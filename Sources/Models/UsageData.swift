import Foundation

// MARK: - API Response

struct UsageResponse: Codable {
    let fiveHour:     UsageWindow?
    let sevenDay:     UsageWindow?
    let sevenDayOpus: UsageWindow?
    /// Undocumented; decoded leniently (see init(from:)).
    var sevenDayBreakdown: SevenDayBreakdown? = nil

    enum CodingKeys: String, CodingKey {
        case fiveHour          = "five_hour"
        case sevenDay          = "seven_day"
        case sevenDayOpus      = "seven_day_opus"
        case sevenDayBreakdown = "seven_day_breakdown"
    }
}

extension UsageResponse {
    /// In an extension so the memberwise init survives. A breakdown of any
    /// unexpected shape becomes nil rather than failing the whole response:
    /// the field is undocumented and must never cost us the 5h/7d numbers.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fiveHour          = try c.decodeIfPresent(UsageWindow.self, forKey: .fiveHour)
        sevenDay          = try c.decodeIfPresent(UsageWindow.self, forKey: .sevenDay)
        // An optional extra (null for most accounts now): lenient like the breakdown.
        sevenDayOpus      = (try? c.decodeIfPresent(UsageWindow.self, forKey: .sevenDayOpus)) ?? nil
        sevenDayBreakdown = (try? c.decodeIfPresent(SevenDayBreakdown.self, forKey: .sevenDayBreakdown)) ?? nil
    }
}

/// Each surface's share of the current 7-day window's usage. Shares sum to 100.
struct SevenDayBreakdown: Codable, Equatable {
    let rows: [SurfaceRow]
}

struct SurfaceRow: Codable, Equatable {
    let key:         String
    let displayName: String
    let percent:     Double

    enum CodingKeys: String, CodingKey {
        case key
        case displayName = "display_name"
        case percent
    }
}

struct UsageWindow: Codable {
    /// 0–100, a whole number the API rounds up; matches claude.ai, so it's
    /// what the headline, menu bar and notifications show.
    let utilization: Double
    let resetsAt:    Date?
    /// One decimal (31.3 where utilization says 32). Absent from older
    /// responses and caches.
    var utilizationPrecise: Double? = nil

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt           = "resets_at"
        case utilizationPrecise = "utilization_precise"
    }

    /// What history and charts record: the precise value when there is one.
    var chartValue: Double { utilizationPrecise ?? utilization }

    var fraction: Double { min(utilization / 100.0, 1.0) }
    var percent:  Int    { Int(utilization.rounded()) }

    /// The window as it must be at `now`: once its reset time has passed it
    /// reads 0%, whatever was last fetched.
    func asOf(_ now: Date) -> UsageWindow {
        guard let resetsAt, resetsAt <= now else { return self }
        return UsageWindow(utilization: 0, resetsAt: resetsAt)
    }
}

// MARK: - History Data Point

struct UsageDataPoint: Codable, Identifiable {
    let id:              UUID
    let timestamp:       Date
    let fiveHourPct:     Double?
    let sevenDayPct:     Double?
    let sevenDayOpusPct: Double?
    /// Surface key → share of the 7-day window (sums to 100). Absent in
    /// history written before per-surface logging, so optional.
    var surfaceShares:   [String: Double]? = nil
}

extension UsageDataPoint {
    init(response: UsageResponse, at timestamp: Date) {
        self.init(
            id:              UUID(),
            timestamp:       timestamp,
            fiveHourPct:     response.fiveHour?.chartValue,
            sevenDayPct:     response.sevenDay?.chartValue,
            sevenDayOpusPct: response.sevenDayOpus?.chartValue,
            surfaceShares:   response.sevenDayBreakdown.map { b in
                Dictionary(b.rows.map { ($0.key, $0.percent) }, uniquingKeysWith: { _, last in last })
            }
        )
    }
}

// MARK: - Per-surface stack (7 Day "By surface" chart)

/// One surface's share of one history point, in percent of the weekly limit.
struct SurfaceSlice: Identifiable, Equatable {
    /// "<bucket index>-<key>": depends only on the data, never on the clock,
    /// because Swift Charts keeps views for every identity it has seen.
    let id:        String
    let timestamp: Date
    let key:       String
    let value:     Double
}

enum SurfaceStack {

    /// Bucket length for downsampling. Buckets are aligned to absolute time.
    static let bucket: TimeInterval = 1800

    private static let knownOrder = ["claude_code", "chat", "cowork", "claude_duet", "other"]

    private static let shortNames = [
        "claude_code": "Code", "chat": "Chats", "cowork": "Cowork",
        "claude_duet": "Duet", "other": "Other",
    ]

    /// Known surfaces in a fixed order, then unknown ones alphabetically.
    static func ordered(_ keys: some Sequence<String>) -> [String] {
        let unique = Set(keys)
        return knownOrder.filter(unique.contains) + unique.subtracting(knownOrder).sorted()
    }

    static func displayName(for key: String, in breakdown: SevenDayBreakdown?) -> String {
        if let row = breakdown?.rows.first(where: { $0.key == key }) { return row.displayName }
        return key.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    static func shortName(for key: String, in breakdown: SevenDayBreakdown?) -> String {
        shortNames[key] ?? displayName(for: key, in: breakdown)
    }

    /// share / sum(shares) × sevenDayPct for each surface of each kept point.
    /// Keeps the last point per bucket; skips points without shares or a total,
    /// and points whose shares are all 0 while the week has usage.
    static func slices(from points: [UsageDataPoint], since: Date) -> [SurfaceSlice] {
        var lastInBucket: [Int: UsageDataPoint] = [:]
        for p in points where p.timestamp >= since && p.sevenDayPct != nil && p.surfaceShares != nil {
            // No shares but some usage means the split is unknown, not zero:
            // drawing it as 0 would put the stack under the Total line.
            let sum = p.surfaceShares!.values.reduce(0, +)
            if sum == 0 && p.sevenDayPct! > 0 { continue }
            let b = bucketIndex(p.timestamp)
            if let existing = lastInBucket[b], existing.timestamp > p.timestamp { continue }
            lastInBucket[b] = p
        }
        let keys = ordered(lastInBucket.values.flatMap { $0.surfaceShares!.keys })

        return lastInBucket.sorted { $0.key < $1.key }.flatMap { b, p -> [SurfaceSlice] in
            let shares = p.surfaceShares!
            let sum = shares.values.reduce(0, +)
            return keys.map { key in
                let share = shares[key] ?? 0
                let value = sum > 0 ? share / sum * p.sevenDayPct! : 0
                return SurfaceSlice(id: "\(b)-\(key)", timestamp: p.timestamp, key: key, value: value)
            }
        }
    }

    /// "Duet 67%": short names keep the legend to a line or two.
    static func legendLabel(_ row: SurfaceRow, in breakdown: SevenDayBreakdown?) -> String {
        "\(shortName(for: row.key, in: breakdown)) \(Int(row.percent))%"
    }

    /// Rows with a non-zero share, in stack order.
    static func legend(_ breakdown: SevenDayBreakdown) -> [SurfaceRow] {
        let rows = breakdown.rows.filter { $0.percent > 0 }
        return ordered(rows.map(\.key)).compactMap { key in rows.first { $0.key == key } }
    }

    private static func bucketIndex(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSinceReferenceDate / bucket))
    }
}

// MARK: - Cached Snapshot

struct CachedUsage: Codable {
    let response:  UsageResponse
    let fetchedAt: Date

    var ageMinutes: Int { Int(Date().timeIntervalSince(fetchedAt) / 60) }
    var isStale:    Bool { Date().timeIntervalSince(fetchedAt) > 24 * 3600 }
}

// MARK: - Utilization Level (drives polling cadence + icon color)

enum UtilizationLevel: Equatable {
    case low       // < 50 %
    case medium    // 50–74 %
    case high      // 75–89 %
    case critical  // >= 90 %

    init(fraction: Double) {
        switch fraction {
        case ..<0.50:       self = .low
        case 0.50..<0.75:   self = .medium
        case 0.75..<0.90:   self = .high
        default:            self = .critical
        }
    }

    var pollInterval: TimeInterval {
        switch self {
        case .low:      return 300
        case .medium:   return 300
        case .high:     return 180
        case .critical: return 120
        }
    }
}
