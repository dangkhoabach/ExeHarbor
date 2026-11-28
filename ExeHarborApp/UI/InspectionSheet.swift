import ExeHarborCore
import SwiftUI

/// The card before a file first runs: what it is, what ExeHarbor will do
/// with it, and anything known to stop it.
struct InspectionSheet: View {
    let inspection: Library.Inspection
    @Environment(\.dismiss) private var dismiss

    private var facts: ProgramFacts { inspection.facts }
    private var icon: NSImage? {
        (try? PEFile(url: inspection.url))?.iconData().flatMap { NSImage(data: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: icon ?? NSWorkspace.shared.icon(forFile: inspection.url.path))
                    .resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: facts.name).font(.title2.bold())
                    Text(verbatim: [facts.company, facts.version].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                    Text(verbatim: inspection.url.lastPathComponent).font(.caption).foregroundStyle(.tertiary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Kind").foregroundStyle(.secondary)
                    Text(facts.installer != nil ? "Installer" : (facts.isGUI ? "Program" : "Console program"))
                }
                if let machine = facts.machine {
                    GridRow {
                        Text("Built for").foregroundStyle(.secondary)
                        Text(verbatim: Library.describe(machine))
                    }
                }
                if !facts.graphics.isEmpty {
                    GridRow {
                        Text("Graphics").foregroundStyle(.secondary)
                        Text(verbatim: GraphicsNames.list(facts.graphics))
                    }
                }
            }
            Text(facts.installer != nil
                 ? "ExeHarbor installs it into an environment of its own and adds what it installs to your programs."
                 : "ExeHarbor adds it to your programs and runs it in the Default environment.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !facts.risks.isEmpty || !inspection.rules.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(facts.risks, id: \.self) { RiskRow(risk: $0) }
                    ForEach(inspection.rules, id: \.id) { rule in
                        Label {
                            Text(verbatim: rule.note)
                        } icon: {
                            Image(systemName: rule.verdict == .broken ? "xmark.octagon.fill" : "info.circle")
                                .foregroundStyle(rule.verdict == .broken ? .red : .blue)
                        }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("It runs with your user's rights on this Mac. Run only programs you trust.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { Library.shared.inspection = nil; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(facts.installer != nil ? "Install" : "Run") {
                    Library.shared.proceed(with: inspection)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}

struct RiskRow: View {
    let risk: ProgramFacts.Risk

    var body: some View {
        Label {
            text.fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: severe ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(severe ? .red : .orange)
        }
    }

    private var severe: Bool {
        if case .kernelAntiCheat = risk { return true }
        return false
    }

    private var text: Text {
        switch risk {
        case .kernelAntiCheat(let name):
            Text("It uses \(name), anti-cheat that needs a Windows kernel driver. It cannot run on macOS.")
        case .kernelDriver(let file):
            Text("It comes with a Windows driver (\(file)). Drivers do not run here; the parts that need it will fail.")
        case .webView2:
            Text("It draws its window with Microsoft Edge WebView2, which often shows an empty window here.")
        case .electron:
            Text("It is an Electron app. Some of them show an empty window here.")
        case .needsWineMono:
            Text("It needs .NET Framework: ExeHarbor installs Wine Mono into its environment before it first runs (about 80 MB).")
        case .needsDotNetRuntime:
            Text("It needs the .NET Desktop Runtime: ExeHarbor installs it from Microsoft into its environment before it first runs.")
        case .missingDLLs(let dlls) where dlls.allSatisfy(Component.isVCRedistDLL):
            Text("It needs \(dlls.joined(separator: ", ")) from the Visual C++ Redistributable: ExeHarbor installs it from Microsoft into its environment before it first runs.")
        case .missingDLLs(let dlls):
            Text("It needs \(dlls.joined(separator: ", ")), which the engine does not have. It may not start.")
        }
    }
}

enum GraphicsNames {
    /// Oldest to newest, as the enum lists them ("Direct3D 9, Direct3D 11", not "11, 9").
    static func list<APIs: Collection<GraphicsAPI>>(_ apis: APIs) -> String {
        GraphicsAPI.allCases.filter(apis.contains).map(name).joined(separator: ", ")
    }

    static func name(_ api: GraphicsAPI) -> String {
        switch api {
        case .directDraw: "DirectDraw"
        case .direct3D8: "Direct3D 8"
        case .direct3D9: "Direct3D 9"
        case .direct3D10: "Direct3D 10"
        case .direct3D11: "Direct3D 11"
        case .direct3D12: "Direct3D 12"
        case .vulkan: "Vulkan"
        case .openGL: "OpenGL"
        }
    }
}
