import ExeHarborCore
import SwiftUI

/// The card before a file first runs: what it is, what ExeHarbor will do
/// with it, and anything known to stop it.
struct InspectionSheet: View {
    let inspection: Library.Inspection
    @Environment(\.dismiss) private var dismiss

    private var facts: ProgramFacts { inspection.facts }
    private var risks: [ProgramFacts.Risk] { facts.risks(on: .current) }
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
                        .foregroundStyle(Palette.mutedText)
                    Text(verbatim: inspection.url.lastPathComponent).font(.caption).foregroundStyle(Palette.mutedText)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Kind").foregroundStyle(Palette.mutedText)
                    Text(facts.installer != nil ? "Installer" : (facts.isGUI ? "Program" : "Console program"))
                }
                if let machine = facts.machine {
                    GridRow {
                        Text("Built for").foregroundStyle(Palette.mutedText)
                        Text(verbatim: Library.describe(machine))
                    }
                }
                if !facts.graphics.isEmpty {
                    GridRow {
                        Text("Graphics").foregroundStyle(Palette.mutedText)
                        Text(verbatim: GraphicsNames.list(facts.graphics))
                    }
                }
            }
            Text(facts.installer != nil
                 ? "ExeHarbor installs it into an environment of its own and adds what it installs to your programs."
                 : "ExeHarbor adds it to your programs and runs it in the Default environment.")
                .foregroundStyle(Palette.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            if !risks.isEmpty || !inspection.rules.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(risks, id: \.self) { RiskRow(risk: $0) }
                    ForEach(inspection.rules, id: \.id) { rule in
                        Label {
                            Text(verbatim: rule.note)
                        } icon: {
                            Image(systemName: rule.verdict == .broken ? "xmark.octagon.fill" : "info.circle")
                                .foregroundStyle(rule.verdict == .broken ? Palette.danger : Palette.accentText)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(radius: 12)
            }
            Text("It runs with your user's rights on this Mac. Run only programs you trust.")
                .font(.caption)
                .foregroundStyle(Palette.mutedText)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { Library.shared.inspection = nil; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(facts.installer != nil ? "Install" : "Run") {
                    Library.shared.proceed(with: inspection)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .primaryButton()
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(Palette.sidebar)   // a step off the page behind it, whose colour would hide its edge
    }
}

struct RiskRow: View {
    let risk: ProgramFacts.Risk

    var body: some View {
        Label {
            text.fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: severe ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(severe ? Palette.danger : Palette.warning)
        }
    }

    private var severe: Bool {
        if case .kernelAntiCheat = risk { return true }
        return false
    }

    private var text: Text {
        switch risk {
        case .kernelAntiCheat(let name):
            Text("It uses \(name), anti-cheat with a Windows driver that cannot run on macOS. The game may not start, or may remove you from online matches.")
        case .kernelDriver(let file):
            Text("It comes with a Windows driver (\(file)). Drivers do not run here; the parts that need it will fail.")
        case .webView2:
            Text("It draws its window with Microsoft Edge WebView2, which often shows an empty window here.")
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
