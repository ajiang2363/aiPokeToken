import Foundation

public struct Companion: Codable, Equatable {
    public var speciesID: String
    public var shiny: Bool
    public var tokensInForm: Int
    /// Item id currently held, if any.
    public var heldItem: String?

    public var isHoldingEverstone: Bool { heldItem == Item.everstoneID }
}

/// One party or box entry: an egg with its hatch progress, or a hatched companion.
public enum PartySlot: Equatable {
    case egg(tokens: Int)
    case companion(Companion)
}

extension PartySlot: Codable {
    private enum CodingKeys: String, CodingKey { case egg, companion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let tokens = try c.decodeIfPresent(Int.self, forKey: .egg) {
            self = .egg(tokens: tokens)
        } else {
            self = .companion(try c.decode(Companion.self, forKey: .companion))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .egg(let tokens): try c.encode(tokens, forKey: .egg)
        case .companion(let companion): try c.encode(companion, forKey: .companion)
        }
    }
}

/// A final form stored away for good.
public struct StoredEntry: Codable, Equatable {
    public var speciesID: String
    public var shiny: Bool
    public var graduatedAt: Date
}

/// A species the player has owned at some point.
public struct DexEntry: Codable, Equatable {
    public var firstOwnedAt: Date
    /// True once a shiny of this species has been owned.
    public var shiny: Bool
}

public struct GameState: Codable, Equatable {
    public static let maxParty = 6

    public var startedAt: Date
    /// Bytes already consumed per log file.
    public var offsets: [String: UInt64] = [:]
    /// Tokens per local day, keyed `yyyy-MM-dd`.
    public var daily: [String: Int] = [:]
    public var totalTokens = 0
    /// Up to `maxParty` entries; the first is the lead shown in the menu bar.
    public var party: [PartySlot] = [.egg(tokens: 0)]
    /// Stored entries that keep their progress until withdrawn.
    public var box: [PartySlot] = []
    /// Final forms stored away; stored under the `pokedex` key for older save files.
    public var storedAway: [StoredEntry] = []
    /// Every species ever owned, by species id.
    public var dex: [String: DexEntry] = [:]
    public var rngState: UInt64
    /// Tokens spent in the shop. The wallet is earned tokens minus this.
    public var spentTokens = 0
    /// Item id -> count owned.
    public var bag: [String: Int] = [:]

    public var wallet: Int { totalTokens - spentTokens }
    public var isPartyFull: Bool { party.count >= Self.maxParty }

    public init(startedAt: Date, rngSeed: UInt64 = .random(in: .min ... .max)) {
        self.startedAt = startedAt
        self.rngState = rngSeed
    }

    private enum CodingKeys: String, CodingKey {
        case startedAt, offsets, daily, totalTokens, party, box, rngState, spentTokens, bag, dex
        case storedAway = "pokedex"
        // Single-companion fields from before the party existed; read only.
        case eggTokens, companion
    }

    // Fields added after the first release decode as empty so older state files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        offsets = try c.decode([String: UInt64].self, forKey: .offsets)
        daily = try c.decode([String: Int].self, forKey: .daily)
        totalTokens = try c.decode(Int.self, forKey: .totalTokens)
        storedAway = try c.decode([StoredEntry].self, forKey: .storedAway)
        rngState = try c.decode(UInt64.self, forKey: .rngState)
        spentTokens = try c.decodeIfPresent(Int.self, forKey: .spentTokens) ?? 0
        bag = try c.decodeIfPresent([String: Int].self, forKey: .bag) ?? [:]
        box = try c.decodeIfPresent([PartySlot].self, forKey: .box) ?? []
        if let party = try c.decodeIfPresent([PartySlot].self, forKey: .party) {
            self.party = party
        } else if let companion = try c.decodeIfPresent(Companion.self, forKey: .companion) {
            party = [.companion(companion)]
        } else {
            party = [.egg(tokens: try c.decodeIfPresent(Int.self, forKey: .eggTokens) ?? 0)]
        }
        if let dex = try c.decodeIfPresent([String: DexEntry].self, forKey: .dex) {
            self.dex = dex
        } else {
            registerEverythingOwned()
        }
    }

    /// Registers what the save already holds, for files from before the dex existed.
    private mutating func registerEverythingOwned() {
        for slot in party + box {
            if case .companion(let companion) = slot {
                register(companion.speciesID, shiny: companion.shiny, at: startedAt)
            }
        }
        for entry in storedAway { register(entry.speciesID, shiny: entry.shiny, at: entry.graduatedAt) }
    }

    public mutating func register(_ speciesID: String, shiny: Bool, at date: Date = Date()) {
        if var entry = dex[speciesID] {
            entry.shiny = entry.shiny || shiny
            dex[speciesID] = entry
        } else {
            dex[speciesID] = DexEntry(firstOwnedAt: date, shiny: shiny)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(offsets, forKey: .offsets)
        try c.encode(daily, forKey: .daily)
        try c.encode(totalTokens, forKey: .totalTokens)
        try c.encode(party, forKey: .party)
        try c.encode(box, forKey: .box)
        try c.encode(storedAway, forKey: .storedAway)
        try c.encode(dex, forKey: .dex)
        try c.encode(rngState, forKey: .rngState)
        try c.encode(spentTokens, forKey: .spentTokens)
        try c.encode(bag, forKey: .bag)
    }

    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func tokens(on date: Date, calendar: Calendar = .current) -> Int {
        daily[Self.dayKey(date, calendar: calendar)] ?? 0
    }

    public mutating func record(_ events: [UsageEvent], calendar: Calendar = .current) {
        for event in events {
            daily[Self.dayKey(event.timestamp, calendar: calendar), default: 0] += event.tokens
            totalTokens += event.tokens
        }
        if daily.count > 60 {
            for key in daily.keys.sorted().dropLast(60) { daily[key] = nil }
        }
    }
}
