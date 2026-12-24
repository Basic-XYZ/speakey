import Foundation

public struct VoiceProgression: Sendable {
  public struct Rank: Sendable {
    public let title: String
    public let minimum: Int
    init(_ title: String, _ minimum: Int) {
      self.title = title
      self.minimum = minimum
    }
  }
  public struct Day: Sendable {
    public let date: Date
    public let chars: Int
    public var checkedIn: Bool { chars > 0 }
  }
  public static let ranks: [Rank] = [
    Rank("破冰学徒", 0), Rank("开麦新手", 1_000), Rank("顺口行者", 5_000),
    Rank("疾风口述", 20_000), Rank("脱手键盘侠", 60_000), Rank("连珠妙语", 150_000),
    Rank("声纹剑客", 350_000), Rank("言出法随", 800_000), Rank("出口成章", 1_800_000),
    Rank("万象留声", 3_500_000), Rank("声域宗师", 6_000_000), Rank("传说·无键之境", 10_000_000),
  ]
  public let totalChars: Int, level: Int, streakDays: Int, corrections: Int
  public let last7Days: [Day]
  public let todaySeconds: Double, totalSeconds: Double
  public var todayChars: Int { last7Days.last?.chars ?? 0 }
  public var checkedInToday: Bool { todayChars > 0 }
  public var streakPendingToday: Bool { !checkedInToday && streakDays > 0 }
  public var rank: Rank { Self.ranks[level - 1] }
  public var next: Rank? { level < Self.ranks.count ? Self.ranks[level] : nil }
  public var remaining: Int { (next?.minimum ?? totalChars) - totalChars }
  public var fraction: Double {
    guard let next else { return 1 }
    return Double(totalChars - rank.minimum) / Double(next.minimum - rank.minimum)
  }
  public var savedMinutes: Int { max(0, Int(Double(totalChars) / 200 - totalSeconds / 60)) }
  public var speedRatio: Double { todaySeconds > 0 ? Double(todayChars) * 0.3 / todaySeconds : 0 }

  public init() {
    self.init(now: Date(), calendar: .current)
  }

  init(
    now: Date, calendar: Calendar,
    days: [Date: Int] = [:], todaySeconds: Double = 0, totalSeconds: Double = 0,
    corrections: Int = 0
  ) {
    let totalChars = days.values.reduce(0, +)
    self.totalChars = totalChars
    level = Self.ranks.lastIndex(where: { $0.minimum <= totalChars }).map { $0 + 1 } ?? 1
    self.corrections = corrections
    self.totalSeconds = totalSeconds
    self.todaySeconds = todaySeconds
    let today = calendar.startOfDay(for: now)
    last7Days = (-6...0).compactMap { offset in
      guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
      return Day(date: date, chars: days[date, default: 0])
    }
    var cursor =
      days[today, default: 0] > 0 ? today : calendar.date(byAdding: .day, value: -1, to: today)
    var count = 0
    while let day = cursor, days[day, default: 0] > 0 {
      count += 1
      cursor = calendar.date(byAdding: .day, value: -1, to: day)
    }
    streakDays = count
  }
}
