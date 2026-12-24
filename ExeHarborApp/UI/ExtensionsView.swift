import ExeHarborCore
import SwiftUI

/// What can be added to ExeHarbor; nothing is added at first.
struct ExtensionsView: View {
    var body: some View {
        Form {
            ForEach(AppExtension.allCases) { ExtensionSection(item: $0) }
            Section {
                Text("Extensions come with ExeHarbor and its updates, and stay off until you add them.")
                    .font(.caption).foregroundStyle(Palette.mutedText)
            }
        }
        .pageForm()
        .navigationTitle(Text(verbatim: String(localized: "Extensions", bundle: AppLocale.bundle)))
    }
}

private struct ExtensionSection: View {
    let item: AppExtension
    @AppStorage private var added: Bool
    /// The games with mods in them, which have to go before the Mod Manager does.
    @State private var modded: [ProgramRecord] = []

    init(item: AppExtension) {
        self.item = item
        _added = AppStorage(wrappedValue: false, item.key)
    }

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 26))
                    .foregroundStyle(Palette.accentText)
                    .frame(width: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.headline)
                    Text(item.summary)
                    Text(item.details).font(.caption).foregroundStyle(Palette.mutedText)
                }
                Spacer()
                Button(added ? "Remove" : "Add") {
                    if added, item == .modManager { modded = ModKeeper.shared.deployed(of: Library.shared.programs) }
                    if modded.isEmpty { toggle() }
                }
            }
            .confirmationDialog(Text("Take the mods out of your games?"), isPresented: Binding(get: { !modded.isEmpty }, set: { if !$0 { modded = [] } })) {
                Button("Take Them Out and Remove") { takeOutAndRemove(modded) }
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text("There are mods in \(modded.map(\.name).formatted(.list(type: .and).locale(AppLocale.selected.locale))). The mods stay in ExeHarbor, turned off, for when you add the Mod Manager again.")
            }
            .padding(.vertical, 4)
        }
        if added, item == .performanceOverlay {
            OverlaySettings()
        }
    }

    private func toggle() {
        added.toggle()
        item.apply()
        Library.shared.refreshShortcuts()   // the HUD comes and goes with it
    }

    private func takeOutAndRemove(_ games: [ProgramRecord]) {
        do {
            for game in games { try ModKeeper.shared.takeAllOut(of: game) }
            toggle()
        } catch {
            Library.shared.errorMessage = ErrorText.describe(error)
        }
    }
}

/// Where the overlay sits and how it looks, with a preview.
private struct OverlaySettings: View {
    @AppStorage(AppSettings.overlayPositionKey) private var position = OverlayPosition.topLeft.rawValue
    @AppStorage(AppSettings.overlayIsRowKey) private var isRow = true
    @AppStorage(AppSettings.overlayOpacityKey) private var opacity = 0.5

    var body: some View {
        Section {
            LabeledContent("Position") {
                Picker("Position", selection: $position) {
                    Text("Top left").tag(OverlayPosition.topLeft.rawValue)
                    Text("Top right").tag(OverlayPosition.topRight.rawValue)
                    Text("Bottom left").tag(OverlayPosition.bottomLeft.rawValue)
                    Text("Bottom right").tag(OverlayPosition.bottomRight.rawValue)
                }
                .rowMenu()
            }
            LabeledContent("Panel") {
                Picker("Panel", selection: $isRow) {
                    Text("One row").tag(true)
                    Text("A column").tag(false)
                }
                .pickerStyle(.segmented).tint(Palette.segment).labelsHidden().fixedSize()
            }
            LabeledContent("Opacity") {
                HStack {
                    Slider(value: $opacity, in: 0.2...1).tint(Palette.accent).frame(width: 260)
                    Text(opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(Palette.mutedText).frame(width: 44, alignment: .trailing)
                }
            }
            OverlayPreview(position: OverlayPosition(rawValue: position) ?? .topLeft, isRow: isRow, opacity: opacity)
            Text("The preview has this Mac's numbers and the screen's refresh rate. In a game the frame rate is the game's own, read while it runs; a game gets the overlay the next time it starts (for Steam games, quit Steam and start it again).")
                .font(.caption).foregroundStyle(Palette.mutedText)
        } header: {
            Text("Look")
        }
    }
}

/// The overlay as it will look, on a stand-in for a game.
private struct OverlayPreview: View {
    let position: OverlayPosition
    let isRow: Bool
    let opacity: Double
    @State private var model = OverlayModel()
    @State private var scale: CGFloat = 1

    var body: some View {
        LinearGradient(colors: [Color(red: 0.42, green: 0.62, blue: 0.82), Color(red: 0.85, green: 0.72, blue: 0.55),
                                Color(red: 0.25, green: 0.32, blue: 0.22)],
                       startPoint: .top, endPoint: .bottom)
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: 640)
            // Smaller in a small window, as the scene is: whole numbers at any width.
            .onGeometryChange(for: CGFloat.self) { $0.size.width / 640 } action: { scale = $0 }
            .overlay(alignment: position.alignment) {
                OverlayView(model: model).fixedSize().padding(12).scaleEffect(scale, anchor: position.anchor)
            }
            .clipShape(.rect(cornerRadius: 10))
            .accessibilityHidden(true)
            .onChange(of: isRow, initial: true) { model.isRow = isRow }
            .onChange(of: opacity, initial: true) { model.opacity = opacity }
            .task {
                let sensors = SystemSensors()
                model.fps = Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
                while !Task.isCancelled {
                    model.sample = sensors.sample()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }
}
