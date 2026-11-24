import Testing
import Foundation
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
