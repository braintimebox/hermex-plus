import SwiftUI

/// The 4 × 3 workspace launcher.
///
/// A panel of shortcuts to existing objects — bots, groups and chats side by side.
/// It draws twelve fixed cells in reading order so the grid never reflows as tiles
/// are added: an empty cell is an "Add" affordance, not a hole.
struct WorkspaceLauncherView: View {
    @Bindable var store: LauncherStore
    /// Режим правки: включается встряхиванием телефона, как на домашнем экране iOS.
    /// В нём плитки «дрожат» и показывают кнопку удаления; выход — повторное встряхивание.
    var isEditing: Binding<Bool> = .constant(false)
    /// Opens the object a tile names. The caller decides which section to switch
    /// to and which object to show.
    let onOpen: (LauncherItem) -> Void
    /// Открывает системную ячейку (Tasks, Skills, Memory…). Панель сама не знает,
    /// куда ведёт ячейка: маршруты живут в списке сессий.
    var onOpenSystem: (SystemLauncherTarget) -> Void = { _ in }
    /// Presents the picker that adds an existing object.
    let onAdd: (Int) -> Void

    /// Плитка, открытая в листе настройки: имя, иконка, цвет.
    @State private var customizing: LauncherItem?
    /// Число рядов внутри приложения. Виджет на домашнем экране не зависит от
    /// этой настройки: у него своя геометрия (4 × 3).
    @AppStorage(LauncherLayout.rowsKey) private var rows = LauncherLayout.defaultRows

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 10),
        count: LauncherStore.columns
    )

    var body: some View {
        VStack(spacing: 12) {
            systemBlock
            personalBlock
        }
        .sheet(item: $customizing) { item in
            LauncherCustomizeSheet(item: item, store: store)
        }
    }

    /// Верхний блок: 4 × 2 системных ячеек, которые заменяют строки главной.
    private var systemBlock: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(SystemLauncherTarget.allCases) { target in
                Button {
                    onOpenSystem(target)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: target.systemImage)
                            .font(.system(size: 20, weight: .medium))
                            .frame(height: 26)
                        Text(target.title)
                            .font(.caption2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 72)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(target.title))
            }
        }
    }

    /// Нижний блок: личные плитки, до восьми.
    private var personalBlock: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(0..<LauncherLayout.visibleSlots(rows: rows), id: \.self) { slot in
                if let item = store.item(atSlot: slot) {
                    tile(item)
                } else {
                    addCell(slot: slot)
                }
            }
        }
        .animation(.snappy(duration: 0.22), value: store.items)
        .animation(.snappy(duration: 0.22), value: isEditing.wrappedValue)
    }

    // MARK: - Cells

    /// Плитка. В режиме правки она перестаёт быть кнопкой: обёртка-кнопка съедает
    /// тапы, и тогда подпись нельзя отредактировать на месте — приходится уходить
    /// в меню по долгому нажатию, что и было костылём.
    private func tile(_ item: LauncherItem) -> some View {
        Group {
            if isEditing.wrappedValue {
                tileBody(item)
            } else {
                Button {
                    onOpen(item)
                } label: {
                    tileBody(item)
                }
                .buttonStyle(.plain)
            }
        }
        .overlay(alignment: .topLeading) {
            if isEditing.wrappedValue {
                Button {
                    store.remove(item)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 20))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .offset(x: -6, y: -6)
                .accessibilityLabel(Text("Remove \(item.displayLabel)"))
            }
        }
        .overlay(alignment: .topTrailing) {
            if isEditing.wrappedValue {
                Button {
                    customizing = item
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(.systemGray))
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .accessibilityLabel(Text("Customize \(item.displayLabel)"))
            }
        }
        .jiggle(isActive: isEditing.wrappedValue)
        .accessibilityLabel(Text("\(item.kind.title): \(item.displayLabel)"))
        .contextMenu {
            Button {
                customizing = item
            } label: {
                Label("Customize…", systemImage: "slider.horizontal.3")
            }
            Button(role: .destructive) {
                store.remove(item)
            } label: {
                Label("Remove Tile", systemImage: "minus.circle")
            }
        }
        .draggable(item.id.uuidString) {
            Text(item.displayLabel)
                .font(.caption)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
        .dropDestination(for: String.self) { payload, _ in
            guard let raw = payload.first,
                  let id = UUID(uuidString: raw),
                  let source = store.items.first(where: { $0.id == id })
            else { return false }
            store.move(source, to: item.slot)
            return true
        }
    }

    /// Содержимое плитки без обёртки-кнопки: иконка, метка типа и подпись.
    private func tileBody(_ item: LauncherItem) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: item.resolvedSymbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(LauncherPalette.color(item.tint) ?? Color.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)

                // The kind marker: three kinds share one panel, so the tile
                // says which one it is without relying on the icon alone.
                Image(systemName: kindBadge(item.kind))
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }

            LauncherTileCaption(item: item, store: store, isEditing: isEditing.wrappedValue)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .frame(height: 86)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func addCell(slot: Int) -> some View {
        Button {
            onAdd(slot)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                    .frame(height: 28)
                Text("Add")
                    .font(.caption2)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 86)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(0.10),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Add a shortcut to slot \(slot + 1)"))
        .dropDestination(for: String.self) { payload, _ in
            guard let raw = payload.first,
                  let id = UUID(uuidString: raw),
                  let source = store.items.first(where: { $0.id == id })
            else { return false }
            store.move(source, to: slot)
            return true
        }
    }

    /// A short glyph that tells the kinds apart at a glance.
    private func kindBadge(_ kind: LauncherObjectKind) -> String {
        switch kind {
        case .bot: "circle.fill"
        case .group: "square.fill"
        case .chat: "bubble.fill"
        }
    }

    /// Подпись плитки. В правке — поле ввода прямо на месте: переименование не
    /// спрятано в меню по долгому нажатию и не требует отдельного листа.
    private struct LauncherTileCaption: View {
        let item: LauncherItem
        let store: LauncherStore
        let isEditing: Bool

        @State private var draft = ""
        @FocusState private var focused: Bool

        var body: some View {
            Group {
                if isEditing {
                    TextField("", text: $draft)
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(commit)
                        .onChange(of: focused) { _, nowFocused in
                            if !nowFocused { commit() }
                        }
                        .onAppear { draft = item.displayLabel }
                        .onChange(of: item.displayLabel) { _, newValue in
                            if !focused { draft = newValue }
                        }
                } else {
                    Text(item.displayLabel)
                        .font(.caption2)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
        }

        /// Пустое поле — не имя: возвращаем прежнее, иначе плитка станет безымянной.
        private func commit() {
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                draft = item.displayLabel
                return
            }
            guard trimmed != item.displayLabel else { return }
            store.setLabel(trimmed == item.objectTitle ? "" : trimmed, for: item.id)
        }
    }
}

/// Ловит встряхивание устройства. SwiftUI не доставляет motion-события, поэтому
/// нужен первый респондер UIKit: невидимый контроллер, который перехватывает
/// `motionEnded(.motionShake)` и отдаёт наружу одно событие.
struct ShakeDetector: UIViewControllerRepresentable {
    let onShake: () -> Void

    func makeUIViewController(context: Context) -> ShakeHostController {
        ShakeHostController(onShake: onShake)
    }

    func updateUIViewController(_ controller: ShakeHostController, context: Context) {
        controller.onShake = onShake
    }
}

final class ShakeHostController: UIViewController {
    var onShake: () -> Void

    init(onShake: @escaping () -> Void) {
        self.onShake = onShake
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { onShake() }
        super.motionEnded(motion, with: event)
    }
}

/// Дрожание плитки в режиме правки.
///
/// Раньше поворот шёл от 0 к 1.2° и обратно — плитка «кивала», а не дрожала, и
/// при остановке замирала под углом. Здесь фазы идут от −1° к 1°, симметрично и
/// бесконечно, а при выходе из правки угол возвращается в ноль.
struct JiggleEffect: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .phaseAnimator([false, true], trigger: isActive) { view, phase in
                view
                    .rotationEffect(.degrees(isActive ? (phase ? 1.0 : -1.0) : 0))
                    .scaleEffect(isActive ? 1.0 : 1.0)
            } animation: { _ in
                .easeInOut(duration: 0.14)
            }
    }
}

extension View {
    func jiggle(isActive: Bool) -> some View { modifier(JiggleEffect(isActive: isActive)) }
}
