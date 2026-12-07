import Foundation

actor APIClient {
    let baseURL: URL
    let session: URLSession
    /// Transport for calls that may legitimately take minutes. A `URLSession`
    /// fixes its resource ceiling in configuration, so one session cannot serve
    /// both a 60 s JSON call and a 180 s download.
    let longSession: URLSession
    let publicMediaSession: URLSession
    /// The redirect guard wired into both default sessions. Strips the user's
    /// custom headers when the server redirects a same-origin request to a
    /// cross-origin host (#277). `nonisolated` so tests can drive the exact
    /// delegate the client installs; it is immutable and `Sendable`.
    nonisolated let redirectHeaderStripper: CrossOriginHeaderStripper
    /// Sessions this client created (vs. ones a caller injected). A `URLSession`
    /// built with a delegate keeps a strong reference to it and to itself until
    /// invalidated, so we tear these down in `deinit` to avoid leaking them — many
    /// `APIClient`s are created ad hoc and discarded (#277).
    private let ownedSessions: [URLSession]
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    /// Read when building each request so live edits apply without rebuilding the
    /// client. Defaults to the process-wide store; tests inject a fixed list (#255).
    /// Internal, not private, because the upload and transcribe extensions build
    /// their multipart requests by hand and need the same header injection (#61).
    let customHeaderProvider: @Sendable () -> [CustomHeader]

    /// Один запрос в полёте на URL (только идемпотентные GET без тела).
    ///
    /// Привычка, которую это лечит, видна в телеметрии: `/api/session` — восемь
    /// вызовов за 45 минут и все восемь `cancelled`. Экран стартует загрузку,
    /// вид пересоздаётся, ожидающая задача отменяется — и следом идёт новый
    /// запрос. На медленном сервере (профили 13 с) это очередь отмен и повторов.
    ///
    /// Общий запрос живёт в отдельной задаче, поэтому отмена одного ожидающего
    /// не убивает работу для остальных: остальные получат тот же результат.
    private var inFlightGET: [String: Task<(Data, HTTPURLResponse), Error>] = [:]

    /// Сколько раз запрос не пошёл в сеть, потому что уже был в полёте.
    /// Величина нужна телеметрии: рост означает, что экраны дублируют загрузку.
    private(set) var coalescedGETRequests = 0

    // MARK: - Profiles TTL

    /// Profiles answer "which profiles exist and which one is active". They change
    /// only on an explicit switch, but five screens read them on every appear —
    /// telemetry showed 236 requests over 3.5 days on one device, p95 2.3 s and one
    /// tail of 172 s. In-flight coalescing cannot help sequential reads, so a short
    /// TTL does: a screen appearing twice in half a minute makes one request.
    /// `switchProfile` invalidates, so the picker never shows a stale active profile.
    /// Internal, not private: `APIClient+ServerPanels` reads and writes them from
    /// another file (a private member is file-scoped and the extension cannot see it).
    var profilesCache: ProfilesResponse?
    var profilesCacheAt = Date.distantPast
    static let profilesTTL: TimeInterval = 30

    init(
        baseURL: URL,
        session: URLSession? = nil,
        publicMediaSession: URLSession? = nil,
        customHeaderProvider: @escaping @Sendable () -> [CustomHeader] = { CustomHeaderStore.shared.snapshot() }
    ) {
        self.baseURL = baseURL
        self.customHeaderProvider = customHeaderProvider

        // One redirect guard shared by both sessions (same origin + same header
        // provider). Wired into the default sessions so a server-issued
        // same-origin → cross-origin redirect can't forward the user's custom
        // headers off-origin (#277).
        let redirectHeaderStripper = CrossOriginHeaderStripper(
            baseURL: baseURL,
            customHeaderProvider: customHeaderProvider
        )
        self.redirectHeaderStripper = redirectHeaderStripper

        let resolvedSession = session ?? Self.makeDefaultSession(delegate: redirectHeaderStripper)
        let resolvedPublicMediaSession = publicMediaSession
            ?? Self.makeDefaultPublicMediaSession(delegate: redirectHeaderStripper)
        // An injected session is what tests drive, so the long path reuses it:
        // creating a second live transport would bypass the injected stub.
        let resolvedLongSession = session
            ?? Self.makeLongSession(delegate: redirectHeaderStripper)
        self.session = resolvedSession
        self.longSession = resolvedLongSession
        self.publicMediaSession = resolvedPublicMediaSession
        // Only the sessions we created carry our delegate and must be invalidated;
        // an injected session is the caller's to manage.
        var ownedSessions: [URLSession] = []
        if session == nil {
            ownedSessions.append(resolvedSession)
            ownedSessions.append(resolvedLongSession)
        }
        if publicMediaSession == nil { ownedSessions.append(resolvedPublicMediaSession) }
        self.ownedSessions = ownedSessions

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        self.encoder = encoder
    }

    deinit {
        // Break the session ↔ delegate retain so the sessions we created don't
        // outlive this client (#277). `finishTasksAndInvalidate` lets any in-flight
        // request finish first; by deinit there should be none, since an in-flight
        // actor call keeps `self` alive.
        for session in ownedSessions {
            session.finishTasksAndInvalidate()
        }
    }

    func health() async throws -> HealthResponse {
        try await send(endpoint: .health, method: "GET")
    }

    func authStatus() async throws -> AuthStatusResponse {
        try await send(endpoint: .authStatus, method: "GET")
    }

    /// Discovers how the server authenticates — `GET /api/auth/providers`, public.
    func authProviders() async throws -> AuthProvidersResponse {
        try await send(endpoint: .authProviders, method: "GET")
    }

    /// Signs into the dashboard's password provider (`POST /auth/password-login`).
    /// This is the direct Hermes auth path, not the legacy webui `/api/auth/login`.
    func login(username: String, password: String) async throws -> LoginResponse {
        // HERMEX-FORK 4.4.20: WebUI логинит на POST /api/auth/login с {"password": …}
        // (username не нужен, cookie ставится ответом). Дашборд держит свой путь
        // /dash/auth/password-login — он остаётся запасным, если WebUI не отвечает.
        let response: LoginResponse
        do {
            response = try await send(
                endpoint: .login,
                method: "POST",
                body: WebUILoginRequest(password: password)
            )
        } catch APIError.http(let statusCode, _) where statusCode == 404 || statusCode == 405 {
            return try await send(
                endpoint: .dashboardLogin,
                method: "POST",
                body: DashboardLoginRequest(username: username, password: password)
            )
        }

        // HERMEX-FORK 4.4.25: Kanban и часть панелей живут в дашборде
        // (/dash/api/plugins/kanban/*) и требуют ЕГО cookie — с одной лишь
        // webui-сессией они отвечали 401 «no_cookie», и приложение показывало
        // «сессия истекла, войдите заново». Входим и в дашборд тем же паролем;
        // неудача не должна ломать основной вход.
        let _: LoginResponse? = try? await send(
            endpoint: .dashboardLogin,
            method: "POST",
            body: DashboardLoginRequest(username: username, password: password)
        )

        return response
    }

    func logout() async throws -> LoginResponse {
        try await send(endpoint: .logout, method: "POST", body: EmptyBody())
    }

    func send<Response: Decodable>(
        endpoint: Endpoint,
        method: String
    ) async throws -> Response {
        let data = try await sendData(endpoint: endpoint, method: method, encodedBody: nil)
        return try decode(Response.self, from: data)
    }

    func send<Response: Decodable, Body: Encodable>(
        endpoint: Endpoint,
        method: String,
        body: Body?,
        timeout: TimeInterval? = nil
    ) async throws -> Response {
        let encodedBody = try body.map { try encoder.encode($0) }
        let data = try await sendData(endpoint: endpoint, method: method, encodedBody: encodedBody, timeout: timeout)
        return try decode(Response.self, from: data)
    }

    func decode<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
        HeavyOperationTracker.begin("APIClient.decode")
        defer { HeavyOperationTracker.end() }
        // v2 telemetry: parse cost as its own span, so a slow open can be split
        // into network and parsing instead of being attributed to "loading".
        let span = SpanTracer.shared.begin("decode")
        span?.set("bytes", data.count)
        do {
            let value = try decoder.decode(Response.self, from: data)
            if let span { SpanTracer.shared.end(span, outcome: .success) }
            return value
        } catch {
            if let span { SpanTracer.shared.end(span, outcome: .failure) }
            throw APIError.decoding(underlying: error)
        }
    }

    func sendData(
        endpoint: Endpoint,
        method: String
    ) async throws -> Data {
        try await sendData(endpoint: endpoint, method: method, encodedBody: nil)
    }

    func sendData<Body: Encodable>(
        endpoint: Endpoint,
        method: String,
        body: Body?
    ) async throws -> Data {
        let encodedBody = try body.map { try encoder.encode($0) }
        return try await sendData(endpoint: endpoint, method: method, encodedBody: encodedBody)
    }

    func sendData(
        endpoint: Endpoint,
        method: String,
        encodedBody: Data?,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        try await sendDataReturningResponse(
            endpoint: endpoint,
            method: method,
            encodedBody: encodedBody,
            timeout: timeout
        ).0
    }

    /// Same request/error contract as `sendData`, but also returns the
    /// `HTTPURLResponse` so callers can read response headers (e.g. the
    /// `Content-Disposition` filename on `GET /api/session/export`).
    ///
    /// `accept` overrides the default `application/json` Accept header for
    /// endpoints whose 2xx response is a file download rather than JSON.
    func sendDataReturningResponse(
        endpoint: Endpoint,
        method: String,
        encodedBody: Data?,
        timeout: TimeInterval? = nil,
        accept: String = "application/json"
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: endpoint.url(relativeTo: baseURL))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Slow server work (e.g. LLM commit-message generation) needs more than the
        // 60s session default, so callers can widen the per-request timeout.
        if let timeout { request.timeoutInterval = timeout }
        // Custom headers first, then built-ins so Accept/Content-Type always win.
        customHeaderProvider().apply(to: &request)
        // 4.5.8: одно имя на действие уезжает вместе с запросом. Сервер и агент
        // пишут его в свои строки, поэтому цепочку «тап → ответ модели» можно
        // собрать выборкой по одному идентификатору, а не сверкой двух логов
        // по времени. Без заголовка сервер работает как раньше.
        if let traceId = TraceChain.shared.currentTraceId {
            request.setValue(traceId, forHTTPHeaderField: "X-Hermes-Trace")
        }
        request.setValue(accept, forHTTPHeaderField: "Accept")

        if let encodedBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = encodedBody
        }

        // Дедупликация идемпотентных запросов. POST/PATCH с телом не трогаем:
        // повтор такой операции меняет состояние, и склеивать её нельзя.
        guard method == "GET", encodedBody == nil else {
            return try await perform(request, endpoint: endpoint, method: method, timeout: timeout)
        }

        let dedupeKey = request.url?.absoluteString ?? endpoint.url(relativeTo: baseURL).absoluteString
        if let existing = inFlightGET[dedupeKey] {
            coalescedGETRequests += 1
            return try await existing.value
        }

        let shared = Task { [self] () -> (Data, HTTPURLResponse) in
            do {
                let value = try await perform(request, endpoint: endpoint, method: method, timeout: timeout)
                await clearInFlight(dedupeKey)
                return value
            } catch {
                await clearInFlight(dedupeKey)
                throw error
            }
        }
        inFlightGET[dedupeKey] = shared
        return try await shared.value
    }

    private func clearInFlight(_ key: String) {
        inFlightGET[key] = nil
    }

    /// Единственная точка, где запрос реально уходит и пишется спан.
    private func perform(
        _ request: URLRequest,
        endpoint: Endpoint,
        method: String,
        timeout: TimeInterval?
    ) async throws -> (Data, HTTPURLResponse) {
        // v2 telemetry: every request passes through here, so this is the one
        // place that can answer "was it the network, the server, or us".
        // The endpoint is normalised (ids collapsed) so paths cannot leak data.
        let span = SpanTracer.shared.begin("http.request")
        var spanOutcome: SpanTracer.Outcome = .cancelled
        var spanStatus = -1
        var spanBytes = 0
        var spanErrorKind = "none"
        defer {
            span?.set("endpoint", Self.normalizedPath(endpoint.url(relativeTo: baseURL).path))
            span?.set("method", method)
            span?.set("status", spanStatus)
            span?.set("bytesIn", spanBytes)
            span?.set("errorKind", spanErrorKind)
            if let span { SpanTracer.shared.end(span, outcome: spanOutcome) }
        }

        let data: Data
        let response: URLResponse
        // Long calls opt into the long ceiling explicitly; everything else stays
        // under the short one, so a dead connection costs seconds, not minutes.
        let transport = (timeout ?? 0) >= SessionTimeouts.longCallThreshold ? longSession : session
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            spanOutcome = (error as? URLError)?.code == .cancelled ? .cancelled : .failure
            spanErrorKind = (error as? URLError)?.code == .cancelled ? "cancelled" : "network"
            throw APIError.network(underlying: error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            spanErrorKind = "no_response"
            spanOutcome = .failure
            throw APIError.http(statusCode: -1, body: nil)
        }

        spanStatus = httpResponse.statusCode
        spanBytes = data.count

        if httpResponse.statusCode == 401 {
            spanErrorKind = "unauthorized"
            spanOutcome = .failure
            throw APIError.unauthorized
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            spanErrorKind = "http"
            spanOutcome = .failure
            throw APIError.http(
                statusCode: httpResponse.statusCode,
                body: String(data: data, encoding: .utf8)
            )
        }

        spanOutcome = .success
        return (data, httpResponse)
    }

    /// Collapses path identifiers so `endpoint` is a stable dimension:
    /// `/api/session/5f3c…/messages` → `/api/session/:id/messages`.
    /// Prevents ids (and anything id-like) from reaching telemetry.
    static func normalizedPath(_ path: String) -> String {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        let normalized = segments.map { segment -> String in
            if segment.count >= 12, segment.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
                return ":id"
            }
            return String(segment)
        }
        return normalized.joined(separator: "/")
    }

    func downloadData(
        from url: URL,
        using session: URLSession,
        mapsUnauthorized: Bool
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Same-origin media (incl. the user's own server via the cookie-less
        // publicMediaSession) traverses the proxy, so it carries the custom
        // headers. But downloadData also fetches *external* transcript media
        // (third-party image URLs); those must NOT receive the headers, which may
        // be secrets — that would leak them off-origin. Built-in Accept set after
        // so it wins (#255).
        if Self.isSameOrigin(url, as: baseURL) {
            customHeaderProvider().apply(to: &request)
        }
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.network(underlying: error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.http(statusCode: -1, body: nil)
        }

        if mapsUnauthorized && httpResponse.statusCode == 401 {
            throw APIError.unauthorized
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw APIError.http(
                statusCode: httpResponse.statusCode,
                body: String(data: data, encoding: .utf8)
            )
        }

        return data
    }

    /// Stream a GET to a temporary file on disk (bypasses memory-backed
    /// `data(for:)`). Use for large binaries (e.g. an .ipa) where loading the
    /// whole response into a single `Data` would spike memory or be dropped.
    /// Returns the temp file URL; the caller owns/moves it.
    func downloadFile(
        from url: URL,
        using session: URLSession
    ) async throws -> URL {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        customHeaderProvider().apply(to: &request)
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        let (tempURL, response) = try await longSession.download(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.http(statusCode: -1, body: nil)
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw APIError.http(statusCode: httpResponse.statusCode, body: nil)
        }
        return tempURL
    }

    static func isSameOrigin(_ url: URL, as baseURL: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let baseScheme = baseURL.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              let baseHost = baseURL.host?.lowercased()
        else {
            return false
        }

        return scheme == baseScheme
            && host == baseHost
            && normalizedPort(for: url) == normalizedPort(for: baseURL)
    }

    private static func normalizedPort(for url: URL) -> Int? {
        if let port = url.port {
            return port
        }

        switch url.scheme?.lowercased() {
        case "http":
            return 80
        case "https":
            return 443
        default:
            return nil
        }
    }
}

/// Session-level timeouts for the default sessions `APIClient` creates.
///
/// Neither was set before, so both were whatever `URLSessionConfiguration.default`
/// implies: `timeoutIntervalForRequest = 60s` and, more importantly,
/// `timeoutIntervalForResource = 7 days`. The resource timeout is the one that
/// bites — it is the ceiling for a whole transfer, and a connection that dies
/// without a FIN (server gone, tunnel dropped) leaves the request waiting against
/// a seven-day budget. A request that passes an explicit `timeout:` overrides only
/// the *request* interval, so nothing bounded the total.
///
/// These are ceilings, not per-call values: a caller that passes `timeout:` still
/// wins for that request. Chosen so a stalled connection surfaces as an error the
/// UI can show, within a wait a person will tolerate.
enum SessionTimeouts {
    /// Time allowed between bytes of a response. The host is reachable and
    /// answering, so a gap this long means it stopped.
    static let request: TimeInterval = 30
    /// Ceiling for a whole transfer on the default session.
    ///
    /// This used to be 300 s, and the field data showed why that is too much:
    /// a connection that dies without a FIN keeps the transfer open until the
    /// ceiling, so a user saw a five-minute "hang" (`http.request` max 300.04 s,
    /// session load 305.10 s). Sixty seconds is longer than any healthy JSON
    /// call needs and short enough to surface as an error the UI can explain.
    static let resource: TimeInterval = 60
    /// Ceiling for calls that are legitimately slow: raw file downloads and
    /// commit-message generation already pass `timeout: 180`.
    static let longResource: TimeInterval = 600
    /// A caller passing at or above this `timeout:` is routed to the long
    /// session; below it, the short ceiling protects the user from a stall.
    static let longCallThreshold: TimeInterval = 120

    /// Applied to both default session configurations, so the two cannot drift.
    static func apply(to configuration: URLSessionConfiguration) {
        configuration.timeoutIntervalForRequest = request
        configuration.timeoutIntervalForResource = resource
    }

    /// Same request interval, long resource ceiling: only the transport differs.
    static func applyLong(to configuration: URLSessionConfiguration) {
        configuration.timeoutIntervalForRequest = request
        configuration.timeoutIntervalForResource = longResource
    }
}

private extension APIClient {
    /// Applies the shared session timeouts. Kept as a thin hop so both factories
    /// read identically and a future third factory cannot silently omit them.
    static func applySessionTimeouts(to configuration: URLSessionConfiguration) {
        SessionTimeouts.apply(to: configuration)
    }

    static func makeDefaultSession(delegate: URLSessionDelegate?) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        applySessionTimeouts(to: configuration)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    static func makeLongSession(delegate: URLSessionDelegate?) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        SessionTimeouts.applyLong(to: configuration)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    static func makeDefaultPublicMediaSession(delegate: URLSessionDelegate?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        // Media transfers are the one class that legitimately outlives a minute
        // on cellular: images, audio and downloads. JSON goes through the short
        // session instead, so a dead socket there costs seconds, not minutes.
        SessionTimeouts.applyLong(to: configuration)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}

/// Тело входа WebUI: пароль без username (сервер аутентифицирует одного владельца).
private struct WebUILoginRequest: Encodable {
    let password: String
}

private struct DashboardLoginRequest: Encodable {
    let provider: String = "basic"
    let username: String
    let password: String
}

private struct EmptyBody: Encodable {}

/// A `URLSession` redirect guard that removes the user's custom request headers
/// when the server redirects a **same-origin** request to a **cross-origin** host.
///
/// `APIClient` only attaches custom headers (e.g. `Authorization`, `X-Api-Key`)
/// to same-origin requests (#255). But if the server answers a same-origin
/// request with a 3xx redirect to another host, `URLSession` would by default
/// forward those headers to the new host. `URLSession` already strips
/// `Authorization` (and a few sensitive headers) on cross-origin redirects, so
/// the realistic residual leak is a non-`Authorization` custom header (e.g.
/// `X-Api-Key`) — which may be a secret. This delegate closes that gap (#277).
///
/// Same-origin → same-origin redirects keep the headers (a proxy path rewrite
/// still needs them); a request with no custom headers is left byte-identical.
/// Only `willPerformHTTPRedirection` is implemented, so every other delegate
/// responsibility (TLS trust, auth challenges) falls back to `URLSession`'s
/// default handling — unchanged from when these sessions had no delegate.
///
/// `@unchecked Sendable` is safe: both stored properties are immutable and
/// `Sendable` (the header provider is `@Sendable`); `NSObject` just isn't
/// `Sendable` on its own.
final class CrossOriginHeaderStripper: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let baseURL: URL
    private let customHeaderProvider: @Sendable () -> [CustomHeader]

    init(baseURL: URL, customHeaderProvider: @escaping @Sendable () -> [CustomHeader]) {
        self.baseURL = baseURL
        self.customHeaderProvider = customHeaderProvider
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Same-origin (or an indeterminate destination): follow the redirect with
        // headers untouched. We only strip when we can prove the hop is off-origin.
        guard let destination = request.url,
              !APIClient.isSameOrigin(destination, as: baseURL) else {
            completionHandler(request)
            return
        }

        // Cross-origin hop: drop every configured custom header by name so none of
        // the user's (possibly secret) headers reach the new host. Names match
        // case-insensitively because HTTP field names are case-insensitive.
        //
        // The strip set is read from the live config here — the same source that
        // applied the headers. If the user removed a header from the store between
        // a request being sent and its redirect arriving, that header's value could
        // slip through unstripped (a sub-second live-edit race; see #277 review).
        // Accepted as a known narrow gap; closing it would require carrying the
        // applied-name set through the redirect.
        let namesToStrip = Set(
            customHeaderProvider()
                .filter { $0.isApplicable }
                .map { $0.sanitizedName.lowercased() }
        )
        guard !namesToStrip.isEmpty, let fields = request.allHTTPHeaderFields else {
            completionHandler(request)
            return
        }

        // Remove each matching header by its real (original-case) name. We clear
        // fields individually via `setValue(nil:)` rather than reassigning
        // `allHTTPHeaderFields`, because that setter merges new keys instead of
        // deleting omitted ones, so a filtered dictionary would not drop anything.
        var sanitized = request
        for name in fields.keys where namesToStrip.contains(name.lowercased()) {
            sanitized.setValue(nil, forHTTPHeaderField: name)
        }
        completionHandler(sanitized)
    }
}
