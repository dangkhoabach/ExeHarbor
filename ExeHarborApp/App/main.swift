import AppKit

// As the host of its unit tests the app opens no window and starts nothing: the library, the
// shortcuts and Steam's games on this Mac are the user's, and the tests need only the app's bundle.
let environment = ProcessInfo.processInfo.environment
if ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"].contains(where: { environment[$0] != nil }) {
    NSApplication.shared.run()
} else {
    ExeHarborApp.main()
}
