import AppKit
import Foundation
import PokeTokenCore

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state: GameState
    @Published private(set) var lastEvent: String?
    @Published private(set) var lastSync: Date?

    let catalog: SpeciesCatalog
    private let engine: GameEngine
    private let sources: [UsageSource]
    private let openCode: OpenCodeScanner
    private let store: StateStore
    private var timer: Timer?
    private var scanning = false

    init() {
        let env = ProcessInfo.processInfo.environment
        let logsRoot = env["AIPOKETOKEN_LOGS"].map(URL.init(fileURLWithPath:))
            ?? realHomeDirectory().appendingPathComponent(".claude/projects")
        let stateURL = env["AIPOKETOKEN_STATE"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIPokeToken/state.json")

        // Species data ships inside the app bundle; a missing file is a build error.
        catalog = try! SpeciesCatalog.bundled()
        engine = GameEngine(catalog: catalog)
        let openCodeURL = env["AIPOKETOKEN_OPENCODE_DB"].map(URL.init(fileURLWithPath:))
            ?? realHomeDirectory().appendingPathComponent(".local/share/opencode/opencode.db")
        openCode = OpenCodeScanner(databaseURL: openCodeURL)
        sources = [UsageScanner(root: logsRoot), openCode]
        store = StateStore(url: stateURL)
        state = store.load() ?? GameState(startedAt: Date())

        // Only usage while the app is open counts: skip past everything already in the logs.
        var offsets = state.offsets
        for source in sources { source.fastForward(offsets: &offsets) }
        state.offsets = offsets
        try? store.save(state)
        if openCode.existsButUnreadable {
            lastEvent = "OpenCode data found but it can't be read, so it won't count"
        }

        let interval = env["AIPOKETOKEN_SYNC_SECONDS"].flatMap(TimeInterval.init) ?? Self.syncInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = min(30, interval / 10)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncBeforeQuit() }
        }
    }

    static let syncInterval: TimeInterval = 300

    /// Counts usage since the last sync so the final minutes before quitting are not lost.
    private func syncBeforeQuit() {
        guard !scanning else { return }
        var offsets = state.offsets
        let events = sources.flatMap { $0.scan(offsets: &offsets, since: state.startedAt) }
        applyScan(offsets: offsets, events: events)
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        let sources = sources
        let since = state.startedAt
        let startOffsets = state.offsets
        Task.detached {
            var offsets = startOffsets
            let events = sources.flatMap { $0.scan(offsets: &offsets, since: since) }
            await self.applyScan(offsets: offsets, events: events)
        }
    }

    /// Applies scan results to the latest state, so shop actions made during a scan are kept.
    private func applyScan(offsets: [String: UInt64], events: [UsageEvent]) {
        scanning = false
        lastSync = Date()
        var next = state
        next.offsets = offsets
        next.record(events)
        let gameEvents = engine.apply(tokens: events.reduce(0) { $0 + $1.tokens }, to: &next)
        commit(next, gameEvents)
    }

    // MARK: Actions

    @discardableResult
    private func perform(_ body: (inout GameState) throws -> GameEvent?) -> Bool {
        var next = state
        do {
            let event = try body(&next)
            commit(next, event.map { [$0] } ?? [])
            return true
        } catch ShopError.insufficientTokens {
            lastEvent = "Not enough tokens"
        } catch PartyError.partyFull {
            lastEvent = "Your party is full"
        } catch PartyError.lastPartyMember {
            lastEvent = "Keep at least one in your party"
        } catch ShopError.holdingEverstone {
            lastEvent = "It's holding an Everstone, so it won't evolve"
        } catch PartyError.alreadyHolding {
            lastEvent = "It's already holding an item"
        } catch {
            lastEvent = "Can't do that"
        }
        return false
    }

    func buy(_ itemID: String) {
        if perform({ try engine.buy(itemID, state: &$0); return nil }) {
            lastEvent = "Bought \(catalog.item(itemID)?.name ?? itemID)"
        }
    }

    func buyEgg() {
        var placement = GameEngine.EggPlacement.party
        if perform({ placement = try engine.buyEgg(state: &$0); return nil }) {
            lastEvent = placement == .box ? "Bought an egg. Your party is full, so it went to the Box" : "Bought an egg"
        }
    }

    func use(_ itemID: String, slot: Int) {
        perform { try engine.use(itemID, slot: slot, state: &$0) }
    }

    func give(_ itemID: String, slot: Int) {
        perform { try engine.give(itemID, slot: slot, state: &$0); return nil }
    }

    func take(slot: Int) {
        perform { try engine.take(slot: slot, state: &$0); return nil }
    }

    func release(boxIndex: Int) {
        var released: PartySlot?
        if perform({ released = try engine.release(boxIndex: boxIndex, state: &$0); return nil }),
            let released
        {
            lastEvent = "Released \(name(of: released))"
        }
    }

    func storeInBox(slot: Int) {
        perform { try engine.storeInBox(slot: slot, state: &$0); return nil }
    }

    func withdraw(boxIndex: Int) {
        perform { try engine.withdraw(boxIndex: boxIndex, state: &$0); return nil }
    }

    func storeAway(slot: Int) {
        perform { try engine.storeAway(slot: slot, state: &$0) }
    }

    func makeLead(slot: Int) {
        perform { try engine.makeLead(slot: slot, state: &$0); return nil }
    }

    private func commit(_ next: GameState, _ events: [GameEvent]) {
        state = next
        try? store.save(next)
        if let last = events.last { lastEvent = describe(last) }
    }

    private func describe(_ event: GameEvent) -> String {
        func name(_ id: String) -> String { catalog[id]?.name ?? id }
        switch event {
        case .hatched(let id, let shiny): return "Hatched \(shiny ? "a shiny " : "")\(name(id))!"
        case .evolved(let from, let to): return "\(name(from)) evolved into \(name(to))!"
        case .graduated(let id, _): return "\(name(id)) was released!"
        }
    }

    // MARK: Display helpers

    func species(of slot: PartySlot) -> Species? {
        if case .companion(let companion) = slot { return catalog[companion.speciesID] }
        return nil
    }

    func isShiny(_ slot: PartySlot) -> Bool {
        if case .companion(let companion) = slot { return companion.shiny }
        return false
    }

    func name(of slot: PartySlot) -> String {
        guard let species = species(of: slot) else { return "Egg" }
        return (isShiny(slot) ? "✨ " : "") + species.name
    }

    func heldItem(of slot: PartySlot) -> Item? {
        if case .companion(let companion) = slot, let id = companion.heldItem { return catalog.item(id) }
        return nil
    }

    func isFinalForm(_ slot: PartySlot) -> Bool {
        species(of: slot)?.evolvesTo.isEmpty == true
    }

    /// True when the slot can only evolve by using an item.
    func isWaitingForItem(_ slot: PartySlot) -> Bool {
        guard let species = species(of: slot) else { return false }
        return !species.evolvesTo.isEmpty && species.tokenEvolutions.allSatisfy { catalog[$0] == nil }
    }

    func status(of slot: PartySlot) -> String {
        if case .egg = slot { return "Egg" }
        if let held = heldItem(of: slot) { return "Holding \(held.name)" }
        if isFinalForm(slot) { return "Final form" }
        return isWaitingForItem(slot) ? "Needs an item" : "Evolving"
    }

    /// "2.97M / 3M" progress toward hatching or the next form; nil when nothing accrues.
    func progressText(of slot: PartySlot) -> String? {
        switch slot {
        case .egg(let tokens):
            return progressText(tokens, of: catalog.eggTokens)
        case .companion(let companion):
            guard let species = catalog[companion.speciesID], species.tokensToAdvance > 0,
                !isWaitingForItem(slot), !companion.isHoldingEverstone
            else { return nil }
            return progressText(companion.tokensInForm, of: species.tokensToAdvance)
        }
    }

    private func progressText(_ tokens: Int, of goal: Int) -> String {
        "\(millions(tokens)) / \(millions(goal)) · \(millions(max(0, goal - tokens))) to go"
    }

    /// 0...1 progress toward hatching or the next form; full when nothing more accrues.
    func progress(of slot: PartySlot) -> Double {
        switch slot {
        case .egg(let tokens):
            return min(1, Double(tokens) / Double(catalog.eggTokens))
        case .companion(let companion):
            guard let species = catalog[companion.speciesID], species.tokensToAdvance > 0,
                !isWaitingForItem(slot)
            else { return 1 }
            return min(1, Double(companion.tokensInForm) / Double(species.tokensToAdvance))
        }
    }

    /// The form `slot` would become with `itemID`.
    func evolutionTarget(using itemID: String, slot: PartySlot) -> Species? {
        guard heldItem(of: slot)?.isHoldable != true else { return nil }
        return engine.evolutionTarget(using: itemID, for: slot)
    }

    var lead: PartySlot? { state.party.first }
    var todayTokens: Int { state.tokens(on: Date()) }
}
