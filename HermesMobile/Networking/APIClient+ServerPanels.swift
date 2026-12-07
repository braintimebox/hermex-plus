import Foundation

extension APIClient {
    /// HERMEX-FORK 4.4.6: сервер может не иметь маршрута (404/405/501) — для
    /// НЕОБЯЗАТЕЛЬНЫХ панелей (проекты, модели, настройки, проверка обновлений,
    /// команды) это не ошибка, а «фича недоступна». Возвращаем пустой объект,
    /// чтобы экран не показывал «server endpoint was not found» вместо данных.
    /// Все поля этих ответов — optional, поэтому `{}` декодируется безопасно.
    func sendOrEmpty<T: Decodable>(endpoint: Endpoint, method: String) async throws -> T {
        do {
            return try await send(endpoint: endpoint, method: method)
        } catch APIError.http(let statusCode, _) where statusCode == 400 || statusCode == 404 || statusCode == 405 || statusCode == 501 {
            // 400 добавлен по факту: `/api/session/yolo` на сервере 0.23.x
            // отвечает 400, а не 404 — и приложение считало это ошибкой
            // (122 ответа за сутки). Для необязательного маршрута «не понял
            // запрос» означает то же, что и «маршрута нет»: флага нет.
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: Data("{}".utf8))
        }
    }

    /// Вариант с телом запроса: POST к необязательному маршруту (404/405/501)
    /// отдаёт пустой объект вместо ошибки на экране.
    func sendOrEmpty<T: Decodable, Body: Encodable>(
        endpoint: Endpoint,
        method: String,
        body: Body
    ) async throws -> T {
        do {
            return try await send(endpoint: endpoint, method: method, body: body)
        } catch APIError.http(let statusCode, _) where statusCode == 400 || statusCode == 404 || statusCode == 405 || statusCode == 501 {
            // 400 добавлен по факту: `/api/session/yolo` на сервере 0.23.x
            // отвечает 400, а не 404 — и приложение считало это ошибкой
            // (122 ответа за сутки). Для необязательного маршрута «не понял
            // запрос» означает то же, что и «маршрута нет»: флага нет.
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: Data("{}".utf8))
        }
    }

    func models() async throws -> ModelsResponse {
        try await sendOrEmpty(endpoint: .models, method: "GET")
    }

    /// Live (uncached) model list for the active provider. The server resolves
    /// the provider itself when no `provider` param is sent and echoes it back,
    /// so callers can match the result against the cached catalog's groups.
    func modelsLive() async throws -> ModelsLiveResponse {
        try await sendOrEmpty(endpoint: .modelsLive, method: "GET")
    }

    func commands() async throws -> CommandsResponse {
        try await sendOrEmpty(endpoint: .commands, method: "GET")
    }

    /// Saves the default model. Pass `provider` whenever the row names its
    /// provider (`provider_id` from the catalog group): Core persists
    /// `{model, provider}` atomically and resolves slash-qualified ids like
    /// `anthropic/...` through the named provider's route. Without it such an
    /// id can be persisted through the wrong provider.
    func saveDefaultModel(model: String, provider: String? = nil) async throws -> DefaultModelResponse {
        try await send(
            endpoint: .defaultModel,
            method: "POST",
            body: DefaultModelRequest(model: model, provider: provider)
        )
    }

    /// Reasoning status for a specific model/provider (`GET /api/reasoning`).
    /// Passing the session's current model + provider makes `supported_efforts`
    /// model-accurate (mirrors the upstream WebUI composer chip, issue #18);
    /// with no params the server resolves the config default model instead.
    func reasoning(model: String? = nil, provider: String? = nil) async throws -> ReasoningStatusResponse {
        // 4.4.13: /api/reasoning у сервера 0.23.x нет — пустой статус, без плашки.
        try await sendOrEmpty(endpoint: .reasoning(model: model, provider: provider), method: "GET")
    }

    func saveReasoningEffort(
        _ effort: String,
        sessionID: String
    ) async throws -> ReasoningStatusResponse {
        try await send(
            endpoint: .reasoning(),
            method: "POST",
            body: ReasoningEffortRequest(effort: effort, sessionId: sessionID)
        )
    }

    func saveReasoningDisplay(_ display: String) async throws -> ReasoningStatusResponse {
        try await send(
            endpoint: .reasoning(),
            method: "POST",
            body: ReasoningDisplayRequest(display: display)
        )
    }

    func personalities() async throws -> PersonalitiesResponse {
        try await send(endpoint: .personalities, method: "GET")
    }

    func setPersonality(sessionID: String, name: String) async throws -> PersonalitySetResponse {
        try await send(
            endpoint: .setPersonality,
            method: "POST",
            body: PersonalitySetRequest(sessionId: sessionID, name: name)
        )
    }

    func profiles(forceRefresh: Bool = false) async throws -> ProfilesResponse {
        if !forceRefresh,
           let cached = profilesCache,
           Date().timeIntervalSince(profilesCacheAt) < Self.profilesTTL {
            return cached
        }
        let fresh: ProfilesResponse = try await send(endpoint: .profiles, method: "GET")
        profilesCache = fresh
        profilesCacheAt = Date()
        return fresh
    }

    func switchProfile(name: String) async throws -> ProfileSwitchResponse {
        let response: ProfileSwitchResponse
        do {
            response = try await send(
                endpoint: .switchProfile,
                method: "POST",
                body: ProfileSwitchRequest(name: name)
            )
        } catch APIError.http(let statusCode, _) where statusCode == 404 || statusCode == 405 {
            // 4.4.19: WebUI держит переключение на /api/profile/switch.
            response = try await send(
                endpoint: .switchProfileWebUI,
                method: "POST",
                body: ProfileSwitchRequest(name: name)
            )
        }
        // The active profile just changed, so the cached list is stale by definition.
        profilesCache = nil
        profilesCacheAt = .distantPast
        return response
    }

    /// Creates a new profile (`POST /api/profile/create`), mirroring the webui's
    /// create form payload: `clone_config` is always sent, everything else only
    /// when provided (`clone_from` is intentionally omitted — the server clones
    /// from the active profile). Rejected with 403 in single-profile mode.
    func createProfile(
        name: String,
        cloneConfig: Bool = false,
        defaultModel: String? = nil,
        modelProvider: String? = nil,
        baseUrl: String? = nil,
        apiKey: String? = nil
    ) async throws -> ProfileCreateResponse {
        try await send(
            endpoint: .createProfile,
            method: "POST",
            body: ProfileCreateRequest(
                name: name,
                cloneConfig: cloneConfig,
                defaultModel: defaultModel,
                modelProvider: modelProvider,
                baseUrl: baseUrl,
                apiKey: apiKey
            )
        )
    }

    func providers() async throws -> ProvidersResponse {
        try await sendOrEmpty(endpoint: .providers, method: "GET")
    }

    func settings() async throws -> SettingsResponse {
        try await sendOrEmpty(endpoint: .settings, method: "GET")
    }

    /// Writes the single server-synced session-visibility key (#19):
    /// `POST /api/settings {"show_cli_sessions": <bool>}`. Upstream
    /// `save_settings(body)` merges exactly the keys sent — nothing else is
    /// touched — and responds with the full saved settings dict, so the
    /// response reuses `SettingsResponse`. A general settings editor stays
    /// out of scope.
    func updateSettings(showCliSessions: Bool) async throws -> SettingsResponse {
        try await send(
            endpoint: .settings,
            method: "POST",
            body: ShowCliSessionsUpdateRequest(showCliSessions: showCliSessions)
        )
    }

    /// Writes only the server-synced Claude Code session visibility key.
    func updateSettings(showClaudeCodeSessions: Bool) async throws -> SettingsResponse {
        try await send(
            endpoint: .settings,
            method: "POST",
            body: ShowClaudeCodeSessionsUpdateRequest(
                showClaudeCodeSessions: showClaudeCodeSessions
            )
        )
    }

    func updatesCheck() async throws -> UpdatesCheckResponse {
        try await sendOrEmpty(endpoint: .updatesCheck, method: "GET")
    }

    /// Forces a *live* update check: `POST /api/updates/check` with `{ "force": true }`.
    /// Upstream runs a real `git fetch` for this path (`check_for_updates(force=True)`),
    /// whereas the plain GET only returns the cached status. Same response shape, so
    /// `UpdatesCheckResponse` is reused. Used by the manual "Check for updates" button (#308).
    func updatesCheckForced() async throws -> UpdatesCheckResponse {
        try await send(
            endpoint: .updatesCheck,
            method: "POST",
            body: UpdatesCheckForceRequest(force: true)
        )
    }

    /// Applies a pending repo update. The server pulls `--ff-only` and then
    /// restarts itself, so the caller must tolerate a brief connection outage
    /// and re-poll afterwards. Defaults to the `webui` target (issue #180 scope;
    /// no `agent` target, `/force`, or `/summary`).
    func applyUpdate(target: String = "webui") async throws -> UpdatesApplyResponse {
        try await send(
            endpoint: .updatesApply,
            method: "POST",
            body: UpdatesApplyRequest(target: target)
        )
    }

    func insights(days: Int) async throws -> InsightsResponse {
        // 4.4.10: /api/insights у сервера 0.23.x нет. Экран Usage показывал
        // «Server insights failed»; пустой ответ включает локальный fallback
        // без предупреждения.
        try await sendOrEmpty(endpoint: .insights(days: days), method: "GET")
    }
}

private struct DefaultModelRequest: Encodable {
    let model: String
    /// The catalog row's provider, so the server persists `{model, provider}`
    /// atomically and resolves slash-qualified ids through the right route.
    /// Surface split, verified in source: the compatibility pin
    /// (`f1d399b4`, `routes.py:4475`) reads only `body.get("model")` and
    /// silently ignores the extra key; `set_hermes_default_model` accepts
    /// `provider` from upstream HEAD `a00b02f` (`api/config.py:4780`).
    /// Optional so a providerless custom-model save still sends the bare
    /// `{model}` body; synthesized Encodable omits nil keys.
    let provider: String?
}

private struct ReasoningEffortRequest: Encodable {
    let effort: String
    let sessionId: String
}

private struct ReasoningDisplayRequest: Encodable {
    let display: String
}

private struct PersonalitySetRequest: Encodable {
    let sessionId: String
    let name: String
}

private struct ProfileSwitchRequest: Encodable {
    let name: String
}

private struct ProfileCreateRequest: Encodable {
    let name: String
    let cloneConfig: Bool
    let defaultModel: String?
    let modelProvider: String?
    let baseUrl: String?
    let apiKey: String?
}

private struct UpdatesApplyRequest: Encodable {
    let target: String
}

private struct UpdatesCheckForceRequest: Encodable {
    let force: Bool
}

private struct ShowCliSessionsUpdateRequest: Encodable {
    // Encoded as `show_cli_sessions` via the client's convertToSnakeCase strategy.
    let showCliSessions: Bool
}

private struct ShowClaudeCodeSessionsUpdateRequest: Encodable {
    // Encoded as `show_claude_code_sessions` by convertToSnakeCase.
    let showClaudeCodeSessions: Bool
}
