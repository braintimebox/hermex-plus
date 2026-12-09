import SwiftUI
import SwiftData
import UIKit

@MainActor
struct SessionListView: View {
    private static let searchChromeIconVisualSize: CGFloat = 36
    private static let searchChromeIconHitTarget: CGFloat = 44

    @Bindable var authManager: AuthManager
    let server: URL
    private let draftStore: ChatDraftStore
    @Binding private var pendingSharedImport: SharedImportReservation?
    private let didRoutePendingSharedImport: (SharedImportReservation) -> Void
    private let hasWaitingSharedImport: Bool
    private let openNextSharedImport: () -> Void
    @Binding private var pendingDeepLinkedSessionID: String?
    @Binding private var requestedNewChat: NewChatRequest?
    /// Запрос раздела, поднятый в `ContentView`: применяется, даже если ссылка
    /// пришла, пока список не был смонтирован.
    @Binding private var pendingSectionRequest: String?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var viewModel: SessionListViewModel
    @State private var navigationState: SessionNavigationState
    @State private var sessionPendingRename: SessionSummary?
    @State private var sessionPendingDeletion: SessionSummary?
    @State private var sessionPendingProjectCreation: SessionSummary?
    @State private var sessionOpenErrorMessage: String?
    @State private var sessionOpenTask: Task<Void, Never>?
    @State private var sessionExportShareItem: SessionExportShareItem?
    @State private var isPresentingProjectCreation = false
    @State private var isPresentingAddServer = false
    @State private var projectPendingDeletion: ProjectSummary?
    @State private var projectPendingRename: ProjectSummary?
    @State private var searchText = ""
    @State private var showsBots = false
    /// Groups opens the inbox filtered to rooms; Bots opens it filtered to bots.
    @State private var botsScope: BotInbox.Scope = .bots
    /// The 4 × 3 workspace launcher's tiles, per server. Built on first appearance
    /// because it needs the active server URL.
    ///
    /// HERMEX-FORK 4.4.8: сама сетка показывается только при включённом тумблере
    /// (`SectionVisibilitySettings.launcherKey`, по умолчанию false) — иначе
    /// двенадцать пустых плиток «Add» занимали первый экран.
    @AppStorage(SectionVisibilitySettings.launcherKey) private var showsLauncherSection = true
    @State private var launcherStore: LauncherStore?
    /// Режим правки панели: включается и выключается встряхиванием телефона.
    @State private var launcherEditing = false
    /// Set while the "add an existing object" picker is open, with the slot to fill.
    @State private var launcherAddSlot: LauncherAddSlot?
    /// A bot tile that has to wait for the bot roster before it can be opened.
    @State private var launcherPendingBot: BotDestination?
    /// A group tile, resolved the same way once the roster is live.
    @State private var launcherPendingRoom: BotRoomKey?
    /// True while a bot chat or a room is open inside the bots stack. The dock stays on
    /// the section roots (Groups/Bots lists) and leaves only for a conversation.
    @State private var botsInConversation = false
    /// The dock's measured height, so the floating button clears it exactly.
    @State private var dockHeight: CGFloat = 0
    @State private var isSearchVisible = false
    @State private var isSearchFocused = false
    @State private var searchChromeIsExpanded = false
    @State private var selectedProjectID: String?
    @State private var sidebarScrollPosition: String?
    @State private var didCompleteInitialLoad = false
    @State private var returnRefreshID: UUID?
    @State private var pendingSharedDraft: String?
    @State private var pendingSharedAttachments: [SharedAttachmentImport] = []
    @State private var showSharedDestinationPicker = false
    /// The reservation backing `pendingSharedDraft`; released exactly once when the
    /// chosen destination consumes it (consume-once, incl. cancel).
    @State private var pendingSharedReservation: SharedImportReservation?
    @State private var showExistingSessionPicker = false
    @State private var sharedDraftForExistingSession: (draft: String, attachments: [SharedAttachmentImport])?
    @State private var showingChatSchedulePicker = false
    @FocusState private var searchFieldIsFocused: Bool
    @AppStorage(SessionSidebarDisclosureSettings.profilesAreExpandedKey)
    private var profilesAreExpanded = SessionSidebarDisclosureSettings.defaultProfilesAreExpanded
    @AppStorage(SessionSidebarDisclosureSettings.projectsAreExpandedKey)
    private var projectsAreExpanded = SessionSidebarDisclosureSettings.defaultProjectsAreExpanded
    @AppStorage(SessionSidebarDisclosureSettings.scheduledSessionsAreExpandedKey)
    private var scheduledSessionsAreExpanded = SessionSidebarDisclosureSettings.defaultScheduledSessionsAreExpanded
    @AppStorage(SessionRowDisplaySettings.showMessageCountKey) private var showsSessionMessageCount = true
    @AppStorage(SessionRowDisplaySettings.showWorkspaceKey) private var showsSessionWorkspace = true
    @AppStorage(SessionRowDisplaySettings.showCronSessionsKey) private var showsCronSessions = true
    @AppStorage(SessionRowDisplaySettings.showSubagentSessionsKey)
    private var showsSubagentSessions = SessionRowDisplaySettings.defaultShowsSubagentSessions
    @AppStorage(SectionVisibilitySettings.tasksKey) private var showsTasksSection = true
    @AppStorage(SectionVisibilitySettings.kanbanKey) private var showsKanbanSection = true
    @AppStorage(SectionVisibilitySettings.skillsKey) private var showsSkillsSection = true
    @AppStorage(SectionVisibilitySettings.memoryKey) private var showsMemorySection = true
    @AppStorage(SectionVisibilitySettings.insightsKey) private var showsInsightsSection = true
    // UX ТЗ v0.2 §2.1: Active Profile is the first thing on the Sessions screen, so
    // it is visible by default. The old default was `false`, which left the section's
    // leading control hidden on every install that never opened Navigation settings.
    @AppStorage(SectionVisibilitySettings.activeProfileKey) private var showsActiveProfileSection = true
    @AppStorage(SectionVisibilitySettings.projectsKey) private var showsProjectsSection = true
    @AppStorage("sidebar_shows_saved_section") private var showsSavedSection = true
    // Per-server key (#19): the CLI toggle mirrors the active server's
    // `show_cli_sessions`, so its cached value must not leak across servers.
    // Configured in `init`, where the server URL is known.
    @AppStorage private var showsCliSessions: Bool
    @AppStorage private var showsClaudeCodeSessions: Bool
    @AppStorage(HeaderLogoColor.storageKey) private var headerLogoColorHex = HeaderLogoColor.defaultHex
    @AppStorage(PrimaryActionTintSettings.isEnabledKey) private var tintsPrimaryActions = false
    @AppStorage(GlassPreference.isEnabledKey) private var isGlassEnabled = GlassPreference.defaultIsEnabled
    @AppStorage(SessionIdentitySettings.displayNameKey) private var identityDisplayName = ""
    @AppStorage(SessionIdentitySettings.initialsKey) private var identityInitials = ""
    @AppStorage(SessionIdentitySettings.avatarImageDataKey) private var identityAvatarImageData: Data?
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @AppStorage(BotModeGate.isEnabledKey) private var isBotModeEnabled = true

    init(
        authManager: AuthManager,
        server: URL,
        pendingSharedImport: Binding<SharedImportReservation?> = .constant(nil),
        didRoutePendingSharedImport: @escaping (SharedImportReservation) -> Void = { _ in },
        hasWaitingSharedImport: Bool = false,
        openNextSharedImport: @escaping () -> Void = {},
        pendingDeepLinkedSessionID: Binding<String?> = .constant(nil),
        requestedNewChat: Binding<NewChatRequest?> = .constant(nil),
        pendingSectionRequest: Binding<String?> = .constant(nil),
        draftStore: ChatDraftStore? = nil
    ) {
        self.authManager = authManager
        self.server = server
        _pendingSharedImport = pendingSharedImport
        self.didRoutePendingSharedImport = didRoutePendingSharedImport
        self.hasWaitingSharedImport = hasWaitingSharedImport
        self.openNextSharedImport = openNextSharedImport
        self.draftStore = draftStore ?? .shared
        _pendingDeepLinkedSessionID = pendingDeepLinkedSessionID
        _requestedNewChat = requestedNewChat
        _pendingSectionRequest = pendingSectionRequest
        _viewModel = State(initialValue: SessionListViewModel(server: server))
        _navigationState = State(
            initialValue: SessionNavigationState(
                lastSelectedSessionID: SessionNavigationPersistence.load(for: server)
            )
        )
        _showsCliSessions = AppStorage(
            wrappedValue: SessionRowDisplaySettings.showsCliSessions(for: server),
            SessionRowDisplaySettings.showCliSessionsKey(for: server)
        )
        _showsClaudeCodeSessions = AppStorage(
            wrappedValue: SessionRowDisplaySettings.showsClaudeCodeSessions(for: server),
            SessionRowDisplaySettings.showClaudeCodeSessionsKey(for: server)
        )
    }

    var body: some View {
        let base = navigationContainer
            // The floating New Chat button sits on the container, above the dock, by the
            // dock's own measured height. It used to live inside the list, where the
            // full-screen background made its 16 pt count from the screen edge and the
            // dock clipped it (owner screenshot, 4.3.2).
            // New Chat is a list affordance: on the section root only. Inside a chat it
            // covered the composer's corner and had nothing to do — the chat's own send
            // button is the action there.
            .overlay(alignment: .bottomTrailing) {
                if !isSearchingSessions, !showsBots, navigationState.destination == nil {
                    newSessionButton
                        .padding(.trailing, 20)
                        .padding(.bottom, (showsAppDock ? dockHeight : 0) + 16)
                }
            }
            .onPreferenceChange(DockHeightKey.self) { dockHeight = $0 }
            .task(id: server) {
                if launcherStore == nil {
                    launcherStore = LauncherStore(server: server)
                }
                await publishLauncherCatalog()
            }
            // The widget's own picker ("Edit Widget") reads the catalog from the App
            // Group and has no network access, so it showed "No options available"
            // until the user happened to open the add sheet. Publishing whenever the
            // session roster changes removes that hidden prerequisite.
            .onChange(of: viewModel.sessions.count) { _, _ in publishLauncherCatalogChats() }
            .sheet(item: $launcherAddSlot) { request in
                if let launcherStore {
                    LauncherAddSheet(
                        slot: request.slot,
                        server: server,
                        sessions: viewModel.sessions,
                        store: launcherStore
                    )
                }
            }
            .onChange(of: pendingSharedImport?.reservationID) { if pendingSharedImport != nil { showsBots = false } }
            .onChange(of: isBotModeEnabled) { if !isBotModeEnabled { showsBots = false } }
            .safeAreaInset(edge: .top, spacing: 0) {
                if hasWaitingSharedImport {
                    waitingSharedImportBanner
                }
            }
            .sheet(item: $sessionExportShareItem) { item in
                SessionExportShareSheet(fileURL: item.fileURL)
                    .presentationDetents([.medium, .large])
                    .adaptiveFormPresentation()
                    .ignoresSafeArea()
                    // The temp file lives in its own UUID directory (see
                    // SessionListViewModel.export); remove the directory once
                    // the share sheet is gone, shared and cancelled alike.
                    .onDisappear {
                        try? FileManager.default.removeItem(
                            at: item.fileURL.deletingLastPathComponent()
                        )
                    }
            }
            .sheet(item: $sessionPendingRename) { session in
                SessionRenameSheet(
                    initialTitle: SessionRowView.displayTitle(for: session),
                    isSaving: viewModel.isRenamingSession
                ) {
                    sessionPendingRename = nil
                } onSave: { title in
                    Task {
                        guard let session = sessionPendingRename else { return }

                        let didRename = await rename(session, to: title)
                        if didRename {
                            sessionPendingRename = nil
                        }
                    }
                }
                .presentationDetents([.height(180), .medium])
            }
            .alert("Session Action Failed", isPresented: sessionOpenErrorIsPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sessionOpenErrorMessage ?? "")
            }
            .sheet(item: $sessionPendingProjectCreation) { session in
                ProjectCreationSheet(
                    existingProjectCount: viewModel.projects.count,
                    isSaving: viewModel.isCreatingProject || viewModel.isMovingSession
                ) {
                    sessionPendingProjectCreation = nil
                } onSave: { name, color in
                    Task {
                        let didMove = await viewModel.createProject(
                            named: name,
                            color: color,
                            moving: session,
                            modelContext: modelContext
                        )
                        handleLastError()

                        if didMove {
                            sessionPendingProjectCreation = nil
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $isPresentingProjectCreation) {
                ProjectCreationSheet(
                    existingProjectCount: viewModel.projects.count,
                    isSaving: viewModel.isCreatingProject
                ) {
                    isPresentingProjectCreation = false
                } onSave: { name, color in
                    Task {
                        let didCreate = await viewModel.createEmptyProject(
                            named: name,
                            color: color,
                            modelContext: modelContext
                        )
                        handleLastError()

                        if didCreate {
                            isPresentingProjectCreation = false
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(item: $projectPendingRename) { project in
                ProjectRenameSheet(
                    project: project,
                    isSaving: viewModel.isRenamingProject
                ) {
                    projectPendingRename = nil
                } onSave: { name, color in
                    Task {
                        let didRename = await viewModel.rename(project, named: name, color: color)
                        handleLastError()

                        if didRename {
                            projectPendingRename = nil
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $isPresentingAddServer) {
                // Reuse #17's add-server flow directly as a power-user shortcut.
                // On success `addServer` switches the active server, which
                // rebuilds this stack via ContentView's `.id(server)` (#283).
                AddServerView(authManager: authManager)
            }
            .sheet(isPresented: $showingChatSchedulePicker) {
                ScheduleMessageSheet(
                    draftMessage: "",
                    client: APIClient(baseURL: server)
                ) { date, text, target in
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

                    let sessionId: String
                    let sessionTitle: String?
                    switch target {
                    case .currentChat:
                        sessionId = ""
                        sessionTitle = nil
                    case .newChat(let title):
                        sessionId = ""
                        sessionTitle = title
                    case .existing(let pickedID, let pickedTitle):
                        sessionId = pickedID
                        sessionTitle = pickedTitle
                    }

                    modelContext.insert(
                        PendingScheduledMessage(
                            sessionId: sessionId,
                            sessionTitle: sessionTitle,
                            draftText: text,
                            scheduledAt: date,
                            serverURLString: server.absoluteString
                        )
                    )
                    // Commit immediately so the detached-context fetches in
                    // Tasks/Scheduled see the new row without autosave delay.
                    try? modelContext.save()
                    showingChatSchedulePicker = false
                } onCancel: {
                    showingChatSchedulePicker = false
                }
            }
            .confirmationDialog(
                "Send shared content to…",
                isPresented: $showSharedDestinationPicker,
                titleVisibility: .visible
            ) {
                Button("New Chat") {
                    navigationState.select(
                        PendingNewChatRoute(
                            initialDraft: pendingSharedDraft ?? "",
                            initialAttachments: pendingSharedAttachments
                        )
                    )
                    // Consume-once: the shared draft is routed to ONE destination.
                    // Clear it here (mirrors the "Choose existing…" branch) so a
                    // stale shared draft can't leak into a later New Chat.
                    pendingSharedDraft = nil
                    pendingSharedAttachments = []
                    if let reservation = pendingSharedReservation {
                        didRoutePendingSharedImport(reservation)
                    }
                    pendingSharedReservation = nil
                }
                Button("Choose existing…") {
                    showExistingSessionPicker = true
                }
                Button("Cancel", role: .cancel) {
                    // Abandoning the shared import: clear the staged draft so a
                    // cancelled Share Sheet action can't leak into a later chat.
                    pendingSharedDraft = nil
                    pendingSharedAttachments = []
                    sharedDraftForExistingSession = nil
                    if let reservation = pendingSharedReservation {
                        didRoutePendingSharedImport(reservation)
                    }
                    pendingSharedReservation = nil
                }
            }
            .sheet(isPresented: $showExistingSessionPicker) {
                ExistingSessionPicker(
                    sessions: viewModel.sections.flatMap(\.sessions),
                    onSelect: { session in
                        sharedDraftForExistingSession = (
                            draft: pendingSharedDraft ?? "",
                            attachments: pendingSharedAttachments
                        )
                        pendingSharedDraft = nil
                        pendingSharedAttachments = []
                        showExistingSessionPicker = false
                        // Consume-once, same as the New Chat and Cancel branches:
                        // without releasing the reservation the destination dialog
                        // re-arms on the next scene activation and asks the same
                        // question again ("Send shared content to…" after every
                        // return to the app).
                        if let reservation = pendingSharedReservation {
                            didRoutePendingSharedImport(reservation)
                        }
                        pendingSharedReservation = nil
                        navigationState.select(session)
                        persistLastSelectedSession()
                    },
                    onCancel: { showExistingSessionPicker = false }
                )
            }
            .task {
                // Start the normal refresh immediately so a slow direct session
                // request cannot leave the sidebar empty. Deep-link resolution still
                // owns navigation precedence and is awaited before stored selection
                // restoration.
                await SessionListInitialLoad.run(
                    resolvePendingDeepLink: {
                        await openPendingDeepLinkedSessionIfNeeded()
                    },
                    refreshSessionsAndActiveProfile: {
                        await refreshSessionsAndActiveProfile()
                    }
                )
                guard !Task.isCancelled else { return }
                didCompleteInitialLoad = true
                // Ordered after the deep link so restoreIfNeeded() sees the explicit
                // destination and leaves the stored selection alone.
                restoreLastSelectedSessionIfNeeded()
                // Dispatch any due scheduled messages
                await viewModel.dispatchDueScheduledMessages(modelContext: modelContext)
            }
            .task(id: remoteSearchTaskID) {
                await viewModel.searchSessions(query: searchText, content: true, depth: 5)
            }
            .task(id: activeSessionMonitorTaskID) {
                await monitorActiveSessionRows()
            }
            .task(id: returnRefreshID) {
                guard returnRefreshID != nil else { return }
                await refreshSessionsAndActiveProfile()
            }
            .task {
                // Periodic dispatch of due scheduled messages (every 30s)
                while !Task.isCancelled {
                    await viewModel.dispatchDueScheduledMessages(modelContext: modelContext)
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .task {
                // Auto-reconnect: while the list is showing a load failure and has
                // no rows to fall back on, retry every 10s so it recovers on its
                // own without a manual Retry tap.
                //
                // This used to key on `isOffline`, which is set only when
                // `CacheFallbackPolicy` recognises the failure as a connectivity
                // error. Every other failure — an unrecognised network code, a
                // 500, a malformed response — left `isOffline == false`, so the
                // screen kept its full-page "Could not load sessions" error and
                // nothing ever retried: the app only refreshed the chats when the
                // user tapped Retry. Keying on the visible failure instead makes
                // every load error self-heal.
                while !Task.isCancelled {
                    if viewModel.sessions.isEmpty, viewModel.sessionLoadError != nil, !viewModel.isLoading {
                        await viewModel.load(modelContext: modelContext)
                    }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            .onAppear {
                MainThreadWatchdog.shared.setScreen("SessionList")
                HermexLogger.shared.log(type: "event", screen: "SessionList", message: "session list appeared")
                openPendingSharedImportIfNeeded()
                openRequestedNewChatIfNeeded()
                refreshAfterReturningIfNeeded()
            }
            .onDisappear {
                sessionOpenTask?.cancel()
                viewModel.invalidateSessionOpening()
            }
            .onChange(of: pendingSharedImport) {
                openPendingSharedImportIfNeeded()
            }
            // HERMEX-FORK: the activation hook for an incoming share lives in
            // `sessionListSurface`, not here. This chain is long enough that one
            // more modifier fails to type-check as a single expression (runs
            // 37121532212 at line 430, 37122039325 at line 427) — the cost is the
            // chain, not the closure, so the hook was moved to an expression with
            // room for it instead of being reworded here.
            .onChange(of: pendingDeepLinkedSessionID) {
                // A deep link or a new-chat request is a navigation intent:
                // close the bots sheet first, then open the session.
                if pendingDeepLinkedSessionID != nil { showsBots = false }
                Task { await openPendingDeepLinkedSessionIfNeeded() }
            }
            .onChange(of: requestedNewChat) {
                if requestedNewChat != nil { showsBots = false }
                openRequestedNewChatIfNeeded()
            }
    return base
        .onChange(of: showsProjectsSection) {
            // The "All" button that clears a project filter lives in the
            // Projects header, so hiding the section mid-filter would strand
            // the list on one project with no way back (#189).
            guard !showsProjectsSection else { return }
            selectedProjectID = nil
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The dock IS the navigation, so it is drawn exactly where it navigates:
            // the Chats root and the utility sections (Kanban, Settings). It is absent
            // in the bots branch and inside a conversation — there its height plus the
            // keyboard left the composer no room, which is the bug 4.3.0 shipped.
            if showsAppDock {
                AppDock(
                    selection: $navigationState.selectedTab,
                    available: availableTabs,
                    isEditing: $launcherEditing
                )
            }
        }
        .onChange(of: navigationState.selectedTab) { _, tab in
            // The sections are the existing surfaces, not new ones: Bots and Groups are
            // the inbox, Kanban and Settings are the utility destinations that already
            // existed. Only the way in changes.
            switch tab {
            case .chats:
                showsBots = false
                navigationState.clearDestination()
            case .bots:
                botsScope = .bots
                showsBots = true
            case .groups:
                botsScope = .rooms
                showsBots = true
            case .kanban:
                showsBots = false
                navigationState.select(.kanban)
            case .settings:
                showsBots = false
                navigationState.select(.settings(nil))
            }
        }
        .onChange(of: navigationState.destination) { oldValue, newValue in
            SessionListDestinationReturn.run(
                from: oldValue,
                to: newValue,
                suppressEmptyPlaceholders: viewModel.removeEmptySidebarPlaceholders,
                refreshSessions: refreshAfterReturningIfNeeded
            )
        }
        .modifier(
            SessionActionConfirmations(
                viewModel: viewModel,
                sessionPendingDeletion: $sessionPendingDeletion,
                projectPendingDeletion: $projectPendingDeletion,
                deleteSession: { session in
                    Task { await delete(session) }
                },
                deleteProject: { project in
                    Task { await delete(project) }
                }
            )
        )
        .focusedSceneValue(\.hermexSceneActions, sceneActions)
    }

    private var waitingSharedImportBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.and.arrow.down")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text("Another shared item is waiting")
                    .font(.subheadline.weight(.semibold))
                Text("Open it when you are done with this draft.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button("Open Next", action: openNextSharedImport)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
        .accessibilityElement(children: .contain)
    }

    private var showsBotsInbox: Bool {
        BotModeGate.showsBotsInbox(isEnabled: isBotModeEnabled, userPickedBots: showsBots)
    }

    /// The dock is drawn on every section root — Chats, Groups, Bots, Kanban, Settings —
    /// and leaves only for a conversation, where its height would fight the composer.
    private var showsAppDock: Bool {
        if botsInConversation { return false }
        if case .session = navigationState.destination { return false }
        if case .newChat = navigationState.destination { return false }
        return true
    }

    /// Observed, not read through a function: a plain `UserDefaults` read is invisible to
    /// SwiftUI, so reordering in Settings left the dock unchanged until relaunch. The
    /// @AppStorage wrapper makes the order a real dependency of this view.
    @AppStorage(NavigationPreferences.dockOrderKey) private var dockOrderRaw = ""

    /// The dock's composition is the owner's, not the app's: the stored order decides
    /// which sections appear and in what sequence. A section whose feature is off is
    /// dropped here (its editor row says why), so the dock never carries a dead button.
    private var availableTabs: [AppTab] {
        NavigationPreferences
            .availableSections(from: dockOrderRaw, botModeEnabled: isBotModeEnabled, kanbanEnabled: showsKanbanSection)
            .map(\.tab)
    }

    @ViewBuilder
    private var navigationContainer: some View {
        if showsBotsInbox {
            NavigationStack {
                // The ported inbox owns its own navigation, but it is this stack's root, so
                // iOS draws no back chevron for it and the picker that got us here lives on
                // the other side of the switch. The leading button it renders calls this.
                BotsInboxView(
                    server: server,
                    scope: botsScope,
                    isInConversation: $botsInConversation,
                    pendingDestination: $launcherPendingBot,
                    pendingRoom: $launcherPendingRoom,
                    onClose: { showsBots = false }
                )
            }
        } else if horizontalSizeClass == .regular {
            NavigationSplitView {
                sessionListSurface
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
            } detail: {
                NavigationStack {
                    regularWidthDetail
                }
            }
            .navigationSplitViewStyle(.balanced)
            .id(navigationState.rootRevision)
        } else {
            NavigationStack {
                sessionListSurface
                    .navigationDestination(item: navigationDestinationBinding) { destination in
                        navigationDestination(destination)
                    }
            }
        }
    }

    private var sessionListSurface: some View {
        // The FAB is an overlay of the content, not a sibling of the full-screen
        // background. A Color that ignores the safe area stretched the ZStack to the
        // screen edge, so the button's 16 pt were measured from the edge — under the
        // dock, which then clipped it (owner screenshot, 4.3.2). An overlay lives in
        // the content's bounds, which the dock's safe-area inset has already shrunk.
        content
            .background {
                Color(.systemBackground)
                    .ignoresSafeArea()
                    // HERMEX-FORK: the share-activation hook rides here, on a leaf
                    // whose chain is two nodes long, instead of in `body` — see the
                    // note at the top of the body chain. The observer reports every
                    // return to the foreground; the callback decides whether a staged
                    // share still has its destination dialog.
                    .background(SceneActivationObserver { reaskShareDestinationIfActive() })
            }
    }

    @ViewBuilder
    private var regularWidthDetail: some View {
        if let destination = navigationState.destination {
            navigationDestination(destination)
        } else {
            ContentUnavailableView {
                Label("Select a Chat", systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text("Choose a session from the sidebar or start a new chat.")
            } actions: {
                Button("New Chat", action: openNewChat)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func navigationDestination(_ destination: SessionNavigationDestination) -> some View {
        switch destination {
        case .session(let session):
            let initialDraft = sharedDraftForExistingSession?.draft ?? ""
            let initialAttachments = sharedDraftForExistingSession?.attachments ?? []
            ChatView(
                session: session,
                server: server,
                onAPIError: authManager.handleAPIError,
                initialDraft: initialDraft,
                initialAttachments: initialAttachments,
                draftStore: draftStore
            )
                .id(session.id)
                // Consume-once: `sharedDraftForExistingSession` carries the
                // shared (Share Sheet) draft routed into ONE destination chat.
                // ChatView reads `initialDraft` once in its @State init, so
                // clearing here after first appearance prevents the stale
                // draft leaking into every OTHER session opened this launch.
                .onAppear { sharedDraftForExistingSession = nil }
        case .newChat(let route):
            PendingNewChatView(
                initialDraft: route.initialDraft,
                initialAttachments: route.initialAttachments,
                autoStartsVoiceInput: route.autoStartsVoiceInput,
                profileName: route.profileName,
                server: server,
                viewModel: viewModel,
                onAPIError: authManager.handleAPIError,
                onSessionCreated: rememberCreatedSession,
                draftStore: draftStore
            )
            .id(route.id)
        case .utility(let destination):
            utilityDestination(destination)
        }
    }

    @ViewBuilder
    private var savedMessagesDestination: some View {
        SavedMessagesView { sessionId, _ in
            let summary = SessionSummary(sessionId: sessionId, title: "Chat")
            selectSession(summary)
        }
    }

    @ViewBuilder
    private func utilityDestination(_ destination: SessionListUtilityDestination) -> some View {
        Group {
            switch destination {
            case .settings(let scrollTo):
                SettingsView(authManager: authManager, server: server, initialScrollTarget: scrollTo)
            case .tasks:
                TasksView(server: server, onAPIError: authManager.handleAPIError)
            case .kanban:
                KanbanView(server: server, onAPIError: authManager.handleAPIError)
            case .skills:
                SkillsView(server: server, onAPIError: authManager.handleAPIError)
            case .pluginsHooks:
                PluginsHooksView(server: server, onAPIError: authManager.handleAPIError)
            case .memory:
                MemoryView(server: server, onAPIError: authManager.handleAPIError)
            case .insights:
                InsightsView(server: server, onAPIError: authManager.handleAPIError)
            case .archived:
                ArchivedSessionsView(server: server, onAPIError: authManager.handleAPIError)
            case .scheduledMessages:
                ScheduledMessagesView { msg in
                    await sendScheduledNow(msg)
                }
            case .scheduled:
                ScheduledSessionsView(
                    viewModel: viewModel,
                    showsCronSessions: showsCronSessions,
                    showsMessageCount: showsSessionMessageCount,
                    showsWorkspace: showsSessionWorkspace,
                    selectedSessionID: horizontalSizeClass == .regular
                        ? navigationState.selectedSessionID
                        : nil,
                    actions: sessionRowActions
                )
            case .saved:
                savedMessagesDestination
            }
        }
        .adaptiveSecondaryNavigationTitle()
    }

    private var navigationDestinationBinding: Binding<SessionNavigationDestination?> {
        Binding(
            get: { navigationState.destination },
            set: { destination in
                guard destination == nil else { return }
                navigationState.clearDestination()
            }
        )
    }

    /// Publishes the chat roster into the App Group so the widget's system picker has
    /// something to show. Without it "Edit Widget" reported "No options available",
    /// because the extension cannot reach the server and only the add sheet ever wrote
    /// this file.
    /// Publishes every openable object — chats, bots and groups — into the App Group.
    ///
    /// The widget's own picker reads this file and has no network. Publishing only
    /// chats left it with a half-empty list, and bots/groups appeared there only
    /// after the user happened to open the add sheet.
    private func publishLauncherCatalog() async {
        var entries: [LauncherCatalog.Entry] = viewModel.sessions.compactMap { session in
            guard let id = session.sessionId, !id.isEmpty else { return nil }
            let title = (session.title?.isEmpty == false ? session.title! : "Untitled chat")
            return LauncherCatalog.Entry(id: "chat:\(id)", title: title)
        }

        let inbox = BotInbox(server: server)
        inbox.scope = .all
        await inbox.open()
        if inbox.connection != nil {
            for profile in inbox.profiles {
                entries.append(LauncherCatalog.Entry(id: "bot:\(profile.id)", title: profile.name))
            }
            for room in inbox.rooms {
                entries.append(LauncherCatalog.Entry(id: "group:\(room.id)", title: room.name))
            }
        }

        guard !entries.isEmpty else { return }
        LauncherCatalog.publish(entries)
    }

    private func publishLauncherCatalogChats() {
        let entries: [LauncherCatalog.Entry] = viewModel.sessions.compactMap { session in
            guard let id = session.sessionId, !id.isEmpty else { return nil }
            let title = (session.title?.isEmpty == false ? session.title! : "Untitled chat")
            return LauncherCatalog.Entry(id: "chat:\(id)", title: title)
        }
        guard !entries.isEmpty else { return }
        LauncherCatalog.publish(entries)
    }

    /// Opens what a launcher tile names. The tile is a shortcut, so this only
    /// switches to the owning section and points it at the existing object — it
    /// never creates anything.
    private func openLauncherItem(_ item: LauncherItem) {
        openLauncherTarget(kind: item.kind, objectID: item.objectID)
    }

    /// Единственный маршрут «плитка → объект». Им пользуются и панель в приложении,
    /// и тап по плитке виджета: два разных пути разошлись бы в поведении.
    /// Цель, которую ещё нельзя открыть: сессии не загрузились. Ждёт загрузки.
    @State private var pendingLauncherChatID: String?

    /// Раздел из ссылки виджета. Запрос снимается только после того, как навигация
    /// его применила, — иначе холодный старт и пересоздание экрана его съедали.
    private func consumePendingSection() {
        guard let name = DeepLinkInbox.shared.peekSection(),
              let tab = AppTab(rawValue: name)
        else { return }
        DeepLinkInbox.shared.clearSection()
        HermexLogger.shared.log(
            type: "deeplink",
            screen: "launcher",
            message: "section-apply \(name) from=\(navigationState.selectedTab.rawValue)"
        )
        pendingSectionRequest = nil
        navigationState.select(tab: tab)
        // `onChange` в теле мог ещё не быть установлен на момент холодного старта:
        // применяем состояние экрана руками, а не надеемся на реакцию.
        switch tab {
        case .bots:
            botsScope = .bots
            showsBots = true
        case .groups:
            botsScope = .rooms
            showsBots = true
        case .chats:
            showsBots = false
            navigationState.clearDestination()
        default:
            showsBots = false
        }
        HermexLogger.shared.log(
            type: "deeplink",
            screen: "launcher",
            message: "section-applied \(name) tab=\(navigationState.selectedTab.rawValue) bots=\(showsBots)"
        )
    }

    /// Забрать цель из буфера ровно один раз (уведомление либо появление).
    private func consumePendingLauncherTarget() {
        guard let target = DeepLinkInbox.shared.peekTarget(),
              let kind = LauncherObjectKind(rawValue: target.kind)
        else { return }
        HermexLogger.shared.log(
            type: "deeplink",
            screen: "launcher",
            message: "target-consumed \(target.kind)",
            extras: ["objectID": target.objectID]
        )
        openLauncherTarget(kind: kind, objectID: target.objectID)
        // Снимаем только здесь: если экземпляр вида был заменён, запрос дождётся
        // живого экрана, а не исчезнет вместе с ним.
        DeepLinkInbox.shared.clearTarget()
    }

    private func openLauncherTarget(kind: LauncherObjectKind, objectID: String) {
        switch kind {
        case .chat:
            guard let session = viewModel.sessions.first(where: { $0.sessionId == objectID }) else {
                // Список может быть ещё не загружен (холодный старт из виджета).
                // Держим цель до прихода сессий; если её нет и тогда — чат удалён
                // или лежит под другим профилем, гадать не будем.
                pendingLauncherChatID = objectID
                return
            }
            pendingLauncherChatID = nil
            // No tab switch here: the launcher is drawn on the Chats root, so the
            // section is already `.chats`. Switching would fire the dock's
            // `onChange`, which clears the destination we are about to set.
            showsBots = false
            navigationState.select(session)
        case .bot:
            // 4.5.11: scope не сбрасывался, поэтому вход «в ботов» открывал
            // ровно то, что было выбрано в доке последним — чаще всего группы.
            // Теперь пункт «боты» всегда означает ботов, а группы — группы.
            botsScope = .bots
            showsBots = true
            botsScope = .bots
            navigationState.select(tab: .bots)
            Task { await prepareLauncherBot(profileID: objectID) }
        case .group:
            showsBots = true
            botsScope = .rooms
            navigationState.select(tab: .groups)
            Task { await prepareLauncherRoom(roomID: objectID) }
        }
    }

    /// Resolves the bot connection the tile's profile belongs to, then hands the
    /// inbox a destination it can open once its roster is live.
    private func prepareLauncherBot(profileID: String) async {
        let inbox = BotInbox(server: server)
        inbox.scope = .all
        await inbox.open()
        guard let connection = inbox.connection,
              inbox.profiles.contains(where: { $0.id == profileID })
        else { return }
        launcherPendingBot = BotDestination(
            server: server,
            connectionID: connection.id,
            profile: profileID
        )
    }

    /// Same for a group: identity is the room id inside the live connection.
    private func prepareLauncherRoom(roomID: String) async {
        let inbox = BotInbox(server: server)
        inbox.scope = .all
        await inbox.open()
        guard let connection = inbox.connection,
              inbox.rooms.contains(where: { $0.id == roomID })
        else { return }
        launcherPendingRoom = BotRoomKey(
            server: server,
            connectionID: connection.id,
            roomID: roomID
        )
    }

    private var content: some View {
        List {
            header
                .sessionsTopChromeListRow()

            if showsLauncherSection, let launcherStore, !isSearchingSessions {
                WorkspaceLauncherView(
                    store: launcherStore,
                    isEditing: $launcherEditing,
                    onOpen: openLauncherItem,
                    onOpenSystem: { target in
                        switch target {
                        case .tasks: selectDestination(.tasks)
                        case .kanban: selectDestination(.kanban)
                        case .skills: selectDestination(.skills)
                        case .plugins: selectDestination(.pluginsHooks)
                        case .memory: selectDestination(.memory)
                        case .usage: selectDestination(.insights)
                        case .saved: selectDestination(.saved)
                        case .archived: selectDestination(.archived)
                        }
                    },
                    onAdd: { slot in launcherAddSlot = LauncherAddSlot(slot: slot) }
                )
                .sessionsScreenListRow()
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }

            // The "Sessions | Bots" segmented picker used to live here, gated on
            // bot mode. It was a second, competing way into BotsInboxView: the dock
            // already owns that navigation through `navigationState.selectedTab`
            // (.bots → botsScope .bots, .groups → .rooms, .chats → showsBots false).
            // Two controls for one destination meant the screen's state could be
            // changed from two places, and the picker disappeared entirely outside
            // bot mode while the dock's Bots entry did not. Removed by the owner's
            // UX ТЗ v0.2 §2.3; Bots and Groups stay reachable from the dock only.

            // Кэш списка не объявляется: сохранённый список и есть список.
            if !isSearchingSessions {
                SessionSidebarUtilityRows(
                    viewModel: viewModel,
                    topPadding: 10,
                    automatedVisibility: automatedSessionVisibility,
                    sectionVisibility: sidebarSectionVisibility,
                    profilesAreExpanded: $profilesAreExpanded,
                    projectsAreExpanded: $projectsAreExpanded,
                    selectedProjectID: $selectedProjectID,
                    projectPendingDeletion: $projectPendingDeletion,
                    projectPendingRename: $projectPendingRename,
                    openDestination: selectDestination,
                    switchActiveProfile: { profile in
                        Task { await switchActiveProfile(profile) }
                    },
                    presentProjectCreation: {
                        isPresentingProjectCreation = true
                    }
                )
            }

            if scheduledSessionGroups.showsDisclosure(isSearchActive: isSearchingSessions) {
                ScheduledSessionsDisclosure(
                    viewModel: viewModel,
                    searchText: searchText,
                    sessions: scheduledSessionGroups.scheduled,
                    totalCount: scheduledSessionGroups.totalScheduledCount,
                    isSearchActive: isSearchingSessions,
                    showsMessageCount: showsSessionMessageCount,
                    showsWorkspace: showsSessionWorkspace,
                    selectedSessionID: horizontalSizeClass == .regular
                        ? navigationState.selectedSessionID
                        : nil,
                    userIsExpanded: $scheduledSessionsAreExpanded,
                    actions: sessionRowActions,
                    viewAll: { selectDestination(.scheduled) }
                )
            }

            SessionListRowsSection(
                viewModel: viewModel,
                searchText: searchText,
                sessions: scheduledSessionGroups.ordinary,
                emptyTitle: emptySessionsTitle,
                emptyDescription: emptySessionsDescription,
                isSearchActive: isSearchingSessions,
                showsMessageCount: showsSessionMessageCount,
                showsWorkspace: showsSessionWorkspace,
                selectedSessionID: horizontalSizeClass == .regular
                    ? navigationState.selectedSessionID
                    : nil,
                actions: sessionRowActions,
                suppressEmptyState: !scheduledSessionGroups.scheduled.isEmpty
            )

            if showsArchivedEntry {
                archivedEntryRow
                    .sessionsScreenListRow()
            }

            Color.clear
                .frame(height: 104)
                .sessionsScreenListRow()
                .accessibilityHidden(true)
        }
        .listStyle(.plain)
        .onReceive(NotificationCenter.default.publisher(for: .hermesOpenSection)) { _ in
            consumePendingSection()
        }
        // Запрос, поднятый в родителе: срабатывает и после повторного монтирования.
        .onChange(of: pendingSectionRequest) { _, _ in
            consumePendingSection()
        }
        // Тап по плитке виджета: открыть именно этот объект.
        .onReceive(NotificationCenter.default.publisher(for: .hermesOpenLauncherTarget)) { _ in
            consumePendingLauncherTarget()
        }
        // Холодный старт: уведомление могло уйти до подписки — забираем остаток.
        .onAppear {
            consumePendingSection()
            consumePendingLauncherTarget()
        }
        .task {
            // Холодный старт: экран мог быть пересоздан после первого onAppear.
            consumePendingSection()
            consumePendingLauncherTarget()
        }
        .onChange(of: viewModel.sessions.count) { _, _ in
            guard let pendingID = pendingLauncherChatID else { return }
            guard viewModel.sessions.contains(where: { $0.sessionId == pendingID }) else { return }
            pendingLauncherChatID = nil
            openLauncherTarget(kind: .chat, objectID: pendingID)
        }
        .background {
            // Встряхивание телефона — вход и выход из режима правки панели.
            // Детектор живёт здесь: это тот список, который виден всегда.
            ShakeDetector {
                guard showsLauncherSection else { return }
                launcherEditing.toggle()
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        // On the List itself, not the navigation container: a refresh action
        // set higher up is inherited by every ScrollView in pushed chats, which
        // made the composer's attachment strip pullable.
        .refreshable {
            await refreshSessionsAndActiveProfile()
        }
        // Let rows hug their content instead of the 44pt default minimum, so the
        // single-line utility/disclosure rows aren't padded out and stay aligned
        // with the tightly-packed navigation rows.
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .scrollPosition(id: $sidebarScrollPosition)
        .background(Color(.systemBackground))
        .scrollDismissesKeyboard(.interactively)
        // Disclosure subrows are real List rows; drive their fold from the List
        // so insert/remove animates. Value-based so it works with @AppStorage.
        .animation(SessionListMotion.disclosureAnimation(reduceMotion: reduceMotion), value: profilesAreExpanded)
        .animation(SessionListMotion.disclosureAnimation(reduceMotion: reduceMotion), value: projectsAreExpanded)
        .animation(SessionListMotion.disclosureAnimation(reduceMotion: reduceMotion), value: scheduledSessionsAreExpanded)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: searchChromeIsExpanded ? 0 : 16) {
            HermesHeaderLogo(selectedColor: selectedHeaderLogoColor)
                .frame(width: searchChromeIsExpanded ? 0 : 160, alignment: .leading)
                .opacity(searchChromeIsExpanded ? 0 : 1)
                .clipped()
                .accessibilityHidden(searchChromeIsExpanded)

            searchChrome
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .animation(SessionListMotion.searchChromeAnimation(reduceMotion: reduceMotion), value: searchChromeIsExpanded)
        .animation(SessionListMotion.searchFocusAnimation(reduceMotion: reduceMotion), value: showsSearchClearButton)
        .onChange(of: searchFieldIsFocused) { _, newValue in
            handleSearchFieldFocusChange(newValue)
        }
    }

    private var searchChrome: some View {
        HStack(spacing: searchChromeIsExpanded ? 8 : 4) {
            HapticButton {
                if searchChromeIsExpanded {
                    searchFieldIsFocused = true
                } else {
                    openSearch()
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(searchChromeIsExpanded ? .secondary : .primary)
                    .frame(width: Self.searchChromeIconVisualSize, height: Self.searchChromeIconVisualSize)
                    .frame(width: Self.searchChromeIconHitTarget, height: Self.searchChromeIconHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(searchChromeIsExpanded ? "Focus session search" : "Search sessions")
            .accessibilityHint("Shows the session search field.")
            .accessibilityHidden(searchChromeIsExpanded)

            searchTextField

            if showsSearchClearButton {
                searchClearButton
                    .transition(.scale.combined(with: .opacity))
            }

            searchTrailingButton
        }
        .padding(.vertical, 2)
        .frame(maxWidth: searchChromeIsExpanded ? .infinity : nil, alignment: .trailing)
        .sessionsChromeGlass(
            isInteractive: true,
            in: Capsule()
        )
        .clipShape(Capsule())
        .contentShape(Capsule())
    }

    private var searchTextField: some View {
        TextField("Search sessions", text: $searchText)
            .font(AppFont.subheadline())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($searchFieldIsFocused)
            .submitLabel(.done)
            .lineLimit(1)
            .layoutPriority(1)
            .frame(maxWidth: searchChromeIsExpanded ? .infinity : 0)
            .opacity(searchChromeIsExpanded ? 1 : 0)
            .clipped()
            .accessibilityHidden(!searchChromeIsExpanded)
    }

    private var searchClearButton: some View {
        Button {
            searchText = ""
            searchFieldIsFocused = true
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(AppFont.subheadline())
                .foregroundStyle(.secondary)
                .frame(width: Self.searchChromeIconVisualSize, height: Self.searchChromeIconVisualSize)
                .frame(width: Self.searchChromeIconHitTarget, height: Self.searchChromeIconHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear search")
    }

    private var searchTrailingButton: some View {
        HapticButton(feedbackStyle: .medium) {
            if searchChromeIsExpanded {
                closeSearch()
            } else {
                selectDestination(.settings(nil))
            }
        } label: {
            ZStack {
                Group {
                    if let identityAvatarImageData,
                       let image = UIImage(data: identityAvatarImageData) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: Self.searchChromeIconVisualSize, height: Self.searchChromeIconVisualSize)
                            .clipShape(Circle())
                    } else {
                        Text(settingsInitials)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(initialsAvatarForegroundColor)
                            .frame(width: Self.searchChromeIconVisualSize, height: Self.searchChromeIconVisualSize)
                            .background(selectedHeaderLogoColor, in: Circle())
                    }
                }
                .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
                .opacity(searchChromeIsExpanded ? 0 : 1)
                .scaleEffect(searchChromeIsExpanded ? 0.72 : 1)
                .rotationEffect(.degrees(searchChromeIsExpanded ? -18 : 0))

                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: Self.searchChromeIconVisualSize, height: Self.searchChromeIconVisualSize)
                    .opacity(searchChromeIsExpanded ? 1 : 0)
                    .scaleEffect(searchChromeIsExpanded ? 1 : 0.72)
                    .rotationEffect(.degrees(searchChromeIsExpanded ? 0 : 18))
            }
            .frame(width: Self.searchChromeIconHitTarget, height: Self.searchChromeIconHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(searchChromeIsExpanded ? "Close search" : "Settings")
        .accessibilityHint(
            searchChromeIsExpanded
                ? "Closes search and clears the current query."
                : "Opens Settings. Long press to switch servers."
        )
        // Long-press the avatar to switch the active server, reusing #17's
        // switch/add actions. Suppressed while search is expanded so the
        // "close search" tap state is untouched (#283). The plain tap above is
        // preserved — `contextMenu` adds long-press without stealing the tap.
        .contextMenu {
            if !searchChromeIsExpanded {
                AvatarServerSwitcherMenu(
                    model: AvatarServerSwitcherModel(
                        servers: authManager.servers,
                        activeServerID: authManager.activeServerID
                    ),
                    switchToServer: { account in
                        authManager.switchActiveServer(to: account)
                    },
                    addServer: { isPresentingAddServer = true },
                    manageServers: { selectDestination(.settings(.servers)) }
                )
            }
        }
    }

    private var newSessionButton: some View {
        HapticButton(feedbackStyle: .medium) {
            openNewChat()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .font(.title3.weight(.semibold))

                Text("Chat")
                    .font(.headline.weight(.semibold))
            }
            .foregroundStyle(newSessionButtonForegroundColor)
            .padding(.horizontal, 22)
            .frame(height: 58)
            // Lock the hit region to the visible capsule so taps in the padding,
            // rounded ends, and icon↔text gap start a new chat instead of falling
            // through to the session row behind the FAB (issue #242).
            .contentShape(Capsule())
            .background {
                if let fill = newSessionButtonSolidThemeFill {
                    Capsule().fill(fill)
                }
            }
            .sessionsChromeGlass(
                isInteractive: true,
                tint: newSessionButtonGlassTint,
                fallbackMaterial: .regularMaterial,
                in: Capsule()
            )
        }
        .buttonStyle(SessionListFloatingChatButtonStyle())
        .contextMenu {
            Button {
                showingChatSchedulePicker = true
            } label: {
                Label("Schedule Message", systemImage: "clock.badge")
            }
            Button {
                navigationState.select(.scheduledMessages)
            } label: {
                Label("Scheduled Messages", systemImage: "calendar.badge.clock")
            }
        }
        .disabled(viewModel.isViewingCachedData || navigationState.isCreatingNewChat)
        .opacity(viewModel.isViewingCachedData ? 0.45 : 1)
        .accessibilityLabel("New Session")
    }

    private var visibleSessions: [SessionSummary] {
        viewModel.visibleSessions(
            searchText: searchText,
            selectedProjectID: selectedProjectID,
            automatedVisibility: automatedSessionVisibility
        )
    }

    private var scheduledSessionGroups: ScheduledSessionGroups {
        viewModel.scheduledSessionGroups(
            searchText: searchText,
            selectedProjectID: selectedProjectID,
            automatedVisibility: automatedSessionVisibility
        )
    }

    private var automatedSessionVisibility: AutomatedSessionVisibility {
        AutomatedSessionVisibility(
            showsCron: showsCronSessions,
            showsCli: showsCliSessions,
            showsClaudeCode: showsClaudeCodeSessions,
            showsSubagents: showsSubagentSessions
        )
    }

    private var sidebarSectionVisibility: SidebarSectionVisibility {
        SidebarSectionVisibility(
            tasks: showsTasksSection,
            kanban: showsKanbanSection,
            skills: showsSkillsSection,
            memory: showsMemorySection,
            insights: showsInsightsSection,
            activeProfile: showsActiveProfileSection,
            projects: showsProjectsSection,
            saved: showsSavedSection
        )
    }

    /// Bottom-of-list entry to the Archived screen (issue #17). Hidden while
    /// searching, offline (cached data cannot fetch archived rows), and when the
    /// server reports zero archived sessions or omits `archived_count` (older
    /// server) — so the list is unchanged for users with nothing archived.
    private var showsArchivedEntry: Bool {
        guard !isSearchingSessions, !viewModel.isViewingCachedData else { return false }
        return (viewModel.archivedCount ?? 0) > 0
    }

    private var archivedEntryRow: some View {
        HapticButton {
            selectDestination(.archived)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "archivebox")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                Text("Archived Sessions")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let archivedCount = viewModel.archivedCount {
                    Text("\(archivedCount)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule())
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 24)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 12)
        .accessibilityHint("Shows archived sessions.")
    }

    private var emptySessionsTitle: String {
        if hasActiveSessionFilter {
            return String(localized: "No matching sessions")
        }

        return String(localized: "No sessions yet")
    }

    private var emptySessionsDescription: String? {
        if hasActiveSessionFilter {
            return String(localized: "Try another search or project filter.")
        }

        return String(localized: "Tap Chat to start.")
    }

    private var hasActiveSessionFilter: Bool {
        selectedProjectID != nil || !normalizedSearchText.isEmpty
    }

    private var showsSearchClearButton: Bool {
        searchChromeIsExpanded && !searchText.isEmpty
    }

    private func isActiveProfile(_ profile: ProfileSummary) -> Bool {
        guard let profileName = profile.normalizedName else { return false }

        if let activeProfileName = viewModel.activeProfileName {
            return profileName == activeProfileName
        }

        return profile.isActive == true
    }

    private var settingsInitials: String {
        SessionIdentitySettings.displayInitials(
            displayName: identityDisplayName,
            storedInitials: identityInitials,
            fallbackFullName: NSFullUserName()
        )
    }

    private var selectedHeaderLogoColor: Color {
        HeaderLogoColor.color(for: headerLogoColorHex)
    }

    private var newSessionButtonUsesThemeColor: Bool {
        PrimaryActionTintSettings.usesThemeColor(
            isEnabled: tintsPrimaryActions,
            controlIsEnabled: !viewModel.isViewingCachedData
        )
    }

    private var newSessionButtonSurface: AdaptiveGlassSurface {
        AdaptiveGlassSurface.resolve(
            liquidGlassAvailable: GlassPreference.isLiquidGlassSupported,
            isGlassEnabled: isGlassEnabled,
            reduceTransparency: reduceTransparency
        )
    }

    // The glass tint is dropped on the material/opaque fallback surfaces, so a
    // themed button would otherwise show its contrast-picked foreground over a
    // neutral material (e.g. black-on-dark for a light theme color). Draw a
    // solid header-color fill there so the button stays themed and readable;
    // the liquid-glass surface keeps tinting via `newSessionButtonGlassTint`.
    private var newSessionButtonSolidThemeFill: Color? {
        guard newSessionButtonUsesThemeColor, newSessionButtonSurface != .liquidGlass else {
            return nil
        }

        return selectedHeaderLogoColor
    }

    private var newSessionButtonGlassTint: Color {
        if newSessionButtonUsesThemeColor {
            return selectedHeaderLogoColor
        }

        return colorScheme == .dark ? .white : .black
    }

    private var newSessionButtonForegroundColor: Color {
        if newSessionButtonUsesThemeColor {
            return HeaderLogoColor.prefersDarkForeground(for: headerLogoColorHex) ? .black : .white
        }

        return colorScheme == .dark ? .black : .white
    }

    private var initialsAvatarForegroundColor: Color {
        HeaderLogoColor.prefersDarkForeground(for: headerLogoColorHex) ? .black : .white
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var isSearchingSessions: Bool {
        isSearchVisible || isSearchFocused
    }

    private var remoteSearchTaskID: SessionSearchTaskID {
        SessionSearchTaskID(query: normalizedSearchText, isViewingCachedData: viewModel.isViewingCachedData)
    }

    private var activeSessionMonitorTaskID: ActiveSessionMonitorTaskID {
        let activeSessions = visibleSessions.filter(SessionRowView.isActiveStreaming)
        return ActiveSessionMonitorTaskID(
            streamIDs: SessionListViewModel.activeStreamIDs(in: activeSessions),
            hasActiveRows: !activeSessions.isEmpty,
            isViewingCachedData: viewModel.isViewingCachedData
        )
    }

    private var sessionRowActions: SessionListRowActions {
        SessionListRowActions(
            retryLoad: {
                Task { await refreshSessionsAndActiveProfile() }
            },
            open: { session in
                startOpeningSession(session)
            },
            togglePinned: { session in
                Task { await togglePinned(session) }
            },
            archive: { session in
                Task { await archive(session) }
            },
            delete: { session in
                sessionPendingDeletion = session
            },
            rename: { session in
                sessionPendingRename = session
            },
            duplicate: { session in
                Task { await duplicate(session) }
            },
            move: { session, projectID in
                Task { await move(session, to: projectID) }
            },
            createProject: { session in
                sessionPendingProjectCreation = session
            },
            refreshProjects: {
                Task { await viewModel.loadProjects() }
            },
            export: { session, format in
                Task { await export(session, format: format) }
            }
        )
    }

    private func refreshSessionsAndActiveProfile() async {
        await loadSessions()
        guard !Task.isCancelled else { return }
        await viewModel.loadActiveProfile()
    }

    private func closeSearch() {
        searchText = ""
        searchFieldIsFocused = false
        isSearchFocused = false

        withAnimation(SessionListMotion.searchChromeAnimation(reduceMotion: reduceMotion)) {
            searchChromeIsExpanded = false
            isSearchVisible = false
        }
    }

    private func openSearch() {
        withAnimation(SessionListMotion.searchChromeAnimation(reduceMotion: reduceMotion)) {
            isSearchVisible = true
            searchChromeIsExpanded = true
        }
        searchFieldIsFocused = true
    }

    private var sceneActions: HermexSceneActions {
        HermexSceneActions(
            canCreateNewChat: !viewModel.isViewingCachedData && !navigationState.isCreatingNewChat,
            createNewChat: openNewChatFromKeyboard,
            searchSessions: openSearchFromKeyboard
        )
    }

    private func openNewChatFromKeyboard() {
        guard !viewModel.isViewingCachedData, !navigationState.isCreatingNewChat else { return }
        openNewChat()
    }

    private func openSearchFromKeyboard() {
        searchFieldIsFocused = false

        if horizontalSizeClass != .regular {
            navigationState.clearDestination()
        }

        Task { @MainActor in
            await Task.yield()
            openSearch()
        }
    }

    private func handleSearchFieldFocusChange(_ isFocused: Bool) {
        guard isFocused else {
            isSearchFocused = false
            return
        }

        guard searchChromeIsExpanded || isSearchVisible else {
            searchFieldIsFocused = false
            isSearchFocused = false
            return
        }

        isSearchFocused = true
    }

    private func refreshAfterReturningIfNeeded() {
        guard didCompleteInitialLoad else { return }
        returnRefreshID = UUID()
    }

    private func monitorActiveSessionRows() async {
        while !Task.isCancelled {
            let taskID = activeSessionMonitorTaskID
            guard taskID.hasActiveRows, !taskID.isViewingCachedData else { return }

            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }

            let refreshResult = await viewModel.refreshActiveSessionStatesIfNeeded(
                streamIDs: taskID.streamIDs,
                modelContext: modelContext
            )
            if refreshResult == .reloaded || refreshResult == .failed {
                handleLastError()
            }
        }
    }

    @MainActor
    private func switchActiveProfile(_ profile: ProfileSummary) async {
        let didSwitch = await viewModel.switchActiveProfile(profile)
        handleLastError()

        guard didSwitch else { return }

        withAnimation(SessionListMotion.disclosureAnimation(reduceMotion: reduceMotion)) {
            profilesAreExpanded = false
        }

        await loadSessions()
    }

    private func loadSessions() async {
        await viewModel.load(modelContext: modelContext)
        guard !Task.isCancelled else { return }
        handleLastError()

        if !viewModel.isViewingCachedData {
            await viewModel.loadProjects()
            guard !Task.isCancelled else { return }
            handleLastError()
        }
    }

    private func togglePinned(_ session: SessionSummary) async {
        let didChangePinState = await viewModel.setPinned(
            !(session.pinned ?? false),
            for: session,
            modelContext: modelContext,
            animation: SessionListMotion.sessionMutationAnimation(reduceMotion: reduceMotion)
        )
        handleLastError()

        if didChangePinState {
            SessionHaptics.pinStateChanged(isEnabled: isHapticsEnabled)
        }
    }

    private func archive(_ session: SessionSummary) async {
        let didArchive = await viewModel.archive(
            session,
            modelContext: modelContext,
            animation: SessionListMotion.sessionMutationAnimation(reduceMotion: reduceMotion)
        )
        handleLastError()

        if didArchive {
            removeSessionFromNavigation(session)
            SessionHaptics.archiveStateChanged(isEnabled: isHapticsEnabled)
        }
    }

    private func delete(_ session: SessionSummary) async {
        let didDelete = await viewModel.delete(
            session,
            modelContext: modelContext,
            animation: SessionListMotion.sessionMutationAnimation(reduceMotion: reduceMotion)
        )
        handleLastError()

        if didDelete {
            await draftStore.discardDraft(for: draftKey(for: session))
            removeSessionFromNavigation(session)
            SessionHaptics.sessionDeleted(isEnabled: isHapticsEnabled)
        }
    }

    private func draftKey(for session: SessionSummary) -> ChatDraftKey {
        let normalizedSessionID = session.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionID = normalizedSessionID.flatMap { $0.isEmpty ? nil : $0 } ?? session.id
        return .session(server: server, sessionID: sessionID)
    }

    private func rename(_ session: SessionSummary, to title: String) async -> Bool {
        let didChangeTitle = normalizedTitle(title) != normalizedTitle(session.title)
        let didRename = await viewModel.rename(session, to: title, modelContext: modelContext)
        handleLastError()

        if didRename, didChangeTitle {
            SessionHaptics.sessionRenamed(isEnabled: isHapticsEnabled)
        }

        return didRename
    }

    private func duplicate(_ session: SessionSummary) async {
        let duplicatedSession = await viewModel.duplicate(session, modelContext: modelContext)
        handleLastError()

        if let duplicatedSession {
            selectSession(duplicatedSession)
        }
    }

    private func move(_ session: SessionSummary, to projectID: String?) async {
        await viewModel.move(session, to: projectID, modelContext: modelContext)
        handleLastError()
    }

    private func export(_ session: SessionSummary, format: SessionExportFormat) async {
        let fileURL = await viewModel.export(session, format: format)
        handleLastError()

        if let fileURL {
            sessionExportShareItem = SessionExportShareItem(fileURL: fileURL)
        }
    }

    private func delete(_ project: ProjectSummary) async {
        let deletedProjectID = project.projectId
        let didDelete = await viewModel.delete(project, modelContext: modelContext)
        handleLastError()

        if didDelete, selectedProjectID == deletedProjectID {
            selectedProjectID = nil
        }
    }

    private func normalizedTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func handleLastError() {
        if let lastError = viewModel.lastError {
            authManager.handleAPIError(lastError)
        }
    }

    /// Send a scheduled message immediately (the "Send Now" button).
    /// Same flow as `dispatchDueScheduledMessages`: create a session when the
    /// message has none, send via startChat, then drop the pending row.
    private func sendScheduledNow(_ msg: PendingScheduledMessage) async {
        guard !msg.draftText.isEmpty,
              let serverURL = URL(string: msg.serverURLString) else { return }

        HermexLogger.shared.log(
            type: "event",
            screen: "SessionList",
            message: "send now tapped session=\(msg.sessionId)"
        )

        let apiClient = APIClient(baseURL: serverURL)
        var targetSessionId = msg.sessionId
        if targetSessionId.isEmpty {
            do {
                let response = try await apiClient.createSession(
                    workspace: nil, model: nil, modelProvider: nil, profile: nil
                )
                targetSessionId = response.session?.sessionId ?? ""
            } catch {
                authManager.handleAPIError(error)
                return
            }
        }
        guard !targetSessionId.isEmpty else { return }

        do {
            _ = try await apiClient.startChat(
                sessionID: targetSessionId,
                message: msg.draftText,
                workspace: nil,
                model: nil
            )
            // Capture scalars BEFORE deleting the row — the model must not be
            // touched after delete.
            let scheduleKey = msg.scheduleKey
            let serverURLString = msg.serverURLString
            modelContext.delete(msg)
            try? modelContext.save()
            // Cancel the server timer so the message is NOT re-sent
            // automatically at its scheduled time (duplicate-delivery bug).
            await PendingScheduledMessage.deleteFromServer(
                scheduleKey: scheduleKey,
                serverURLString: serverURLString
            )
        } catch {
            authManager.handleAPIError(error)
        }
    }

    /// HERMEX-FORK: re-ask for the share destination when the app comes back to
    /// the foreground.
    ///
    /// WHY THIS EXISTS
    ///     The payload arrives while the app is in the background, and the
    ///     destination dialog is requested in that same instant — SwiftUI
    ///     discards a presentation asked for by an inactive scene. Nothing
    ///     re-asked: `pendingSharedImport` had not changed again, and this view
    ///     was already on screen, so `onAppear` never fired a second time. The
    ///     reservation stayed staged and the user saw only an empty chat
    ///     (measured 02.10.2026 20:54:53 → 20:55:06, then the shared text was
    ///     retyped by hand).
    ///
    ///     The body lives here rather than inline in `body` deliberately: the
    ///     `body` chain is long enough that a closure with a `guard` and an `if`
    ///     inside it pushed the Swift type checker past its limit — "unable to
    ///     type-check this expression in reasonable time" at the modifier's own
    ///     line, in run 37121532212.
    ///     Only ever called by `SceneActivationObserver`, which reports the
    ///     transition to `.active` itself — so the phase check lives there, next
    ///     to the value it reads, and this method does not need `scenePhase` in
    ///     scope (run 37122924716 failed asking for it after the unused-looking
    ///     environment value had been removed).
    private func reaskShareDestinationIfActive() {
        guard pendingSharedReservation != nil else { return }
        showSharedDestinationPicker = true
    }

    private func openPendingSharedImportIfNeeded() {
        guard let reservation = pendingSharedImport else {
            return
        }

        let sharedImport = reservation.sharedImport
        let draft = HermesShareDraft.composerDraft(from: sharedImport.draft)
        guard !draft.isEmpty || !sharedImport.attachments.isEmpty else {
            didRoutePendingSharedImport(reservation)
            return
        }

        // Owner's flow: shared content asks WHERE it should land (new chat or an
        // existing one) instead of always opening a new chat. The reservation is
        // released once the chosen destination consumes it (consume-once).
        pendingSharedDraft = draft
        pendingSharedAttachments = sharedImport.attachments
        pendingSharedReservation = reservation
        showSharedDestinationPicker = true
    }

    /// Awaited (not fire-and-forget) so the cold-start `.task` can resolve it before
    /// `restoreLastSelectedSessionIfNeeded()` — otherwise the restore races the deep
    /// link's network load and wins with the previous session.
    private func openPendingDeepLinkedSessionIfNeeded() async {
        guard !Task.isCancelled else { return }

        while let sessionID = navigationState.beginDeepLinkedSessionLoad(
            id: pendingDeepLinkedSessionID
        ) {
            pendingDeepLinkedSessionID = nil
            await openDeepLinkedSession(id: sessionID)
            navigationState.finishDeepLinkedSessionLoad(id: sessionID)
            guard !Task.isCancelled else { return }
        }
    }

    private func openDeepLinkedSession(id sessionID: String) async {
        if let loadedSession = viewModel.sessions.first(where: { $0.sessionId == sessionID }) {
            selectSession(loadedSession)
            return
        }

        let session = await viewModel.loadSessionForDeepLink(id: sessionID, modelContext: modelContext)
        // Re-checked post-await: the view (and this task) may have been torn down —
        // e.g. dismissed, or the active server changed under `.id(server)` — while
        // the network load was in flight. Selecting or persisting for a session
        // whose owning view no longer exists is stale work, not a real navigation.
        guard !Task.isCancelled else { return }
        if let session {
            selectSession(session)
        }
        handleLastError()
    }

    /// Opens the New Chat composer in response to the "New Chat" App Intents (#337/#338),
    /// mirroring the "+" button. Carries `autoStartsVoiceInput` so the voice variant begins
    /// dictation once the composer appears. The request is cleared so it fires once per
    /// invocation.
    private func openRequestedNewChatIfNeeded() {
        guard let request = requestedNewChat else { return }
        requestedNewChat = nil
        selectDestination(
            PendingNewChatRoute(
                autoStartsVoiceInput: request.autoStartsVoiceInput,
                profileName: request.profileName
            )
        )
    }

    private func openNewChat() {
        selectDestination(PendingNewChatRoute())
    }

    private func selectSession(_ session: SessionSummary) {
        selectDestination(session)
        persistLastSelectedSession()
    }

    private func selectDestination(_ session: SessionSummary) {
        viewModel.invalidateSessionOpening()
        navigationState.select(session)
    }

    private func selectDestination(_ route: PendingNewChatRoute) {
        viewModel.invalidateSessionOpening()
        navigationState.select(route)
    }

    private func selectDestination(_ utility: SessionListUtilityDestination) {
        viewModel.invalidateSessionOpening()
        navigationState.select(utility)
    }

    private func startOpeningSession(_ session: SessionSummary) {
        // HERMEX-FORK: #920 — taps and keyboard opens both start here.
        SessionOpenSignpost.begin(sessionID: session.sessionId)
        PhaseTelemetry.shared.begin(.sessionOpen)
        sessionOpenTask?.cancel()
        sessionOpenTask = Task { await openSession(session) }
    }

    private func openSession(_ session: SessionSummary) async {
        let sessionToOpen = await viewModel.sessionForOpening(session, modelContext: modelContext)
        guard !Task.isCancelled else { return }

        if let message = viewModel.actionErrorMessage {
            sessionOpenErrorMessage = message
        }

        if let sessionToOpen {
            selectSession(sessionToOpen)
        } else {
            // HERMEX-FORK: #920 — no chat will show to end the interval.
            SessionOpenSignpost.end(sessionID: session.sessionId, messages: nil)
        }
    }

    private var sessionOpenErrorIsPresented: Binding<Bool> {
        Binding(
            get: { sessionOpenErrorMessage != nil },
            set: { isPresented in
                if !isPresented { sessionOpenErrorMessage = nil }
            }
        )
    }

    private func rememberCreatedSession(_ session: SessionSummary) {
        navigationState.remember(session)
        persistLastSelectedSession()
    }

    private func removeSessionFromNavigation(_ session: SessionSummary) {
        navigationState.remove(sessionID: session.sessionId)
        persistLastSelectedSession()
    }

    private func restoreLastSelectedSessionIfNeeded() {
        navigationState.restoreIfNeeded(
            from: viewModel.sessions,
            clearsMissingSelection: viewModel.sessionLoadError == nil,
            pendingDeepLinkedSessionID: pendingDeepLinkedSessionID,
            activeProfileName: viewModel.activeProfileName
        )
        persistLastSelectedSession()
    }

    private func persistLastSelectedSession() {
        SessionNavigationPersistence.save(navigationState.lastSelectedSessionID, for: server)
    }

}

enum SessionListInitialLoad {
    @MainActor
    static func run(
        resolvePendingDeepLink: @escaping @MainActor () async -> Void,
        refreshSessionsAndActiveProfile: @escaping @MainActor () async -> Void
    ) async {
        async let initialRefresh: Void = refreshSessionsAndActiveProfile()
        await resolvePendingDeepLink()
        await initialRefresh
    }
}

/// Refreshes the session list whenever the user leaves one destination for
/// another, so a row reflects whatever just happened in the chat it opened
/// (a rename, a `/clear`, new messages). Driven from the `destination`
/// `onChange` in `SessionListView`.
enum SessionListDestinationReturn {
    static func run(
        from oldValue: SessionNavigationDestination?,
        to newValue: SessionNavigationDestination?,
        suppressEmptyPlaceholders: () -> Void,
        refreshSessions: () -> Void
    ) {
        // Nothing to refresh against before the first destination, and a
        // destination that re-emits itself has no new server state to adopt.
        guard let oldValue, oldValue != newValue else { return }
        // Replacing one pending new-chat route with another stays on the same
        // screen, so it is not a return.
        if case .newChat = oldValue, case .newChat = newValue { return }

        if case .newChat = oldValue {
            // Keep this synchronous so an empty Untitled placeholder cannot
            // flash during the navigation transition. The refresh then adopts
            // the server's latest metadata for a new chat that became
            // contentful.
            suppressEmptyPlaceholders()
        }
        refreshSessions()
    }
}

struct HermesHeaderLogo: View {
    let selectedColor: Color

    private static let aspectRatio = 643.0 / 185.0

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            ZStack {
                Image("hermes-fill-mask")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(selectedColor)

                Image("hermes-shading-overlay")
                    .resizable()
                    .scaledToFit()
                    .blendMode(.multiply)

                Image("hermes-highlight")
                    .resizable()
                    .scaledToFit()
                    .blendMode(.screen)

                Image("hermes-outline-shadow")
                    .resizable()
                    .scaledToFit()
            }
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .compositingGroup()

            Text("Plus")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(selectedColor)
                .opacity(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hermex Plus")
    }
}

/// A request from `ContentView` to open the New Chat composer. Carries whether voice
/// dictation should auto-start (the "New Chat with Voice" App Intent, #338) and an optional
/// profile name to pin the new session to (the "New Chat in <Profile>" App Intent, #339).
/// A fresh `id` each time so a repeat invocation re-triggers navigation even if the previous
/// value lingers.
struct NewChatRequest: Equatable {
    let id: UUID
    let autoStartsVoiceInput: Bool
    /// When set, the new session is created pinned to this profile; nil uses the server's
    /// active profile (the plain "+" / "New Chat" behavior).
    let profileName: String?

    init(autoStartsVoiceInput: Bool = false, profileName: String? = nil) {
        self.id = UUID()
        self.autoStartsVoiceInput = autoStartsVoiceInput
        self.profileName = profileName
    }
}

struct PendingNewChatRoute: Identifiable, Hashable {
    let id = UUID()
    let initialDraft: String
    let initialAttachments: [SharedAttachmentImport]
    /// When true, the composer auto-starts voice dictation on appear (#338).
    let autoStartsVoiceInput: Bool
    /// When set, the new session is created pinned to this profile (#339).
    let profileName: String?

    init(
        initialDraft: String = "",
        initialAttachments: [SharedAttachmentImport] = [],
        autoStartsVoiceInput: Bool = false,
        profileName: String? = nil
    ) {
        self.initialDraft = initialDraft
        self.initialAttachments = initialAttachments
        self.autoStartsVoiceInput = autoStartsVoiceInput
        self.profileName = profileName
    }

    static func == (lhs: PendingNewChatRoute, rhs: PendingNewChatRoute) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

enum SessionListUtilityDestination: Hashable, Identifiable {
    /// Optional section to scroll to when Settings opens — "Manage Servers"
    /// passes `.servers`, a plain avatar tap passes `nil` (#283).
    case settings(SettingsScrollAnchor?)
    case tasks
    case kanban
    case skills
    case pluginsHooks
    case memory
    case insights
    /// Archived sessions screen (issue #17), also reachable from Settings.
    case archived
    case scheduled
    case scheduledMessages
    case saved

    var id: Self { self }
}

private struct SessionSearchTaskID: Hashable {
    let query: String
    let isViewingCachedData: Bool
}

private struct ActiveSessionMonitorTaskID: Hashable {
    let streamIDs: [String]
    let hasActiveRows: Bool
    let isViewingCachedData: Bool
}

private struct PendingNewChatView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true

    let server: URL
    let viewModel: SessionListViewModel
    let onAPIError: (Error) -> Void
    let onSessionCreated: (SessionSummary) -> Void
    let initialAttachments: [SharedAttachmentImport]
    let autoStartsVoiceInput: Bool
    let profileName: String?
    let draftStore: ChatDraftStore

    @State private var createdSession: SessionSummary?
    @State private var draftMessage = ""
    @State private var draftQuotes: [ComposerQuote] = []
    @State private var didStartCreation = false
    @State private var didStartConversation = false
    @State private var didRequestComposerFocus = false
    @State private var creationErrorMessage: String?
    @FocusState private var composerIsFocused: Bool

    init(
        initialDraft: String = "",
        initialAttachments: [SharedAttachmentImport] = [],
        autoStartsVoiceInput: Bool = false,
        profileName: String? = nil,
        server: URL,
        viewModel: SessionListViewModel,
        onAPIError: @escaping (Error) -> Void,
        onSessionCreated: @escaping (SessionSummary) -> Void = { _ in },
        draftStore: ChatDraftStore? = nil
    ) {
        self.server = server
        self.viewModel = viewModel
        self.onAPIError = onAPIError
        self.onSessionCreated = onSessionCreated
        self.initialAttachments = initialAttachments
        self.autoStartsVoiceInput = autoStartsVoiceInput
        self.profileName = profileName
        self.draftStore = draftStore ?? .shared
        _draftMessage = State(initialValue: initialDraft)
    }

    var body: some View {
        Group {
            if let createdSession {
                ChatView(
                    session: createdSession,
                    server: server,
                    onAPIError: onAPIError,
                    initialDraft: draftMessage,
                    initialQuotes: draftQuotes,
                    initialAttachments: initialAttachments,
                    loadsInitialMessages: false,
                    autoStartsVoiceInput: autoStartsVoiceInput,
                    draftStore: draftStore,
                    restoresDraftSettings: true,
                    onConversationStarted: markConversationStarted
                )
            } else {
                pendingContent
            }
        }
        .background(
            NavigationAppearanceCompletionObserver(action: requestPendingComposerFocus)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        .task {
            await prepareNewChat()
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active {
                flushDraftsBestEffort()
            }
        }
        .onDisappear {
            restoreAbandonedDraftIfNeeded()
            flushDraftsBestEffort()
        }
    }

    private var pendingContent: some View {
        ZStack(alignment: .bottom) {
            Color(.systemBackground)
                .ignoresSafeArea()

            ContentUnavailableView {
                Image(systemName: "bubble.left.and.bubble.right")
            } description: {
                Text("Send a message to start the conversation.")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                composerIsFocused = false
            }

            VStack(spacing: 10) {
                if let creationErrorMessage {
                    pendingErrorBanner(creationErrorMessage)
                }

                pendingComposer
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
        .navigationTitle("New Chat")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pendingComposer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message Hermex", text: persistedDraftBinding, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($composerIsFocused)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color(.separator).opacity(0.18), lineWidth: 0.5)
                }
                .submitLabel(.send)

            Button {} label: {
                Image(systemName: "arrow.up")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 44, height: 44)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(true)
            .accessibilityLabel("Send")
        }
    }

    private func pendingErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)

            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Spacer(minLength: 0)

            Button("Retry") {
                Task { await retryCreateSession() }
            }
            .font(.footnote.weight(.semibold))
            .disabled(viewModel.isCreatingSession)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func createSessionIfNeeded() async {
        guard !didStartCreation, createdSession == nil else { return }

        didStartCreation = true
        creationErrorMessage = nil
        let session = await viewModel.createSession(modelContext: modelContext, profile: profileName)
        guard !Task.isCancelled else { return }
        if let lastError = viewModel.lastError {
            onAPIError(lastError)
        }

        if let session {
            let sessionKey = draftKey(for: session)
            draftStore.setDraft(draftMessage, for: draftKey)
            let movedDraft = draftStore.moveDraft(from: draftKey, to: sessionKey)
            draftMessage = movedDraft.text
            draftQuotes = movedDraft.quotes
            SessionHaptics.sessionCreated(isEnabled: isHapticsEnabled)
            onSessionCreated(session)
            createdSession = session
        } else {
            creationErrorMessage = viewModel.actionErrorMessage
                ?? viewModel.lastError?.localizedDescription
                ?? String(localized: "Could not start a new chat.")
            viewModel.clearActionError()
            didStartCreation = false
        }
    }

    private func retryCreateSession() async {
        didStartCreation = false
        creationErrorMessage = nil
        viewModel.clearActionError()
        await createSessionIfNeeded()
    }

    private var draftKey: ChatDraftKey {
        .newChat(server: server)
    }

    private func draftKey(for session: SessionSummary) -> ChatDraftKey {
        let normalizedSessionID = session.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionID = normalizedSessionID.flatMap { $0.isEmpty ? nil : $0 } ?? session.id
        return .session(server: server, sessionID: sessionID)
    }

    private var persistedDraftBinding: Binding<String> {
        Binding(
            get: { draftMessage },
            set: { newValue in
                draftMessage = newValue
                draftStore.setDraft(newValue, for: draftKey)
            }
        )
    }

    private func prepareNewChat() async {
        await hydrateDraft()
        guard !Task.isCancelled else { return }
        await createSessionIfNeeded()
    }

    private func hydrateDraft() async {
        let textBeforeHydration = draftMessage
        let persistedDraft = await draftStore.draft(for: draftKey)
        // HERMEX-FORK: (diagnostic, temporary): the new-chat slot read on hydrate.
        draftStore.logDraftProbe("hydrate.SessionListView", key: draftKey, textLength: persistedDraft?.text.count ?? 0)
        guard !Task.isCancelled, draftMessage == textBeforeHydration else { return }

        if textBeforeHydration.isEmpty {
            if let persistedDraft, !persistedDraft.text.isEmpty {
                draftMessage = persistedDraft.text
            }
        } else {
            draftStore.setDraft(textBeforeHydration, for: draftKey)
        }
    }

    private func flushDraftsBestEffort() {
        Task {
            try? await draftStore.flush()
        }
    }

    private func markConversationStarted() {
        didStartConversation = true
    }

    private func restoreAbandonedDraftIfNeeded() {
        guard let createdSession else { return }
        draftMessage = draftStore.restoreAbandonedNewChatDraft(
            from: draftKey(for: createdSession),
            to: draftKey,
            didStartConversation: didStartConversation
        )?.text ?? draftMessage
    }

    private func requestPendingComposerFocus() {
        guard !didRequestComposerFocus else { return }
        didRequestComposerFocus = true

        Task { @MainActor in
            await Task.yield()
            guard createdSession == nil else { return }
            composerIsFocused = true
        }
    }
}

#Preview("Hermes Header Logo") {
    VStack(spacing: 16) {
        ForEach(HeaderLogoColor.presets.prefix(4)) { preset in
            HermesHeaderLogo(selectedColor: preset.color)
                .frame(width: 220)
        }
    }
    .padding(24)
    .background(Color.black)
    .preferredColorScheme(.dark)
}

// MARK: - Existing Session Picker (Share Sheet "Choose existing…")

private struct ExistingSessionPicker: View {
    @Environment(\.dismiss) private var dismiss

    let sessions: [SessionSummary]
    let onSelect: (SessionSummary) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if sessions.isEmpty {
                    ContentUnavailableView(
                        "No Chats",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Create a chat first, then share to it.")
                    )
                } else {
                    List(sessions) { session in
                        Button {
                            onSelect(session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(SessionRowView.displayTitle(for: session))
                                    .font(.body)
                                    .foregroundColor(.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Choose Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
            }
        }
    }
}


/// HERMEX-FORK: reports every return of the app to the foreground.
///
/// WHY THIS EXISTS
///     A share extension cannot reliably launch its containing app — Apple
///     permits that for Today widgets only, `extensionContext.open` works in a
///     debug session and fails in a release build, and iOS 18 blocks
///     `UIApplication.openURL(_:)` outright — so the payload arrives through the
///     shared container while the app is still in the background. The destination
///     dialog requested at that instant is discarded, because SwiftUI presents
///     only from an active scene, and nothing re-asked: the reservation stayed
///     staged and the user saw an empty chat (measured 02.10.2026 20:54:53 →
///     20:55:06, the shared text retyped by hand afterwards).
///
///     It is its own view rather than an `.onChange(of: scenePhase)` inside
///     `SessionListView.body` on purpose: that chain already refuses to
///     type-check with one more modifier (runs 37121532212 at line 430 and
///     37122039325 at line 427), while this chain is two nodes long.
private struct SceneActivationObserver: View {
    let onActivate: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .onChange(of: scenePhase) {
                guard scenePhase == .active else { return }
                onActivate()
            }
    }
}
