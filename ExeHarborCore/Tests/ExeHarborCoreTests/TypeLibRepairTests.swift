import Foundation
import Testing
@testable import ExeHarborCore

@Suite("Type libraries")
struct TypeLibRepairTests {
    @Test func findsTypeLibrariesRegisteredByNumber() {
        let reg = #"""
        [Software\\Classes\\Typelib\\{944DE083-8FB8-45CF-BCB7-C477ACB2F897}\\1.0\\0\\win64] 1795873055
        #time=1dd7f3da08db260
        @="C:\\windows\\system32\\uiautomationcore.dll\\2"

        [Software\\Classes\\Typelib\\{00020430-0000-0000-C000-000000000046}\\2.0\\0\\win32] 1795873055
        @="C:\\windows\\system32\\stdole2.tlb"

        [Software\\Classes\\Typelib\\{3F4DACA7-160D-11D2-A8E9-00104B365C9F}\\5.5\\0\\win32] 1795873055
        @="C:\\windows\\system32\\vbscript.dll\\3"

        [Software\\Classes\\CLSID\\{x}\\InprocServer32] 1
        @="C:\\windows\\system32\\other.dll\\2"
        """#
        #expect(TypeLibRepair.registrations(in: reg) == [
            .init(key: #"Software\Classes\Typelib\{944DE083-8FB8-45CF-BCB7-C477ACB2F897}\1.0\0\win64"#, dll: "uiautomationcore", index: 2),
            .init(key: #"Software\Classes\Typelib\{3F4DACA7-160D-11D2-A8E9-00104B365C9F}\5.5\0\win32"#, dll: "vbscript", index: 3),
        ])
    }

    @Test func swapsOnlyTheTwoLibraries() {
        #expect(TypeLibRepair.position(of: 1, swap: 2) == 2)
        #expect(TypeLibRepair.position(of: 2, swap: 2) == 1)
        #expect(TypeLibRepair.position(of: 3, swap: 2) == 3)
        #expect(TypeLibRepair.position(of: 2, swap: nil) == 2)
    }

    @Test func readsTheTypeLibrariesOfTheEnginesDLL() throws {
        let dll = StorageLayout.standard.engines
            .appendingPathComponent("\(EngineDescriptor.current.folderName)/lib/wine/aarch64-windows/uiautomationcore.dll")
        guard let data = try? Data(contentsOf: dll) else { return }  // no engine on this Mac
        let libraries = try #require(TypeLibRepair.typeLibraries(in: data))
        #expect(Set(libraries.keys) == [1, 2, 3])
        #expect(libraries.values.allSatisfy { $0.data.prefix(4) == Data("MSFT".utf8) })
        #expect(TypeLibRepair.typeLibraries(in: Data("not a PE".utf8)) == nil)
    }

    /// Another engine replaces the DLLs the repair changed, so the repair counts only for the files it was made on.
    @Test func countsOnlyForTheEngineFilesItWasMadeOn() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: prefix) }
        let stamp = prefix.appendingPathComponent(".update-timestamp"), marker = prefix.appendingPathComponent(TypeLibRepair.marker)
        try "1794897899\n".write(to: stamp, atomically: true, encoding: .utf8)
        #expect(!TypeLibRepair.isApplied(in: prefix))
        try Data().write(to: marker)                       // as written before the engine could change
        #expect(!TypeLibRepair.isApplied(in: prefix))
        try "1794897899".write(to: marker, atomically: true, encoding: .utf8)
        #expect(TypeLibRepair.isApplied(in: prefix))
        try "1796501116\n".write(to: stamp, atomically: true, encoding: .utf8)
        #expect(!TypeLibRepair.isApplied(in: prefix))
    }
}
