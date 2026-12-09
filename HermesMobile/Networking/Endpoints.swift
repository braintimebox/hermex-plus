import Foundation

enum Endpoint {
    case health
    case authStatus
    case authProviders
    case login
    case dashboardLogin
    case logout
    case sessions(includeArchived: Bool = false, archivedLimit: Int? = nil)
    /// HERMEX-FORK 4.4.12: следующая страница списка (limit ≤ 100 на сервере).
    case sessionsPage(offset: Int)
    case sessionsSearch(query: String, content: Bool, depth: Int)
    case session(id: String, includeMessages: Bool, messageLimit: Int?, messageBefore: Int?, expandRenderable: Bool = false)
    /// HERMEX-FORK 4.4.19: история глазами dashboard (/api/sessions/{id}/messages).
    /// Нужен как запасной путь: WebUI отдаёт историю через /api/session?session_id=.
    case sessionMessagesDashboard(id: String, limit: Int?)
    case sessionStatus(id: String)
    case importCLISession
    case newSession
    case renameSession
    case deleteSession
    case pinSession
    case archiveSession
    case branchSession
    /// A real copy: independent messages, tool calls and usage counters, and no
    /// fork lineage. `branchSession` means "fork a child from here" (#25).
    case duplicateSession
    case compressSession
    /// Truncates the session to empty on the server, resetting the title.
    /// Destructive and irreversible: always confirm before calling it (#389).
    case clearSession
    case undoSession
    case retrySession
    case truncateSession
    case updateSession
    case moveSession
    case sessionYolo(sessionID: String?)
    case exportSession(sessionID: String, format: SessionExportFormat)
    case projects
    case createProject
    case renameProject
    case deleteProject
    case chatStart
    case chatStream(streamID: String)
    case chatCancel(streamID: String)
    case chatStreamStatus(streamID: String)
    case chatSteer
    case submitGoal
    case approvalPending(sessionID: String)
    case approvalStream(sessionID: String)
    case approvalRespond
    case clarifyPending(sessionID: String)
    case clarifyStream(sessionID: String)
    case clarifyRespond
    case btw
    case background
    case backgroundStatus(sessionID: String)
    case workspaces
    case workspaceSuggestions(prefix: String)
    case workspaceAdd
    case workspaceRemove
    case workspaceRename
    case workspaceReorder
    case directoryList(sessionID: String, path: String?)
    // HERMEX-FORK: the server has carried these since long before the app knew
    // about them (api/routes.py:15451-15472); the client only ever read files.
    // Manual file management is client work — the contract is already there.
    case fileDelete(sessionID: String, path: String)
    case fileCreate(sessionID: String, path: String, content: String)
    case fileRename(sessionID: String, path: String, newName: String)
    case fileMove(sessionID: String, path: String, destDir: String)
    case fileCreateDir(sessionID: String, path: String)
    case file(sessionID: String, path: String)
    case rawFile(sessionID: String, path: String)
    case media(sessionID: String, path: String)
    case gitInfo(sessionID: String)
    case gitStatus(sessionID: String)
    case gitBranches(sessionID: String)
    case gitDiff(sessionID: String, path: String, kind: String)
    case gitFetch
    case gitPull
    case gitPush
    case gitCheckout
    case gitStashCheckout
    case gitStage
    case gitUnstage
    case gitDiscard
    case gitCommit
    case gitCommitSelected
    case gitCommitMessage
    case gitCommitMessageSelected
    case models
    case modelsLive
    case commands
    case defaultModel
    case reasoning(model: String? = nil, provider: String? = nil)
    case personalities
    case setPersonality
    case profiles
    case switchProfile
    case switchProfileWebUI
    case createProfile
    case providers
    /// `GET /api/provider/quota` — subscription limits or credits for one
    /// provider. `refresh` bypasses the server's 45 s probe cache; a cold probe
    /// can take several seconds, so only explicit refresh gestures pass it.
    case providerQuota(provider: String, refresh: Bool = false)
    case settings
    case updatesCheck
    case updatesApply
    case insights(days: Int)
    case crons
    case cronCreate
    case cronUpdate
    case cronDelete
    /// POST: triggers a run. `/api/crons/run` also serves a GET that reads one
    /// past run's output — that is `cronRunDetail`, a separate case.
    case cronRun
    /// GET on `/api/crons/run`: one past run's full output.
    case cronRunDetail(jobID: String, filename: String)
    case cronHistory(jobID: String, offset: Int, limit: Int)
    case cronPause
    case cronResume
    case cronStatus(jobID: String?)
    case cronOutput(jobID: String, limit: Int?)
    case cronDeliveryOptions
    /// GET: every job's latest completion, for the Tasks list's recent-runs
    /// group. Upstream also accepts `since` for polling; this app does not poll.
    case cronRecent
    case kanbanConfig
    case kanbanBoards
    case kanbanCreateBoard
    case kanbanEditBoard(KanbanEditBoardRequest)
    case kanbanArchiveBoard(KanbanBoardMutationRequest)
    case kanbanMakeBoardActive(KanbanBoardMutationRequest)
    case kanbanDispatch(KanbanDispatchRequest)
    case kanbanBoard(KanbanBoardRequest)
    case kanbanStats(board: String)
    case kanbanAssignees(board: String)
    case kanbanEvents(KanbanEventsRequest)
    case kanbanEventsStream(KanbanEventsStreamRequest)
    case kanbanCardDetail(KanbanCardDetailRequest)
    case kanbanWorkerLog(KanbanWorkerLogRequest)
    case kanbanAddComment(KanbanAddCommentRequest)
    case kanbanCreateCard(KanbanCreateCardRequest)
    case kanbanBulkAction(KanbanBulkActionRequest)
    case kanbanEditCard(KanbanEditCardRequest)
    case kanbanCardStatus(KanbanCardStatusRequest)
    case kanbanBlockCard(KanbanCardActionRequest)
    case kanbanUnblockCard(KanbanCardActionRequest)
    case kanbanAddDependency(KanbanDependencyMutationRequest)
    case kanbanRemoveDependency(KanbanDependencyMutationRequest)
    case memory
    case memoryWrite
    case skills
    case skillContent(name: String, file: String?)
    case toggleSkill
    case plugins
    case upload
    case transcribe
    case tts

    var path: String {
        switch self {
        case .health:
            return "/api/health"
        case .authStatus:
            return "/api/auth/status"
        case .authProviders:
            return "/api/auth/providers"
        case .login:
            return "/api/auth/login"
        case .dashboardLogin:
            // The dashboard's password login. It is NOT a legacy webui endpoint:
            // it lives under the dashboard and is mounted with the proxy prefix
            // (see the `isDashboardRoute` handling in `url(relativeTo:)`).
            return "auth/password-login"
        case .logout:
            // Dashboard logout, mounted like the password login (proxy prefix).
            return "auth/logout"
        case .sessions:
            return "/api/sessions"
        case .sessionsPage:
            return "/api/sessions"
        case .sessionsSearch:
            return "/api/sessions/search"
        case .sessionMessagesDashboard:
            return "/api/sessions"
        case .session:
            return "/api/session"
        case .sessionStatus:
            return "/api/session/status"
        case .importCLISession:
            return "/api/session/import_cli"
        case .newSession:
            return "/api/session/new"
        case .renameSession:
            return "/api/session/rename"
        case .deleteSession:
            return "/api/session/delete"
        case .pinSession:
            return "/api/session/pin"
        case .archiveSession:
            return "/api/session/archive"
        case .branchSession:
            return "/api/session/branch"
        case .duplicateSession:
            return "/api/session/duplicate"
        case .compressSession:
            return "/api/session/compress"
        case .clearSession:
            return "/api/session/clear"
        case .undoSession:
            return "/api/session/undo"
        case .retrySession:
            return "/api/session/retry"
        case .truncateSession:
            return "/api/session/truncate"
        case .updateSession:
            return "/api/session/update"
        case .moveSession:
            return "/api/session/move"
        case .sessionYolo:
            return "/api/session/yolo"
        case .exportSession:
            return "/api/session/export"
        case .projects:
            return "/api/projects"
        case .createProject:
            return "/api/projects/create"
        case .renameProject:
            return "/api/projects/rename"
        case .deleteProject:
            return "/api/projects/delete"
        case .chatStart:
            return "/api/chat/start"
        case .chatStream:
            return "/api/chat/stream"
        case .chatCancel:
            return "/api/chat/cancel"
        case .chatStreamStatus:
            return "/api/chat/stream/status"
        case .chatSteer:
            return "/api/chat/steer"
        case .submitGoal:
            return "/api/goal"
        case .approvalPending:
            return "/api/approval/pending"
        case .approvalStream:
            return "/api/approval/stream"
        case .approvalRespond:
            return "/api/approval/respond"
        case .clarifyPending:
            return "/api/clarify/pending"
        case .clarifyStream:
            return "/api/clarify/stream"
        case .clarifyRespond:
            return "/api/clarify/respond"
        case .btw:
            return "/api/btw"
        case .background:
            return "/api/background"
        case .backgroundStatus:
            return "/api/background/status"
        case .workspaces:
            return "/api/workspaces"
        case .workspaceSuggestions:
            return "/api/workspaces/suggest"
        case .workspaceAdd:
            return "/api/workspaces/add"
        case .workspaceRemove:
            return "/api/workspaces/remove"
        case .workspaceRename:
            return "/api/workspaces/rename"
        case .workspaceReorder:
            return "/api/workspaces/reorder"
        case .directoryList:
                        // 4.4.13: файловый API сервера — /api/files (отдаёт
            // {path, parent, entries:[{name, path, is_directory}]}). /api/list → 404.
            return "/api/files"
        // HERMEX-FORK: paths the server already routes (api/routes.py:15451-15472).
        case .fileDelete:
            return "/api/file/delete"
        case .fileCreate:
            return "/api/file/create"
        case .fileRename:
            return "/api/file/rename"
        case .fileMove:
            return "/api/file/move"
        case .fileCreateDir:
            return "/api/file/create-dir"
        case .file:
            return "/api/file"
        case .rawFile:
            return "/api/files/read"
        case .media:
            return "/api/media"
        case .gitInfo:
            return "/api/git-info"
        case .gitStatus:
            return "/api/git/status"
        case .gitBranches:
            return "/api/git/branches"
        case .gitDiff:
            return "/api/git/diff"
        case .gitFetch:
            return "/api/git/fetch"
        case .gitPull:
            return "/api/git/pull"
        case .gitPush:
            return "/api/git/push"
        case .gitCheckout:
            return "/api/git/checkout"
        case .gitStashCheckout:
            return "/api/git/stash-checkout"
        case .gitStage:
            return "/api/git/stage"
        case .gitUnstage:
            return "/api/git/unstage"
        case .gitDiscard:
            return "/api/git/discard"
        case .gitCommit:
            return "/api/git/commit"
        case .gitCommitSelected:
            return "/api/git/commit-selected"
        case .gitCommitMessage:
            return "/api/git/commit-message"
        case .gitCommitMessageSelected:
            return "/api/git/commit-message-selected"
        case .models:
            return "/api/models"
        case .modelsLive:
            return "/api/models/live"
        case .commands:
            return "/api/commands"
        case .defaultModel:
            return "/api/default-model"
        case .reasoning:
            return "/api/reasoning"
        case .personalities:
            return "/api/personalities"
        case .setPersonality:
            return "/api/personality/set"
        case .profiles:
            return "/api/profiles"
        case .switchProfile:
            // HERMEX-FORK 4.4.8: сервер принимает смену активного профиля на
            // POST /api/profiles/active с телом {"name": …} (dashboard 0.23.x).
            // Прежний /api/profile/switch отдавал 404, поэтому переключение
            // молча не работало (скриншот «не работает смена профиля»).
            return "/api/profiles/active"
        case .switchProfileWebUI:
            // HERMEX-FORK 4.4.19: WebUI переключает профиль на POST /api/profile/switch
            // с телом {"name": …} и ставит подписанную cookie hermes_profile.
            // Без этого /api/session отвечает 409 session_profile_mismatch.
            return "/api/profile/switch"
        case .createProfile:
            return "/api/profile/create"
        case .providers:
            return "/api/providers"
        case .providerQuota:
            return "/api/provider/quota"
        case .settings:
            return "/api/settings"
        case .updatesCheck:
            return "/api/updates/check"
        case .updatesApply:
            return "/api/updates/apply"
        case .insights:
            return "/api/insights"
        case .crons:
            // HERMEX-FORK 4.4.10: сервер держит cron-задачи на /api/cron/jobs
            // (единственное число), старый /api/crons отдавал 404 — экран Tasks
            // показывал «Could Not Load Tasks».
            return "/api/cron/jobs"
        case .cronCreate:
            return "/api/crons/create"
        case .cronUpdate:
            return "/api/crons/update"
        case .cronDelete:
            return "/api/crons/delete"
        case .cronRun, .cronRunDetail:
            return "/api/crons/run"
        case .cronHistory:
            return "/api/crons/history"
        case .cronPause:
            return "/api/crons/pause"
        case .cronResume:
            return "/api/crons/resume"
        case .cronStatus:
            return "/api/crons/status"
        case .cronOutput:
            return "/api/crons/output"
        case .cronDeliveryOptions:
            // Сервер: /api/cron/delivery-targets (200); старый путь давал 404.
            return "/api/cron/delivery-targets"
        case .cronRecent:
            return "/api/crons/recent"
        case .kanbanConfig:
            // Mounted at `/api/plugins/<name>` by the dashboard
            // (`hermes_cli/web_server_dashboard.py:1258-1262`), and relative on purpose:
            // the base address carries the proxy prefix (`…/dash`), so an absolute path
            // would drop it and 404 at the door.
            return "api/plugins/kanban/config"
        case .kanbanBoards, .kanbanCreateBoard:
            return "api/plugins/kanban/boards"
        case let .kanbanEditBoard(request):
            return "api/plugins/kanban/boards/\(request.slug)"
        case let .kanbanArchiveBoard(request):
            return "api/plugins/kanban/boards/\(request.slug)"
        case let .kanbanMakeBoardActive(request):
            return "api/plugins/kanban/boards/\(request.slug)/switch"
        case .kanbanDispatch:
            return "api/plugins/kanban/dispatch"
        case .kanbanBoard:
            return "api/plugins/kanban/board"
        case .kanbanStats:
            return "api/plugins/kanban/stats"
        case .kanbanAssignees:
            return "api/plugins/kanban/assignees"
        case .kanbanEvents:
            return "api/plugins/kanban/events"
        case .kanbanEventsStream:
            // The plugin tails task events over a WebSocket (`/events`); an SSE path does
            // not exist. Until that channel lands with the room stream, the board is read
            // by polling `/board`, so this case stays as a marker, not as a request.
            return "api/plugins/kanban/board"
        case let .kanbanCardDetail(request):
            return "api/plugins/kanban/tasks/\(request.cardID)"
        case let .kanbanWorkerLog(request):
            return "api/plugins/kanban/tasks/\(request.cardID)/log"
        case let .kanbanAddComment(request):
            return "api/plugins/kanban/tasks/\(request.cardID)/comments"
        case .kanbanCreateCard:
            return "api/plugins/kanban/tasks"
        case .kanbanBulkAction:
            return "api/plugins/kanban/tasks/bulk"
        case let .kanbanEditCard(request):
            return "api/plugins/kanban/tasks/\(request.cardID)"
        case let .kanbanCardStatus(request):
            return "api/plugins/kanban/tasks/\(request.cardID)"
        case let .kanbanBlockCard(request):
            return "api/plugins/kanban/tasks/\(request.cardID)/block"
        case let .kanbanUnblockCard(request):
            return "api/plugins/kanban/tasks/\(request.cardID)/unblock"
        case .kanbanAddDependency:
            return "api/plugins/kanban/links"
        case .kanbanRemoveDependency:
            // Same route as the add: the plugin distinguishes them by method (DELETE).
            return "api/plugins/kanban/links"
        case .memory:
            return "/api/memory"
        case .memoryWrite:
            return "/api/memory/write"
        case .skills:
            return "/api/skills"
        case .skillContent:
            return "/api/skills/content"
        case .toggleSkill:
            return "/api/skills/toggle"
        case .plugins:
            return "/api/plugins"
        case .upload:
            return "/api/upload"
        case .transcribe:
            return "/api/transcribe"
        case .tts:
            return "/api/tts"
        }
    }

    var queryItems: [URLQueryItem] {
        switch self {
        case let .chatStream(streamID), let .chatCancel(streamID), let .chatStreamStatus(streamID):
            // HERMEX-FORK: отмена и проверка статуса адресуются конкретному стриму.
            // Без `stream_id` сервер не знает, что отменять, и `cancelChat` уходил
            // в пустоту: локальный стрим закрывался, но сервер продолжал работу.
            return [URLQueryItem(name: "stream_id", value: streamID)]
        case let .sessions(includeArchived, archivedLimit):
            // HERMEX-FORK 4.4.8: без параметров сервер отдаёт 20 самых свежих
            // сессий, а cron-сессии новее человеческих — после входа список
            // выглядел пустым («No sessions yet») при 1905 сессиях в базе
            // (из них 503 не-cron). Просим максимум страницы (сервер принимает
            // limit ≤ 100; 120 уже 422) и исключаем cron.
            // `archived_limit` только вместе с `include_archived=1`.
            var items = [
                URLQueryItem(name: "limit", value: "100"),
                // 4.4.12: свежие сверху. Без order сервер сортирует по created,
                // и недавно продолженная старая сессия уезжала вниз.
                URLQueryItem(name: "order", value: "recent"),
                URLQueryItem(name: "exclude_sources", value: "cron")
            ]
            guard includeArchived else { return items }

            items.append(URLQueryItem(name: "include_archived", value: "1"))
            if let archivedLimit {
                items.append(URLQueryItem(name: "archived_limit", value: "\(archivedLimit)"))
            }
            return items
        case let .sessionsPage(offset):
            // Та же выборка, что и у первой страницы: без одинаковых limit/order
            // вторая страница «съезжала» бы относительно первой.
            var items = [
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "order", value: "recent"),
                URLQueryItem(name: "exclude_sources", value: "cron")
            ]
            if offset > 0 {
                items.append(URLQueryItem(name: "offset", value: "\(offset)"))
            }
            return items
        case let .sessionsSearch(query, content, depth):
            return [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "content", value: content ? "1" : "0"),
                URLQueryItem(name: "depth", value: "\(depth)")
            ]
        case let .session(id, includeMessages, messageLimit, messageBefore, expandRenderable):
            // HERMEX-FORK 4.4.19: история — родной путь WebUI (/api/session?session_id=…).
            // Дашборд отвечает на него 404, поэтому APIClient.session при 404
            // повторяет запрос к /api/sessions/{id}/messages (.sessionMessagesDashboard).
            var items = [URLQueryItem(name: "session_id", value: id)]
            if includeMessages, let messageLimit {
                // 4.4.30: WebUI ИГНОРИРУЕТ `limit` и отдаёт ВЕСЬ транскрипт
                // (проверено: limit=100 → 5796 сообщений, 26.6 МБ). Его параметр —
                // `msg_limit` (msg_limit=200 → 353 сообщения, 1.8 МБ). Дашборд
                // понимает `limit`, поэтому отправляем оба: каждый сервер берёт своё.
                items.append(URLQueryItem(name: "limit", value: "\(messageLimit)"))
                items.append(URLQueryItem(name: "msg_limit", value: "\(messageLimit)"))
            } else if !includeMessages {
                items.append(URLQueryItem(name: "limit", value: "0"))
                items.append(URLQueryItem(name: "msg_limit", value: "0"))
            }
            if let messageBefore {
                items.append(URLQueryItem(name: "msg_before", value: "\(messageBefore)"))
            }
            if expandRenderable {
                items.append(URLQueryItem(name: "expand_renderable", value: "1"))
            }
            return items
        case let .sessionMessagesDashboard(_, limit):
            // Дашборд отдаёт историю с НАЧАЛА (order=oldest) — просим последние.
            var items = [URLQueryItem(name: "order", value: "latest")]
            if let limit { items.append(URLQueryItem(name: "limit", value: "\(limit)")) }
            return items
        case let .exportSession(sessionID, format):
            return [
                URLQueryItem(name: "session_id", value: sessionID),
                URLQueryItem(name: "format", value: format.rawValue)
            ]
        case let .approvalPending(sessionID),
            let .approvalStream(sessionID),
            let .clarifyPending(sessionID),
            let .clarifyStream(sessionID):
            return [URLQueryItem(name: "session_id", value: sessionID)]
        case let .backgroundStatus(sessionID):
            return [URLQueryItem(name: "session_id", value: sessionID)]
        case let .directoryList(sessionID, path):
            var items = [URLQueryItem(name: "session_id", value: sessionID)]
            // 4.4.18: /api/files у сервера принимает только абсолютный путь —
            // относительный «.» давал 400 Bad Request на каждом открытии панели.
            // Без path сервер отдаёт домашний каталог.
            if let path, path.hasPrefix("/") {
                items.append(URLQueryItem(name: "path", value: path))
            }
            return items
        case let .workspaceSuggestions(prefix):
            return [URLQueryItem(name: "prefix", value: prefix)]
        case let .file(sessionID, path),
            let .rawFile(sessionID, path):
            return [
                URLQueryItem(name: "session_id", value: sessionID),
                URLQueryItem(name: "path", value: path)
            ]
        case let .media(sessionID, path):
            return [
                URLQueryItem(name: "session_id", value: sessionID),
                URLQueryItem(name: "path", value: path)
            ]
        case let .gitInfo(sessionID),
            let .gitStatus(sessionID),
            let .gitBranches(sessionID):
            return [URLQueryItem(name: "session_id", value: sessionID)]
        case let .gitDiff(sessionID, path, kind):
            return [
                URLQueryItem(name: "session_id", value: sessionID),
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "kind", value: kind)
            ]
        case let .cronStatus(jobID):
            guard let jobID else { return [] }
            return [URLQueryItem(name: "job_id", value: jobID)]
        case let .cronRunDetail(jobID, filename):
            return [
                URLQueryItem(name: "job_id", value: jobID),
                URLQueryItem(name: "filename", value: filename)
            ]
        case let .cronHistory(jobID, offset, limit):
            return [
                URLQueryItem(name: "job_id", value: jobID),
                URLQueryItem(name: "offset", value: "\(offset)"),
                URLQueryItem(name: "limit", value: "\(limit)")
            ]
        case let .cronOutput(jobID, limit):
            var items = [URLQueryItem(name: "job_id", value: jobID)]
            if let limit {
                items.append(URLQueryItem(name: "limit", value: "\(limit)"))
            }
            return items
        case let .kanbanBoard(request):
            return request.queryItems
        case let .kanbanDispatch(request):
            return request.queryItems
        case let .kanbanStats(board), let .kanbanAssignees(board):
            return [URLQueryItem(name: "board", value: board)]
        case let .kanbanEvents(request):
            return request.queryItems
        case let .kanbanEventsStream(request):
            return request.queryItems
        case let .kanbanCardDetail(request):
            return request.queryItems
        case let .kanbanWorkerLog(request):
            return request.queryItems
        case let .kanbanAddComment(request):
            return request.queryItems
        case let .kanbanCreateCard(request):
            return request.queryItems
        case let .kanbanBulkAction(request):
            return request.queryItems
        case let .kanbanEditCard(request):
            return request.queryItems
        case let .kanbanCardStatus(request):
            return request.queryItems
        case let .kanbanBlockCard(request), let .kanbanUnblockCard(request):
            return request.queryItems
        case let .kanbanAddDependency(request), let .kanbanRemoveDependency(request):
            return request.queryItems
        case let .reasoning(model, provider):
            var items: [URLQueryItem] = []
            if let model, !model.isEmpty {
                items.append(URLQueryItem(name: "model", value: model))
            }
            if let provider, !provider.isEmpty {
                items.append(URLQueryItem(name: "provider", value: provider))
            }
            return items
        case let .insights(days):
            return [URLQueryItem(name: "days", value: "\(days)")]
        case let .providerQuota(provider, refresh):
            var items = [URLQueryItem(name: "provider", value: provider)]
            if refresh {
                items.append(URLQueryItem(name: "refresh", value: "1"))
            }
            return items
        case let .skillContent(name, file):
            var items = [URLQueryItem(name: "name", value: name)]
            if let file {
                items.append(URLQueryItem(name: "file", value: file))
            }
            return items
        default:
            return []
        }
    }

    /// 4.4.11: query-параметры применяет САМ `rawURL` (в его конце), поэтому здесь
    /// только делегирование. В 4.4.9 здесь было второе наложение — сервер получал
    /// дубли (`limit=100&limit=100`), а диагностика уводила в ложную сторону.
    func url(relativeTo baseURL: URL) -> URL {
        rawURL(relativeTo: baseURL)
    }

    private func rawURL(relativeTo baseURL: URL) -> URL {
        let url: URL
        switch self {
        case let .kanbanCardDetail(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID)
        case let .kanbanEditBoard(request):
            url = kanbanBoardURL(relativeTo: baseURL, slug: request.slug)
        case let .kanbanArchiveBoard(request):
            url = kanbanBoardURL(relativeTo: baseURL, slug: request.slug)
        case let .kanbanMakeBoardActive(request):
            url = kanbanBoardURL(relativeTo: baseURL, slug: request.slug, suffix: "/switch")
        case let .kanbanWorkerLog(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID, suffix: "/log")
        case let .kanbanAddComment(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID, suffix: "/comments")
        case let .kanbanEditCard(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID)
        case let .kanbanCardStatus(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID)
        case let .kanbanBlockCard(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID, suffix: "/block")
        case let .kanbanUnblockCard(request):
            url = kanbanTaskURL(relativeTo: baseURL, cardID: request.cardID, suffix: "/unblock")
        case .session:
            // Родной путь WebUI: /api/session?session_id=… (id идёт в query).
            url = baseURL.appending(path: "api/session")
        case let .sessionMessagesDashboard(id, _):
            // Запасной путь дашборда: id обязан быть в ПУТИ.
            let encodedID = id.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? id
            url = baseURL.appending(path: "api/sessions/\(encodedID)/messages")
        default:
            // Kanban is a dashboard plugin, mounted under `<host>/dash/api/plugins/kanban`,
            // and the dashboard's password login lives under `<host>/dash/auth/password-login`.
            // The app's base URL is the Hermes/webui root, where the same path answers with
            // the SPA's HTML instead of JSON — the decode then fails and the screen looks
            // dead. Unless the base already carries the proxy prefix, ask for the dashboard.
            let isDashboardRoute = path.hasPrefix("api/plugins/kanban")
                || path == "auth/password-login"
                || path == "auth/logout"
            let mounted = isDashboardRoute
                ? Self.kanbanMount(in: baseURL) + path
                : path
            url = baseURL.appending(path: mounted)
        }
        guard !queryItems.isEmpty else {
            return url
        }

        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = queryItems
        return components?.url ?? url
    }

    /// The dashboard's proxy prefix for plugin routes: empty when the base already ends
    /// in `/dash` (a link that opens the dashboard directly), `dash/` for the plain host.
    static func kanbanMount(in baseURL: URL) -> String {
        baseURL.path.contains("/dash") ? "" : "dash/"
    }

    private func kanbanTaskURL(relativeTo baseURL: URL, cardID: String, suffix: String = "") -> URL {
        let root = baseURL.appending(path: Self.kanbanMount(in: baseURL) + "api/plugins/kanban/tasks")
        guard var components = URLComponents(url: root, resolvingAgainstBaseURL: false),
              let encodedCardID = cardID.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed)
        else {
            return root
        }
        components.percentEncodedPath += "/\(encodedCardID)\(suffix)"
        return components.url ?? root
    }

    private func kanbanBoardURL(relativeTo baseURL: URL, slug: String, suffix: String = "") -> URL {
        let root = baseURL.appending(path: Self.kanbanMount(in: baseURL) + "api/plugins/kanban/boards")
        guard var components = URLComponents(url: root, resolvingAgainstBaseURL: false),
              let encodedSlug = slug.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed)
        else {
            return root
        }
        components.percentEncodedPath += "/\(encodedSlug)\(suffix)"
        return components.url ?? root
    }

    /// RFC 3986 unreserved characters minus `.`. Encoding dots as well keeps
    /// the special `.` and `..` path segments inert while preserving the exact
    /// Card identity after the server decodes the segment.
    private static let pathSegmentAllowed = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-_~"))
}
