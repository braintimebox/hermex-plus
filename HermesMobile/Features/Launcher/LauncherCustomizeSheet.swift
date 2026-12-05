import SwiftUI

/// Акценты плитки.
///
/// Цвет хранится **именем**, а не `Color`: тот же выбор читает виджет из App Group,
/// и он не может разделить с приложением SwiftUI-тип. Пустая строка — «по умолчанию».
enum LauncherPalette {
    struct Entry: Identifiable, Hashable {
        let name: String
        let title: String
        let color: Color

        var id: String { name }
    }

    static let entries: [Entry] = [
        .init(name: "blue", title: "Blue", color: .blue),
        .init(name: "indigo", title: "Indigo", color: .indigo),
        .init(name: "purple", title: "Purple", color: .purple),
        .init(name: "pink", title: "Pink", color: .pink),
        .init(name: "red", title: "Red", color: .red),
        .init(name: "orange", title: "Orange", color: .orange),
        .init(name: "yellow", title: "Yellow", color: .yellow),
        .init(name: "green", title: "Green", color: .green),
        .init(name: "mint", title: "Mint", color: .mint),
        .init(name: "teal", title: "Teal", color: .teal),
        .init(name: "cyan", title: "Cyan", color: .cyan),
        .init(name: "gray", title: "Gray", color: .gray),
    ]

    static func color(_ name: String?) -> Color? {
        guard let name, !name.isEmpty else { return nil }
        return entries.first { $0.name == name }?.color
    }
}

/// Символы, из которых владелец выбирает иконку плитки.
///
/// Набор курируемый, а не «все SF Symbols»: системный список — это сотни строк,
/// то есть ровно тот длинный список, из-за которого выбор иконки обычно бросают.
/// Неизвестный символ SwiftUI просто не рисует — катастрофы нет.
enum LauncherSymbols {
    static let groups: [(title: String, symbols: [String])] = [
        ("Chats", [
            "bubble.left.fill", "bubble.left.and.bubble.right.fill", "text.bubble.fill",
            "envelope.fill", "paperplane.fill", "message.fill",
        ]),
        ("People", [
            "person.fill", "person.2.fill", "person.3.fill", "person.crop.circle.fill",
            "figure.wave", "hands.sparkles.fill",
        ]),
        ("Work", [
            "checklist", "checkmark.circle.fill", "square.grid.2x2.fill", "rectangle.split.3x1.fill",
            "chart.bar.fill", "folder.fill", "tray.fill", "doc.text.fill",
        ]),
        ("Agent", [
            "cpu", "brain", "sparkles", "bolt.fill", "wand.and.stars", "terminal",
            "hammer.fill", "puzzlepiece.extension.fill", "gearshape.fill", "slider.horizontal.3",
        ]),
        ("Marks", [
            "star.fill", "heart.fill", "flag.fill", "bookmark.fill", "tag.fill", "pin.fill",
            "bell.fill", "flame.fill", "leaf.fill", "lightbulb.fill",
        ]),
    ]

    static let all: [String] = groups.flatMap(\.symbols)
}

/// Одна плитка: имя, иконка, цвет. Всё необязательное — «Restore defaults» возвращает
/// вид, который плитка имела сразу после добавления.
struct LauncherCustomizeSheet: View {
    let item: LauncherItem
    @Bindable var store: LauncherStore
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var symbol: String
    @State private var tint: String
    @State private var query = ""

    init(item: LauncherItem, store: LauncherStore) {
        self.item = item
        self.store = store
        _name = State(initialValue: item.displayLabel)
        _symbol = State(initialValue: item.resolvedSymbol)
        _tint = State(initialValue: item.tint ?? "")
    }

    private var filteredGroups: [(title: String, symbols: [String])] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return LauncherSymbols.groups }
        return LauncherSymbols.groups.compactMap { group in
            let hits = group.symbols.filter { $0.contains(needle) }
            return hits.isEmpty ? nil : (group.title, hits)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: symbol)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(LauncherPalette.color(tint) ?? Color.primary)
                            .frame(width: 44, height: 44)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        TextField(item.objectTitle, text: $name)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Name")
                } footer: {
                    Text("Only the caption on this tile. It does not rename “\(item.objectTitle)”.")
                }

                Section("Colour") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                        swatch(name: "", color: Color.primary.opacity(0.25), label: "Default")
                        ForEach(LauncherPalette.entries) { entry in
                            swatch(name: entry.name, color: entry.color, label: entry.title)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Icon") {
                    ForEach(filteredGroups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                                ForEach(group.symbols, id: \.self) { candidate in
                                    symbolButton(candidate)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    Button("Restore defaults") {
                        name = item.objectTitle
                        symbol = item.kind.systemImage
                        tint = ""
                    }
                    Button("Remove tile", role: .destructive) {
                        store.remove(item)
                        dismiss()
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an icon")
            .navigationTitle("Tile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
        }
    }

    private func swatch(name: String, color: Color, label: String) -> some View {
        Button {
            tint = name
        } label: {
            Circle()
                .fill(color)
                .frame(width: 28, height: 28)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                .overlay {
                    if tint == name {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(radius: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func symbolButton(_ candidate: String) -> some View {
        Button {
            symbol = candidate
        } label: {
            Image(systemName: candidate)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 40, height: 40)
                .background(
                    symbol == candidate ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(symbol == candidate ? Color.accentColor : Color.clear, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(candidate))
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmedName == item.objectTitle ? "" : trimmedName
        let glyph = symbol == item.kind.systemImage ? nil : symbol
        store.setAppearance(label: label, symbol: glyph, tint: tint.isEmpty ? nil : tint, for: item.id)
        dismiss()
    }
}
