import SwiftUI

/// Parts of ExeHarbor that are not there until they are added on the
/// Extensions page. They come inside the app, signed and updated with it:
/// code downloaded on its own could not be notarized without a Developer ID.
enum AppExtension: String, CaseIterable, Identifiable {
    case performanceOverlay, modManager

    var id: String { rawValue }

    /// The UserDefaults key of whether it is added; also `@AppStorage`'s.
    var key: String { "extension.\(rawValue)" }

    var isAdded: Bool { UserDefaults.standard.bool(forKey: key) }

    var title: LocalizedStringKey {
        switch self {
        case .performanceOverlay: "Performance Overlay"
        case .modManager: "Mod Manager"
        }
    }

    var systemImage: String {
        switch self {
        case .performanceOverlay: "gauge.with.dots.needle.bottom.50percent"
        case .modManager: "puzzlepiece.extension"
        }
    }

    var summary: LocalizedStringKey {
        switch self {
        case .performanceOverlay:
            "While a game is in front, one bar in a corner of it shows the frame rate, the processor, the graphics, the memory, the chip's temperature and the fans. Where it sits and how it looks is set below, with a preview."
        case .modManager:
            "Puts mods into a game's folder and takes them out again, so the game is as it was before. It knows files a game reads by itself, and mod loaders such as BepInEx, MelonLoader, UE4SS and the ASI loader."
        }
    }

    var details: LocalizedStringKey {
        switch self {
        case .performanceOverlay:
            "Turn it on in a game's page, or in Steam's page for every Steam game. The frame rate of each run is kept on the game's page. Everything is read on this Mac, without administrator rights, and sent nowhere. ExeHarbor has to be open; in the menu bar is enough."
        case .modManager:
            "Add mods on a game's page, as zip, 7z or rar. ExeHarbor writes only their files into the game's folder and sets aside each file they replace. A mod is code from somebody else and runs with everything the game may do: add only ones you trust, and none in a game with anti-cheat. Mods that replace the graphics, come with an installer of their own or need a set order are not supported."
        }
    }

    /// Starts or stops what it does, after it was added or removed and when ExeHarbor opens.
    @MainActor func apply() {
        switch self {
        case .performanceOverlay: PerformanceOverlay.shared.setRunning(isAdded)
        case .modManager: break
        }
    }
}
