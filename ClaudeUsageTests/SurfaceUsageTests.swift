import Testing
import Foundation
import SwiftUI
@testable import Claude_Usage

// MARK: - Fixtures

/// The live response from 2026-11-24, trimmed to the fields the app reads.
let liveUsageJSON = """
{
  "five_hour": { "utilization": 2.0, "resets_at": "2026-11-24T23:39:59.760418+00:00" },
  "seven_day": { "utilization": 7.0, "resets_at": "2026-11-29T11:59:59.760444+00:00" },
  "seven_day_opus": null,
  "seven_day_breakdown": {
    "as_of": "2026-11-24T22:22:32.792818+00:00",
    "window_started_at": "2026-11-22T11:59:59.760444+00:00",
    "rows": [
      { "key": "claude_code", "display_name": "Claude Code", "percent": 8,  "percent_of_limit": 0 },
      { "key": "chat",        "display_name": "Chats",       "percent": 13, "percent_of_limit": 1 },
      { "key": "cowork",      "display_name": "Cowork",      "percent": 12, "percent_of_limit": 1 },
      { "key": "claude_duet", "display_name": "Claude Duet", "percent": 67, "percent_of_limit": 5 },
      { "key": "other",       "display_name": "Other",       "percent": 0,  "percent_of_limit": 0 }
    ]
  }
}
"""

/// Decodes with the same date strategy as APIService.
func decodeUsage(_ json: String) throws -> UsageResponse {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let str = try decoder.singleValueContainer().decode(String.self)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: str) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: str) { return d }
        throw DecodingError.dataCorruptedError(
            in: try decoder.singleValueContainer(),
            debugDescription: "Cannot parse date: \(str)"
        )
    }
    return try decoder.decode(UsageResponse.self, from: Data(json.utf8))
}

/// The live JSON with its breakdown object replaced.
func liveJSON(breakdown: String?) -> String {
    let start = liveUsageJSON.range(of: ",\n  \"seven_day_breakdown\"")!.lowerBound
    let head = String(liveUsageJSON[..<start])
    guard let breakdown else { return head + "\n}" }
    return head + ",\n  \"seven_day_breakdown\": \(breakdown)\n}"
}

// MARK: - Precise utilization and lenient windows

struct WindowDecodeTests {

    private let preciseJSON = """
    {"five_hour": {"utilization": 32.0, "utilization_precise": 31.3, "resets_at": "2026-12-10T07:00:00.665421+00:00"}}
    """

    /// The API's whole number rounds up (it matches claude.ai); charts get the
    /// precise value.
    @Test @MainActor func precise_isKeptForCharts() throws {
        let w = try #require(try decodeUsage(preciseJSON).fiveHour)
        #expect(w.percent == 32)
        #expect(w.chartValue == 31.3)
    }

    @Test @MainActor func historyPoint_usesPreciseValue() throws {
        let point = UsageDataPoint(response: try decodeUsage(preciseJSON), at: Date())
        #expect(point.fiveHourPct == 31.3)
    }

    @Test @MainActor func cacheWithoutPrecise_decodes() throws {
        let w = try #require(try decodeUsage(#"{"five_hour": {"utilization": 31, "resets_at": "2026-12-10T07:00:00Z"}}"#).fiveHour)
        #expect(w.utilizationPrecise == nil)
        #expect(w.chartValue == 31)
    }

    @Test @MainActor func precise_roundTripsThroughTheCache() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let again = try decodeUsage(String(decoding: try encoder.encode(try decodeUsage(preciseJSON)), as: UTF8.self))
        #expect(again.fiveHour?.utilizationPrecise == 31.3)
    }

    /// seven_day_opus is an optional extra (null for most accounts now); a
    /// malformed one must not cost the 5h and 7d numbers.
    @Test @MainActor func malformedOpus_keepsOtherWindows() throws {
        let json = liveUsageJSON.replacingOccurrences(of: #""seven_day_opus": null"#,
                                                      with: #""seven_day_opus": {"utilization": null}"#)
        let r = try decodeUsage(json)
        #expect(r.sevenDayOpus == nil)
        #expect(r.fiveHour?.utilization == 2)
    }
}

// MARK: - Task 1: decoding

struct BreakdownDecodeTests {

    @Test func liveResponse_decodesRows() throws {
        let r = try decodeUsage(liveUsageJSON)
        let rows = try #require(r.sevenDayBreakdown?.rows)
        #expect(rows.count == 5)
        #expect(rows[3] == SurfaceRow(key: "claude_duet", displayName: "Claude Duet", percent: 67))
        #expect(r.sevenDay?.utilization == 7)
    }

    @Test func missingBreakdown_isNil() throws {
        let r = try decodeUsage(liveJSON(breakdown: nil))
        #expect(r.sevenDayBreakdown == nil)
        #expect(r.fiveHour?.utilization == 2)
    }

    @Test func malformedBreakdown_keepsWindows() throws {
        let wrongType = try decodeUsage(liveJSON(breakdown: #"{"rows": "oops"}"#))
        #expect(wrongType.sevenDayBreakdown == nil)
        #expect(wrongType.sevenDay?.utilization == 7)

        let missingName = try decodeUsage(liveJSON(breakdown: #"{"rows": [{"key": "chat", "percent": 13}]}"#))
        #expect(missingName.sevenDayBreakdown == nil)
        #expect(missingName.sevenDay?.utilization == 7)
    }

    @Test func encodeDecode_roundTrips() throws {
        let original = try decodeUsage(liveUsageJSON)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)
        let decoded = try decodeUsage(String(decoding: data, as: UTF8.self))
        #expect(decoded.sevenDayBreakdown == original.sevenDayBreakdown)
        #expect(decoded.sevenDayBreakdown != nil)
    }
}

// MARK: - Task 2: history points

struct HistoryShareTests {

    @Test func point_fromResponse_carriesShares() throws {
        let r = try decodeUsage(liveUsageJSON)
        let p = UsageDataPoint(response: r, at: Date())
        #expect(p.surfaceShares == ["claude_code": 8, "chat": 13, "cowork": 12, "claude_duet": 67, "other": 0])
        #expect(p.sevenDayPct == 7)
    }

    @Test func point_withoutBreakdown_hasNilShares() throws {
        let r = try decodeUsage(liveJSON(breakdown: nil))
        #expect(UsageDataPoint(response: r, at: Date()).surfaceShares == nil)
    }

    @Test func legacyHistoryJSON_decodes() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","timestamp":"2026-11-20T10:00:00Z","fiveHourPct":3,"sevenDayPct":5}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let points = try decoder.decode([UsageDataPoint].self, from: Data(json.utf8))
        #expect(points.count == 1)
        #expect(points[0].surfaceShares == nil)
        #expect(points[0].sevenDayPct == 5)
    }
}

// MARK: - Task 3: SurfaceStack

let liveShares: [String: Double] = ["claude_code": 8, "chat": 13, "cowork": 12, "claude_duet": 67, "other": 0]

func point(_ t: TimeInterval, pct: Double?, shares: [String: Double]?) -> UsageDataPoint {
    UsageDataPoint(id: UUID(), timestamp: Date(timeIntervalSinceReferenceDate: t),
                   fiveHourPct: nil, sevenDayPct: pct, sevenDayOpusPct: nil, surfaceShares: shares)
}

let distantPast = Date(timeIntervalSinceReferenceDate: 0)

struct SurfaceStackTests {

    @Test func liveShares_stackToWeeklyTotal() {
        let slices = SurfaceStack.slices(from: [point(1_000_000, pct: 7, shares: liveShares)], since: distantPast)
        let v = Dictionary(uniqueKeysWithValues: slices.map { ($0.key, $0.value) })
        #expect(abs(v["claude_duet"]! - 4.69) < 0.001)
        #expect(abs(v["chat"]! - 0.91) < 0.001)
        #expect(abs(v["cowork"]! - 0.84) < 0.001)
        #expect(abs(v["claude_code"]! - 0.56) < 0.001)
        #expect(v["other"] == 0)
        #expect(abs(slices.map(\.value).reduce(0, +) - 7) < 0.001)
    }

    @Test func sharesOff100_areNormalised() {
        let slices = SurfaceStack.slices(from: [point(1_000_000, pct: 10, shares: ["chat": 51, "cowork": 50])], since: distantPast)
        #expect(abs(slices.map(\.value).reduce(0, +) - 10) < 1e-9)
    }

    @Test func zeroShares_giveZeroValues() {
        let zeros = liveShares.mapValues { _ in 0.0 }
        let slices = SurfaceStack.slices(from: [point(1_000_000, pct: 0, shares: zeros)], since: distantPast)
        #expect(!slices.isEmpty)
        #expect(slices.allSatisfy { $0.value == 0 && !$0.value.isNaN })
    }

    @Test func zeroShares_withUsage_areSkipped() {
        let zeros = liveShares.mapValues { _ in 0.0 }
        let pts = [point(1800 * 10, pct: 3, shares: zeros), point(1800 * 11, pct: 3, shares: [:])]
        #expect(SurfaceStack.slices(from: pts, since: distantPast).isEmpty)
    }

    @Test func pointsWithoutShares_areSkipped() {
        let pts = [point(1800 * 10, pct: 1, shares: liveShares),
                   point(1800 * 11, pct: 2, shares: nil),
                   point(1800 * 12, pct: 3, shares: liveShares)]
        let times = Set(SurfaceStack.slices(from: pts, since: distantPast).map(\.timestamp.timeIntervalSinceReferenceDate))
        #expect(times == Set<TimeInterval>([1800 * 10, 1800 * 12]))
    }

    @Test func lastPointPerBucket_isKept() {
        let pts = [point(1800 * 10 + 60, pct: 1, shares: liveShares),
                   point(1800 * 10 + 900, pct: 2, shares: liveShares)]
        let times = Set(SurfaceStack.slices(from: pts, since: distantPast).map(\.timestamp.timeIntervalSinceReferenceDate))
        #expect(times == Set<TimeInterval>([1800 * 10 + 900]))
    }

    @Test func bucketIDs_dontDependOnSince() {
        let t0: TimeInterval = 1800 * 100
        let pts = [point(t0, pct: 1, shares: liveShares), point(t0 + 2000, pct: 2, shares: liveShares)]
        let a = SurfaceStack.slices(from: pts, since: Date(timeIntervalSinceReferenceDate: t0))
        let b = SurfaceStack.slices(from: pts, since: Date(timeIntervalSinceReferenceDate: t0 - 3600))
        #expect(a == b)
        #expect(a.first?.id == "100-claude_code")
    }

    /// Five-minute samples for an hour, a two-hour gap, then half an hour more.
    private var runsWithAGap: [UsageDataPoint] {
        let t0: TimeInterval = 1800 * 100
        let first = stride(from: t0, through: t0 + 3600, by: 300).map { point($0, pct: 1, shares: liveShares) }
        let second = stride(from: t0 + 10_800, through: t0 + 12_600, by: 300).map { point($0, pct: 2, shares: liveShares) }
        return first + second
    }

    @Test func segments_breakAtGaps() {
        let slices = SurfaceStack.slices(from: runsWithAGap, since: distantPast)
        #expect(Set(slices.map(\.segment)) == [100, 106])
    }

    /// A run keeps its id when the window's start cuts into it, so series
    /// keys never follow the clock.
    @Test func segmentIDs_dontDependOnSince() {
        let all = SurfaceStack.slices(from: runsWithAGap, since: distantPast)
        let cut = SurfaceStack.slices(from: runsWithAGap, since: Date(timeIntervalSinceReferenceDate: 1800 * 101))
        #expect(Set(cut.map(\.segment)) == [100, 106])
        for s in cut { #expect(all.first { $0.id == s.id }?.segment == s.segment) }
    }

    @Test func order_putsUnknownKeysLast_alphabetically() {
        #expect(SurfaceStack.ordered(["other", "zeta", "chat", "claude_widget", "claude_code", "chat"])
                == ["claude_code", "chat", "other", "claude_widget", "zeta"])
    }

    @Test func displayName_fallsBackToKey() throws {
        let breakdown = try decodeUsage(liveUsageJSON).sevenDayBreakdown
        #expect(SurfaceStack.displayName(for: "claude_widget", in: nil) == "Claude Widget")
        #expect(SurfaceStack.displayName(for: "chat", in: breakdown) == "Chats")
    }

    @Test func shortName_usesFixedNames() {
        #expect(SurfaceStack.shortName(for: "claude_duet", in: nil) == "Duet")
        #expect(SurfaceStack.shortName(for: "claude_widget", in: nil) == "Claude Widget")
    }

    @Test func legend_dropsZeroRows_inOrder() throws {
        let breakdown = try #require(try decodeUsage(liveUsageJSON).sevenDayBreakdown)
        #expect(SurfaceStack.legend(breakdown).map(\.key) == ["claude_code", "chat", "cowork", "claude_duet"])
    }
}

// MARK: - Task 4: chart mode + colours

struct ChartModeTests {

    @Test func effectiveMode_fallsBackToTotal_withoutBreakdown() {
        #expect(SevenDayChartMode.effective(saved: .bySurface, hasBreakdown: false) == .total)
        #expect(SevenDayChartMode.effective(saved: .bySurface, hasBreakdown: true) == .bySurface)
        #expect(SevenDayChartMode.effective(saved: .total, hasBreakdown: true) == .total)
    }

    @Test func colors_mapKnownAndCycleUnknown() {
        let c = SurfaceStack.colors(for: ["claude_code", "claude_duet", "a", "b", "c", "d", "e"])
        #expect(c["claude_code"] == .teal)
        #expect(c["claude_duet"] == .orange)
        #expect(c["a"] == .pink)
        #expect(c["e"] == .pink)
    }
}

// MARK: - Task 5: demo data

struct DemoSurfaceTests {

    @Test func demoSnapshot_hasBreakdownAndShares() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for scenario in DemoMode.Scenario.allCases {
            let snap = DemoData.snapshot(for: scenario, now: now)
            let breakdown = try #require(snap.response.sevenDayBreakdown)
            for p in snap.history {
                let shares = try #require(p.surfaceShares)
                #expect(abs(shares.values.reduce(0, +) - 100) < 1e-9)
            }
            let last = try #require(snap.history.last?.surfaceShares)
            #expect(last == Dictionary(uniqueKeysWithValues: breakdown.rows.map { ($0.key, $0.percent) }))

            let again = DemoData.snapshot(for: scenario, now: now)
            #expect(again.history.map(\.surfaceShares) == snap.history.map(\.surfaceShares))
        }
    }

    /// Charts break lines at gaps, so demo history must be one unbroken run
    /// or the 7 Day charts draw only their last few hours.
    @Test func demoHistory_hasNoGaps() {
        let history = DemoData.snapshot(for: .mixed, now: Date(timeIntervalSinceReferenceDate: 800_000_000)).history
        #expect(Set(ChartGaps.runStarts(history.map(\.timestamp))).count == 1)
    }
}

// MARK: - Final review fixes

struct HoverAlignmentTests {

    @Test func annotation_opensAwayFromTheNearestEdge() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let domain = start...start.addingTimeInterval(1000)
        #expect(SurfaceChartView.annotationAlignment(for: start.addingTimeInterval(100), in: domain) == .leading)
        #expect(SurfaceChartView.annotationAlignment(for: start.addingTimeInterval(900), in: domain) == .trailing)
    }
}

struct LegendLabelTests {

    @Test func legendLabel_usesShortNames() throws {
        let breakdown = try decodeUsage(liveUsageJSON).sevenDayBreakdown
        #expect(SurfaceStack.legendLabel(SurfaceRow(key: "claude_duet", displayName: "Claude Duet", percent: 67), in: breakdown) == "Duet 67%")
        #expect(SurfaceStack.legendLabel(SurfaceRow(key: "claude_code", displayName: "Claude Code", percent: 8), in: breakdown) == "Code 8%")
        #expect(SurfaceStack.legendLabel(SurfaceRow(key: "chat", displayName: "Chats", percent: 13), in: breakdown) == "Chats 13%")
    }
}
