import Foundation

/// Incrementally reads new bytes from `*.jsonl` logs under `root`.
/// Streamed messages repeat the same message id with growing counters, so only
/// the increase over the highest count already seen for an id is reported.
public final class UsageScanner {
    public let root: URL
    private var ledger: [String: Int] = [:]
    private let ledgerLimit = 50_000

    public init(root: URL) {
        self.root = root
    }

    /// Marks every existing log as fully read without counting anything, so usage from
    /// while the app was not running is never counted.
    public func fastForward(offsets: inout [String: UInt64]) {
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey])
        else { return }
        let prefix = root.standardizedFileURL.path + "/"
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                offsets[relativeKey(url, prefix: prefix)] = UInt64(size)
            }
        }
    }

    private func relativeKey(_ url: URL, prefix: String) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// `offsets` maps relative file path to the byte offset already consumed.
    /// Events older than `since` are ignored.
    public func scan(offsets: inout [String: UInt64], since: Date) -> [UsageEvent] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return [] }

        if ledger.count > ledgerLimit { ledger.removeAll() }
        let prefix = root.standardizedFileURL.path + "/"
        var events: [UsageEvent] = []

        for case let url as URL in walker where url.pathExtension == "jsonl" {
            let key = relativeKey(url, prefix: prefix)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                let size = values.fileSize.map(UInt64.init)
            else { continue }

            var offset = offsets[key]
            if offset == nil, let modified = values.contentModificationDate, modified < since {
                offsets[key] = size
                continue
            }
            if let current = offset, current > size { offset = 0 }
            let start = offset ?? 0
            guard size > start else { continue }

            guard let consumed = read(url, from: start, since: since, into: &events) else { continue }
            offsets[key] = start + consumed
        }
        return events
    }

    /// Returns bytes consumed (complete lines only), or nil if the file could not be read.
    private func read(_ url: URL, from start: UInt64, since: Date, into events: inout [UsageEvent]) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd(),
            let lastNewline = data.lastIndex(of: 0x0A)
        else { return nil }

        let complete = data[data.startIndex...lastNewline]
        for line in complete.split(separator: 0x0A) {
            guard let parsed = UsageParser.parse(line: Data(line)) else { continue }
            let delta: Int
            if let id = parsed.messageID {
                let seen = ledger[id] ?? 0
                delta = max(0, parsed.tokens - seen)
                ledger[id] = max(seen, parsed.tokens)
            } else {
                delta = parsed.tokens
            }
            if delta > 0, parsed.timestamp >= since {
                events.append(UsageEvent(timestamp: parsed.timestamp, tokens: delta))
            }
        }
        return UInt64(complete.count)
    }
}
