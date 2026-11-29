import SwiftUI

/// The sidebar: the library, the tools, and Settings pinned at the bottom.
enum SidebarSection: Hashable {
    case programs, running, environments, performance, extensions, engine, settings

    static let library: [SidebarSection] = [.programs, .running]
    static let tools: [SidebarSection] = [.environments, .performance, .extensions, .engine]

    var title: LocalizedStringKey {
        switch self {
        case .programs: "Programs"
        case .running: "Running"
        case .environments: "Environments"
        case .performance: "Performance"
        case .extensions: "Extensions"
        case .engine: "Engine"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .programs: "square.grid.2x2"
        case .running: "play.circle"
        case .environments: "shippingbox"
        case .performance: "gauge.with.dots.needle.67percent"
        case .extensions: "puzzlepiece.extension"
        case .engine: "cpu"
        case .settings: "gearshape"
        }
    }
}
