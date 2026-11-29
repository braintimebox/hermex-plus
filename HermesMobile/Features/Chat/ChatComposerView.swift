import SwiftUI
import UIKit
import PhotosUI
// HERMEX-FORK: `UTType.item` for the document picker. The fork presents
// `UIDocumentPickerViewController` directly instead of SwiftUI's `.fileImporter`,
// which never returned a picked file on device.
import UniformTypeIdentifiers

private struct ComposerStatusView: View {
    let text: String
    let isError: Bool
    let isDismissible: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(AppFont.caption())
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isDismissible {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(AppFont.caption(weight: .bold))
                        .foregroundStyle(textColor)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss attachment error")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(borderColor, lineWidth: 0.5)
        )
        .padding(.horizontal, 16)
    }

    private var textColor: Color {
        isError ? Color(.label) : Color.secondary
    }

    private var backgroundColor: Color {
        isError ? Color.red.opacity(0.08) : Color(.secondarySystemBackground)
    }

    private var borderColor: Color {
        isError ? Color.red.opacity(0.25) : Color(.separator).opacity(0.25)
    }
}

private struct ComposerQuoteDetailView: View {
    @Environment(\.dismiss) private var dismiss

    let quote: ComposerQuote
    let onRemove: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: quote.text)
                    .font(AppFont.body())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Quoted passage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Remove Quote", role: .destructive, action: onRemove)
                }
            }
        }
    }
}

struct MessageComposerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(HeaderLogoColor.storageKey) private var headerLogoColorHex = HeaderLogoColor.defaultHex
    @AppStorage(PrimaryActionTintSettings.isEnabledKey) private var tintsPrimaryActions = false
    @ScaledMetric(relativeTo: .body) private var actionIconSize: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var plusIconSize: CGFloat = 20

    /// t3code sizing: every circle in the composer is 44 pt, which is also the
    /// minimum hit target, so no invisible hit padding is needed.
    private let circleSize = ChatComposerMetrics.actionSize
    private let pillInset = ChatComposerMetrics.pillInset

    @Binding var draftMessage: String
    @Binding var quotes: [ComposerQuote]
    @Binding var isFocused: Bool
    let isSending: Bool
    let isCompressingSession: Bool
    let isWaitingForStream: Bool
    let isCancellingStream: Bool
    let readOnlyMessage: String?
    let errorMessage: String?
    let configurationErrorMessage: String?
    let contextWindowSnapshot: ContextWindowSnapshot?
    let gitViewModel: GitWorkspaceAvailabilityViewModel
    let modelGroups: [ModelCatalogGroup]
    let selectedModelID: String?
    let selectedModelProviderID: String?
    let selectedModelTitle: String
    let workspaceRoots: [WorkspaceRoot]
    let selectedWorkspacePath: String?
    let workspaceSuggestions: [String]
    /// Server base URL for the workspace-registry manager; nil hides the
    /// Manage affordance in the workspace picker.
    let workspaceManagementServer: URL?
    let personalitySuggestions: [String]
    let skillSuggestions: [SkillSlashSuggestion]
    /// Whether a skills request has succeeded, even an empty one. Lets the
    /// mid-sentence close rule tell "still loading" from "loaded, none match".
    let hasLoadedSkillSuggestions: Bool
    let agentCommands: [AgentCommand]
    let profileOptions: [ProfileSummary]
    let isSingleProfileMode: Bool
    let selectedProfileName: String?
    let selectedProfileTitle: String
    let selectedReasoningEffort: String?
    /// Model-aware effort vocabulary; `nil` → full static list (issue #18).
    let supportedReasoningEfforts: [String]?
    let supportsReasoningEffort: Bool?
    /// When false the model has no effort setting, so the combined title omits it.
    let showsReasoningControl: Bool
    let isUpdatingConfiguration: Bool
    let pendingAttachments: [PendingAttachment]
    let isUploadingAttachment: Bool
    let attachmentUploadCount: Int
    let attachmentUploadGeneration: Int
    let isSendingVoiceNote: Bool
    /// When true, dictation auto-starts once this composer appears with the app active —
    /// the "New Chat with Voice" App Intent (#338). Defaults to false for normal composers.
    let autoStartsVoiceInput: Bool
    let apiClient: APIClient?
    /// This chat's server-side session, which the `@` panel lists workspace
    /// files for. Nil before the session exists, which keeps the panel closed.
    let sessionID: String?
    /// The workspace files already picked in this chat. The editor draws their
    /// `@path` references as chips; the view model owns the set so the sent
    /// transcript can draw the same ones.
    let chipFilePaths: Set<String>
    /// The `@` panel's rows and its directory listings. Owned by the view model
    /// so a folder listed to confirm a restored draft's references is not listed
    /// again the first time the panel opens.
    let filePathSearch: ComposerFilePathSearch
    let uploadAttachmentErrorMessage: String?
    let onSend: () -> Void
    let onSendVoiceNote: (Data, String) -> Void
    // HERMEX-FORK: Reply feature — upstream has no quote banner; the composer
    // receives the quoted draft so the banner can render above the field.
    let quotedMessage: (messageId: String, author: String, text: String)?
    let onDismissQuote: () -> Void
    let onSchedule: () -> Void
    /// Steer the current streaming response — sends the draft as a steer hint
    /// to modify the agent's in-progress answer.
    let onSteer: () -> Void
    /// Extra hook fired when the Schedule menu item is tapped — used by the
    /// diagnostics logger to capture context right before a potential freeze.
    let onScheduleTapped: (() -> Void)?
    let scheduledCount: Int
    let onOpenScheduledList: (() -> Void)?
    let onCancel: () -> Void
    let onSelectModel: (ModelCatalogOption) -> Void
    let onModelPickerOpen: () async -> Void
    let onSelectReasoningEffort: (String) -> Void
    let onLoadWorkspaceSuggestions: (String) async -> Void
    let onWorkspaceRegistryChanged: () async -> Void
    let onLoadPersonalitySuggestions: () async -> Void
    let onLoadSkillSuggestions: () async -> Void
    let onSelectWorkspace: (String) async -> Void
    let onSelectProfile: (ProfileSummary) -> Void
    let onHeightChange: (CGFloat) -> Void
    let onPhotoItemSelected: (PhotosPickerItem) -> Void
    let onFileURLsSelected: ([URL]) -> Void
    let onPasteFileProviders: ([NSItemProvider]) -> Void
    let onPasteFileURLs: ([URL]) -> Void
    let onPasteImageProviders: ([NSItemProvider]) -> Void
    let onPasteImages: ([UIImage]) -> Void
    let onRemoveAttachment: (UUID) -> Void
    let onPreviewAttachment: (PendingAttachment) -> Void
    let onDismissUploadAttachmentError: () -> Void
    /// A workspace file the user just picked, for the chip catalog.
    let onSelectFileReference: (String) -> Void
    /// A file chip the user tapped, by workspace-relative path.
    let onOpenFileReference: (String) -> Void
    let onSelectGitBranch: (GitCheckoutTarget) -> Void
    let onCreateGitBranch: (GitCheckoutTarget) -> Void
    let onRefreshGitBranches: () -> Void

    @State private var textFieldHeight: CGFloat = 0
    @State private var textInputHeight: CGFloat = 22
    /// Where the caret is in `draftMessage`, in UTF-16 units. Transient by
    /// design: a restored draft starts with the caret at its end, not wherever
    /// it was left last week.
    @State private var composerSelection = ComposerSelection()
    @State private var noticeMessage: String?
    @State private var showsAllModelsSheet = false
    @State private var showsWorkspaceSheet = false
    @State private var optimisticWorkspacePath: String?
    @State private var favoriteModelKeys = ModelFavoritesStore.shared.favoriteKeys
    @State private var recentModelKeys = ModelRecentsStore.shared.recentKeys
    @State private var keyboardIsVisible = false
    /// v2 telemetry: focus set -> keyboard fully shown. This is the only part of
    /// input latency that is measurable without swizzling UIKit's event pump;
    /// touch-to-action latency needs an event hook and is not invented here.
    @State private var keyboardRequestedAtMonoMs: Double?
    @State private var keyboardLatencyLogged = false
    /// 1-in-10 sampling counter for `input.latency`.
    @State private var inputLatencySampleTick = 0
    @State private var shouldRestoreFocusAfterPresentation = false
    @State private var selectedQuote: ComposerQuote?

    @State private var deferredUploadFocusPhase: DeferredUploadFocusPhase = .none
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var showFileImporter = false
    @State private var voiceInput = ComposerVoiceInputController()
    @State private var voiceNoteRecorder = ComposerVoiceNoteRecorder()
    @State private var voiceNoteCancelArmed = false
    @State private var didAutoStartVoiceInput = false
    @AppStorage(ComposerSTTProviderPreference.storageKey) private var sttProviderPreferenceRawValue = ComposerSTTProviderPreference.defaultValue.rawValue
    @AppStorage(SectionVisibilitySettings.chatGitKey) private var showsGitControls = true

    private var isReadOnly: Bool {
        readOnlyMessage != nil
    }

    private enum DeferredUploadFocusPhase: Equatable {
        case none
        case waitingForUploadStart(afterGeneration: Int)
        case waitingForUploadsToFinish
    }

    /// The `/…` the caret is sitting in, whether that is the start of the draft
    /// or the middle of a sentence.
    private var slashTrigger: ComposerSlashTrigger? {
        ComposerSlashTrigger.detect(in: draftMessage, selection: composerSelection.range)
    }

    /// The `@…` the caret is sitting in, or `nil` when there is none.
    ///
    /// Needs a session to list, since every path the panel offers comes from
    /// that session's workspace.
    private var fileTrigger: ComposerFileTrigger? {
        guard !isReadOnly, apiClient != nil, fileReferenceSessionID != nil else { return nil }
        return ComposerFileTrigger.detect(in: draftMessage, selection: composerSelection.range)
    }

    private var showsFileAutocomplete: Bool {
        fileTrigger != nil
    }

    private var fileReferenceSessionID: String? {
        guard let sessionID = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sessionID.isEmpty
        else {
            return nil
        }
        return sessionID
    }

    /// What the panel filters on, or `nil` when it should be closed.
    ///
    /// The `@` panel wins when both triggers match: a `/` inside a path never
    /// triggers at all (it follows a non-space), but an `@` inside a command's
    /// free-form argument is still a file reference.
    ///
    /// A command the user has typed past no longer produces a trigger at all —
    /// `ComposerSlashTrigger` ends at the space after a command that takes no
    /// sub-argument — so besides the trigger itself, three things close the
    /// panel: a settled `/skills` invocation, a settled goal action, and a
    /// mid-sentence word no loaded skill matches.
    private var slashQuery: String? {
        guard fileTrigger == nil, let query = slashTrigger?.text else { return nil }

        let parsed = ParsedSlashQuery(query: query)
        if parsed.commandName.lowercased() == "skills",
           SlashSkillFormatter.invocation(from: parsed.argQuery, suggestions: skillSuggestions) != nil {
            return nil
        }

        if parsed.command?.subArgs == .goalActions,
           parsed.isSubArgMode,
           !parsed.argQuery.isEmpty,
           !SlashCommandCatalog.goalActions.contains(where: {
               $0.hasPrefix(parsed.argQuery.lowercased())
           }) {
            return nil
        }

        // Mid-sentence the panel's only content is skills, so once the catalog
        // question is settled — a request has succeeded, even one that found
        // no skills — and nothing matches the typed word, close rather than
        // hold an empty box up. Before that, keep the panel open so its load
        // task can fetch the list and judge the word against real data.
        if slashTrigger?.startsDraft == false,
           hasLoadedSkillSuggestions,
           SlashSkillFormatter.matching(parsed.commandName, in: skillSuggestions).isEmpty {
            return nil
        }

        return query
    }

    private var showsSlashAutocomplete: Bool {
        slashQuery != nil
    }

    /// Whether the panel may only offer skills. The send path runs a command
    /// only when the trimmed draft starts with `/`, so past other text a
    /// command row would be inserted text nothing executes.
    private var showsSlashAutocompleteSkillsOnly: Bool {
        !(slashTrigger?.startsDraft ?? true)
    }

    /// Swaps the `/…` at the caret for `replacement` and leaves the caret just
    /// after it, so the rest of the draft survives accepting a row.
    private func applyCompletion(_ replacement: String) {
        guard let trigger = slashTrigger else { return }

        let completed = trigger.applying(replacement, to: draftMessage)
        draftMessage = completed.draft
        composerSelection = composerSelection.moved(to: completed.selection)
    }

    /// Swaps the `@…` at the caret for the picked entry.
    ///
    /// A file finishes the reference: `@path` plus a space, recorded so the
    /// editor draws it as a chip. A folder is a step on the way, so it inserts
    /// with a trailing `/` and no space and the panel stays open listing what is
    /// inside it. Only files are recorded, which is what keeps a folder
    /// reference from becoming a chip that opens nothing.
    private func applyFileCompletion(_ match: ComposerFilePathSearch.Match) {
        guard let trigger = fileTrigger else { return }

        let completed = trigger.applying(
            match.isDirectory ? "@\(match.path)/" : "@\(match.path) ",
            to: draftMessage
        )
        draftMessage = completed.draft
        composerSelection = composerSelection.moved(to: completed.selection)

        if !match.isDirectory {
            onSelectFileReference(match.path)
        }
    }

    private var parsedSlashQuery: ParsedSlashQuery {
        ParsedSlashQuery(query: slashQuery ?? "")
    }

    private var slashAutocompleteLoadKey: String {
        guard showsSlashAutocomplete,
              let command = parsedSlashQuery.command
        else {
            return showsSlashAutocomplete ? "skills" : ""
        }

        guard parsedSlashQuery.isSubArgMode else {
            return "skills"
        }

        switch command.subArgs {
        case .workspaces:
            return "workspace:\(parsedSlashQuery.argQuery)"
        case .personalities:
            return "personalities"
        case .skills:
            return "skills"
        case .models, .reasoningLevels, .goalActions, .none:
            return ""
        }
    }

    var body: some View {
        AdaptiveGlassContainer(spacing: 6) {
            VStack(spacing: 6) {
                if let quote = quotedMessage {
                    QuoteReplyBanner(
                        author: quote.author,
                        text: quote.text,
                        onDismiss: onDismissQuote
                    )
                }

                if voiceNoteRecorder.isRecording {
                    ComposerVoiceRecordingBar(
                        elapsed: voiceNoteRecorder.elapsed,
                        isCancelArmed: voiceNoteCancelArmed,
                        onStop: { finishVoiceNote(translationHeight: 0) },
                        onCancel: cancelVoiceNote
                    )
                    .padding(.horizontal, 16)
                } else if let voiceNoteStatus {
                    ComposerVoiceStatusView(status: voiceNoteStatus)
                } else if let voiceStatus {
                    ComposerVoiceStatusView(status: voiceStatus)
                } else if let composerStatus {
                    ComposerStatusView(
                        text: composerStatus.text,
                        isError: composerStatus.isError,
                        isDismissible: composerStatus.isDismissible,
                        onDismiss: onDismissUploadAttachmentError
                    )
                }

                Group {
                    if let fileTrigger, let sessionID = fileReferenceSessionID, let apiClient {
                        FilePathAutocompleteView(
                            query: fileTrigger.query,
                            sessionID: sessionID,
                            apiClient: apiClient,
                            search: filePathSearch,
                            onSelect: applyFileCompletion
                        )
                        .padding(.horizontal)
                        .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                    } else if let slashQuery {
                        SlashCommandAutocompleteView(
                            query: slashQuery,
                            selectedModelID: selectedModelID,
                            modelGroups: modelGroups,
                            workspaceRoots: workspaceRoots,
                            workspaceSuggestions: workspaceSuggestions,
                            personalitySuggestions: personalitySuggestions,
                            skillSuggestions: skillSuggestions,
                            agentCommands: agentCommands,
                            skillsOnly: showsSlashAutocompleteSkillsOnly,
                            selectedReasoningEffort: selectedReasoningEffort,
                            onSelectCommand: { command in
                                applyCompletion("/\(command.name) ")
                            },
                            onSelectSkillCommand: { skill in
                                applyCompletion("/\(skill.slashName) ")
                            },
                            onSelectAgentCommand: { command in
                                applyCompletion("/\(command.name) ")
                            },
                            onSelectSkillSubArg: { skill in
                                applyCompletion("/skills \(skill.slashName) ")
                            },
                            onSelectSubArg: { subArg in
                                applyCompletion("/\(parsedSlashQuery.commandName) \(subArg)")
                            }
                        )
                        .padding(.horizontal, 8)
                        .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
                    }
                }
                .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsSlashAutocomplete)
                .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsFileAutocomplete)

                composerSurface
                    .padding(.horizontal, 8)
                    // HERMEX-FORK: слагаемое «поверхность» в телеметрию.
                    .background(GeometryReader { proxy in
                        Color.clear
                            .onAppear { logComposerPart("surface", proxy.size.height) }
                            .onAppear { HermexLogger.shared.setSurface("sessions") }
                            .onChange(of: proxy.size.height) { _, h in logComposerPart("surface", h) }
                    })
            }
            // Focus flips arrive from UIKit outside any withAnimation, so the
            // morph and the row's insertion take their animation from here.
            .animation(ChatMotion.composerChrome(reduceMotion: reduceMotion), value: isExpanded)
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        onHeightChange(proxy.size.height)
                    }
                    .onChange(of: proxy.size.height) { _, newHeight in
                        onHeightChange(newHeight)
                    }
            }
        )
        .task(id: draftMayReferenceSkill) {
            await loadSkillSuggestionsForChipsIfNeeded()
        }
        .task(id: slashAutocompleteLoadKey) {
            await loadSlashAutocompleteSubArgsIfNeeded()
        }
        .task {
            // Cold path: the composer appears already active (the usual case for the
            // "New Chat with Voice" intent once its session is created) — start here.
            autoStartVoiceInputIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                voiceInput.stopBeforeSubmittingDraft()
                // Backgrounding stops the recorder's run-loop ticker, so cancel
                // the in-flight recording rather than leave it silently stalled.
                cancelVoiceNote()
            } else {
                // An intent that opened this composer may have foregrounded the app
                // a beat after it appeared; auto-start once we're active (#338).
                autoStartVoiceInputIfNeeded()
            }
        }
        .onChange(of: voiceNoteRecorder.elapsed) { _, elapsed in
            // Enforce the max-duration cap: auto-stop and send (not cancel) once
            // the clip hits the limit, mirroring a finger release.
            if voiceNoteRecorder.isRecording, elapsed >= ComposerVoiceNoteRecorder.maximumDuration {
                finishVoiceNote(translationHeight: 0)
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItems, matching: .images)
        .onChange(of: selectedPhotoItems) {
            let items = selectedPhotoItems
            guard !items.isEmpty else { return }
            deferFocusRestoreUntilUploadCompletes()
            selectedPhotoItems.removeAll()
            for item in items {
                onPhotoItemSelected(item)
            }
        }
        .fullScreenCover(isPresented: $showCameraPicker) {
            CameraPickerView { image in
                deferFocusRestoreUntilUploadCompletes()
                onPasteImages([image])
            }
            .ignoresSafeArea()
        }
        .onChange(of: showCameraPicker) { _, isPresented in
            if !isPresented {
                restoreFocusAfterPresentationDismissalSettles()
            }
        }
        .sheet(isPresented: $showsAllModelsSheet, onDismiss: restoreFocusAfterPresentationIfNeeded) {
            ModelPickerSheet(
                configuration: .composer,
                modelGroups: modelGroups,
                selectedModelID: selectedModelID,
                selectedModelProviderID: selectedModelProviderID,
                favoriteModelKeys: favoriteModelKeys,
                recentModelKeys: recentModelKeys,
                isSelected: { option in
                    option.matchesSelection(
                        modelID: selectedModelID,
                        providerID: selectedModelProviderID
                    )
                },
                onSelect: { option in
                    selectModel(option)
                },
                onToggleFavorite: { option in
                    favoriteModelKeys = ModelFavoritesStore.shared.toggleFavorite(for: option)
                },
                onDeleteSavedCustom: { option in
                    favoriteModelKeys = ModelFavoritesStore.shared.removeFavorite(for: option)
                    recentModelKeys = ModelRecentsStore.shared.removeRecent(for: option)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .task {
                await onModelPickerOpen()
            }
        }
        .sheet(isPresented: $showsWorkspaceSheet, onDismiss: restoreFocusAfterPresentationIfNeeded) {
            ComposerWorkspacePickerSheet(
                workspaceRoots: workspaceRoots,
                selectedWorkspacePath: displayedWorkspacePath,
                suggestions: workspaceSuggestions,
                managementServer: isReadOnly ? nil : workspaceManagementServer,
                onLoadSuggestions: onLoadWorkspaceSuggestions,
                onSelect: { path in
                    optimisticWorkspacePath = path
                    showsWorkspaceSheet = false
                    await onSelectWorkspace(path)
                },
                onRegistryChanged: onWorkspaceRegistryChanged
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedQuote, onDismiss: restoreFocusAfterPresentationIfNeeded) { quote in
            ComposerQuoteDetailView(
                quote: quote,
                onRemove: {
                    removeQuote(quote.id)
                    selectedQuote = nil
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        // HERMEX-FORK: the SwiftUI `.fileImporter` modifier stood here and never
        // delivered a result on device. Measured 30.09.2026: across 29 784 logged
        // events (12.08 → 30.09) the string "attachment" appears ZERO times — no
        // "attachment picked" (success), no "attachment read failed" (refusal).
        // Both log lines exist in the shipped build (added 14.09), so the
        // completion handler was not called at all: the picker's "Open" was inert.
        // A size/format refusal would have logged and alerted; neither happened.
        // Fixed by presenting UIDocumentPickerViewController directly — see
        // `ComposerDocumentPicker` at the bottom of this file.
        .alert(
            "Composer Option",
            isPresented: Binding(
                get: { noticeMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        noticeMessage = nil
                    }
                }
            )
        ) {
            Button("OK") {
                noticeMessage = nil
            }
        } message: {
            Text(noticeMessage ?? "")
        }
        .onChange(of: selectedWorkspacePath) { _, newValue in
            if optimisticWorkspacePath == newValue {
                optimisticWorkspacePath = nil
            }
        }
        .onChange(of: isUpdatingConfiguration) { _, isUpdating in
            if !isUpdating {
                optimisticWorkspacePath = nil
            }
        }
        .onChange(of: configurationErrorMessage) { _, newValue in
            if newValue != nil {
                optimisticWorkspacePath = nil
            }
        }
        .onChange(of: showPhotoPicker) { _, isPresented in
            if !isPresented, selectedPhotoItems.isEmpty {
                restoreFocusAfterPresentationDismissalSettles()
            }
        }
        .onChange(of: showFileImporter) { _, isPresented in
            if !isPresented {
                restoreFocusAfterPresentationDismissalSettles()
            }
        }
        .onChange(of: attachmentUploadGeneration) { _, newGeneration in
            handleDeferredUploadStart(newGeneration)
        }
        .onChange(of: attachmentUploadCount) { _, newCount in
            handleDeferredUploadCountChange(newCount)
        }
        .onChange(of: uploadAttachmentErrorMessage) { _, newValue in
            if newValue != nil {
                deferredUploadFocusPhase = .none
            }
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                keyboardRequestedAtMonoMs = ProcessInfo.processInfo.systemUptime * 1000
                keyboardLatencyLogged = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            // v2 telemetry: focus -> keyboard fully presented, sampled 1-in-10 so
            // a user who opens the keyboard constantly does not flood the log.
            guard let requestedAt = keyboardRequestedAtMonoMs, !keyboardLatencyLogged else { return }
            keyboardLatencyLogged = true
            inputLatencySampleTick &+= 1
            guard inputLatencySampleTick % 10 == 0 else { return }
            let durationMs = max(0, ProcessInfo.processInfo.systemUptime * 1000 - requestedAt)
            HermexLogger.shared.log(
                type: "input.latency",
                durationMs: durationMs,
                extras: [
                    "kind": "keyboard",
                    "sampled": true,
                ]
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardIsVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardIsVisible = false
        }
        .onDisappear {
            voiceInput.stopBeforeSubmittingDraft()
            cancelVoiceNote()
        }
    }

    /// Pill while the editor is idle; card while it is focused or a composer
    /// sheet is up (so a picker never snaps it shut). `shouldRestoreFocus…`
    /// bridges the gap between a sheet dismissing and focus coming back.
    private var isExpanded: Bool {
        isFocused
            || !quotes.isEmpty
            || shouldRestoreFocusAfterPresentation
            || showsAllModelsSheet
            || showsWorkspaceSheet
            || showPhotoPicker
            || showCameraPicker
            || showFileImporter
    }

    /// HERMEX-FORK: телеметрия слагаемых композера. Четыре правки подряд не
    /// сдвинули итоговую высоту, потому что правилось слагаемое, а измерялась
    /// сумма (GeometryReader ниже меряет весь MessageComposerView). Эти строки
    /// дают разложение по частям с самого устройства.
    private func logComposerPart(_ part: String, _ height: CGFloat) {
        HermexLogger.shared.log(
            type: "event",
            screen: "ComposerParts",
            message: "\(part)=\(Int(height))"
        )
    }

    /// The glass surface: one text view in both states so focus and the draft
    /// survive the morph. Pill: text, thumbnails, mic, Stop/Send in a row.
    /// Card: strip above the editor, controls move to `toolbarRow` below.
    private var composerSurface: some View {
        VStack(spacing: 0) {
            // HERMEX-FORK: measured cause. The strip draws nothing when empty
            // (`if !attachments.isEmpty` inside ComposerAttachmentStripView), but
            // mounting it on every expanded frame kept the attachment transition
            // alive on every focus change — the morph, not the draft, decided the
            // composer's shape. `ChatComposerGrowth.showsAttachmentStrip` makes
            // content the only condition, and the policy file (fork-owned, absent
            // upstream) is where the rule lives so a sync cannot quietly revert it.
            if ChatComposerGrowth.showsAttachmentStrip(hasAttachments: !pendingAttachments.isEmpty) {
                ComposerAttachmentStripView(
                    attachments: pendingAttachments,
                    onRemove: onRemoveAttachment,
                    onPreview: onPreviewAttachment
                )
                .transition(.opacity)
                // HERMEX-FORK: мерка полосы вложений — подозреваемый на 108pt.
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { logComposerPart("strip", proxy.size.height) }
                        .onChange(of: proxy.size.height) { _, h in logComposerPart("strip", h) }
                })
            }

            HStack(alignment: .center, spacing: 4) {
                ComposerTextInputView(
                    text: $draftMessage,
                    selection: $composerSelection,
                    isFocused: $isFocused,
                    inputHeight: $textInputHeight,
                    measuredHeight: $textFieldHeight,
                    isDisabled: isReadOnly,
                    isCollapsed: !isExpanded,
                    isKeyboardSendEnabled: !showsStopButton && !isActionButtonDisabled,
                    // HERMEX-FORK: 12 → 6. Measured cause: the empty focused card
                    // was 122pt tall (44 field + 24 padding + 2 + 4 surface + 52
                    // controls row), which reads as four lines against Telegram's
                    // one. The user asked for height only ("уменьшить базово,
                    // расширять по мере необходимости") — the
                    // surface's look is untouched by this change.
                    verticalPadding: 6,
                    chipSkills: skillSuggestions,
                    chipFilePaths: chipFilePaths,
                    quotes: quotes,
                    onKeyboardSend: actionButtonTapped,
                    onPasteFileProviders: onPasteFileProviders,
                    onPasteFileURLs: onPasteFileURLs,
                    onPasteImageProviders: onPasteImageProviders,
                    onPasteImages: onPasteImages,
                    onTapChip: { token in
                        // A skill chip is inert; a file chip opens the file.
                        guard let path = token.filePath else { return }
                        onOpenFileReference(path)
                    },
                    onTapQuote: presentQuote,
                    onRemoveQuote: removeQuote
                )
                // HERMEX-FORK: мерка самого поля ввода внутри поверхности — отделяет
                // «поле раздуто» от «рядом с полем что-то ещё занимает место».
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { logComposerPart("fieldView", proxy.size.height) }
                        .onChange(of: proxy.size.height) { _, h in logComposerPart("fieldView", h) }
                })

                if !isExpanded {
                    ComposerAttachmentPillPreview(
                        attachments: pendingAttachments,
                        onPreview: onPreviewAttachment
                    )

                    voiceControlButton

                    // HERMEX-FORK: schedule entry points (pill layout).
                    scheduledBadge

                    actionButton
                }
            }
            .padding(.trailing, isExpanded ? 0 : pillInset)
            .padding(.vertical, isExpanded ? 0 : pillInset)

            // HERMEX-FORK: move toolbar row inside composer surface card for unified solid background and clean geometry
            if isExpanded {
                toolbarRow
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .padding(.top, 2)
            }
        }
        .padding(.top, isExpanded ? 1 : 0)
        .padding(.bottom, isExpanded ? 1 : 0)
        .modifier(ChatComposerSurfaceStyle(isExpanded: isExpanded))
    }

    /// Card-state row under the surface: a scroller of secondary controls plus
    /// the pinned Stop/Send circle. Visual order is VoiceOver order.
    private var toolbarRow: some View {
        HStack(alignment: .center, spacing: 8) {
            ComposerToolbarScroller {
                composerPlusMenu

                modelEffortControl

                workspaceSelector

                profileSelector

                gitBranchPicker

                ContextWindowIndicatorView(snapshot: contextWindowSnapshot)
                    .padding(.horizontal, 4)
            }

            // HERMEX-FORK: микрофон и отложенные вынуты из горизонтальной прокрутки.
            // Раньше они лежали внутри `ComposerToolbarScroller` вместе с шестью
            // другими элементами, и на телефонной ширине до них нужно было тянуть
            // ряд вбок — жест, который в чате ничего не значит и конфликтует с
            // вертикальным скроллом ленты. Микрофон и вход в отложенные должны быть
            // на виду всегда; прокрутка остаётся для селекторов.
            // HERMEX-FORK: микрофон, отложенные и Send — фиксированная часть ряда,
            // они не прокручиваются. Мерка `toolbarFixed` показывает, сколько ширины
            // они занимают и сколько остаётся прокрутке селекторов: если фиксированная
            // часть съест весь ряд, это будет видно в логе, а не на глаз.
            HStack(alignment: .center, spacing: 8) {
                voiceControlButton

                scheduledBadge

                actionButton
            }
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { logComposerPart("toolbarFixed", proxy.size.width) }
                    .onChange(of: proxy.size.width) { _, w in logComposerPart("toolbarFixed", w) }
            })
        }
    }

    /// HERMEX-FORK: Orange clock with the number of pending scheduled messages;
    /// tapping it opens the scheduled list. Restored with the schedule wiring:
    /// the 3.7.0 sync kept `scheduledCount` and `onOpenScheduledList` declared
    /// and stopped reading them, so the counter and its entry point became
    /// unreachable.
    @ViewBuilder
    private var scheduledBadge: some View {
        if !showsStopButton, let onOpenScheduledList, scheduledCount > 0 {
            Button {
                onOpenScheduledList()
            } label: {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 17))
                    .foregroundStyle(.orange)
                    .frame(width: circleSize, height: circleSize)
                    .overlay(alignment: .topTrailing) {
                        Text("\(scheduledCount)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Circle().fill(.orange))
                            .offset(x: 4, y: -2)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Scheduled messages, \(scheduledCount) pending")
        }
    }

    private var voiceControlButton: some View {
        ComposerVoiceControlButton(
            isListening: voiceInput.isListening,
            isDisabled: isVoiceInputDisabled,
            color: metaControlColor,
            isRecordingVoiceNote: voiceNoteRecorder.isRecording,
            onTap: toggleVoiceInput,
            onRecordingStart: startVoiceNoteRecording,
            onRecordingDragChanged: { height in
                voiceNoteCancelArmed = ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: height)
            },
            onRecordingEnd: { height in
                finishVoiceNote(translationHeight: height)
            }
        )
    }

    /// One trailing circle in both states. Stop while a response streams and the
    /// draft is empty; Send (which queues mid-run) as soon as there is text.
    private var actionButton: some View {
        Button(action: actionButtonTapped) {
            actionButtonLabel
                .frame(width: circleSize, height: circleSize)
                .background(actionButtonBackground)
                .foregroundStyle(actionButtonForeground)
                .clipShape(Circle())
        }
        .buttonStyle(.chatTactile(.icon))
        .disabled(isActionButtonDisabled)
        .accessibilityLabel(showsStopButton ? "Stop response" : "Send")
        // HERMEX-FORK: restored. The 3.7.0 upstream sync kept the declarations of
        // `onSchedule`/`onScheduleTapped` and dropped the only thing that called
        // them, so "long-press Send → Schedule Message" silently stopped working
        // while ChatView kept passing the closures and README kept promising it.
        // Nothing warned: an unused stored property is not a compile error.
        // `scripts/pipeline-precheck.py` gate 16 now fails on wiring like this.
        .contextMenu {
            if showsStopButton {
                Button {
                    actionButtonTapped()
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                }
            } else if !isActionButtonDisabled {
                Button {
                    actionButtonTapped()
                } label: {
                    Label("Send", systemImage: "arrow.up.circle.fill")
                }
                Button {
                    onSteer()
                } label: {
                    Label("Steer", systemImage: "arrow.turn.up.right")
                }
                Button {
                    onScheduleTapped?()
                    onSchedule()
                } label: {
                    Label("Schedule Message", systemImage: "calendar.badge.plus")
                }
            }
        }
    }

    @ViewBuilder
    private var actionButtonLabel: some View {
        if isSending || isCancellingStream || isCompressingSession {
            ProgressView()
                .tint(actionButtonForeground)
                .scaleEffect(0.9)
        } else if showsStopButton {
            Image(systemName: "stop.fill")
                .font(.system(size: actionIconSize, weight: .semibold))
        } else {
            Image(systemName: "arrow.up")
                .font(.system(size: actionIconSize, weight: .semibold))
        }
    }

    /// Whether the draft holds anything that could be drawn as a skill chip.
    private var draftMayReferenceSkill: Bool {
        ComposerChipTokenizer.mayContainReference(draftMessage)
    }

    /// A draft restored from the store can already name a skill, and chips are
    /// only drawn for skills the app has heard of. Fetching the list the moment
    /// the draft looks like it needs one keeps a reopened chat from showing raw
    /// `/skill` text, without a skills request on every chat that never uses one.
    private func loadSkillSuggestionsForChipsIfNeeded() async {
        guard draftMayReferenceSkill, skillSuggestions.isEmpty else { return }
        await onLoadSkillSuggestions()
    }

    private func loadSlashAutocompleteSubArgsIfNeeded() async {
        guard showsSlashAutocomplete else {
            return
        }

        guard parsedSlashQuery.isSubArgMode,
              let command = parsedSlashQuery.command
        else {
            await onLoadSkillSuggestions()
            return
        }

        switch command.subArgs {
        case .workspaces:
            await onLoadWorkspaceSuggestions(parsedSlashQuery.argQuery)
        case .personalities:
            await onLoadPersonalitySuggestions()
        case .skills:
            await onLoadSkillSuggestions()
        case .models, .reasoningLevels, .goalActions, .none:
            break
        }
    }

    private var composerPlusMenu: some View {
        ChatUIKitMenuButton {
            Image(systemName: "plus")
                .font(.system(size: plusIconSize, weight: .medium))
                .foregroundStyle(metaControlColor)
                .frame(width: circleSize, height: circleSize)
                // Inside the masked toolbar scroller, like the context ring.
                .adaptiveGlass(
                    .regular,
                    isInteractive: true,
                    fallbackMaterial: .ultraThinMaterial,
                    inheritsClipping: true,
                    in: Circle()
                )
                .clipShape(Circle())
        } menu: {
            composerOptionsMenu()
        }
        .tint(metaControlColor)
        .disabled(isAttachMenuDisabled)
        .accessibilityLabel("Composer options")
    }

    private func composerOptionsMenu() -> UIMenu {
        UIMenu(title: "", children: [
            UIMenu(
                title: String(localized: "Attach"),
                options: [.displayInline],
                children: [
                    UIAction(
                        title: String(localized: "Attach File"),
                        image: UIImage(systemName: "paperclip")
                    ) { _ in
                        Task { @MainActor in
                            // HERMEX-FORK: UIKit picker; SwiftUI's `.fileImporter`
                            // never returned a result on device (see presentFilePicker).
                            presentFilePicker()
                        }
                    },
                    UIAction(
                        title: String(localized: "Photos"),
                        image: UIImage(systemName: "photo.on.rectangle")
                    ) { _ in
                        Task { @MainActor in
                            prepareForComposerPresentation()
                            showPhotoPicker = true
                        }
                    },
                    UIAction(
                        title: String(localized: "Camera"),
                        image: UIImage(systemName: "camera"),
                        attributes: UIImagePickerController.isSourceTypeAvailable(.camera) ? [] : .disabled
                    ) { _ in
                        Task { @MainActor in
                            prepareForComposerPresentation()
                            showCameraPicker = true
                        }
                    }
                ]
            )
        ])
    }

    @ViewBuilder
    private var gitBranchPicker: some View {
        // One "Git Actions" toggle covers every git control in chat (#189), so the
        // branch chip goes with the toolbar menu rather than lingering alone.
        if showsGitControls, gitViewModel.hasRepository {
            GitBranchPickerButton(
                currentBranch: gitViewModel.currentBranchName,
                branches: gitViewModel.branches,
                isLoading: gitViewModel.isLoadingBranches,
                isSwitching: gitViewModel.isSwitchingBranch,
                isDisabled: isReadOnly || isWaitingForStream,
                onSelect: onSelectGitBranch,
                onCreate: onCreateGitBranch,
                onRefresh: onRefreshGitBranches
            )
        }
    }

    private var usesAccessibilityLayout: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    private var metaControlFont: Font {
        AppFont.subheadline()
    }

    private var metaChevronFont: Font {
        AppFont.caption2()
    }

    private var workspaceSelector: some View {
        ComposerWorkspaceSelectorButton(
            title: workspaceTitle,
            isDisabled: isConfigurationControlDisabled,
            color: metaControlColor,
            controlFont: metaControlFont,
            chevronFont: metaChevronFont
        ) {
            prepareForComposerPresentation()
            showsWorkspaceSheet = true
        }
    }

    private var profileSelector: some View {
        ComposerProfileSelectorMenu(
            profileOptions: profileOptions,
            selectedProfileName: selectedProfileName,
            selectedProfileTitle: selectedProfileTitle,
            isStatic: isSingleProfileMode,
            isDisabled: isConfigurationControlDisabled,
            color: metaControlColor,
            controlFont: metaControlFont,
            chevronFont: metaChevronFont,
            onSelectProfile: onSelectProfile
        )
    }

    private var modelEffortControl: some View {
        ComposerModelEffortMenu(
            selection: currentModelEffortSelection,
            modelGroups: modelGroups,
            favoriteModelKeys: favoriteModelKeys,
            recentModelKeys: recentModelKeys,
            isDisabled: isConfigurationControlDisabled,
            color: metaControlColor,
            controlFont: metaControlFont,
            chevronFont: metaChevronFont,
            onSelectModel: selectModel,
            onSelectEffort: onSelectReasoningEffort,
            onShowAllModels: showAllModels
        )
    }

    private var currentModelEffortSelection: ComposerModelEffortSelection {
        ComposerModelEffortSelection(
            model: selectedModelOption,
            effort: selectedReasoningEffort,
            supportedEfforts: supportedReasoningEfforts,
            supportsEffort: showsReasoningControl ? supportsReasoningEffort : false
        )
    }

    private var selectedModelOption: ModelCatalogOption {
        let allModels = modelGroups.flatMap(\.allModels)
        if let selectedModelID,
           let match = allModels.firstMatchingSelection(
               modelID: selectedModelID,
               providerID: selectedModelProviderID
           ) {
            return match
        }

        return ModelCatalogOption(
            id: selectedModelID ?? selectedModelTitle,
            displayName: selectedModelTitle,
            providerID: selectedModelProviderID
        )
    }

    private func selectModel(_ option: ModelCatalogOption) {
        recentModelKeys = ModelRecentsStore.shared.recordRecent(option)
        onSelectModel(option)
    }

    private func showAllModels() {
        prepareForComposerPresentation()
        showsAllModelsSheet = true
    }

    private var composerStatus: (text: String, isError: Bool, isDismissible: Bool)? {
        if let readOnlyMessage {
            return (readOnlyMessage, false, false)
        } else if let uploadAttachmentErrorMessage {
            // An upload rejection answers something the user just did, so it
            // outranks the transient progress lines below. It used to sit under
            // them: attaching a file over the cap while a stream was winding
            // down showed "Stopping response…" instead, and the reason nothing
            // was attached never appeared anywhere.
            return (uploadAttachmentErrorMessage, true, true)
        } else if isWaitingForStream && isCancellingStream {
            return (String(localized: "Stopping response..."), false, false)
        } else if isCompressingSession {
            return (String(localized: "Compressing context..."), false, false)
        } else if isSendingVoiceNote {
            return (String(localized: "Sending voice note..."), false, false)
        } else if isUploadingAttachment {
            return (String(localized: "Uploading attachment..."), false, false)
        } else if let errorMessage {
            return (errorMessage, true, false)
        } else if let configurationErrorMessage {
            return (configurationErrorMessage, true, false)
        } else if isUpdatingConfiguration {
            return (String(localized: "Updating composer settings..."), false, false)
        }

        return nil
    }

    private var voiceStatus: ComposerVoiceStatus? {
        switch voiceInput.state {
        case .listening:
            return ComposerVoiceStatus(text: String(localized: "Listening..."), systemImage: "waveform", isError: false)
        case .serverListening:
            return ComposerVoiceStatus(text: String(localized: "Recording..."), systemImage: "mic.fill", isError: false)
        case .transcribing:
            return ComposerVoiceStatus(text: String(localized: "Transcribing..."), systemImage: "waveform", isError: false)
        case .requestingPermission:
            return ComposerVoiceStatus(
                text: String(localized: "Requesting voice permissions..."),
                systemImage: "mic.badge.plus",
                isError: false
            )
        case .idle:
            break
        }

        if let errorMessage = voiceInput.errorMessage {
            return ComposerVoiceStatus(
                text: errorMessage,
                systemImage: "exclamationmark.triangle",
                isError: true
            )
        }

        return nil
    }

    /// Voice-note status shown above the composer when *not* actively recording
    /// (the recording bar covers that case): the permission prompt and recorder
    /// errors like a denied microphone.
    private var voiceNoteStatus: ComposerVoiceStatus? {
        if voiceNoteRecorder.isRequestingPermission {
            return ComposerVoiceStatus(
                text: String(localized: "Requesting microphone access..."),
                systemImage: "mic.badge.plus",
                isError: false
            )
        }

        if let errorMessage = voiceNoteRecorder.errorMessage {
            return ComposerVoiceStatus(
                text: errorMessage,
                systemImage: "exclamationmark.triangle",
                isError: true
            )
        }

        return nil
    }

    private var metaControlColor: Color {
        Color(.secondaryLabel)
    }

    private var workspaceTitle: String {
        guard let selectedWorkspacePath = displayedWorkspacePath,
              !selectedWorkspacePath.isEmpty
        else {
            return String(localized: "Workspace")
        }

        if let root = workspaceRoots.first(where: { $0.path == selectedWorkspacePath }),
           let name = root.name,
           !name.isEmpty {
            return name
        }

        return selectedWorkspacePath.lastPathComponentFallback
    }

    private var displayedWorkspacePath: String? {
        optimisticWorkspacePath ?? selectedWorkspacePath
    }

    private var isConfigurationControlDisabled: Bool {
        isReadOnly || isSending || isCompressingSession || isWaitingForStream || isUpdatingConfiguration
    }

    /// Whether the Attach menu (File / Photos / Camera) is disabled.
    ///
    /// Deliberately NOT gated on `isWaitingForStream`. Picking an attachment only
    /// stages it in the draft; it leaves with the next send, so a running stream
    /// is no reason to close the picker. It used to share
    /// `isConfigurationControlDisabled`, which meant that while the agent was
    /// thinking the attach menu was greyed out — reported as "не могу прикрепить
    /// фото, пока агент думает". Configuration controls keep their stricter gate
    /// above; an upload already in flight still blocks a second one.
    private var isAttachMenuDisabled: Bool {
        isReadOnly || isUploadingAttachment
    }

    private var isVoiceInputDisabled: Bool {
        if voiceInput.isListening {
            return false
        }

        return isReadOnly
            || isSending
            || isCompressingSession
            || isWaitingForStream
            || isUploadingAttachment
            || isUpdatingConfiguration
            || voiceInput.isRequestingPermission
    }

    /// Whether a hold-to-record gesture is allowed to start a new voice note.
    /// Recording mid-stream is fine (it queues like any send), so unlike dictation
    /// this does not block on `isWaitingForStream`.
    private var isVoiceNoteRecordingDisabled: Bool {
        isReadOnly
            || isSending
            || isSendingVoiceNote
            || isCompressingSession
            || isUploadingAttachment
            || isUpdatingConfiguration
    }

    private var actionAppearance: ChatComposerActionAppearance {
        ChatComposerActionAppearance(
            isStop: showsStopButton, isDisabled: isActionButtonDisabled,
            colorScheme: colorScheme, tintsPrimaryActions: tintsPrimaryActions,
            themeHex: headerLogoColorHex
        )
    }

    private var actionButtonBackground: Color { actionAppearance.background }
    private var actionButtonForeground: Color { actionAppearance.foreground }

    private var trimmedDraftMessage: String {
        draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsStopButton: Bool {
        ChatComposerSendGate.showsStopButton(
            isWaitingForStream: isWaitingForStream,
            hasText: !trimmedDraftMessage.isEmpty,
            hasQuotes: !quotes.isEmpty
        )
    }

    private var isActionButtonDisabled: Bool {
        if isReadOnly {
            return true
        }

        if showsStopButton {
            return isCancellingStream
        }

        return ChatComposerSendGate.isDisabled(
            hasText: !trimmedDraftMessage.isEmpty,
            hasQuotes: !quotes.isEmpty,
            hasStagedAttachments: !pendingAttachments.isEmpty,
            isSending: isSending,
            isCompressingSession: isCompressingSession,
            isUploadingAttachment: isUploadingAttachment,
            isUpdatingConfiguration: isUpdatingConfiguration
        )
    }

    private func actionButtonTapped() {
        if showsStopButton {
            onCancel()
        } else {
            if voiceInput.isListening {
                voiceInput.stopBeforeSubmittingDraft()
            }
            onSend()
        }
    }

    /// Starts dictation once for a composer opened by the "New Chat with Voice" intent (#338),
    /// mirroring a mic tap. Gated so it fires a single time, only while the app is active and
    /// the mic is free; the reused tap path handles the mic/speech permission prompt and surfaces
    /// a clear error if access is denied, so a denied/undetermined mic degrades gracefully.
    @MainActor
    private func autoStartVoiceInputIfNeeded() {
        guard autoStartsVoiceInput, !didAutoStartVoiceInput else { return }
        guard scenePhase == .active else { return }
        didAutoStartVoiceInput = true
        guard !voiceInput.isListening, !isVoiceInputDisabled else { return }
        toggleVoiceInput()
    }

    @MainActor
    private func toggleVoiceInput() {
        voiceInput.apiClient = apiClient
        voiceInput.providerPreference = ComposerSTTProviderPreference.storedValue(sttProviderPreferenceRawValue)
        voiceInput.locale = .current
        Task {
            await voiceInput.toggle(currentDraft: draftMessage) { newDraft in
                draftMessage = newDraft
            }
        }
    }

    /// Hold recognized → start recording a voice note. Gated by the recording
    /// disabled conditions; stops dictation first if it's running.
    @MainActor
    private func startVoiceNoteRecording() {
        guard !isVoiceNoteRecordingDisabled, !voiceNoteRecorder.isRecording else { return }

        if voiceInput.isListening {
            voiceInput.stopKeepingTranscript()
        }
        voiceNoteCancelArmed = false
        Task { await voiceNoteRecorder.begin() }
    }

    /// Finger lifted (or max duration hit). Cancels if slid up past the threshold,
    /// otherwise stops and sends the clip.
    @MainActor
    private func finishVoiceNote(translationHeight: CGFloat) {
        let shouldCancel = ComposerVoiceNoteGesture.isCancelArmed(dragTranslationHeight: translationHeight)
        voiceNoteCancelArmed = false

        guard !shouldCancel else {
            voiceNoteRecorder.cancel()
            return
        }

        guard let note = voiceNoteRecorder.finish() else { return }
        onSendVoiceNote(note.data, note.filename)
    }

    @MainActor
    private func cancelVoiceNote() {
        voiceNoteCancelArmed = false
        voiceNoteRecorder.cancel()
    }

    private var canFocusTextView: Bool {
        !isReadOnly && !isUploadingAttachment && uploadAttachmentErrorMessage == nil
    }

    private func prepareForComposerPresentation() {
        shouldRestoreFocusAfterPresentation = isFocused
        if isFocused {
            isFocused = false
        }
    }

    private func presentQuote(_ quote: ComposerQuote) {
        prepareForComposerPresentation()
        selectedQuote = quote
    }

    private func removeQuote(_ id: UUID) {
        quotes.removeAll { $0.id == id }
    }

    private func restoreFocusAfterPresentationIfNeeded() {
        guard shouldRestoreFocusAfterPresentation else { return }
        shouldRestoreFocusAfterPresentation = false
        requestTextViewFocusIfPossible()
    }

    private func restoreFocusAfterPresentationDismissalSettles() {
        guard shouldRestoreFocusAfterPresentation else { return }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard shouldRestoreFocusAfterPresentation else { return }
            restoreFocusAfterPresentationIfNeeded()
        }
    }

    private func deferFocusRestoreUntilUploadCompletes() {
        guard shouldRestoreFocusAfterPresentation else { return }
        shouldRestoreFocusAfterPresentation = false
        deferredUploadFocusPhase = .waitingForUploadStart(afterGeneration: attachmentUploadGeneration)
    }

    private func handleDeferredUploadStart(_ newGeneration: Int) {
        guard case let .waitingForUploadStart(afterGeneration) = deferredUploadFocusPhase,
              newGeneration > afterGeneration
        else { return }

        if attachmentUploadCount == 0 {
            restoreFocusAfterDeferredUploadIfNeeded()
        } else {
            deferredUploadFocusPhase = .waitingForUploadsToFinish
        }
    }

    private func handleDeferredUploadCountChange(_ newCount: Int) {
        guard case .waitingForUploadsToFinish = deferredUploadFocusPhase else { return }
        if newCount == 0 {
            restoreFocusAfterDeferredUploadIfNeeded()
        }
    }

    private func restoreFocusAfterDeferredUploadIfNeeded() {
        guard deferredUploadFocusPhase != .none else { return }
        deferredUploadFocusPhase = .none
        requestTextViewFocusIfPossible()
    }

    private func requestTextViewFocusIfPossible() {
        guard canFocusTextView else { return }

        Task { @MainActor in
            await Task.yield()
            guard canFocusTextView else { return }
            isFocused = true
        }
    }

    /// HERMEX-FORK: presents the document picker through UIKit instead of the
    /// SwiftUI `.fileImporter` modifier (see the note at the declaration site).
    /// `asCopy: true` makes the system hand back a copy inside our sandbox, so
    /// reading needs no security-scoped access — one whole class of silent
    /// failures (blocked iCloud materialisation) disappears with it.
    private func presentFilePicker() {
        prepareForComposerPresentation()
        showFileImporter = true

        ComposerDocumentPicker.shared.present(
            onPick: { urls in
                if !urls.isEmpty {
                    deferFocusRestoreUntilUploadCompletes()
                }
                onFileURLsSelected(urls)
            },
            onCancel: {
                restoreFocusAfterPresentationDismissalSettles()
            },
            onPresentationChange: { isPresented in
                showFileImporter = isPresented
            }
        )
    }
}

/// HERMEX-FORK: the fork's document picker (file attachments).
///
/// WHY NOT `.fileImporter`
///     The SwiftUI modifier was here since the initial commit and never delivered
///     a picked file on device. Measured 30.09.2026: across 29 784 logged events
///     (12.08 → 30.09) the string "attachment" appears ZERO times, while both the
///     success branch ("attachment picked") and the refusal branch ("attachment
///     read failed") log — and both lines ship in that build. So the completion
///     handler was never called: the picker's "Open" button was inert. A size or
///     format refusal cannot look like this, because it would log and alert.
///     Presenting UIKit's picker directly takes the SwiftUI presentation state
///     machine out of the path.
///
/// WHY `asCopy: true`
///     The system copies the chosen file into the app container, so the returned
///     URL is readable without `startAccessingSecurityScopedResource()`. Reading
///     a not-yet-materialised iCloud placeholder was one of the silent failures
///     this path used to have.
///
/// WHY AN INSTANCE THAT OUTLIVES THE MENU
///     The picker is triggered from a `UIAction`, which is an ephemeral object.
///     A delegate owned by it would be deallocated with it; one long-lived
///     instance keeps the delegate alive for the whole presentation.
@MainActor
final class ComposerDocumentPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = ComposerDocumentPicker()

    private var onPick: (([URL]) -> Void)?
    private var onCancel: (() -> Void)?
    private var onPresentationChange: ((Bool) -> Void)?

    /// True while a picker is on screen. Exposed so the composer can keep its
    /// "a presentation is in flight" state honest, and so tests can assert it.
    private(set) var isPresenting = false

    func present(
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void,
        onPresentationChange: @escaping (Bool) -> Void
    ) {
        guard !isPresenting else {
            HermexLogger.shared.log(
                type: "event", screen: "ComposerPicker", message: "picker already presenting"
            )
            return
        }

        guard let host = Self.topViewController() else {
            HermexLogger.shared.log(
                type: "error", screen: "ComposerPicker", message: "picker unavailable"
            )
            onPresentationChange(false)
            return
        }

        installCallbacks(
            onPick: onPick,
            onCancel: onCancel,
            onPresentationChange: onPresentationChange
        )
        isPresenting = true
        onPresentationChange(true)

        let picker = Self.makePicker()
        picker.delegate = self

        HermexLogger.shared.log(
            type: "event", screen: "ComposerPicker", message: "picker presented"
        )

        host.present(picker, animated: true)
    }

    /// HERMEX-FORK: test seam. Unit tests have no foreground window scene, so the
    /// callbacks are installed directly and the delegate methods are exercised
    /// without a picker ever reaching the screen.
    func installForTesting(
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void,
        onPresentationChange: @escaping (Bool) -> Void
    ) {
        installCallbacks(
            onPick: onPick,
            onCancel: onCancel,
            onPresentationChange: onPresentationChange
        )
        isPresenting = true
    }

    static func makePicker() -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [UTType.item],
            asCopy: true
        )
        // Multi-select is what the composer expects: one trip for several files.
        picker.allowsMultipleSelection = true
        return picker
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        // Consume before calling back: the composer's handler starts a Task and
        // presents nothing, but a second delivery must never double-attach.
        let callbacks = consumeCallbacks()

        HermexLogger.shared.log(
            type: "event",
            screen: "ComposerPicker",
            message: "picker returned file",
            extras: ["count": urls.count]
        )

        callbacks.onPick?(urls)
        callbacks.onPresentationChange?(false)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let callbacks = consumeCallbacks()

        HermexLogger.shared.log(
            type: "event", screen: "ComposerPicker", message: "picker cancelled"
        )

        callbacks.onCancel?()
        callbacks.onPresentationChange?(false)
    }

    // MARK: - Internals

    private func installCallbacks(
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void,
        onPresentationChange: @escaping (Bool) -> Void
    ) {
        self.onPick = onPick
        self.onCancel = onCancel
        self.onPresentationChange = onPresentationChange
    }

    private func consumeCallbacks() -> (
        onPick: (([URL]) -> Void)?,
        onCancel: (() -> Void)?,
        onPresentationChange: ((Bool) -> Void)?
    ) {
        let callbacks = (onPick, onCancel, onPresentationChange)
        onPick = nil
        onCancel = nil
        onPresentationChange = nil
        isPresenting = false
        return callbacks
    }

    /// The controller a system picker can actually be presented from: the
    /// top-most one of the active window scene, so a picker is never pushed onto
    /// a controller that is already covered by a sheet.
    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)

        var top = windows.first(where: \.isKeyWindow)?.rootViewController
            ?? windows.first?.rootViewController

        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
