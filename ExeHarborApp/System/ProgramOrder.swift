import ExeHarborCore
import Foundation
import SwiftUI

/// How the library is sorted on the Programs page.
enum ProgramOrder: String, CaseIterable, Identifiable {
    case recent, name, kind

    var id: String { rawValue }

    static let key = "programs.order"

    var title: LocalizedStringKey {
        switch self {
        case .recent: "Recent"
        case .name: "Name"
        case .kind: "Kind"
        }
    }

    /// The programs in groups, each with its title; one group without a title unless by kind.
    /// Recent: by the last run, or by when it was added for one that has not run.
    func groups(_ programs: [ProgramRecord]) -> [(title: LocalizedStringKey?, programs: [ProgramRecord])] {
        let byName = programs.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        switch self {
        case .recent: return [(nil, byName.sorted { $0.lastUsedAt > $1.lastUsedAt })]
        case .name: return [(nil, byName)]
        case .kind:
            return [("Games and 3D programs", byName.filter(\.isThreeD)), ("Other programs", byName.filter { !$0.isThreeD })]
                .filter { !$0.1.isEmpty }
        }
    }
}

extension ProgramRecord {
    var lastUsedAt: Date { lastLaunchedAt ?? addedAt }

    var isThreeD: Bool { steamAppID != nil || !graphicsAPIs.isDisjoint(with: Library.threeD) }

    /// The 3D interface it draws with, when its file names a single one; with more, the file does not say which it takes.
    var graphicsName: String? {
        let apis = graphicsAPIs.intersection(Library.threeD)
        return apis.count == 1 ? apis.first.map(GraphicsNames.name) : nil
    }

    /// "8.9.9 · x64 · today", or "Direct3D 11 · today": what tells it apart, and when it last ran.
    func summary(at now: Date = Date(), locale: Locale) -> String {
        ((graphicsName.map { [$0] } ?? [version, architecture]) + [lastLaunchedAt.map { LastRun.text($0, now: now, locale: locale) }])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// When something last ran, by the calendar's days: "today", "3 days ago", "last month".
enum LastRun {
    static func text(_ date: Date, now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String {
        let days = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
        var ago = DateComponents()
        switch days {
        case ..<7: ago.day = -days
        case ..<30: ago.weekOfMonth = -(days / 7)
        case ..<365: ago.month = -(days / 30)
        default: ago.year = -(days / 365)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        // In the middle of a line; Vietnamese has "Hôm nay" with a capital.
        return formatter.localizedString(from: ago).lowercased(with: locale)
    }
}
