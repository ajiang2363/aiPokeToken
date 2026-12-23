import Foundation

public struct UsageEvent: Equatable {
    public let timestamp: Date
    public let tokens: Int
}

/// Extracts token counts from Claude Code JSONL log lines. Prompt and response
/// content is never decoded, only the `usage` counters.
enum UsageParser {
    private struct Line: Decodable {
        let timestamp: String?
        let message: Message?
    }

    private struct Message: Decodable {
        let id: String?
        let model: String?
        let usage: Usage?
    }

    private struct Usage: Decodable {
        let input_tokens: Int?
        let output_tokens: Int?
        let cache_creation_input_tokens: Int?
    }

    struct Parsed {
        let messageID: String?
        let timestamp: Date
        let tokens: Int
    }

    private static let usageMarker = Data("\"usage\"".utf8)

    static func parse(line: Data) -> Parsed? {
        guard line.range(of: usageMarker) != nil,
            let decoded = try? JSONDecoder().decode(Line.self, from: line),
            let message = decoded.message,
            let usage = message.usage,
            message.model != "<synthetic>",
            let stamp = decoded.timestamp,
            let date = parseDate(stamp)
        else { return nil }
        // Cache reads are excluded: they re-count the whole context every turn.
        let tokens = (usage.input_tokens ?? 0) + (usage.output_tokens ?? 0)
            + (usage.cache_creation_input_tokens ?? 0)
        guard tokens > 0 else { return nil }
        return Parsed(messageID: message.id, timestamp: date, tokens: tokens)
    }

    private static func parseDate(_ string: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: string) { return date }
        return ISO8601DateFormatter().date(from: string)
    }
}
