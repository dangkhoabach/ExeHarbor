import ExeHarborCore
import Observation

/// Sidebar selection, shared between `ContentView` and whatever opens a page
/// from outside the window: the menu items (Settings…) and the menu bar panel.
@MainActor
@Observable
final class AppNavigationState {
    static let shared = AppNavigationState()

    /// Nil until the window first opens, which then picks the main display.
    /// Choosing a page, also the one shown, leaves the page of a program: SwiftUI
    /// closes it by itself only for a `List` sidebar.
    var sidebarSelection: SidebarSection? { didSet { programPath = [] } }

    /// The program whose page is open on top of the library.
    var programPath: [ProgramRecord.ID] = []

    private init() {}
}
