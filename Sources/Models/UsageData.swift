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
    /// Bucket index of the first point of this slice's unbroken run of data,
    /// or -1 for the oldest run (see ChartGaps.runKeys). Data-derived, like `id`.
    let segment:   Int
}

// MARK: - Usage over a stretch of history

enum UsageDelta {

    /// How much of a window's limit was used across `values` (oldest first):
    /// the sum of every rise. A fall to under half is a reset, after which the
    /// new value is all fresh usage; a smaller fall (a whole number followed
    /// by the precise value, or a server correction) adds nothing.
    static func consumed(_ values: [Double]) -> Double {
        zip(values, values.dropFirst()).reduce(0) { total, pair in
            let (before, after) = pair
            if after >= before { return total + after - before }
            return total + (after < before / 2 ? after : 0)
        }
    }
}

// MARK: - Gaps in the history

/// Where the history has no data (the Mac asleep, polling failing), charts
/// break their lines instead of drawing a slope that never happened.
enum ChartGaps {

    /// Samples further apart than this start a new run. Polls are at most
    /// 5 minutes apart, so 15 minutes means at least two missed.
    static let threshold: TimeInterval = 15 * 60

    /// For each timestamp (sorted ascending), a key for its run, to use as a
    /// chart's series key: the run's first timestamp, except that the oldest
    /// run is always `.distantPast`. The history drops its oldest point on
    /// every poll, and a key taken from that point would change each time.
    /// A run's key changes only when every run before it has aged out.
    static func runKeys(_ sorted: [Date]) -> [Date] {
        var keys: [Date] = []
        keys.reserveCapacity(sorted.count)
        for (i, t) in sorted.enumerated() {
            if i == 0 {
                keys.append(.distantPast)
            } else if t.timeIntervalSince(sorted[i - 1]) <= threshold {
                keys.append(keys[i - 1])
            } else {
                keys.append(t)
            }
        }
        return keys
    }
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
    /// and points whose shares are all 0 while the week has usage. Runs (see
    /// ChartGaps) are found before `since` cuts the history, so a run keeps
    /// its segment id as the window slides.
    static func slices(from points: [UsageDataPoint], since: Date) -> [SurfaceSlice] {
        let usable = points.filter { p in
            guard let pct = p.sevenDayPct, let shares = p.surfaceShares else { return false }
            // No shares but some usage means the split is unknown, not zero:
            // drawing it as 0 would put the stack under the Total line.
            return !(shares.values.reduce(0, +) == 0 && pct > 0)
        }.sorted { $0.timestamp < $1.timestamp }
        let runKeys = ChartGaps.runKeys(usable.map(\.timestamp))

        // Ascending order, so the last point written to a bucket is its latest.
        var lastInBucket: [Int: (point: UsageDataPoint, segment: Int)] = [:]
        for (p, key) in zip(usable, runKeys) where p.timestamp >= since {
            lastInBucket[bucketIndex(p.timestamp)] = (p, key == .distantPast ? -1 : bucketIndex(key))
        }
        let keys = ordered(lastInBucket.values.flatMap { $0.point.surfaceShares!.keys })

        return lastInBucket.sorted { $0.key < $1.key }.flatMap { b, entry -> [SurfaceSlice] in
            let p = entry.point
            let shares = p.surfaceShares!
            let sum = shares.values.reduce(0, +)
            return keys.map { key in
                let share = shares[key] ?? 0
                let value = sum > 0 ? share / sum * p.sevenDayPct! : 0
                return SurfaceSlice(id: "\(b)-\(key)", timestamp: p.timestamp, key: key, value: value,
                                    segment: entry.segment)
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
