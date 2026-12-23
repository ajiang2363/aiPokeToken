import Foundation

public enum ShopError: Error, Equatable {
    case unknownItem, insufficientTokens, notInBag, noMatchingEvolution, holdingEverstone
}

public enum PartyError: Error, Equatable {
    case partyFull, invalidSlot, lastPartyMember, notFinalForm
    case notHoldable, notACompanion, alreadyHolding, nothingHeld
}

extension GameEngine {
    public func buy(_ itemID: String, state: inout GameState) throws {
        guard let item = catalog.item(itemID) else { throw ShopError.unknownItem }
        guard state.wallet >= item.price else { throw ShopError.insufficientTokens }
        state.spentTokens += item.price
        state.bag[itemID, default: 0] += 1
    }

    public enum EggPlacement: Equatable { case party, box }

    /// Buys an egg, which goes to the party when there is room and to the box otherwise.
    @discardableResult
    public func buyEgg(state: inout GameState) throws -> EggPlacement {
        guard state.wallet >= catalog.eggPrice else { throw ShopError.insufficientTokens }
        state.spentTokens += catalog.eggPrice
        if state.isPartyFull {
            state.box.append(.egg(tokens: 0))
            return .box
        }
        state.party.append(.egg(tokens: 0))
        return .party
    }

    /// The form `slot` would evolve into by using `itemID`, if any.
    public func evolutionTarget(using itemID: String, for slot: PartySlot) -> Species? {
        guard case .companion(let companion) = slot, let species = catalog[companion.speciesID] else {
            return nil
        }
        return species.evolvesTo
            .first { species.evolutionItems?[$0] == itemID && catalog[$0] != nil }
            .flatMap { catalog[$0] }
    }

    /// Consumes one `itemID` from the bag to evolve the party member in `slot`.
    public func use(_ itemID: String, slot: Int, state: inout GameState) throws -> GameEvent {
        guard state.party.indices.contains(slot) else { throw PartyError.invalidSlot }
        guard (state.bag[itemID] ?? 0) > 0 else { throw ShopError.notInBag }
        guard case .companion(let companion) = state.party[slot],
            let target = evolutionTarget(using: itemID, for: state.party[slot])
        else { throw ShopError.noMatchingEvolution }
        guard !companion.isHoldingEverstone else { throw ShopError.holdingEverstone }
        state.bag[itemID, default: 0] -= 1
        if state.bag[itemID] == 0 { state.bag[itemID] = nil }
        state.party[slot] = .companion(Companion(
            speciesID: target.id, shiny: companion.shiny, tokensInForm: 0, heldItem: companion.heldItem))
        state.register(target.id, shiny: companion.shiny)
        return .evolved(from: companion.speciesID, to: target.id)
    }

    /// Gives a holdable item (the Everstone) from the bag to a party companion.
    public func give(_ itemID: String, slot: Int, state: inout GameState) throws {
        guard state.party.indices.contains(slot) else { throw PartyError.invalidSlot }
        guard catalog.item(itemID)?.isHoldable == true else { throw PartyError.notHoldable }
        guard (state.bag[itemID] ?? 0) > 0 else { throw ShopError.notInBag }
        guard case .companion(var companion) = state.party[slot] else { throw PartyError.notACompanion }
        guard companion.heldItem == nil else { throw PartyError.alreadyHolding }
        companion.heldItem = itemID
        state.party[slot] = .companion(companion)
        state.bag[itemID, default: 0] -= 1
        if state.bag[itemID] == 0 { state.bag[itemID] = nil }
    }

    /// Returns the held item to the bag.
    public func take(slot: Int, state: inout GameState) throws {
        guard state.party.indices.contains(slot) else { throw PartyError.invalidSlot }
        guard case .companion(var companion) = state.party[slot] else { throw PartyError.notACompanion }
        guard let item = companion.heldItem else { throw PartyError.nothingHeld }
        companion.heldItem = nil
        state.party[slot] = .companion(companion)
        state.bag[item, default: 0] += 1
    }

    // MARK: Party and box

    /// Moves a party member to the box with its progress intact. The last member stays.
    public func storeInBox(slot: Int, state: inout GameState) throws {
        guard state.party.indices.contains(slot) else { throw PartyError.invalidSlot }
        guard state.party.count > 1 else { throw PartyError.lastPartyMember }
        state.box.append(state.party.remove(at: slot))
    }

    public func withdraw(boxIndex: Int, state: inout GameState) throws {
        guard state.box.indices.contains(boxIndex) else { throw PartyError.invalidSlot }
        guard !state.isPartyFull else { throw PartyError.partyFull }
        state.party.append(state.box.remove(at: boxIndex))
    }

    /// Sends a final-form companion to the Pokédex. An emptied party gets a fresh egg.
    public func storeAway(slot: Int, state: inout GameState) throws -> GameEvent {
        guard state.party.indices.contains(slot) else { throw PartyError.invalidSlot }
        guard case .companion(let companion) = state.party[slot],
            catalog[companion.speciesID]?.evolvesTo.isEmpty == true
        else { throw PartyError.notFinalForm }
        state.party.remove(at: slot)
        if let held = companion.heldItem { state.bag[held, default: 0] += 1 }
        state.storedAway.append(
            StoredEntry(speciesID: companion.speciesID, shiny: companion.shiny, graduatedAt: Date()))
        if state.party.isEmpty { state.party = [.egg(tokens: 0)] }
        return .graduated(speciesID: companion.speciesID, shiny: companion.shiny)
    }

    /// Permanently releases a boxed entry. Its species stays in the dex, and a held item returns to the bag.
    @discardableResult
    public func release(boxIndex: Int, state: inout GameState) throws -> PartySlot {
        guard state.box.indices.contains(boxIndex) else { throw PartyError.invalidSlot }
        let slot = state.box.remove(at: boxIndex)
        if case .companion(let companion) = slot, let held = companion.heldItem {
            state.bag[held, default: 0] += 1
        }
        return slot
    }

    public func makeLead(slot: Int, state: inout GameState) throws {
        guard state.party.indices.contains(slot) else { throw PartyError.invalidSlot }
        state.party.insert(state.party.remove(at: slot), at: 0)
    }
}
