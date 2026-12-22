import SwiftUI

/// The sidebar: the library with its counts, the tools, and Settings pinned below a line, in the
/// same place however long the list grows. Up and Down move through the pages.
struct Sidebar: View {
    @Bindable private var navigation = AppNavigationState.shared
    private var library = Library.shared
    @FocusState private var isFocused: Bool

    private var selection: SidebarSection { navigation.sidebarSelection ?? .programs }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    header("Library")
                    ForEach(SidebarSection.library, id: \.self, content: row)
                    header("Tools").padding(.top, 10)
                    ForEach(SidebarSection.tools, id: \.self, content: row)
                }
                .padding(10)
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(Palette.cardLine).frame(height: 1).padding(.horizontal, 10)
            row(.settings).padding(10)
        }
        .background(Palette.sidebar)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onAppear { isFocused = true }
        .onChange(of: navigation.sidebarSelection) { _, _ in isFocused = true }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let all = SidebarSection.library + SidebarSection.tools + [.settings]
        guard let index = all.firstIndex(of: selection), all.indices.contains(index + step) else { return .ignored }
        navigation.sidebarSelection = all[index + step]
        return .handled
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.mutedText)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ section: SidebarSection) -> some View {
        SidebarRow(section: section, isSelected: section == selection, count: count(of: section)) {
            navigation.sidebarSelection = section
        }
    }

    private func count(of section: SidebarSection) -> Int {
        switch section {
        case .programs: library.programs.count
        case .running: library.running.count
        default: 0
        }
    }
}

private struct SidebarRow: View {
    let section: SidebarSection
    let isSelected: Bool
    let count: Int
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.systemImage).font(.system(size: 14))
                    .foregroundStyle(isSelected ? Palette.accentText : Palette.mutedText)
                    .frame(width: 18)
                Text(section.title).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Palette.text : Palette.secondaryText).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    Text(count, format: .number).font(.system(size: 12, weight: section == .running ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(section == .running ? Palette.accentText : Palette.mutedText)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(isSelected ? Palette.accentSelection : isHovered ? Palette.field : .clear, in: .rect(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
