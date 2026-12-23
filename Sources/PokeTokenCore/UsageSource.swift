import Foundation

/// A tool whose local usage records the app can read incrementally. `offsets` holds one
/// read position per source (file offsets for logs, a timestamp cursor for databases).
public protocol UsageSource: AnyObject {
    /// Marks everything already recorded as read, so only usage from now on counts.
    func fastForward(offsets: inout [String: UInt64])
    /// Returns usage recorded since the last call. Events older than `since` are ignored.
    func scan(offsets: inout [String: UInt64], since: Date) -> [UsageEvent]
}

extension UsageScanner: UsageSource {}
