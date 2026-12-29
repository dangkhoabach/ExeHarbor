import Foundation
import Testing
@testable import ExeHarborCore

@Suite("Wine's registry files")
struct WineRegistryFileTests {
    private static let head = "WINE REGISTRY Version 2\n;; All keys relative to REGISTRY\\\\Machine\n\n#arch=win64\n\n"

    /// Two prefixes with these files, the old one with a profile named `crossover`.
    private func prefixes(user: String, machine: String = "", templateUser: String = "", templateMachine: String = "") throws -> (old: URL, new: URL) {
        let root = try SteamTests.temporaryFolder()
        for (name, user, machine) in [("old", user, machine), ("new", templateUser, templateMachine)] {
            try SteamTests.file(root.appendingPathComponent("\(name)/user.reg"), Self.head + user)
            try SteamTests.file(root.appendingPathComponent("\(name)/system.reg"), Self.head + machine)
        }
        return (root.appendingPathComponent("old"), root.appendingPathComponent("new"))
    }

    private func export(_ old: URL, _ new: URL) throws -> (text: [String], count: WineRegistryFile.Count) {
        var data = Data()
        let count = try WineRegistryFile.export(old, leavingOut: new, moving: MovedPaths(from: old, to: new, profile: ("crossover", "example"))) { data += $0 }
        #expect(data.starts(with: [0xFF, 0xFE]))
        let text = String(decoding: WineRegistryFile.units(Array(data.dropFirst(2))), as: UTF16.self)
        return (text.components(separatedBy: "\r\n"), count)
    }

    @Test func writesEveryKindOfValueAsRegeditReadsIt() throws {
        let (old, new) = try prefixes(user: #"""
        [Software\\Example Vendor\\App \[1\]\\Ti\x1ebfng Vi\x1ec7t] 1798511915
        #time=1dd973db3d65be8
        #class="Example"
        @="m\x1eb7c \x111\x1ecbnh"
        "a \"b\" \\ c"="one\\two \"three\""
        "lines"="one\r\ntwo\tthree"
        "bell"="\a\b\e\f\v\1\x7f"
        "emoji"="\xd83d\xde00 z"
        "half"="\xd83dz"
        "empty"=""
        "expand"=str(2):"%APPDATA%\\\xe91f"
        "multi"=str(7):"a\0\x111\0b\0"
        "number"=dword:ff00a001
        "wide"=hex(b):00,01,02,03,04,05,06,07
        "binary"=hex:00,01,02,03,04,05,06,07,08,09,0a,0b,0c,0d,0e,0f,10,11,12,13,14,15,\
          16,17,18,19,1a,1b,\
          fe,ff
        "nothing"=hex:
        "none"=hex(0):
        "open"=hex(1):61,00

        """#)
        defer { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        let (lines, count) = try export(old, new)
        #expect(lines == [
            "Windows Registry Editor Version 5.00", "",
            #"[HKEY_CURRENT_USER\Software\Example Vendor\App [1]\Tiếng Việt]"#,
            #"@="mặc định""#,
            #""a \"b\" \\ c"="one\\two \"three\"""#,
            #""lines"=hex(1):6f,00,6e,00,65,00,0d,00,0a,00,74,00,77,00,6f,00,09,00,74,00,68,00,72,00,65,00,65,00,00,00"#,
            #""bell"=hex(1):07,00,08,00,1b,00,0c,00,0b,00,01,00,7f,00,00,00"#,
            #""emoji"="😀 z""#,
            // Half a surrogate pair, which only this String shows as a mark.
            #""half"="\#u{FFFD}z""#,
            #""empty"="""#,
            #""expand"=hex(2):25,00,41,00,50,00,50,00,44,00,41,00,54,00,41,00,25,00,5c,00,1f,e9,00,00"#,
            #""multi"=hex(7):61,00,00,00,11,01,00,00,62,00,00,00,00,00"#,
            #""number"=dword:ff00a001"#,
            #""wide"=hex(b):00,01,02,03,04,05,06,07"#,
            #""binary"=hex:00,01,02,03,04,05,06,07,08,09,0a,0b,0c,0d,0e,0f,10,11,12,13,14,15,16,17,18,19,1a,1b,fe,ff"#,
            #""nothing"=hex:"#, #""none"=hex(0):"#, #""open"=hex(1):61,00"#, "", "",
        ])
        #expect(count == .init(keys: 1, values: 15))
    }

    @Test func takesTheKeysOfProgramsAndNotWindowsOwn() throws {
        let (old, new) = try prefixes(user: #"""
        [Control Panel\\Desktop] 1
        "a"="no"
        [Software\\Classes\\.example] 1
        "a"="no"
        [Software\\Example Vendor] 1
        [Software\\Example Vendor\\App] 1
        "a"="yes"
        [Software\\Microsoft\\Windows\\CurrentVersion\\Run] 1
        "a"="no"
        [Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Northwind] 1
        "a"="yes"
        [Software\\Wine\\DllOverrides] 1
        "d3d11"="native"

        """#, machine: #"""
        [Software] 1
        [Software\\Clients\\Mail] 1
        "a"="the environment has its own"
        [Software\\Example Vendor\\Second name] 1
        #time=1
        #link
        "SymbolicLinkValue"=hex(6):5c,00
        [Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall] 1
        [Software\\Policies\\Example] 1
        "a"="no"
        [Software\\Wow6432Node] 1
        [Software\\Wow6432Node\\Example Vendor] 1
        "a"="yes"
        [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{0A}] 1
        "a"="yes"
        [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{0B}] 1
        "a"="the environment has its own"
        [System\\CurrentControlSet\\Services\\example] 1
        "a"="no"

        """#, templateMachine: #"""
        [Software\\CLIENTS] 1
        [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{0b}] 1

        """#)
        defer { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        let (lines, count) = try export(old, new)
        #expect(lines.filter { $0.hasPrefix("[") } == [
            #"[HKEY_CURRENT_USER\Software\Example Vendor]"#, #"[HKEY_CURRENT_USER\Software\Example Vendor\App]"#,
            #"[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Uninstall\Northwind]"#,
            #"[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Example Vendor]"#,
            #"[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{0A}]"#,
        ])
        #expect(lines.filter { $0.contains("=") }.allSatisfy { $0 == #""a"="yes""# })
        #expect(count == .init(keys: 5, values: 4))
        #expect(try WineRegistryFile(.user, of: old).string("D3D11", in: #"software\wine\dlloverrides"#) == "native")
        #expect(try WineRegistryFile(.user, of: old).string("d3d9", in: #"Software\Wine\DllOverrides"#) == nil)
    }

    @Test func pathsNameTheNewEnvironment() throws {
        let old = URL(fileURLWithPath: "/Users/example/Bottles/Games"), new = URL(fileURLWithPath: "/Users/example/New")
        let paths = MovedPaths(from: old, to: new, profile: ("crossover", "example"))
        func moved(_ text: String) -> String { String(decoding: paths.move(Array(text.utf16)), as: UTF16.self) }
        #expect(moved(#"C:\Users\Crossover\AppData\Roaming\App"#) == #"C:\users\example\AppData\Roaming\App"#)
        #expect(moved("\"C:/users/crossover/a b\" -x") == "\"C:/users/example/a b\" -x")
        #expect(moved(#"C:\users\crossover"#) == #"C:\users\example"#)
        #expect(moved("C:\\users\\crossover\0C:\\users\\crossover\\b\0\0") == "C:\\users\\example\0C:\\users\\example\\b\0\0")
        #expect(moved(#"Z:\Users\example\Bottles\Games\drive_c\Games"#) == #"Z:\Users\example\New\drive_c\Games"#)
        #expect(moved("/Users/example/Bottles/Games/drive_c/users/crossover/x") == "/Users/example/New/drive_c/users/example/x")
        for kept in [#"C:\users\crossover2\x"#, #"C:\Program Files\crossover"#, "/Users/example/Bottles/Games 2/x", "crossover", ""] { #expect(moved(kept) == kept) }

        let path = Array(#"C:\users\crossover\x"#.utf16)
        #expect(paths.isNamed(in: [1, 2] + WineRegistryFile.bytes(path)))
        #expect(paths.isNamed(in: [1] + WineRegistryFile.bytes(path)))
        #expect(paths.isNamed(in: path.map { UInt8($0) }))
        #expect(!paths.isNamed(in: Array(repeating: 7, count: 400)))
    }

    @Test func countsValuesThatNameOldFolders() throws {
        let (old, new) = try prefixes(user: #"""
        [Software\\Example Vendor] 1
        "text"="C:\\users\\crossover\\a"
        "expand"=str(2):"C:\\users\\crossover\\b"
        "other"="C:\\Games"
        "ansi"=hex:43,3a,5c,75,73,65,72,73,5c,63,72,6f,73,73,6f,76,65,72,5c,61

        """#)
        defer { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        let (lines, count) = try export(old, new)
        #expect(count == .init(keys: 1, values: 4, moved: 2, unmoved: 1))
        #expect(lines.contains(#""text"="C:\\users\\example\\a""#))
        // A prefix that was never started has no registry.
        try FileManager.default.removeItem(at: old.appendingPathComponent("user.reg"))
        #expect(try export(old, new).count == .init())
    }

    @Test func aFileCutShortEnds() throws {
        let text = #"""
        [Software\\Example Vendor] 1
        "a"="\x1ebf\\"
        "b"=str(2):"x"
        "c"=dword:00000001
        "d"=hex(7):00,01,\
          02,03

        """#
        let (old, new) = try prefixes(user: "")
        defer { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        for length in 0...text.utf8.count {
            try Data(text.utf8.prefix(length)).write(to: old.appendingPathComponent("user.reg"))
            #expect(throws: Never.self) { try export(old, new) }
        }
    }
}
