import Foundation

/// A short-lived reading of Gemini's own account panel. It is never a token
/// count, an Antigravity quota or an input to QuotaForecast.
struct GeminiLimits: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let used: Int
        let reset: Date
    }

    let current: Window
    let weekly: Window
    let updated: Date

    enum Reading: Equatable, Sendable {
        case waiting, needsPermission, stale, unsupported, available(GeminiLimits)
    }

    static let titles: Set<String> = ["Usage limits", "用量限额", "用量限制", "使用量上限"]
    static let lifetime: TimeInterval = 15 * 60

    func valid(at date: Date) -> Bool {
        date >= updated && date.timeIntervalSince(updated) < Self.lifetime
            && date < current.reset && date < weekly.reset
    }

    // The weekly row can expose the reset before the percentage. Bind both
    // fields to their own label and reject missing, mixed or ambiguous panels.
    static func parse(_ labels: [String], at now: Date, zone: TimeZone = .current) -> Reading {
        let lines = labels.flatMap { $0.components(separatedBy: ", ") }
            .flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        guard lines.contains(where: titles.contains) else { return .unsupported }
        let dates = lines.compactMap(ageInMinutes)
        guard dates.count == 1, let age = dates.first else { return .unsupported }
        guard Double(age) * 60 < lifetime else { return .stale }
        let short = ["Current usage", "当前用量", "目前用量", "現在の使用量"]
        let long = ["Weekly limit", "每周限额", "每週限制", "週間上限", "1 週間の上限"]
        let starts = lines.indices.filter { short.contains(lines[$0]) }
        let weeks = lines.indices.filter { long.contains(lines[$0]) }
        guard starts.count == 1, weeks.count == 1, let first = starts.first, let second = weeks.first,
              first < second else { return .unsupported }
        let tail = lines[second...].prefix { !["Use AI credits", "使用 AI 点数", "使用 AI 點數", "AI クレジットを使用"].contains($0) }
        func window(_ row: ArraySlice<String>, hours: Int) -> Window? {
            let values = row.filter { $0.contains("%") }
            let resets = row.filter {
                $0.hasPrefix("Resets ") || $0.hasPrefix("重置时间：") || $0.hasPrefix("重設時間：") || $0.contains("にリセット")
            }
            guard values.count == 1, resets.count == 1,
                  let used = usedPercent(values[0]), let reset = resetDate(resets[0], now: now, zone: zone),
                  reset > now, reset.timeIntervalSince(now) <= Double(hours * 3600) else { return nil }
            return Window(used: used, reset: reset)
        }
        guard let current = window(lines[first..<second], hours: 5),
              let weekly = window(tail, hours: 168) else { return .unsupported }
        return .available(Self(current: current, weekly: weekly, updated: now.addingTimeInterval(-Double(age * 60))))
    }

    private static func number(_ label: String, between start: String, and end: String) -> Int? {
        guard label.hasPrefix(start), label.hasSuffix(end) else { return nil }
        let digits = label.dropFirst(start.count).dropLast(end.count)
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        return Int(digits)
    }

    private static func ageInMinutes(_ text: String) -> Int? {
        if ["Updated just now", "更新时间：刚刚", "更新時間：剛剛", "更新: たった今"].contains(text) { return 0 }
        return number(text, between: "Updated ", and: " min ago")
            ?? number(text, between: "更新时间：", and: " 分钟前")
            ?? number(text, between: "更新時間：", and: " 分鐘前")
            ?? number(text, between: "更新: ", and: " 分前")
    }

    private static func usedPercent(_ text: String) -> Int? {
        guard let amount = number(text, between: "", and: "% used")
                ?? number(text, between: "已使用 ", and: "%")
                ?? number(text, between: "", and: "% を使用済み"),
              amount <= 100 else { return nil }
        return amount
    }

    private static func resetDate(_ label: String, now: Date, zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.isLenient = false
        formatter.defaultDate = calendar.startOfDay(for: now)
        let text = label.replacingOccurrences(of: "Resets at ", with: "")
            .replacingOccurrences(of: "Resets ", with: "").replacingOccurrences(of: " at ", with: " ")
            .replacingOccurrences(of: "重置时间：", with: "").replacingOccurrences(of: "重設時間：", with: "")
            .replacingOccurrences(of: "にリセットされます", with: "").replacingOccurrences(of: "にリセット", with: "")
            .replacingOccurrences(of: "日の", with: "日")
        let clock = text.hasSuffix("AM") || text.hasSuffix("PM") ? "h:mm a" : "H:mm"
        let datePart = text.contains("月") ? "M月d日" : text.first?.isLetter == true ? "MMM d " : ""
        formatter.dateFormat = datePart + clock
        guard let parsed = formatter.date(from: text) else { return nil }
        if parsed > now { return parsed }
        // A time-only value can roll over midnight. A dated one can roll over New Year.
        return calendar.date(byAdding: datePart.isEmpty ? .day : .year, value: 1, to: parsed)
    }
}
