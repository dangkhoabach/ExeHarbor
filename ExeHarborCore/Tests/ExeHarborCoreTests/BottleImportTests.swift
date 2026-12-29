import Darwin
import Foundation
import os
import Testing
@testable import ExeHarborCore

@Suite("Bringing over a bottle")
struct BottleImportTests {
    /// A bottle, and a store whose engine is two scripts: `wine` keeps the .reg files it is given
    /// and counts them, and `wineserver -k` ends a `wine` that waits.
    struct Made {
        let typical: ImportReportTests.Typical
        let root: URL
        let store: EnvironmentStore
        let id = UUID()
        var engine: URL { store.engine.root }
        var environment: URL { store.storage.environment(id) }

        init(root: URL? = nil) throws {
            typical = try ImportReportTests.Typical(metadata: ["info": ["name": "Games"]])
            try typical.fill()
            self.root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
            store = EnvironmentStore(storage: StorageLayout(root: self.root), engine: EngineLayout(root: typical.whisky.home.appendingPathComponent("../\(UUID().uuidString)-engine").standardizedFileURL),
                                     descriptor: .mach9v091)
            let bin = engine.appendingPathComponent("bin")
            for folder in [bin, store.storage.templates] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try FileManager.default.copyItem(at: typical.template, to: store.templateURL)
            try Data().write(to: store.templateURL.appendingPathComponent(EnvironmentStore.readyMarker))
            for (name, script) in [("wine", #"""
            #!/bin/sh
            cd "$(dirname "$0")/.."
            number=$(ls | grep -c 'reg$')
            cp "$WINEPREFIX/drive_c/exeharbor-import.reg" "$number.reg"
            [ -e "fail $number" ] && exit 1
            [ -e "wait $number" ] && { echo $$ > pid; exec sleep 30; }
            exit 0
            """#), ("wineserver", #"""
            #!/bin/sh
            cd "$(dirname "$0")/.."
            [ "$1" = -k ] && [ -e pid ] && kill $(cat pid)
            exit 0
            """#)] {
                try Data(script.utf8).write(to: bin.appendingPathComponent(name))
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent(name).path)
            }
        }

        func remove() {
            typical.remove()
            for folder in [root, engine] { try? FileManager.default.removeItem(at: folder) }
        }

        func set(_ name: String) throws { try Data().write(to: engine.appendingPathComponent(name)) }

        @discardableResult
        func bringOver(drives: Set<String> = [], step: @escaping @Sendable (EnvironmentStore.ImportStep) -> Void = { _ in }) async throws -> [String] {
            try await store.bringOver(WhiskyBottle(folder: typical.bottle), drives: drives, id: id, options: EnvironmentOptions(),
                                      date: Date(timeIntervalSince1970: 1_798_500_000), step: step)
        }

        func text(_ path: String) -> String? { try? String(contentsOf: environment.appendingPathComponent(path), encoding: .utf8) }
        func target(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: environment.appendingPathComponent(path).path) }

        /// Nothing of an import is left, or is about to be.
        func isClean() async throws -> Bool {
            for _ in 0..<100 {
                if try FileManager.default.contentsOfDirectory(atPath: store.storage.environments.path).isEmpty { return true }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
    }

    @Test func bringsOverABottle() async throws {
        let made = try Made()
        defer { made.remove() }
        let bottle = made.typical.bottle, me = "drive_c/users/example"
        try made.typical.file("Volume/Games/x")
        for (letter, folder) in [("d", "Volume"), ("e", "Volume/Games")] { try made.typical.linkInBottle("dosdevices/\(letter):", to: made.typical.whisky.home.appendingPathComponent(folder).path) }
        let app = "drive_c/Program Files/Example App"
        try made.typical.linkInBottle("\(app)/own", to: bottle.path + "/drive_c/users/crossover/AppData")
        try made.typical.linkInBottle("\(app)/near", to: "data")
        try made.typical.linkInBottle("\(app)/away", to: "/Volumes/Somewhere")
        try made.typical.inBottle("user.reg", Data(#"""
        WINE REGISTRY Version 2

        [Software\\Example Vendor\\App] 1
        "folder"="C:\\users\\crossover\\Vi\x1ec7t"

        """#.utf8))
        let before = try made.typical.whisky.signature()
        let steps = Steps()
        let skipped = try await made.bringOver(drives: ["D"]) { steps.add($0) }

        #expect(skipped.isEmpty)
        #expect(try made.typical.whisky.signature() == before)
        #expect(steps.all.first == .environment && steps.all.last == .registry)
        #expect(made.text("\(app)/example.exe") == "example" && made.text("\(app)/data/a.pak") == "example")
        #expect(made.text("drive_c/Games/Trò chơi/game.exe") == "example" && made.text("drive_c/windows/Fonts/example.ttf") == "example")
        #expect(made.text("\(me)/AppData/LocalLow/Example/save.dat") == "example" && made.text("\(me)/Desktop/on the desktop.txt") == "example")
        // Through the old name too, and the Mac's own folder is still the one it was.
        #expect(made.text("drive_c/users/crossover/AppData/Roaming/Example/save.dat") == "example")
        #expect(made.target("drive_c/users/crossover") == "example")
        #expect(made.target("\(me)/Documents") == made.typical.whisky.home.appendingPathComponent("Documents").path)
        for path in ["drive_c/windows/win.ini", "drive_c/windows/system32/drivers", "drive_c/users/someone", "\(me)/AppData/Local/Temp/t.tmp", "Metadata.plist"] {
            #expect(!FileManager.default.fileExists(atPath: made.environment.appendingPathComponent(path).path), "\(path)")
        }
        #expect(made.target("\(app)/own") == made.environment.path + "/drive_c/users/example/AppData")
        #expect(made.target("\(app)/near") == "data" && made.target("\(app)/away") == "/Volumes/Somewhere")
        #expect(made.target("dosdevices/d:") == made.typical.whisky.home.appendingPathComponent("Volume").path && made.target("dosdevices/e:") == nil)

        let registry = try String(contentsOf: made.engine.appendingPathComponent("1.reg"), encoding: .utf16)
        #expect(registry.contains(#""folder"="C:\\users\\example\\Việt""#))
        #expect(!FileManager.default.fileExists(atPath: made.environment.appendingPathComponent("drive_c/exeharbor-import.reg").path))
        let record = try #require(ImportRecord(of: made.environment))
        #expect(record.name == "Games" && record.path == bottle.path && record.date == Date(timeIntervalSince1970: 1_798_500_000))
        #expect(try FileManager.default.contentsOfDirectory(atPath: made.store.storage.environments.path) == [made.id.uuidString])
        // The second name of the profile is not taken for another user.
        #expect(SaveRoots.profiles(in: made.environment).map(\.lastPathComponent) == ["example"])
    }

    /// A folder of the user that is not a link holds files the environment has nowhere else.
    @Test func keepsTheFilesOfAnUnlinkedDocumentsFolder() async throws {
        let made = try Made()
        defer { made.remove() }
        let documents = made.typical.bottle.appendingPathComponent("drive_c/users/crossover/Documents")
        try FileManager.default.removeItem(at: documents)
        try made.typical.inBottle("drive_c/users/crossover/Documents/My Games/save.dat")
        try await made.bringOver()
        #expect(made.target("drive_c/users/example/Documents") == nil)
        #expect(made.text("drive_c/users/example/Documents/My Games/save.dat") == "example")
        #expect(try FileManager.default.contentsOfDirectory(atPath: made.typical.whisky.home.appendingPathComponent("Documents").path) == ["private Documents.txt"])
    }

    @Test func aFileThatCannotBeReadStaysBehind() async throws {
        let made = try Made()
        defer { made.remove() }
        let app = "drive_c/Program Files/Example App"
        try made.typical.inBottle("\(app)/closed/a.dat")
        try made.typical.inBottle("\(app)/locked.dat")
        let closed = ["\(app)/closed", "\(app)/locked.dat"].map(made.typical.bottle.appendingPathComponent)
        for url in closed { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path) }
        defer { for url in closed { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) } }
        #expect(try await Set(made.bringOver()) == Set(["\(app)/closed", "\(app)/locked.dat"]))
        #expect(made.text("\(app)/example.exe") == "example" && made.text("\(app)/data/a.pak") == "example")
    }

    /// The engine writing the options, then the engine importing the registry.
    @Test(arguments: ["fail 0", "fail 1"]) func anErrorLeavesNothing(_ failure: String) async throws {
        let made = try Made()
        defer { made.remove() }
        try made.set(failure)
        let before = try made.typical.whisky.signature()
        await #expect(throws: EngineInstaller.Failure.self) { try await made.bringOver() }
        #expect(try await made.isClean())
        #expect(try made.typical.whisky.signature() == before)
    }

    @Test(arguments: [0, 1, 2]) func cancellingLeavesNothing(_ step: Int) async throws {
        let made = try Made()
        defer { made.remove() }
        // The engine would take half a minute.
        if step != 1 { try made.set("wait \(step / 2)") }
        let before = try made.typical.whisky.signature()
        let reached = AsyncStream.makeStream(of: Void.self), cancelled = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let task = Task {
            try await made.bringOver {
                switch ($0, step) {
                case (.environment, 0), (.registry, 2): reached.continuation.yield()
                case (.files, 1):
                    cancelled.withLock { $0 = .now }
                    withUnsafeCurrentTask { $0?.cancel() }
                default: break
                }
            }
        }
        if step != 1 {
            for await _ in reached.stream { break }
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: made.engine.appendingPathComponent("pid").path) { try await Task.sleep(for: .milliseconds(10)) }
            cancelled.withLock { $0 = .now }
            task.cancel()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - cancelled.withLock { $0 } < .seconds(5))
        #expect(try await made.isClean())
        #expect(try made.typical.whisky.signature() == before)
    }

    @Test func removesWhatAnEndedAppLeft() throws {
        let made = try Made()
        defer { made.remove() }
        let environments = made.store.storage.environments
        for name in [".importing-\(UUID().uuidString)/drive_c", UUID().uuidString] {
            try FileManager.default.createDirectory(at: environments.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        made.store.removeUnfinishedImports()
        #expect(try FileManager.default.contentsOfDirectory(atPath: environments.path).filter { $0.hasPrefix(".") }.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: environments.path).count == 1)
    }

    /// To a disk that cannot share files with the bottle's.
    @Test func copiesToAnotherDisk() async throws {
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("eh-\(UUID().uuidString)")
        let mount = image.appendingPathExtension("mount"), file = image.appendingPathExtension("dmg")
        let tool = URL(fileURLWithPath: "/usr/bin/hdiutil")
        try #require(try await ProcessRunner.run(tool, ["create", "-size", "60m", "-fs", "HFS+", "-volname", "Example", file.path]).status == 0)
        try #require(try await ProcessRunner.run(tool, ["attach", file.path, "-nobrowse", "-noverify", "-mountpoint", mount.path]).status == 0)
        let made = try Made(root: mount.appendingPathComponent("ExeHarbor"))
        try made.typical.inBottle("drive_c/Games/big.pak", Data(repeating: 7, count: 12_000_000))
        let bottle = try WhiskyBottle(folder: made.typical.bottle)
        let space = try made.store.space(for: bottle, bytes: 12_000_000)
        #expect(space.isCopied && !space.isEnough && space.needed == 1_013_200_000)
        // Asked for before a byte is copied.
        await #expect(throws: ImportFailure.self) { try await made.bringOver() }
        #expect(try await made.isClean())

        let survey = try PrefixSurvey(of: made.typical.bottle, into: made.store.templateURL), environment = mount.appendingPathComponent("copy")
        try FileManager.default.copyItem(at: made.store.templateURL, to: environment)
        let progress = Steps()
        var carry = PrefixCarry(survey, from: made.typical.bottle, into: environment, address: environment) { progress.add(.files(name: $0.name, bytes: $0.bytes, total: $0.total)) }
        try carry.run(drives: [])
        #expect(carry.skipped.isEmpty)
        #expect(FileManager.default.contentsEqual(atPath: made.typical.bottle.appendingPathComponent("drive_c/Games").path, andPath: environment.appendingPathComponent("drive_c/Games").path))
        #expect(progress.all.contains { if case .files(_, let bytes, let total) = $0 { bytes >= 0 && bytes <= total } else { false } })
        made.remove()
        try await ProcessRunner.run(tool, ["detach", mount.path, "-force"])
        for url in [file, mount] { try? FileManager.default.removeItem(at: url) }
    }

    /// What this process uses now, as Activity Monitor shows it.
    private static func memory() -> Int {
        var usage = rusage_info_current()
        _ = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) }
        }
        return Int(usage.ri_phys_footprint)
    }

    /// A bottle of 200,000 files, 50 GB and a registry of 20 MB. Takes most of a minute to make, so only when asked for.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXEHARBOR_BIG_TESTS"] == "1")) func aBigBottleIsFast() async throws {
        let whole = try Made(), made = whole.typical
        defer { whole.remove() }
        let apps = made.bottle.appendingPathComponent("drive_c/Program Files")
        DispatchQueue.concurrentPerform(iterations: 2000) { number in
            let folder = apps.appendingPathComponent("App/part \(number / 100)/data \(number)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in 0..<100 { FileManager.default.createFile(atPath: folder.appendingPathComponent("\(file).dat").path, contents: Data(count: 100)) }
        }
        var pins: [[String: Any]] = []
        for number in 0..<20 {
            // Large files without content, which take no room on the disk.
            let big = apps.appendingPathComponent("App/part \(number)/big.pak")
            FileManager.default.createFile(atPath: big.path, contents: nil)
            let handle = try FileHandle(forWritingTo: big)
            try handle.truncate(atOffset: 2_500_000_000)
            try handle.close()
            let exe = "drive_c/Program Files/App \(number)/app.exe"
            try made.inBottle(exe, ImportReportTests.Typical.exe("App \(number)") + Data(count: 40_000_000))
            pins.append(["name": "App \(number)", "url": WhiskyFixture.address(made.bottle.appendingPathComponent(exe))])
        }
        try WhiskyFixture.write(["info": ["pins": pins]], to: made.bottle.appendingPathComponent("Metadata.plist"))
        for (file, group) in [("system.reg", #"Classes\\CLSID"#), ("user.reg", "Example Vendor")] {
            var text = "WINE REGISTRY Version 2\n\n"
            for number in 0..<(file == "user.reg" ? 5000 : 100_000) {
                text += #"[Software\\"# + group + #"\\key \#(number)] 1798511915"# + "\n#time=1dd973db3d65be8\n@=\"value of the key\"\n"
                    + #""path"="C:\\users\\crossover\\folder \#(number)""# + "\n\"number\"=dword:00000001\n\n"
            }
            try made.inBottle(file, Data(text.utf8))
        }
        func measure(_ name: String, _ work: () async throws -> Void) async throws -> (time: Duration, memory: Int) {
            let before = Self.memory()
            let sampler = Task.detached {
                var most = 0
                while !Task.isCancelled {
                    most = max(most, Self.memory())
                    usleep(2000)
                }
                return most
            }
            let start = ContinuousClock.now
            try await work()
            let time = ContinuousClock.now - start
            sampler.cancel()
            let memory = await sampler.value - before
            print("a big bottle, \(name): \(time), memory +\(memory / 1_000_000) MB")
            return (time, memory)
        }
        var report: ImportReport?
        let read = try await measure("report") { report = try await made.report(engineModules: ["kernel32.dll"]) }
        let found = try #require(report)
        #expect(found.files.files > 200_040 && found.files.bytes > 50_000_000_000)
        #expect(found.registryKeys == 5000 && found.programs.count == 23)      // Three of them without a pin.
        // The limit is for the build people get: `swift test -c release -Xswiftc -enable-testing`.
        #if DEBUG
        let limit = Duration.seconds(8)
        #else
        let limit = Duration.seconds(3)
        #endif
        #expect(read.time < limit && read.memory < 150_000_000)

        func free() throws -> Int {
            sync()
            var volume = statfs()
            try #require(statfs(whole.root.path, &volume) == 0)
            return Int(volume.f_bavail) * Int(volume.f_bsize)
        }
        let room = try free()
        let carried = try await measure("import") { try await whole.bringOver() }
        print("a big bottle, disk used: \(try (room - free()) / 1_000_000) MB")
        #expect(carried.time < .seconds(10) && carried.memory < 150_000_000)
        #expect(FileManager.default.fileExists(atPath: whole.environment.appendingPathComponent("drive_c/Program Files/App/part 19/data 1999/99.dat").path))
        try FileManager.default.removeItem(at: whole.environment)

        // Cancelled in the middle of the files.
        let clock = ContinuousClock(), cancelled = Steps()
        let task = Task { try await whole.bringOver { if case .files = $0 { cancelled.add($0) } } }
        while cancelled.all.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let time = await clock.measure { await #expect(throws: CancellationError.self) { try await task.value } }
        print("a big bottle, cancelled within \(time)")
        #expect(time < .seconds(1))
    }
}

/// The steps an import told of, in order.
final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [EnvironmentStore.ImportStep] = []
    var all: [EnvironmentStore.ImportStep] { lock.withLock { steps } }
    func add(_ step: EnvironmentStore.ImportStep) { lock.withLock { steps.append(step) } }
}
