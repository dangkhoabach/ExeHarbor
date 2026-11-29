import Foundation

/// Puts .NET Framework's assemblies where Windows has them.
///
/// On Windows every framework assembly is also a file in the runtime
/// directory (`Framework64\v4.0.30319`), and programs find them there by
/// name: pythonnet's `clr.AddReference("System.Windows.Forms")`, which
/// pywebview uses, or `Assembly.LoadFrom` on `GetRuntimeDirectory()`. Wine
/// Mono keeps them only in its GAC. Mono on Linux links them into its runtime
/// directory, `lib\mono\4.5`, but the Windows build has no links there.
///
/// Each 4.0.0.0 assembly of the GAC, the version Windows' folder has, gets an
/// APFS clone in that directory, so it costs no space. Mono still loads a
/// single copy of each, whichever of the two paths asks for it first.
public enum FrameworkDirectory {
    static func mono(in prefix: URL) -> URL {
        prefix.appendingPathComponent("drive_c/windows/mono/mono-2.0/lib/mono")
    }

    public static func isFilled(in prefix: URL) -> Bool {
        FileManager.default.fileExists(atPath: mono(in: prefix).appendingPathComponent("4.5/System.dll").path)
    }

    public static func fill(_ prefix: URL) throws {
        let fm = FileManager.default
        let gac = mono(in: prefix).appendingPathComponent("gac")
        let runtime = mono(in: prefix).appendingPathComponent("4.5")
        guard let names = try? fm.contentsOfDirectory(atPath: gac.path),
              fm.fileExists(atPath: runtime.path) else { return }
        for name in names.sorted() {
            guard let versions = try? fm.contentsOfDirectory(atPath: gac.appendingPathComponent(name).path),
                  let version = versions.first(where: { $0.hasPrefix("4.0.0.0__") }) else { continue }
            for file in ["\(name).dll", "\(name).exe"] {
                let source = gac.appendingPathComponent("\(name)/\(version)/\(file)")
                let target = runtime.appendingPathComponent(file)
                guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) else { continue }
                try EnvironmentStore.clone(source, to: target)
            }
        }
    }
}
