import Foundation

/// Persists a rolling 7-day log of UsageDataPoints to disk.
///
/// Storage location: ~/Library/Caches/<bundleID>/usage_history.json
final class HistoryService {

    private static let maxAge: TimeInterval = 7 * 24 * 3600

    private(set) var points: [UsageDataPoint] = []

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    /// The file is re-read on every append, so decoding must be cheap: one
    /// pair of formatters for the whole file, whole seconds (what the encoder
    /// writes) tried first. Making two formatters per date and trying
    /// fractional seconds first took ~2 s for a week at 2-minute polls.
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        let whole = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        d.dateDecodingStrategy = .custom { dec in
            let str = try dec.singleValueContainer().decode(String.self)
            if let date = whole.date(from: str) ?? fractional.date(from: str) { return date }
            throw DecodingError.dataCorruptedError(
                in: try dec.singleValueContainer(),
                debugDescription: "Cannot parse date: \(str)"
            )
        }
        return d
    }()

    private let historyURL: URL
    /// The file's modification date as of our last read or write. If it still
    /// matches, nobody else has written and append needn't re-read.
    private var knownModificationDate: Date?

    // MARK: - Init

    init(fileURL: URL = HistoryService.defaultURL) {
        historyURL = fileURL
        knownModificationDate = modificationDate()
        points = loadFromDisk().filter {
            Date().timeIntervalSince($0.timestamp) <= Self.maxAge
        }
    }

    // MARK: - Public API

    /// Merges with what's on disk before saving: another copy of the app (an
    /// Xcode build beside the installed one) may have written since we
    /// loaded, and overwriting would drop its points.
    func append(from response: UsageResponse) {
        let now = Date()
        let onDisk = modificationDate() == knownModificationDate ? [] : loadFromDisk()
        var byID: [UUID: UsageDataPoint] = [:]
        for p in onDisk + points + [UsageDataPoint(response: response, at: now)] {
            byID[p.id] = p
        }
        points = byID.values
            .filter { now.timeIntervalSince($0.timestamp) <= Self.maxAge }
            .sorted { $0.timestamp < $1.timestamp }
        saveToDisk()
    }

    // MARK: - Private

    private func loadFromDisk() -> [UsageDataPoint] {
        guard
            let data    = try? Data(contentsOf: historyURL),
            let decoded = try? decoder.decode([UsageDataPoint].self, from: data)
        else { return [] }
        return decoded
    }

    private func saveToDisk() {
        guard let data = try? encoder.encode(points) else { return }
        try? data.write(to: historyURL, options: .atomic)
        knownModificationDate = modificationDate()
    }

    private func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: historyURL.path))?[.modificationDate] as? Date
    }

    static let defaultURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent(
            Bundle.main.bundleIdentifier ?? "com.claudeusage"
        )
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("usage_history.json")
    }()
}
