import Foundation

public enum GameEvent: Equatable {
    case hatched(speciesID: String, shiny: Bool)
    case evolved(from: String, to: String)
    case graduated(speciesID: String, shiny: Bool)
}

/// SplitMix64, so hatch outcomes are reproducible from the persisted state.
struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ bound: Int) -> Int {
        Int(next() % UInt64(bound))
    }
}

public struct GameEngine {
    public let catalog: SpeciesCatalog

    public init(catalog: SpeciesCatalog) {
        self.catalog = catalog
    }

    /// Splits tokens evenly among party members that can still grow (eggs and forms that
    /// evolve by tokens), carrying leftovers across hatch and evolution boundaries.
    /// Final forms and forms waiting for an item receive nothing.
    public func apply(tokens: Int, to state: inout GameState) -> [GameEvent] {
        var rng = SplitMix64(state: state.rngState)
        defer { state.rngState = rng.state }
        let growers = state.party.indices.filter { canGrow(state.party[$0]) }
        guard tokens > 0, !growers.isEmpty else { return [] }

        var events: [GameEvent] = []
        var owned: [(id: String, shiny: Bool)] = []
        let known = Set(state.dex.keys)
        let base = tokens / growers.count
        let extra = tokens % growers.count
        for (position, index) in growers.enumerated() {
            let share = base + (position < extra ? 1 : 0)
            state.party[index] = advance(
                state.party[index], by: share, rng: &rng, events: &events, owned: &owned, known: known)
        }
        for entry in owned { state.register(entry.id, shiny: entry.shiny) }
        return events
    }

    func canGrow(_ slot: PartySlot) -> Bool {
        switch slot {
        case .egg: return true
        case .companion(let companion):
            guard !companion.isHoldingEverstone, let species = catalog[companion.speciesID] else { return false }
            return species.tokenEvolutions.contains { catalog[$0] != nil }
        }
    }

    private func advance(
        _ start: PartySlot, by tokens: Int, rng: inout SplitMix64, events: inout [GameEvent],
        owned: inout [(id: String, shiny: Bool)], known: Set<String>
    ) -> PartySlot {
        var slot = start
        var remaining = tokens
        while remaining > 0 {
            switch slot {
            case .egg(var progress):
                let used = min(remaining, max(1, catalog.eggTokens - progress))
                progress += used
                remaining -= used
                guard progress >= catalog.eggTokens else { return .egg(tokens: progress) }
                let species = pickHatchling(using: &rng, alreadyOwned: known.union(owned.map(\.id)))
                let shiny = rng.below(catalog.shinyOdds) == 0
                slot = .companion(Companion(speciesID: species.id, shiny: shiny, tokensInForm: 0))
                events.append(.hatched(speciesID: species.id, shiny: shiny))
                owned.append((species.id, shiny))
            case .companion(var companion):
                guard let species = catalog[companion.speciesID] else { return slot }
                let options = species.tokenEvolutions.filter { catalog[$0] != nil }
                guard !options.isEmpty else { return slot }
                let used = min(remaining, max(1, species.tokensToAdvance - companion.tokensInForm))
                companion.tokensInForm += used
                remaining -= used
                guard companion.tokensInForm >= species.tokensToAdvance else { return .companion(companion) }
                let next = options[rng.below(options.count)]
                slot = .companion(Companion(
                    speciesID: next, shiny: companion.shiny, tokensInForm: 0, heldItem: companion.heldItem))
                events.append(.evolved(from: species.id, to: next))
                owned.append((next, companion.shiny))
            }
        }
        return slot
    }

    /// Picks a first-stage form by rarity, with species the player already owned made rare.
    private func pickHatchling(using rng: inout SplitMix64, alreadyOwned: Set<String>) -> Species {
        func weight(_ species: Species) -> Int {
            catalog.weight(of: species, alreadyOwned: alreadyOwned.contains(species.id))
        }
        let total = catalog.hatchable.reduce(0) { $0 + weight($1) }
        var roll = rng.below(max(1, total))
        for species in catalog.hatchable {
            roll -= weight(species)
            if roll < 0 { return species }
        }
        return catalog.hatchable[0]
    }
}
