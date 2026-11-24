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
        sevenDayOpus      = try c.decodeIfPresent(UsageWindow.self, forKey: .sevenDayOpus)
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
    let utilization: Double   // 0–100 percentage
    let resetsAt:    Date?

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }

    var fraction: Double { min(utilization / 100.0, 1.0) }
    var percent:  Int    { Int(utilization.rounded()) }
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
            fiveHourPct:     response.fiveHour?.utilization,
            sevenDayPct:     response.sevenDay?.utilization,
            sevenDayOpusPct: response.sevenDayOpus?.utilization,
            surfaceShares:   response.sevenDayBreakdown.map { b in
                Dictionary(b.rows.map { ($0.key, $0.percent) }, uniquingKeysWith: { _, last in last })
            }
        )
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
