import Foundation
import SQLite3
import Testing

@testable import PokeTokenCore

private func logLine(id: String, output: Int, at stamp: String = "2026-11-17T10:00:00.000Z", model: String = "claude-x") -> String {
    #"{"type":"assistant","timestamp":"\#(stamp)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":10,"output_tokens":\#(output),"cache_creation_input_tokens":5,"cache_read_input_tokens":999}}}"#
}

private func makeCatalog() throws -> SpeciesCatalog {
    try SpeciesCatalog.bundled()
}

private func companion(_ id: String, shiny: Bool = false, tokens: Int = 0) -> PartySlot {
    .companion(Companion(speciesID: id, shiny: shiny, tokensInForm: tokens))
}

/// A state whose party is exactly `party`, with `tokens` earned.
private func makeState(party: [PartySlot], tokens: Int = 0, seed: UInt64 = 1) -> GameState {
    var state = GameState(startedAt: Date(), rngSeed: seed)
    state.party = party
    state.totalTokens = tokens
    return state
}

/// A throwaway OpenCode-shaped database: the `message` table, plus `session_message` when `v2`.
private final class FakeOpenCodeDB {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var url: URL { dir.appendingPathComponent("opencode.db") }
    private var db: OpaquePointer?

    init(wal: Bool = false, v2: Bool = false) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        if wal { run("PRAGMA journal_mode=WAL") }
        run("CREATE TABLE message (id text PRIMARY KEY, session_id text NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL)")
        if v2 {
            run("CREATE TABLE session_message (id text PRIMARY KEY, session_id text NOT NULL, type text NOT NULL, seq integer NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL)")
        }
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: dir)
    }

    func exec(_ sql: String) { run(sql) }

    private func run(_ sql: String) {
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
            Issue.record("sqlite: \(error.map { String(cString: $0) } ?? "unknown")")
        }
    }

    /// Writes an assistant message with token counts, or a user message when `tokens` is nil.
    func put(_ id: String, updated: Int64, input: Int = 0, output: Int = 0, reasoning: Int = 0,
             cacheRead: Int = 0, cacheWrite: Int = 0, tokens: Bool = true) {
        let data = tokens
            ? #"{"role":"assistant","tokens":{"total":1,"input":\#(input),"output":\#(output),"reasoning":\#(reasoning),"cache":{"read":\#(cacheRead),"write":\#(cacheWrite)}},"text":"secret prompt"}"#
            : #"{"role":"user","text":"secret prompt"}"#
        run("INSERT OR REPLACE INTO message VALUES ('\(id)', 's', \(updated), \(updated), '\(data)')")
    }
}

extension FakeOpenCodeDB {
    /// Writes an OpenCode 2.x `session_message` row; its usage has no `total`.
    func putV2(_ id: String, updated: Int64, type: String = "assistant", input: Int = 0, output: Int = 0,
               reasoning: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        let data = type == "assistant"
            ? #"{"tokens":{"input":\#(input),"output":\#(output),"reasoning":\#(reasoning),"cache":{"read":\#(cacheRead),"write":\#(cacheWrite)}},"text":"secret"}"#
            : #"{"text":"secret prompt"}"#
        exec("INSERT OR REPLACE INTO session_message VALUES ('\(id)', 's', '\(type)', \(updated), \(updated), \(updated), '\(data)')")
    }
}

@Suite struct OpenCodeScannerTests {
    private func total(_ events: [UsageEvent]) -> Int { events.map(\.tokens).reduce(0, +) }

    @Test func countsInputOutputReasoningAndCacheWritesButNotCacheReadsOrUserMessages() throws {
        let fake = try FakeOpenCodeDB()
        fake.put("a1", updated: 1_000, input: 10, output: 20, reasoning: 5, cacheRead: 99_999, cacheWrite: 3)
        fake.put("u1", updated: 1_001, tokens: false)
        let scanner = OpenCodeScanner(databaseURL: fake.url)
        var offsets: [String: UInt64] = [:]
        let events = scanner.scan(offsets: &offsets, since: .distantPast)
        #expect(total(events) == 38)
        #expect(events.first?.timestamp == Date(timeIntervalSince1970: 1))
        #expect(offsets[OpenCodeScanner.cursorKey] == 1_001 - 1)  // newest row with usage
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)
    }

    @Test func streamedMessagesReportOnlyTheirGrowth() throws {
        let fake = try FakeOpenCodeDB()
        let scanner = OpenCodeScanner(databaseURL: fake.url)
        var offsets: [String: UInt64] = [:]
        fake.put("a1", updated: 1_000, input: 10)
        #expect(total(scanner.scan(offsets: &offsets, since: .distantPast)) == 10)
        fake.put("a1", updated: 2_000, input: 10, output: 40)
        #expect(total(scanner.scan(offsets: &offsets, since: .distantPast)) == 40)
        fake.put("a1", updated: 3_000, input: 10, output: 40)  // rewritten, unchanged
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)
    }

    @Test func fastForwardSkipsExistingUsageAndOnlyCountsLaterGrowth() throws {
        let fake = try FakeOpenCodeDB()
        fake.put("done", updated: 1_000, input: 500)
        fake.put("streaming", updated: 2_000, input: 100)
        let scanner = OpenCodeScanner(databaseURL: fake.url)
        var offsets: [String: UInt64] = [:]
        scanner.fastForward(offsets: &offsets)
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)

        fake.put("streaming", updated: 3_000, input: 100, output: 30)  // grew after launch
        fake.put("fresh", updated: 3_001, input: 7)
        #expect(total(scanner.scan(offsets: &offsets, since: .distantPast)) == 37)
    }

    @Test func ignoresEventsBeforeStartAndWorksWithWriteAheadLogging() throws {
        let fake = try FakeOpenCodeDB(wal: true)  // like OpenCode: the connection stays open
        fake.put("old", updated: 1_000, input: 5)
        fake.put("new", updated: 5_000_000, input: 9)
        let scanner = OpenCodeScanner(databaseURL: fake.url)
        var offsets: [String: UInt64] = [:]
        let since = Date(timeIntervalSince1970: 4_000)
        #expect(total(scanner.scan(offsets: &offsets, since: since)) == 9)
        #expect(!scanner.existsButUnreadable)
    }

    @Test func readsOpenCodeTwoSessionMessagesAlongsideLegacyMessages() throws {
        let fake = try FakeOpenCodeDB(v2: true)
        fake.put("old", updated: 1_000, input: 4)
        fake.putV2("v1", updated: 2_000, input: 10, output: 20, reasoning: 5, cacheRead: 99_999, cacheWrite: 3)
        fake.putV2("u1", updated: 2_001, type: "user")
        let scanner = OpenCodeScanner(databaseURL: fake.url)
        var offsets: [String: UInt64] = [:]
        #expect(total(scanner.scan(offsets: &offsets, since: .distantPast)) == 42)
        #expect(offsets[OpenCodeScanner.sessionCursorKey] == 2_000)
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)

        fake.putV2("v1", updated: 3_000, input: 10, output: 50, reasoning: 5, cacheWrite: 3)  // streamed
        #expect(total(scanner.scan(offsets: &offsets, since: .distantPast)) == 30)

        let restarted = OpenCodeScanner(databaseURL: fake.url)
        restarted.fastForward(offsets: &offsets)
        #expect(restarted.scan(offsets: &offsets, since: .distantPast).isEmpty)
        fake.putV2("v2", updated: 4_000, input: 7)
        #expect(total(restarted.scan(offsets: &offsets, since: .distantPast)) == 7)
    }

    @Test func missingDatabaseIsQuietlyIgnored() throws {
        let scanner = OpenCodeScanner(databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/opencode.db"))
        var offsets: [String: UInt64] = [:]
        scanner.fastForward(offsets: &offsets)
        #expect(offsets.isEmpty && scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)
        #expect(!scanner.existsButUnreadable)
    }
}

@Suite struct ScannerTests {
    @Test func dedupesStreamedMessagesAndSkipsCacheReadsAndSynthetic() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("proj"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("proj/a.jsonl")
        let lines = [
            logLine(id: "m1", output: 20),  // 35
            logLine(id: "m1", output: 50),  // grows to 65, delta 30
            logLine(id: "m2", output: 0, model: "<synthetic>"),
            #"{"type":"user","message":"plain string"}"#,
        ].joined(separator: "\n") + "\n"
        try lines.write(to: file, atomically: true, encoding: .utf8)

        let scanner = UsageScanner(root: dir)
        var offsets: [String: UInt64] = [:]
        let events = scanner.scan(offsets: &offsets, since: .distantPast)
        #expect(events.map(\.tokens).reduce(0, +) == 65)

        // Appending a partial line is not consumed until it is complete.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        handle.write(Data(logLine(id: "m3", output: 5).prefix(30).utf8))
        try handle.close()
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)

        try lines.appending(logLine(id: "m3", output: 5) + "\n").write(to: file, atomically: true, encoding: .utf8)
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).map(\.tokens) == [20])
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)
    }

    @Test func fastForwardSkipsExistingUsageButCountsNewUsage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.jsonl")
        let existing = logLine(id: "while-closed", output: 100) + "\n"
        try existing.write(to: file, atomically: true, encoding: .utf8)

        let scanner = UsageScanner(root: dir)
        var offsets: [String: UInt64] = [:]
        scanner.fastForward(offsets: &offsets)
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).isEmpty)

        try existing.appending(logLine(id: "while-open", output: 7) + "\n").write(to: file, atomically: true, encoding: .utf8)
        try (logLine(id: "new-file", output: 1) + "\n").write(
            to: dir.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        #expect(scanner.scan(offsets: &offsets, since: .distantPast).map(\.tokens).sorted() == [16, 22])
    }

    @Test func ignoresEventsBeforeStart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try (logLine(id: "old", output: 1, at: "2026-01-01T00:00:00.000Z") + "\n")
            .write(to: dir.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        var offsets: [String: UInt64] = [:]
        let since = ISO8601DateFormatter().date(from: "2026-11-17T00:00:00Z")!
        #expect(UsageScanner(root: dir).scan(offsets: &offsets, since: since).isEmpty)
    }
}

@Suite struct EngineTests {
    @Test func hatchesAndEvolvesThenStopsAtFinalForm() throws {
        let catalog = try makeCatalog()
        let engine = GameEngine(catalog: catalog)
        var state = GameState(startedAt: Date(), rngSeed: 42)

        let events = engine.apply(tokens: 2_000_000_000, to: &state)
        guard case .hatched = events.first else { Issue.record("expected hatch first"); return }
        for event in events {
            if case .evolved(let from, let to) = event {
                #expect(catalog[from]?.evolvesTo.contains(to) == true)
            }
        }
        // Growth stops at a final form or a form waiting for an item; nothing graduates by itself.
        guard case .companion(let finalSlot) = state.party[0], let species = catalog[finalSlot.speciesID] else {
            Issue.record("expected a hatched companion"); return
        }
        #expect(species.tokenEvolutions.isEmpty)
        #expect(state.storedAway.isEmpty)
    }

    @Test func partialProgressDoesNotHatch() throws {
        let catalog = try makeCatalog()
        var state = GameState(startedAt: Date(), rngSeed: 1)
        let events = GameEngine(catalog: catalog).apply(tokens: catalog.eggTokens - 1, to: &state)
        #expect(events.isEmpty)
        #expect(state.party == [.egg(tokens: catalog.eggTokens - 1)])
    }

    @Test func sameSeedHatchesSameSpecies() throws {
        let catalog = try makeCatalog()
        var a = GameState(startedAt: Date(), rngSeed: 7)
        var b = GameState(startedAt: Date(), rngSeed: 7)
        _ = GameEngine(catalog: catalog).apply(tokens: catalog.eggTokens, to: &a)
        _ = GameEngine(catalog: catalog).apply(tokens: catalog.eggTokens, to: &b)
        #expect(a.party == b.party)
        if case .egg = a.party[0] { Issue.record("expected a hatch") }
    }

    @Test func eggsOnlyHatchFirstStageForms() throws {
        let catalog = try makeCatalog()
        let evolvedInto = Set(catalog.species.flatMap(\.evolvesTo))
        for seed in 0..<500 {
            var state = GameState(startedAt: Date(), rngSeed: UInt64(seed))
            let events = GameEngine(catalog: catalog).apply(tokens: catalog.eggTokens, to: &state)
            guard case .hatched(let id, _) = events.first else { Issue.record("no hatch for seed \(seed)"); return }
            #expect(!evolvedInto.contains(id), "\(id) is an evolution")
        }
        let hatchable = Set(catalog.hatchable.map(\.id))
        #expect(hatchable.isSuperset(of: ["pichu", "cleffa", "igglybuff", "tyrogue", "smoochum", "elekid", "magby", "munchlax", "mime-jr", "happiny", "porygon"]))
        #expect(hatchable.isDisjoint(with: ["pikachu", "clefairy", "jigglypuff", "jynx", "mr-mime", "chansey", "hitmonlee", "hitmonchan", "electabuzz", "magmar", "snorlax", "porygon2", "porygon-z"]))
        #expect(catalog.hatchable.contains { $0.id == "eevee" } && !catalog.hatchable.contains { $0.id == "jolteon" })
    }

    @Test func catalogIsConsistent() throws {
        let catalog = try makeCatalog()
        for species in catalog.species {
            for next in species.evolvesTo { #expect(catalog[next] != nil) }
            // Only forms that evolve by tokens have a token threshold.
            #expect(species.tokenEvolutions.isEmpty ? species.tokensToAdvance == 0 : species.tokensToAdvance > 0, "\(species.id)")
        }
        #expect(!catalog.hatchable.isEmpty)
        #expect(catalog.hatchable.allSatisfy { h in !catalog.species.contains(where: { s in s.evolvesTo.contains(h.id) }) })
        #expect(catalog.eggPrice > 0)
        #expect((1..<100).contains(catalog.repeatWeightPercent))
    }
}

@Suite struct PartyTests {
    @Test func tokensSplitEvenlyAmongGrowersOnly() throws {
        let catalog = try makeCatalog()
        let engine = GameEngine(catalog: catalog)
        let egg = catalog.eggTokens
        // Final form and item-gated forms are skipped; the two eggs share the tokens.
        var state = makeState(party: [companion("charizard"), .egg(tokens: 0), companion("eevee"), .egg(tokens: 0)])
        let events = engine.apply(tokens: egg * 2, to: &state)
        #expect(events.count == 2)
        #expect(state.party[0] == companion("charizard"))
        #expect(state.party[2] == companion("eevee"))
        for index in [1, 3] {
            if case .egg = state.party[index] { Issue.record("slot \(index) should have hatched") }
        }
    }

    @Test func oddSplitDistributesEveryToken() throws {
        let catalog = try makeCatalog()
        var state = makeState(party: [.egg(tokens: 0), .egg(tokens: 0), .egg(tokens: 0)])
        _ = GameEngine(catalog: catalog).apply(tokens: 100, to: &state)
        #expect(state.party == [.egg(tokens: 34), .egg(tokens: 33), .egg(tokens: 33)])
    }

    @Test func buyingEggsNeedsTokensAndOverflowsToTheBox() throws {
        let catalog = try makeCatalog()
        let engine = GameEngine(catalog: catalog)
        var state = makeState(party: [.egg(tokens: 0)], tokens: catalog.eggPrice * 10)
        #expect(try engine.buyEgg(state: &state) == .party)
        #expect(state.party.count == 2 && state.wallet == catalog.eggPrice * 9)
        while !state.isPartyFull { try engine.buyEgg(state: &state) }
        #expect(state.party.count == GameState.maxParty && state.box.isEmpty)
        #expect(try engine.buyEgg(state: &state) == .box)
        #expect(state.party.count == GameState.maxParty && state.box == [.egg(tokens: 0)])
        #expect(state.wallet == catalog.eggPrice * 4)  // 10 eggs' worth, 6 bought

        var poor = makeState(party: [.egg(tokens: 0)], tokens: catalog.eggPrice - 1)
        #expect(throws: ShopError.insufficientTokens) { try engine.buyEgg(state: &poor) }
        #expect(poor.party.count == 1 && poor.spentTokens == 0)
    }

    @Test func boxKeepsProgressAndWithdrawNeedsRoom() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [companion("charmander", tokens: 5_000_000), .egg(tokens: 7)])
        try engine.storeInBox(slot: 0, state: &state)
        #expect(state.party == [.egg(tokens: 7)])
        #expect(state.box == [companion("charmander", tokens: 5_000_000)])
        // Boxed entries do not grow.
        _ = engine.apply(tokens: 10, to: &state)
        #expect(state.box == [companion("charmander", tokens: 5_000_000)])

        #expect(throws: PartyError.lastPartyMember) { try engine.storeInBox(slot: 0, state: &state) }
        try engine.withdraw(boxIndex: 0, state: &state)
        #expect(state.party.last == companion("charmander", tokens: 5_000_000) && state.box.isEmpty)

        var full = makeState(party: Array(repeating: .egg(tokens: 0), count: GameState.maxParty))
        full.box = [companion("mew")]
        #expect(throws: PartyError.partyFull) { try engine.withdraw(boxIndex: 0, state: &full) }
        #expect(throws: PartyError.invalidSlot) { try engine.withdraw(boxIndex: 5, state: &full) }
    }

    @Test func onlyFinalFormsCanBeStoredAway() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [companion("charmeleon"), companion("charizard", shiny: true), .egg(tokens: 0)])
        #expect(throws: PartyError.notFinalForm) { _ = try engine.storeAway(slot: 0, state: &state) }
        #expect(throws: PartyError.notFinalForm) { _ = try engine.storeAway(slot: 2, state: &state) }
        let event = try engine.storeAway(slot: 1, state: &state)
        #expect(event == .graduated(speciesID: "charizard", shiny: true))
        #expect(state.storedAway.map(\.speciesID) == ["charizard"] && state.storedAway[0].shiny)
        #expect(state.party.count == 2)
    }

    @Test func storingAwayTheLastMemberStartsAFreshEgg() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [companion("mewtwo")])
        _ = try engine.storeAway(slot: 0, state: &state)
        #expect(state.party == [.egg(tokens: 0)] && state.storedAway.count == 1)
    }

    @Test func releasingRemovesFromBoxKeepsDexAndReturnsHeldItem() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [.egg(tokens: 0), companion("mew")])
        let holder = PartySlot.companion(Companion(speciesID: "eevee", shiny: false, tokensInForm: 0, heldItem: Item.everstoneID))
        state.box = [companion("charmander"), holder, .egg(tokens: 3)]
        state.register("eevee", shiny: false)

        let released = try engine.release(boxIndex: 1, state: &state)
        #expect(released == holder)
        #expect(state.box == [companion("charmander"), .egg(tokens: 3)])
        #expect(state.bag[Item.everstoneID] == 1)
        #expect(state.dex["eevee"] != nil)  // still registered, so a repeat stays rare
        #expect(state.party.count == 2)  // the party is never touched

        #expect(throws: PartyError.invalidSlot) { try engine.release(boxIndex: 2, state: &state) }
        #expect(state.box.count == 2)
    }

    @Test func makeLeadMovesSlotToFront() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [.egg(tokens: 1), companion("mew"), companion("eevee")])
        try engine.makeLead(slot: 2, state: &state)
        #expect(state.party == [companion("eevee"), .egg(tokens: 1), companion("mew")])
        #expect(throws: PartyError.invalidSlot) { try engine.makeLead(slot: 3, state: &state) }
    }
}

@Suite struct NewGameTests {
    @Test func firstLaunchStartsAtZeroWithAGiftedEgg() throws {
        let state = GameState(startedAt: Date())
        #expect(state.party == [.egg(tokens: 0)])
        #expect(state.totalTokens == 0 && state.wallet == 0)
        #expect(state.box.isEmpty && state.storedAway.isEmpty && state.bag.isEmpty)
        // Missing state file means a brand new game, so the same gift applies.
        let missing = StateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/state.json"))
        #expect(missing.load() == nil)
    }
}

@Suite struct EverstoneTests {
    private func setup(_ party: [PartySlot], bag: [String: Int] = [:]) throws -> (GameEngine, GameState) {
        var state = makeState(party: party, tokens: 100_000_000)
        state.bag = bag
        return (GameEngine(catalog: try makeCatalog()), state)
    }

    private func holding(_ id: String) -> PartySlot {
        .companion(Companion(speciesID: id, shiny: false, tokensInForm: 0, heldItem: Item.everstoneID))
    }

    @Test func everstoneIsAShopItem() throws {
        let catalog = try makeCatalog()
        let item = try #require(catalog.item(Item.everstoneID))
        #expect(item.isHoldable && item.price == 20_000_000)
        #expect(catalog.items.filter(\.isHoldable).count == 1)
    }

    @Test func holderGetsNoTokensAndNeverEvolves() throws {
        let (engine, _) = try setup([])
        var state = makeState(party: [holding("charmander"), .egg(tokens: 0)])
        let events = engine.apply(tokens: 1_000_000_000, to: &state)
        #expect(state.party[0] == holding("charmander"))  // untouched: no progress, no evolution
        #expect(events.allSatisfy { if case .evolved(let from, _) = $0 { from != "charmander" } else { true } })
        if case .egg = state.party[1] { Issue.record("the other party member should have received every token") }

        var alone = makeState(party: [holding("charmander")])
        #expect(engine.apply(tokens: 1_000_000_000, to: &alone).isEmpty)
        #expect(alone.party == [holding("charmander")])
    }

    @Test func holderCannotEvolveWithItems() throws {
        var (engine, state) = try setup([holding("eevee")], bag: ["thunder-stone": 1])
        #expect(throws: ShopError.holdingEverstone) { _ = try engine.use("thunder-stone", slot: 0, state: &state) }
        #expect(state.bag["thunder-stone"] == 1 && state.party == [holding("eevee")])
    }

    @Test func giveAndTakeMoveTheItemBetweenBagAndPokemon() throws {
        var (engine, state) = try setup([.egg(tokens: 0), companion("charmander")], bag: [Item.everstoneID: 1])
        #expect(throws: PartyError.notACompanion) { try engine.give(Item.everstoneID, slot: 0, state: &state) }
        #expect(throws: PartyError.notHoldable) { try engine.give("fire-stone", slot: 1, state: &state) }
        try engine.give(Item.everstoneID, slot: 1, state: &state)
        #expect(state.party[1] == holding("charmander") && state.bag[Item.everstoneID] == nil)
        #expect(throws: ShopError.notInBag) { try engine.give(Item.everstoneID, slot: 1, state: &state) }

        state.bag[Item.everstoneID] = 1
        #expect(throws: PartyError.alreadyHolding) { try engine.give(Item.everstoneID, slot: 1, state: &state) }
        try engine.take(slot: 1, state: &state)
        #expect(state.party[1] == companion("charmander") && state.bag[Item.everstoneID] == 2)
        #expect(throws: PartyError.nothingHeld) { try engine.take(slot: 1, state: &state) }

        // The item survives a trip through the box, and growth resumes once it is taken back.
        try engine.give(Item.everstoneID, slot: 1, state: &state)
        try engine.storeInBox(slot: 1, state: &state)
        #expect(state.box == [holding("charmander")])
    }

    @Test func storingAwayReturnsTheHeldItemToTheBag() throws {
        var (engine, state) = try setup([holding("charizard"), .egg(tokens: 0)])
        _ = try engine.storeAway(slot: 0, state: &state)
        #expect(state.bag[Item.everstoneID] == 1 && state.storedAway.count == 1)
    }
}

@Suite struct DexTests {
    @Test func everySpeciesPassedThroughIsRegistered() throws {
        let catalog = try makeCatalog()
        var state = GameState(startedAt: Date(), rngSeed: 42)
        #expect(state.dex.isEmpty)
        let events = GameEngine(catalog: catalog).apply(tokens: 2_000_000_000, to: &state)
        var expected = Set<String>()
        for event in events {
            switch event {
            case .hatched(let id, _): expected.insert(id)
            case .evolved(_, let to): expected.insert(to)
            case .graduated: break
            }
        }
        #expect(expected.count > 1 && Set(state.dex.keys) == expected)
    }

    @Test func itemEvolutionRegistersAndShinyIsRemembered() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [companion("eevee", shiny: true)])
        state.bag = ["fire-stone": 1]
        _ = try engine.use("fire-stone", slot: 0, state: &state)
        #expect(state.dex["flareon"]?.shiny == true)

        state.register("flareon", shiny: false)
        #expect(state.dex["flareon"]?.shiny == true)  // never downgraded
        let first = state.dex["flareon"]?.firstOwnedAt
        state.register("flareon", shiny: false, at: .distantFuture)
        #expect(state.dex["flareon"]?.firstOwnedAt == first)
    }

    @Test func olderSavesRegisterWhatTheyAlreadyOwn() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = #"{"startedAt":"2026-11-17T05:00:00Z","offsets":{},"daily":{},"totalTokens":5,"rngState":1,"#
            + #""party":[{"companion":{"speciesID":"charmeleon","shiny":true,"tokensInForm":1}},{"egg":4}],"#
            + #""box":[{"companion":{"speciesID":"eevee","shiny":false,"tokensInForm":0}}],"#
            + #""pokedex":[{"speciesID":"mewtwo","shiny":false,"graduatedAt":"2026-11-10T00:00:00Z"}]}"#
        let state = try decoder.decode(GameState.self, from: Data(json.utf8))
        #expect(Set(state.dex.keys) == ["charmeleon", "eevee", "mewtwo"])
        #expect(state.dex["charmeleon"]?.shiny == true && state.dex["eevee"]?.shiny == false)
        #expect(state.storedAway.map(\.speciesID) == ["mewtwo"])
    }
}

@Suite struct RepeatTests {
    private func hatch(seed: UInt64, dex: [String: DexEntry], catalog: SpeciesCatalog) -> String? {
        var state = GameState(startedAt: Date(), rngSeed: seed)
        state.dex = dex
        let events = GameEngine(catalog: catalog).apply(tokens: catalog.eggTokens, to: &state)
        if case .hatched(let id, _) = events.first { return id }
        return nil
    }

    @Test func alreadyHatchedSpeciesAreRareButStillPossible() throws {
        let catalog = try makeCatalog()
        // Own species until they hold about half of all hatch weight.
        let total = catalog.hatchable.reduce(0) { $0 + catalog.weight(of: $1, alreadyOwned: false) }
        var owned: [String: DexEntry] = [:]
        var ownedWeight = 0
        for species in catalog.hatchable where ownedWeight * 2 < total {
            owned[species.id] = DexEntry(firstOwnedAt: Date(), shiny: false)
            ownedWeight += catalog.weight(of: species, alreadyOwned: false)
        }
        let share = Double(ownedWeight) / Double(total)

        let trials = 4000
        let repeats = (0..<trials).filter { seed in
            hatch(seed: UInt64(seed), dex: owned, catalog: catalog).map { owned[$0] != nil } ?? false
        }.count
        let observed = Double(repeats) / Double(trials)
        // Unweighted, repeats would be about `share`; the penalty must cut that sharply.
        #expect(observed > 0, "repeats must stay possible")
        #expect(observed < share / 3, "repeat rate \(observed) vs unweighted \(share)")
    }

    @Test func hatchingStillWorksOnceEverythingIsOwned() throws {
        let catalog = try makeCatalog()
        let all = Dictionary(uniqueKeysWithValues: catalog.hatchable.map { ($0.id, DexEntry(firstOwnedAt: Date(), shiny: false)) })
        for seed in 0..<200 { #expect(hatch(seed: UInt64(seed), dex: all, catalog: catalog) != nil) }
    }

    @Test func twoEggsHatchingTogetherAvoidRepeatingEachOther() throws {
        let catalog = try makeCatalog()
        var collisions = 0
        for seed in 0..<2000 {
            var state = makeState(party: [.egg(tokens: 0), .egg(tokens: 0)], seed: UInt64(seed))
            let ids = GameEngine(catalog: catalog).apply(tokens: catalog.eggTokens * 2, to: &state).compactMap { event -> String? in
                if case .hatched(let id, _) = event { return id }
                return nil
            }
            if ids.count == 2, ids[0] == ids[1] { collisions += 1 }
        }
        // Without the within-batch check this is about 1 in 60; with it, far lower.
        #expect(collisions < 10, "\(collisions) collisions")
    }
}

@Suite struct StoreTests {
    @Test func roundTripsState() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var state = GameState(startedAt: Date(timeIntervalSince1970: 1_700_000_000), rngSeed: 3)
        state.record([UsageEvent(timestamp: Date(timeIntervalSince1970: 1_700_000_100), tokens: 500)])
        state.party = [companion("mew", shiny: true, tokens: 9), .egg(tokens: 4)]
        state.box = [companion("eevee")]
        state.bag = ["fire-stone": 2]
        state.register("mew", shiny: true, at: Date(timeIntervalSince1970: 1_700_000_200))
        state.party[0] = .companion(Companion(speciesID: "mew", shiny: true, tokensInForm: 9, heldItem: Item.everstoneID))
        let store = StateStore(url: url)
        try store.save(state)
        #expect(store.load() == state)
        #expect(state.totalTokens == 500)
    }

    @Test func singleCompanionStateFilesMigrateToParty() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let base = #""startedAt":"2026-11-17T05:00:00Z","offsets":{},"daily":{},"totalTokens":5,"pokedex":[],"rngState":1"#

        let egg = try decoder.decode(GameState.self, from: Data(#"{\#(base),"eggTokens":5}"#.utf8))
        #expect(egg.party == [.egg(tokens: 5)] && egg.box.isEmpty && egg.bag.isEmpty && egg.spentTokens == 0 && egg.wallet == 5)

        let hatched = try decoder.decode(
            GameState.self,
            from: Data(#"{\#(base),"eggTokens":0,"companion":{"speciesID":"eevee","shiny":true,"tokensInForm":3}}"#.utf8))
        #expect(hatched.party == [companion("eevee", shiny: true, tokens: 3)])
    }
}

@Suite struct EvolutionCostTests {
    @Test func evolutionCostIsLevelGapInMillionsOfTokens() throws {
        let catalog = try makeCatalog()
        let expected: [String: Int] = [
            "charmander": 16, "charmeleon": 20,  // evolve at levels 16 and 36
            "magikarp": 20, "dratini": 30, "dragonair": 25,  // 20; 30 then 55
            "weedle": 7, "kakuna": 3,  // 7 then 10
            "tyrogue": 20, "pichu": 25,  // level 20; happiness (fallback cost)
            "charizard": 0, "eevee": 0,  // final form; item-gated
        ]
        for (id, millions) in expected {
            #expect(catalog[id]?.tokensToAdvance == millions * 1_000_000, "\(id)")
        }
    }
}

@Suite struct ShopTests {
    private func setup(_ species: String, tokens: Int = 0) throws -> (GameEngine, GameState) {
        (GameEngine(catalog: try makeCatalog()), makeState(party: [companion(species)], tokens: tokens))
    }

    @Test func itemPricesAndEvolutionRequirements() throws {
        let catalog = try makeCatalog()
        #expect(catalog.items.allSatisfy { $0.price == 20_000_000 })
        #expect(catalog.item("trade-cord")?.name == "Trade Cord")
        #expect(catalog["eevee"]?.evolutionItems == ["vaporeon": "water-stone", "jolteon": "thunder-stone", "flareon": "fire-stone"])
        #expect(catalog["kadabra"]?.evolutionItems == ["alakazam": "trade-cord"])
        #expect(catalog["charmander"]?.evolutionItems == nil)
        // Every referenced item and target exists.
        for species in catalog.species {
            for (target, item) in species.evolutionItems ?? [:] {
                #expect(species.evolvesTo.contains(target) && catalog.item(item) != nil, "\(species.id)")
            }
        }
    }

    @Test func itemGatedFormsDoNotEvolveFromTokens() throws {
        var (engine, state) = try setup("eevee")
        #expect(engine.apply(tokens: 1_000_000_000, to: &state).isEmpty)
        #expect(state.party == [companion("eevee")])
    }

    @Test func buyingSpendsWalletNotProgress() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [.egg(tokens: 1_000_000)], tokens: 25_000_000)
        try engine.buy("fire-stone", state: &state)
        #expect(state.wallet == 5_000_000)
        #expect(state.bag["fire-stone"] == 1)
        #expect(state.party == [.egg(tokens: 1_000_000)])
        #expect(throws: ShopError.insufficientTokens) { try engine.buy("fire-stone", state: &state) }
        #expect(throws: ShopError.unknownItem) { try engine.buy("nope", state: &state) }
    }

    @Test func usingItemEvolvesChosenPartyMemberIntoMatchingBranch() throws {
        let engine = GameEngine(catalog: try makeCatalog())
        var state = makeState(party: [companion("charmander"), companion("eevee", shiny: true)])
        state.bag = ["thunder-stone": 1, "moon-stone": 1]
        #expect(throws: ShopError.noMatchingEvolution) { _ = try engine.use("moon-stone", slot: 1, state: &state) }
        #expect(throws: ShopError.noMatchingEvolution) { _ = try engine.use("thunder-stone", slot: 0, state: &state) }
        #expect(throws: PartyError.invalidSlot) { _ = try engine.use("thunder-stone", slot: 9, state: &state) }
        #expect(state.bag["moon-stone"] == 1 && state.bag["thunder-stone"] == 1)

        let event = try engine.use("thunder-stone", slot: 1, state: &state)
        #expect(event == .evolved(from: "eevee", to: "jolteon"))
        #expect(state.party[1] == companion("jolteon", shiny: true))
        #expect(state.party[0] == companion("charmander"))
        #expect(state.bag["thunder-stone"] == nil)
        #expect(throws: ShopError.notInBag) { _ = try engine.use("thunder-stone", slot: 1, state: &state) }
    }

    @Test func tradeCordEvolvesTradeEvolutions() throws {
        var (engine, state) = try setup("graveler")
        state.bag["trade-cord"] = 1
        _ = try engine.use("trade-cord", slot: 0, state: &state)
        #expect(state.party == [companion("golem")])
    }
}

/// Sprites are fetched separately (scripts/fetch-sprites.py), so their tests run only once fetched.
private func spritesAreFetched() -> Bool {
    guard let catalog = try? makeCatalog(), let first = catalog.species.first else { return false }
    return catalog.spriteURL(for: first, shiny: false) != nil
}

@Suite struct SpriteTests {
    @Test(.enabled(if: spritesAreFetched()))
    func everySpeciesHasNormalAndShinySprite() throws {
        let catalog = try makeCatalog()
        for species in catalog.species {
            #expect(catalog.spriteURL(for: species, shiny: false) != nil, "\(species.id)")
            #expect(catalog.spriteURL(for: species, shiny: true) != nil, "\(species.id) shiny")
        }
        for item in catalog.items where item.emoji == nil {
            #expect(catalog.itemSpriteURL(for: item) != nil, "\(item.id)")
        }
    }
}
