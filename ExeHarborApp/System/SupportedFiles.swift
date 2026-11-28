import UniformTypeIdentifiers

/// The files ExeHarbor opens: Windows programs, installer packages,
/// shortcuts and batch files (declared in Info.plist).
enum SupportedFiles {
    static let extensions = ["exe", "msi", "lnk", "bat"]

    static var types: [UTType] {
        extensions.compactMap { UTType(filenameExtension: $0) }
    }

    static func accepts(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }
}
