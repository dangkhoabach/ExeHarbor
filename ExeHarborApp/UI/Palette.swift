import SwiftUI

/// The app's colours, from its icon: lime on a green-tinted black, or on a warm white.
/// Text on `card` and `background` has a contrast of at least 4.5:1 in both.
enum Palette {
    static let background = color(light: 0xFAFBF8, dark: 0x141712)
    static let sidebar = color(light: 0xF1F4EE, dark: 0x1B1F17)
    static let card = color(light: 0xFFFFFF, dark: 0x20241C)
    static let cardLine = color(light: 0xE3E8DE, dark: 0x30352C)
    /// Of a drop area and a text field.
    static let line = color(light: 0xCBD4C4, dark: 0x42493C)
    /// A field, a tag or a choice on a card.
    static let field = color(light: 0xEFF3EC, dark: 0x2B3027)
    static let bar = color(light: 0xDDE4D8, dark: 0x383E32)

    static let text = color(light: 0x1C2216, dark: 0xF3F4F6)
    static let secondaryText = color(light: 0x444D3D, dark: 0xCCD0C8)
    static let mutedText = color(light: 0x636C5A, dark: 0xA3AB9C)
    static let danger = color(light: 0xC52A2A, dark: 0xFF7B7B)
    static let warning = color(light: 0x9A5B00, dark: 0xFFB454)

    /// Fills; what is written on them is `onAccent`.
    static let accent = color(light: 0xA3E635, dark: 0xBEF264)
    static let onAccent = color(light: 0x172204, dark: 0x172204)
    /// Text, icons and lines in the accent's colour, which in light is a dark green.
    static let accentText = color(light: 0x41660A, dark: 0xBEF264)
    /// The second of two runs in a chart, told from `accentText` with any colour vision.
    static let comparison = color(light: 0x7C3AED, dark: 0xA78BFA)
    static let accentSoft = color(light: 0xBEF264, dark: 0xBEF264, alpha: (0.2, 0.14))
    /// The chosen part of a segmented control, on which the system writes white in dark and dark text in light.
    static let segment = color(light: 0xD7F0AE, dark: 0x55692F)
    static let accentSelection = color(light: 0xBEF264, dark: 0xBEF264, alpha: (0.35, 0.16))

    private static func color(light: UInt32, dark: UInt32, alpha: (light: CGFloat, dark: CGFloat) = (1, 1)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? alpha.dark : alpha.light)
        })
    }
}

extension View {
    /// A panel of a page: the card colour, a hairline and rounded corners.
    func card(radius: CGFloat = 16) -> some View {
        background(Palette.card, in: .rect(cornerRadius: radius))
            .clipShape(.rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Palette.cardLine) }
    }

    /// The colour behind a scrolling page, and over what has scrolled under the title bar: that bar is
    /// transparent, so the page would run through the title.
    func pageBackground() -> some View {
        overlay(alignment: .top) { Color.clear.frame(height: 0).background(Palette.background, ignoresSafeAreaEdges: .top) }
            .background(Palette.background)
    }

    /// A page made of sections, in the app's colours.
    func pageForm() -> some View { formStyle(CardForm()) }

    /// Every other button. A glass button takes the tint around it and turns into a filled one.
    func secondaryButton() -> some View {
        buttonStyle(.glass).buttonBorderShape(.capsule).tint(nil as Color?)
    }

    /// A pop-up menu in a row: the row names it. A text colour set on it, or on anything around it, darkens its fill.
    func rowMenu() -> some View {
        labelsHidden().fixedSize().buttonStyle(.automatic).buttonBorderShape(.capsule)
    }

    /// The page's one main button.
    func primaryButton() -> some View {
        modifier(PrimaryButton())
    }
}

/// A form's sections as the app's own cards, as wide as the other pages: the system's grouped
/// form keeps its grey cards whatever row background it is given, and its own narrower width.
private struct CardForm: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(sections: configuration.content) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        if !section.header.isEmpty {
                            section.header.font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                                .accessibilityAddTraits(.isHeader)
                        }
                        VStack(spacing: 0) {
                            ForEach(section.content) { row in
                                row.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                                if row.id != section.content.last?.id { Rectangle().fill(Palette.cardLine).frame(height: 1) }
                            }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 3)
                        .card()
                    }
                }
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
        }
        .labeledContentStyle(CardRow())
        .toggleStyle(CardRowSwitch())
        .secondaryButton()
        .pageBackground()
    }
}

/// The label at the start of the line, its value or control at the end.
private struct CardRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label.foregroundStyle(Palette.text)
            Spacer(minLength: 0)
            configuration.content.multilineTextAlignment(.trailing)
        }
    }
}

private struct CardRowSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.foregroundStyle(Palette.text).accessibilityHidden(true)   // the switch says it
            Spacer(minLength: 0)
            Toggle(configuration).labelsHidden().toggleStyle(AccentSwitch())
        }
    }
}

/// Lime with dark text. Disabled, or in a window behind others, the system takes the lime away, and the text goes with it.
private struct PrimaryButton: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content.buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Palette.accent)
            .foregroundStyle(isEnabled && appearsActive ? Palette.onAccent : Palette.secondaryText)
    }
}

/// A switch in the accent. The colour is given to switches alone: menus and plain buttons would
/// write in it too, which cannot be read on a light page.
struct AccentSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(Palette.accent)
    }
}

/// A short fact beside a name: "x64", "118 fps".
struct Tag: View {
    let text: Text
    var isAccent = false

    init(_ text: Text, isAccent: Bool = false) {
        self.text = text
        self.isAccent = isAccent
    }

    var body: some View {
        text.font(.system(size: 11.5, weight: .semibold)).monospacedDigit().lineLimit(1)
            .foregroundStyle(isAccent ? Palette.accentText : Palette.secondaryText)
            .padding(.horizontal, 8).frame(height: 21)
            .background(isAccent ? Palette.accentSoft : Palette.field, in: .rect(cornerRadius: 7))
            .fixedSize()
    }
}
