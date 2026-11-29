import Foundation
import Testing
@testable import ExeHarborCore

@Suite struct FrameworkDirectoryTests {
    @Test func theFourZeroAssembliesOfTheGACGoInTheRuntimeDirectory() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("fd-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: prefix) }
        let mono = FrameworkDirectory.mono(in: prefix)
        func put(_ path: String, _ text: String) throws {
            let url = mono.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try put("4.5/mscorlib.dll", "own")
        try put("gac/System/4.0.0.0__b77a5c561934e089/System.dll", "system")
        try put("gac/System.Windows.Forms/4.0.0.0__b77a5c561934e089/System.Windows.Forms.dll", "forms")
        try put("gac/Microsoft.Build/12.0.0.0__b03f5f7f11d50a3a/Microsoft.Build.dll", "12")
        try put("gac/Microsoft.Build/4.0.0.0__b03f5f7f11d50a3a/Microsoft.Build.dll", "4")
        try put("gac/Microsoft.DirectX/1.0.2902.0__31bf3856ad364e35/Microsoft.DirectX.dll", "mdx")
        try put("gac/mscorlib/4.0.0.0__b77a5c561934e089/mscorlib.dll", "gac")
        #expect(!FrameworkDirectory.isFilled(in: prefix))

        try FrameworkDirectory.fill(prefix)

        let runtime = mono.appendingPathComponent("4.5")
        func text(_ file: String) -> String? { (try? Data(contentsOf: runtime.appendingPathComponent(file))).map { String(decoding: $0, as: UTF8.self) } }
        #expect(FrameworkDirectory.isFilled(in: prefix))
        #expect(text("System.Windows.Forms.dll") == "forms")
        #expect(text("Microsoft.Build.dll") == "4")
        #expect(text("Microsoft.DirectX.dll") == nil)   // in Windows' GAC only
        #expect(text("mscorlib.dll") == "own")          // never replaced
        try FrameworkDirectory.fill(prefix)              // a second time is harmless
    }

    @Test func nothingHappensWithoutMono() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("fd-\(UUID().uuidString)")
        try FrameworkDirectory.fill(prefix)
        #expect(!FrameworkDirectory.isFilled(in: prefix))
    }
}
