import ExeHarborCore
import SwiftUI

/// The harbor: what runs now, moored over the water of the icon.
struct HarborView: View {
    private var library = Library.shared

    /// The environments with a program in the harbor, by name.
    private var environments: [EnvironmentRecord] {
        let ids = Set(library.running.map(\.environmentID))
        return library.environments.filter { ids.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Ship().stroke(Palette.accentText, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 18, height: 13).accessibilityHidden(true)
                Text("In the harbor").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text(library.running.isEmpty ? "Nothing is running." : "\(library.running.count) running")
                    .foregroundStyle(Palette.mutedText)
                Spacer()
                if environments.count == 1, let environment = environments.first {
                    Text("\(environment.displayName) environment is up").foregroundStyle(Palette.mutedText).lineLimit(1)
                }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 20).padding(.top, 15)
            if !library.running.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 22, alignment: .leading)], alignment: .leading, spacing: 18) {
                    ForEach(library.running) { MooredProgram(item: $0) }
                }
                .padding(.horizontal, 22).padding(.top, 18)
            }
            Water().frame(height: Water.height).padding(.top, 8)
        }
        .card(radius: 20)
        .followsFrameRates()
    }
}

/// The ship of the icon: a window whose lower edge is a hull.
private struct Ship: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        path.addLines([point(0.16, 0.73), point(0.16, 0), point(0.84, 0), point(0.84, 0.73), point(1, 0.73), point(0.84, 1), point(0.16, 1), point(0, 0.73)])
        path.closeSubpath()
        path.move(to: point(0.16, 0.3))
        path.addLine(to: point(0.84, 0.3))
        return path
    }
}

/// One running program: how long it has run, its measured frame rate, and its window or its end one click away.
private struct MooredProgram: View {
    let item: Library.Running
    private var library = Library.shared

    init(item: Library.Running) { self.item = item }

    private var program: ProgramRecord? { library.programs.first { $0.id == item.programID } }

    var body: some View {
        HStack(spacing: 16) {
            ProgramIcon(png: program?.iconPNG, size: 68).decorative()
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.name).font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.text).lineLimit(1)
                TimelineView(.everyMinute) { _ in
                    subtitle.font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Palette.secondaryText).lineLimit(1)
                }
                HStack(spacing: 7) {
                    if let fps = FrameRates.shared.byProcess[item.id] {
                        Tag(Text(verbatim: "\(Int(fps.rounded())) fps"), isAccent: true)
                    }
                    Button { library.show(item) } label: { Label("Show", systemImage: "macwindow") }
                        .accessibilityLabel(Text("Show \(item.name)"))
                    Button("Quit") { library.quit(item) }
                        .accessibilityLabel(Text("Quit \(item.name)"))
                }
                .secondaryButton()
                .padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    private var subtitle: Text {
        if let id = item.programID, library.starting.contains(id) { return Text("Starting…") }
        let duration = RunningTime.duration(since: item.startedAt)
        if duration == .zero { return Text("Started just now") }
        let time = Text(duration, format: RunningTime.format)
        if let graphics = program?.graphicsName { return Text("\(Text(verbatim: graphics)) · \(time)") }
        guard let seconds = library.secondsToWindow(of: item) else { return Text("Running for \(time)") }
        return Text("Running for \(time) · window in \(seconds, format: .number.precision(.fractionLength(1))) s")
    }
}

/// How long a program has run, in whole minutes: "42 min", "1 hr, 12 min".
enum RunningTime {
    static let format = Duration.UnitsFormatStyle(allowedUnits: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2)

    static func duration(since start: Date, now: Date = Date()) -> Duration {
        .seconds(max(0, Int(now.timeIntervalSince(start) / 60)) * 60)
    }
}
