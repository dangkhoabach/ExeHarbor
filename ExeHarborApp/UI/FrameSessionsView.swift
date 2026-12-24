import AppKit
import ExeHarborCore
import SwiftUI

/// What the Frame rate card of a program shows.
enum FrameRateCardState: Equatable {
    /// Performance Overlay is not on the Extensions page's added ones.
    case addExtension
    /// It is, but off for this program.
    case turnOn
    /// On, with no run kept yet.
    case play
    case latest(FrameSessionRecord)

    static func of(isAdded: Bool, isOn: Bool, sessions: [FrameSessionRecord]) -> FrameRateCardState {
        if let latest = sessions.first { return .latest(latest) }
        return !isAdded ? .addExtension : !isOn ? .turnOn : .play
    }
}

/// The frame rate of the last run on a program's page, or how to have one.
struct FrameRateCard: View {
    let program: ProgramRecord
    private var recorder = FrameRecorder.shared
    @State private var timeline: FrameTimeline?
    @AppStorage(AppExtension.performanceOverlay.key) private var isAdded = false
    @Environment(\.locale) private var locale

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        let sessions = recorder.sessions(of: program)
        VStack(alignment: .leading, spacing: 10) {
            Text("Frame rate").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            switch FrameRateCardState.of(isAdded: isAdded, isOn: Library.shared.writesFrameTimes(program), sessions: sessions) {
            case .addExtension:
                hint("To keep the frame rate of each run, add Performance Overlay on the Extensions page, then turn it on for this game.")
                Button("Open Extensions") { AppNavigationState.shared.sidebarSelection = .extensions }.secondaryButton()
            case .turnOn:
                hint("Turn on Performance Overlay for this game to keep the frame rate of each run.")
            case .play:
                hint("The next run is kept here when the game closes, if it draws with Metal and lasts more than ten seconds.")
            case .latest(let session):
                latest(session, count: sessions.count)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(Palette.mutedText)
    }

    @ViewBuilder private func latest(_ session: FrameSessionRecord, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: FrameFigure.fps(session.averageFPS, locale))
                    .font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(Palette.text)
                Text("average fps").font(.system(size: 12)).foregroundStyle(Palette.mutedText)
            }
            Spacer(minLength: 8)
            low("1% low", session.onePercentLow)
            low("0.1% low", session.tenthPercentLow).padding(.leading, 18)
        }
        .monospacedDigit()
        Group {
            if let timeline { FrameTimesChart(runs: [timeline], isSmall: true) } else { SkeletonBlock(height: 56).skeleton() }
        }
        .frame(height: 56)
        .task(id: session.id) { timeline = try? await recorder.timeline(of: session) }
        HStack {
            Text(verbatim: "\(LastRun.text(session.startedAt, locale: locale)) · \(FrameFigure.duration(session, locale))")
                .font(.system(size: 12)).foregroundStyle(Palette.mutedText).lineLimit(1)
            Spacer(minLength: 8)
            Button(count > 1 ? "All Runs" : "Details") { AppNavigationState.shared.programPath.append(.frameSessions(program.id)) }
                .secondaryButton()
        }
    }

    private func low(_ title: LocalizedStringKey, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: value.map { FrameFigure.fps($0, locale) } ?? "–").font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.secondaryText)
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.mutedText)
        }
    }
}

/// The kept runs of a game: one drawn large, or two side by side.
struct FrameSessionsView: View {
    let program: ProgramRecord
    private var recorder = FrameRecorder.shared
    @State private var shown: UUID?
    @State private var compared: UUID?
    /// By session: read once each while the page is open.
    @State private var runs: [UUID: Run] = [:]
    @State private var unreadable: Set<UUID> = []
    @State private var deleting: FrameSessionRecord?
    @FocusState private var isFocused: Bool
    @Environment(\.locale) private var locale

    struct Run {
        let timeline: FrameTimeline
        let statistics: FrameStatistics
    }

    init(program: ProgramRecord) { self.program = program }

    var body: some View {
        let sessions = recorder.sessions(of: program)
        let first = sessions.first { $0.id == shown } ?? sessions.first
        let second = sessions.first { $0.id == compared && $0.id != first?.id }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let first {
                    run(first, second)
                    list(sessions, first: first, second: second)
                    Text("Frame times come from the Metal HUD in the game's log, so only games that draw with Metal have them. 99% of the frames of a run were faster than its 1% low, 99.9% faster than its 0.1% low. The latest \(FrameRecorder.kept) runs are kept, and the pinned ones.")
                        .font(.system(size: 12)).foregroundStyle(Palette.mutedText).padding(.horizontal, 4)
                } else {
                    Text("No run is kept.").foregroundStyle(Palette.mutedText)
                }
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 22)
        }
        .focusable().focused($isFocused).focusEffectDisabled()   // or the first run's name gets the keyboard
        .onAppear { isFocused = true }
        .pageBackground()
        .navigationTitle(Text(verbatim: String(localized: "Frame rate of \(program.name)", bundle: AppLocale.bundle)))
        .task(id: [first?.id, second?.id]) {
            for session in [first, second].compactMap({ $0 }) where runs[session.id] == nil { await read(session) }
        }
        .confirmationDialog(Text("Delete this run?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { session in
            Button("Delete Run", role: .destructive) { recorder.delete(session) }
        } message: { _ in Text("Its frame times are deleted from this Mac.") }
    }

    private func read(_ session: FrameSessionRecord) async {
        guard let timeline = try? await recorder.timeline(of: session),
              let statistics = await Task.detached(operation: { FrameStatistics(intervals: timeline.intervals) }).value else {
            unreadable.insert(session.id)
            return
        }
        runs[session.id] = Run(timeline: timeline, statistics: statistics)
    }

    // MARK: - The run shown

    private func run(_ first: FrameSessionRecord, _ second: FrameSessionRecord?) -> some View {
        let sessions = [first, second].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 14) {
            if sessions.contains(where: { unreadable.contains($0.id) }) {
                Text("The frame times of this run cannot be read any more.").foregroundStyle(Palette.mutedText)
            } else if sessions.allSatisfy({ runs[$0.id] != nil }) {
                FrameTimesChart(runs: sessions.map { runs[$0.id]!.timeline }, names: sessions.map(name))
            } else {
                SkeletonBlock(height: 230).skeleton()
            }
            figures(first, second)
            if second != nil {
                Text("Two runs compare only over the same part of the game.").font(.system(size: 12)).foregroundStyle(Palette.mutedText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .card()
    }

    private func figures(_ first: FrameSessionRecord, _ second: FrameSessionRecord?) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 7) {
            if let second {
                GridRow {
                    Text(verbatim: "")
                    key(0, first)
                    key(1, second)
                    Text("Difference").foregroundStyle(Palette.mutedText)
                }
                .font(.system(size: 12, weight: .semibold))
            }
            ForEach(FrameFigure.all(first, runs[first.id]?.statistics, second, second.flatMap { runs[$0.id]?.statistics }, locale)) { figure in
                GridRow {
                    Text(figure.title).foregroundStyle(Palette.mutedText).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: figure.first).fontWeight(.semibold).foregroundStyle(Palette.text)
                    if second != nil {
                        Text(verbatim: figure.second ?? "–").fontWeight(.semibold).foregroundStyle(Palette.text)
                        Text(verbatim: figure.difference ?? "").foregroundStyle(Palette.secondaryText)
                    }
                }
            }
        }
        .font(.system(size: 13)).monospacedDigit()
        .frame(maxWidth: second == nil ? 360 : 640)
    }

    private func key(_ index: Int, _ session: FrameSessionRecord) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(FrameTimesChart.colors[index]).frame(width: 14, height: 3)
            Text(verbatim: name(session)).foregroundStyle(Palette.secondaryText).lineLimit(1)
        }
        .frame(maxWidth: 170, alignment: .trailing)
    }

    private func name(_ session: FrameSessionRecord) -> String {
        session.label.isEmpty ? FrameFigure.date(session.startedAt, locale) : session.label
    }

    // MARK: - The list

    private func list(_ sessions: [FrameSessionRecord], first: FrameSessionRecord, second: FrameSessionRecord?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Runs").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                .padding(.top, 14).padding(.bottom, 6).padding(.horizontal, 18)
            ForEach(sessions) { session in
                if session.id != sessions.first?.id { Rectangle().fill(Palette.cardLine).frame(height: 1).padding(.horizontal, 18) }
                SessionRow(session: session, isShown: session.id == first.id, isCompared: session.id == second?.id,
                           show: {
                               if session.id == compared { compared = nil }
                               shown = session.id
                           },
                           compare: {
                               shown = first.id
                               compared = session.id == compared ? nil : session.id
                           },
                           export: { Task { await export(session) } }, delete: { deleting = session })
            }
        }
        .padding(.bottom, 6)
        .card()
    }

    private func export(_ session: FrameSessionRecord) async {
        if runs[session.id] == nil { await read(session) }
        guard let run = runs[session.id] else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "\(program.name) \(FrameFigure.fileDate(session.startedAt)).csv".replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let note = FrameFigure.csvNote(program: program.name, session: session, statistics: run.statistics)
        do {
            try await Task.detached { try run.timeline.csv(note: note).write(to: url, atomically: true, encoding: .utf8) }.value
        } catch {
            Library.shared.errorMessage = ErrorText.describe(error)
        }
    }
}

private struct SessionRow: View {
    let session: FrameSessionRecord
    let isShown: Bool, isCompared: Bool
    let show: () -> Void, compare: () -> Void, export: () -> Void, delete: () -> Void
    @State private var label = ""
    @FocusState private var isNaming: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name of the run", text: $label, prompt: Text("Name this run"))
                    .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    .focused($isNaming)
                    .accessibilityLabel(Text("Name of the run"))
                    .onSubmit { isNaming = false }
                    .onChange(of: isNaming) { _, naming in if !naming { rename() } }
                Text(verbatim: FrameFigure.conditions(session, locale)).font(.system(size: 12)).foregroundStyle(Palette.mutedText).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: "\(FrameFigure.fps(session.averageFPS, locale)) fps").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                if let low = session.onePercentLow {
                    Text("1% low \(FrameFigure.fps(low, locale))").font(.system(size: 12)).foregroundStyle(Palette.mutedText)
                }
            }
            .monospacedDigit().fixedSize()
            HStack(spacing: 6) {
                if !isShown { Button(isCompared ? "Stop Comparing" : "Compare", action: compare) }
                Button {
                    var copy = session
                    copy.isPinned.toggle()
                    FrameRecorder.shared.save(copy)
                } label: { Image(systemName: session.isPinned ? "pin.fill" : "pin") }
                .accessibilityLabel(Text(session.isPinned ? "Unpin" : "Pin"))
                .help(Text(session.isPinned ? "Pinned: kept until you delete it" : "Pin, to keep it when newer runs come"))
                Menu {
                    Button("Export CSV…", action: export)
                    Divider()
                    Button("Delete…", role: .destructive, action: delete)
                } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
                .menuStyle(.button).buttonStyle(.glass).menuIndicator(.hidden).accessibilityLabel(Text("More"))
            }
            .secondaryButton().fixedSize()
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(isShown ? Palette.accentSoft : .clear, in: Rectangle())   // or the system rounds it like the card
        .contentShape(Rectangle())
        .onTapGesture(perform: show)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .accessibilityAction(named: Text("Show"), show)
        .onAppear { label = session.label }
        .onDisappear(perform: rename)
    }

    private func rename() {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != session.label else { return }
        var copy = session
        copy.label = name
        FrameRecorder.shared.save(copy)
    }
}

/// One line of figures, for one run or two.
struct FrameFigure: Identifiable {
    let title: LocalizedStringKey
    let first: String
    var second: String?
    var difference: String?
    let id: Int

    static func all(_ a: FrameSessionRecord, _ aFrames: FrameStatistics?, _ b: FrameSessionRecord?, _ bFrames: FrameStatistics?, _ locale: Locale) -> [FrameFigure] {
        func figure(_ id: Int, _ title: LocalizedStringKey, _ a: Double?, _ b: Double?, _ text: (Double) -> String) -> FrameFigure {
            FrameFigure(title: title, first: a.map(text) ?? "–", second: b.map(text), difference: change(from: a, to: b, locale), id: id)
        }
        let rate = { (value: Double) in "\(fps(value, locale)) fps" }
        let ms = { (value: Double) in "\(value.formatted(.number.precision(.fractionLength(1)).locale(locale))) ms" }
        return [
            figure(0, "Average", a.averageFPS, b?.averageFPS, rate),
            figure(1, "1% low", a.onePercentLow, b?.onePercentLow, rate),
            figure(2, "0.1% low", a.tenthPercentLow, b?.tenthPercentLow, rate),
            figure(3, "Half of the frames took less than", a.medianMs, b?.medianMs, ms),
            // Not compared: a share of a share reads as something else.
            FrameFigure(title: "Frames twice as slow as that", first: aFrames.map { share($0.slowShare, locale) } ?? "–",
                        second: bFrames.map { share($0.slowShare, locale) }, id: 4),
            FrameFigure(title: "Length", first: duration(a, locale), second: b.map { duration($0, locale) }, id: 5),
        ]
    }

    /// "+12%", from the first run to the second.
    static func change(from a: Double?, to b: Double?, _ locale: Locale) -> String? {
        guard let a, let b, a > 0 else { return nil }
        return (b / a - 1).formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)).locale(locale))
    }

    static func fps(_ value: Double, _ locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(value < 100 ? 1 : 0)).locale(locale))
    }

    private static func share(_ value: Double, _ locale: Locale) -> String {
        value.formatted(.percent.precision(.fractionLength(1)).locale(locale))
    }

    static func duration(_ session: FrameSessionRecord, _ locale: Locale) -> String {
        Duration.seconds(session.endedAt.timeIntervalSince(session.startedAt).rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale))
    }

    /// With the year only when it is another one.
    static func date(_ date: Date, _ locale: Locale) -> String {
        let style = Date.FormatStyle(locale: locale).day().month().hour().minute()
        return date.formatted(Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? style : style.year())
    }

    /// When it was, and what it ran with: "24 Dec at 21:10 · 12 min, 4 sec · 1920×1080 · 120 Hz · limit 60 fps".
    static func conditions(_ session: FrameSessionRecord, _ locale: Locale) -> String {
        var parts = [date(session.startedAt, locale), duration(session, locale)]
        if let width = session.windowWidth, let height = session.windowHeight { parts.append("\(width)×\(height)") }
        if let hz = session.displayHz, hz > 0 { parts.append("\(hz) Hz") }
        if let limit = session.maxFrameRate { parts.append(String(localized: "limit \(limit) fps", bundle: AppLocale.bundle)) }
        switch GraphicsBackend(rawValue: session.graphics) {
        case .direct3D11: parts.append("Direct3D 11")
        case .direct3D12: parts.append("Direct3D 12")
        case .wined3d: parts.append("wined3d")
        case .automatic, nil: break
        }
        return parts.joined(separator: " · ")
    }

    static func fileDate(_ date: Date) -> String {
        date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
                                 timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    /// In English whatever the app's language, as the columns are.
    static func csvNote(program: String, session: FrameSessionRecord, statistics: FrameStatistics) -> String {
        let en = Locale(identifier: "en_US")
        var parts = [program, fileDate(session.startedAt), session.engine, "average \(fps(statistics.averageFPS, en)) fps"]
        if let low = statistics.onePercentLow { parts.append("1% low \(fps(low, en)) fps (99th percentile of the frame times)") }
        if let low = statistics.tenthPercentLow { parts.append("0.1% low \(fps(low, en)) fps (99.9th percentile)") }
        if let average = statistics.slowestAverage { parts.append("average of the slowest 1% of the frames \(fps(average, en)) fps") }
        return parts.joined(separator: "; ")
    }
}

/// The time each frame took over a run: a band from the fastest to the slowest frame of each
/// moment with the average as a line, drawn against lines at round frame rates.
struct FrameTimesChart: View {
    /// The run shown, then the one it is compared with.
    static let colors = [Palette.accentText, Palette.comparison]
    private static let columnCount = 480

    let runs: [FrameTimeline]
    var names: [String] = []
    var isSmall = false
    private let columns: [[FrameTimeline.Column?]]
    private let longest: Double
    /// Milliseconds at the top: single hitches go past it, so the rest stays readable.
    private let top: Double
    @State private var hover: CGFloat?
    @Environment(\.locale) private var locale

    init(runs: [FrameTimeline], names: [String] = [], isSmall: Bool = false) {
        self.runs = runs
        self.names = names
        self.isSmall = isSmall
        columns = runs.map { $0.columns(isSmall ? 140 : Self.columnCount) }
        longest = max(1, runs.map(\.durationMs).max() ?? 1)
        top = Self.top(columns)
    }

    /// Room for nineteen in twenty of the moments' slowest frames, as long as they leave the averages their height.
    static func top(_ columns: [[FrameTimeline.Column?]]) -> Double {
        let shown = columns.joined().compactMap { $0 }
        let slowest = shown.map(\.slowest).sorted()
        guard !slowest.isEmpty else { return 1 }
        let average = shown.map(\.average).sorted()[shown.count * 99 / 100]
        return Double(min(max(slowest[slowest.count * 95 / 100], average), average * 2.5)) * 1.15
    }

    var body: some View {
        if isSmall {
            plot.accessibilityHidden(true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if runs.count > 1 {
                        Text("Time per frame, lower is smoother").foregroundStyle(Palette.mutedText)
                        HStack(spacing: 18) { ForEach(runs.indices, id: \.self) { readout($0) } }
                    } else {
                        HStack(spacing: 18) {
                            Text("Time per frame, lower is smoother").foregroundStyle(Palette.mutedText)
                            Spacer(minLength: 0)
                            if hover != nil { readout(0) }
                        }
                    }
                }
                .font(.system(size: 12)).monospacedDigit().lineLimit(1).frame(height: 16)
                plot.frame(height: 190)
                    .overlay(alignment: .topLeading) { rates }
                    .onContinuousHover { phase in
                        if case .active(let point) = phase { hover = point.x } else { hover = nil }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                HStack {
                    Text(verbatim: "0:00")
                    Spacer()
                    Text(verbatim: clock(longest))
                }
                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.mutedText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Time per frame over the run"))
        }
    }

    @State private var width: CGFloat = 1

    /// The run's name, or what it did at the pointer.
    private func readout(_ index: Int) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(Self.colors[index]).frame(width: 14, height: 3)
            if let hover {
                let time = Double(max(0, min(1, hover / width))) * longest
                let column = time / runs[index].durationMs * Double(columns[index].count)
                if column < Double(columns[index].count), let found = columns[index][Int(column)] {
                    Text("\(clock(time)): \(FrameFigure.fps(1000 / Double(found.average), locale)) fps, slowest frame \(Int(found.slowest.rounded())) ms")
                        .foregroundStyle(Palette.text)
                } else {
                    Text(verbatim: "\(clock(time)): –").foregroundStyle(Palette.text)
                }
            } else {
                Text(verbatim: names.indices.contains(index) ? names[index] : "").foregroundStyle(Palette.secondaryText)
            }
        }
    }

    private func clock(_ ms: Double) -> String {
        let seconds = Int(ms / 1000)
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    private var plot: some View {
        Canvas { context, size in
            if !isSmall {
                for rate in marks(height: size.height) {
                    let y = size.height * (1 - 1000 / rate / top)
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Palette.cardLine))
                }
            }
            for index in runs.indices.reversed() {
                let step = size.width * runs[index].durationMs / longest / Double(columns[index].count)
                func y(_ ms: Float) -> CGFloat { size.height * max(0, 1 - Double(ms) / top) }
                var from = 0
                // A gap breaks the line: nothing was drawn there.
                while let start = columns[index][from...].firstIndex(where: { $0 != nil }) {
                    let end = columns[index][start...].firstIndex { $0 == nil } ?? columns[index].count
                    let part = columns[index][start..<end].enumerated().map { (x: (Double(start + $0.offset) + 0.5) * step, column: $0.element!) }
                    var band = Path()
                    band.addLines(part.map { CGPoint(x: $0.x, y: y($0.column.slowest)) } + part.reversed().map { CGPoint(x: $0.x, y: y($0.column.fastest)) })
                    band.closeSubpath()
                    context.fill(band, with: .color(Self.colors[index].opacity(0.22)))
                    var line = Path()
                    line.addLines(part.map { CGPoint(x: $0.x, y: y($0.column.average)) })
                    context.stroke(line, with: .color(Self.colors[index]), style: StrokeStyle(lineWidth: isSmall ? 1.5 : 2, lineJoin: .round))
                    from = end
                    if from >= columns[index].count { break }
                }
            }
            if let hover, !isSmall {
                context.fill(Path(CGRect(x: hover, y: 0, width: 1, height: size.height)), with: .color(Palette.mutedText))
            }
        }
    }

    /// The names of the lines, over the chart's start.
    private var rates: some View {
        ZStack(alignment: .topLeading) {
            ForEach(marks(height: 190), id: \.self) { rate in
                Text(verbatim: "\(Int(rate)) fps").font(.system(size: 11)).monospacedDigit().foregroundStyle(Palette.mutedText)
                    .padding(.trailing, 4).background(Palette.card.opacity(0.8), in: .rect(cornerRadius: 4))
                    .offset(y: 190 * (1 - 1000 / rate / top) - 15)
            }
        }
    }

    /// Round frame rates within the chart, the usual ones first, far enough apart to be read.
    private func marks(height: CGFloat) -> [Double] {
        [60.0, 30, 120, 15, 240, 20].reduce(into: []) { marks, rate in
            func y(_ rate: Double) -> CGFloat { height * (1 - 1000 / rate / top) }
            if y(rate) >= 16, marks.allSatisfy({ abs(y($0) - y(rate)) >= 24 }) { marks.append(rate) }
        }
    }
}
