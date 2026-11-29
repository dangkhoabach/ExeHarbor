import SwiftUI

/// Parts of ExeHarbor that are not there until they are added on the
/// Extensions page. They come inside the app, signed and updated with it:
/// code downloaded on its own could not be notarized without a Developer ID.
enum AppExtension: String, CaseIterable, Identifiable {
    case performanceOverlay

    var id: String { rawValue }

    /// The UserDefaults key of whether it is added; also `@AppStorage`'s.
    var key: String { "extension.\(rawValue)" }

    var isAdded: Bool { UserDefaults.standard.bool(forKey: key) }

    var title: LocalizedStringKey {
        switch self {
        case .performanceOverlay: "Performance Overlay"
        }
    }

    var systemImage: String {
        switch self {
        case .performanceOverlay: "gauge.with.dots.needle.bottom.50percent"
        }
    }

    var summary: LocalizedStringKey {
        switch self {
        case .performanceOverlay:
            "While a game is in front, one bar in a corner of it shows the frame rate, the processor, the graphics, the memory, the chip's temperature and the fans. Where it sits and how it looks is set below, with a preview."
        }
    }

    var details: LocalizedStringKey {
        switch self {
        case .performanceOverlay:
            "Turn it on in a game's page, or in Steam's page for every Steam game. Everything is read on this Mac, without administrator rights, and sent nowhere. ExeHarbor has to be open; in the menu bar is enough."
        }
    }

    /// Starts or stops what it does, after it was added or removed and when ExeHarbor opens.
    @MainActor func apply() {
        switch self {
        case .performanceOverlay: PerformanceOverlay.shared.setRunning(isAdded)
        }
    }
}
