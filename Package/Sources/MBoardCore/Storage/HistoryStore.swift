import Foundation

public struct HistoryDaySection: Identifiable, Equatable, Sendable {
    public let id: Date
    public let title: String
    public let records: [DictationRecord]

    public init(dayStart: Date, title: String, records: [DictationRecord]) {
        self.id = dayStart
        self.title = title
        self.records = records
    }
}

public actor HistoryStore {
    private let fileURL: URL
    private let maxRecords: Int
    private var records: [DictationRecord] = []
    private var loaded = false

    public init(fileURL: URL = MBoardPaths.historyFileURL, maxRecords: Int = 500) {
        self.fileURL = fileURL
        self.maxRecords = max(1, maxRecords)
    }

    public func allRecords() -> [DictationRecord] {
        ensureLoaded()
        return records
    }

    public func append(_ record: DictationRecord) {
        ensureLoaded()
        records.insert(record, at: 0)
        if records.count > maxRecords {
            records.removeLast(records.count - maxRecords)
        }
        persist()
    }

    public func delete(id: UUID) {
        ensureLoaded()
        records.removeAll { $0.id == id }
        persist()
    }

    public func clearAll() {
        ensureLoaded()
        records.removeAll()
        persist()
    }

    public static func groupByDay(
        _ records: [DictationRecord],
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> [HistoryDaySection] {
        let grouped = Dictionary(grouping: records) { record in
            calendar.startOfDay(for: record.createdAt)
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none

        return grouped.keys.sorted(by: >).map { day in
            let title: String
            if calendar.isDate(day, inSameDayAs: now) {
                title = "Today"
            } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                      calendar.isDate(day, inSameDayAs: yesterday) {
                title = "Yesterday"
            } else {
                title = formatter.string(from: day)
            }
            let dayRecords = (grouped[day] ?? []).sorted { $0.createdAt > $1.createdAt }
            return HistoryDaySection(dayStart: day, title: title, records: dayRecords)
        }
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL)
        else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([DictationRecord].self, from: data) {
            self.records = decoded.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
