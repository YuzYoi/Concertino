import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor func checkGeminiLimits() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    func day(_ d: Int, _ h: Int, _ m: Int, month: Int = 12, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: d, hour: h, minute: m))!
    }
    let now = day(13, 12, 33)
    let fresh = ["Usage limits", "Updated just now", "Current usage", "23% used", "Resets at 13:46",
                 "Weekly limit", "Resets Dec 19 at 21:46", "76% used", "Use AI credits", "0 credits remaining"]
    func read(_ fields: [String], at date: Date? = nil) -> GeminiLimits.Reading {
        GeminiLimits.parse(fields, at: date ?? now, zone: calendar.timeZone)
    }
    let expected = GeminiLimits(current: .init(used: 23, reset: day(13, 13, 46)),
                                weekly: .init(used: 76, reset: day(19, 21, 46)), updated: now)
    try expect(read(fresh) == .available(expected) && !expected.valid(at: now.addingTimeInterval(900)),
               "The current and weekly percentages must stay with their own reset, even when the order differs")
    var old = fresh
    old[1] = "Updated 93 min ago"
    old[3] = "0% used"
    old[7] = "0% used"
    try expect(read(old) == .stale, "A cached panel cannot report 100% remaining as a current value")
    old[1] = "Updated 14 min ago"
    guard case let .available(last) = read(old) else { throw AppCheckFailure("Missing valid zero-use panel") }
    try expect(last.current.used == 0 && last.weekly.used == 0 && !last.valid(at: now.addingTimeInterval(60)),
               "Use the provider's update time rather than restarting freshness on every read")
    for (index, text) in [(0,"Settings"), (1,""), (2,"Gemini credits"), (3,"120% used"),
                          (3,"23% left"), (4,"Resets at 12:15"), (4,"Resets at 21:00"),
                          (5,""), (6,"Resets Dec 22 at 21:46"), (7,"0 credits remaining")] {
        var fields = fresh
        fields[index] = text
        try expect(read(fields) == .unsupported, "Wrong or missing panel fields must fail closed")
    }
    try expect(read(fresh + fresh) == .unsupported && read(["Usage limits", "100%"]) == .unsupported,
               "Ambiguous panels cannot become quota readings")
    let mixed = ["Usage limits","Updated just now","Current usage, 1% used, Resets at 1:10 AM",
                 "Weekly limit, Resets Jan 3 at 11:32 PM, 100% used"]
    guard case let .available(cross) = read(mixed, at: day(31, 23, 55)) else {
        throw AppCheckFailure("Midnight or year boundary not recognized")
    }
    try expect(cross.current.reset == day(1, 1, 10, month: 1, year: 2027) &&
               cross.weekly.reset == day(3, 23, 32, month: 1, year: 2027) &&
               !cross.valid(at: cross.current.reset), "Do not retain a reading across a reset")
    for lines in [
        ["用量限额","更新时间：刚刚","当前用量","已使用 23%","重置时间：13:46","每周限额","已使用 76%","重置时间：12月19日21:46"],
        ["用量限制","更新時間：剛剛","目前用量","已使用 23%","重設時間：13:46","每週限制","已使用 76%","重設時間：12月19日21:46"],
        ["使用量上限","更新: たった今","現在の使用量","23% を使用済み","13:46にリセット","週間上限","76% を使用済み","12月19日の21:46にリセットされます"]
    ] {
        try expect(read(lines) == .available(expected), "Localized limits disagree for \(lines[0])")
    }

    let reader = GeminiPanelReader()
    reader.configure(false)
    try expect(!reader.enabled && reader.reading == .waiting, "Reading account limits must be opt-in")
}
