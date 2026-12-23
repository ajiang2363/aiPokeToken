import PokeTokenCore
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel
    @State private var tab = Tab.home
    @State private var pendingRelease: Int?

    enum Tab: String, CaseIterable {
        case home = "Party", box = "Box", bag = "Bag", shop = "Shop", dex = "Dex"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .home: home
            case .box: box
            case .bag: bag
            case .shop: shop
            case .dex: dex
            }

            Spacer(minLength: 0)
            if let event = model.lastEvent {
                Text(event).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text(model.lastSync.map { "Synced \($0.formatted(date: .omitted, time: .shortened))" }
                    ?? "Syncs every 5 min while open")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Sync now") { model.refresh() }
            }
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(14)
        // Fixed height: the menu bar window keeps its largest size, leaving empty space around shorter tabs.
        .frame(width: 340, height: 620, alignment: .top)
        // A pending release is by position, so it must not outlive a change to the box.
        .onChange(of: model.state.box) { pendingRelease = nil }
        .onChange(of: tab) { pendingRelease = nil }
    }

    // MARK: Party

    private var home: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Party \(model.state.party.count)/\(GameState.maxParty)")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(model.state.party.enumerated()), id: \.offset) { index, slot in
                        partyRow(index: index, slot: slot)
                    }
                }
            }
            .frame(height: CGFloat(min(model.state.party.count, 4)) * 90)
            Divider()
            HStack {
                stat("Today", compact(model.todayTokens))
                Spacer()
                stat("Total", compact(model.state.totalTokens))
                Spacer()
                stat("Dex", "\(model.state.dex.count)/\(model.catalog.species.count)")
                Spacer()
                stat("Stored", "\(model.state.storedAway.count)")
            }
            pokedex
        }
    }

    private func partyRow(index: Int, slot: PartySlot) -> some View {
        HStack(spacing: 10) {
            SpriteView(
                catalog: model.catalog, species: model.species(of: slot),
                shiny: model.isShiny(slot), size: 80)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name(of: slot)).font(.headline)
                ProgressView(value: model.progress(of: slot))
                Text(statusLine(slot)).font(.caption).foregroundStyle(.secondary)
            }
            Menu {
                if index > 0 { Button("Make lead") { model.makeLead(slot: index) } }
                if model.heldItem(of: slot) != nil {
                    Button("Take \(model.heldItem(of: slot)?.name ?? "item")") { model.take(slot: index) }
                }
                if model.isFinalForm(slot) {
                    Button("Release") { model.storeAway(slot: index) }
                }
                Button("Move to Box") { model.storeInBox(slot: index) }
                    .disabled(model.state.party.count < 2)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)
        }
    }

    private func statusLine(_ slot: PartySlot) -> String {
        switch slot {
        case .egg:
            return "Hatching · " + (model.progressText(of: slot) ?? "")
        case .companion:
            if let held = model.heldItem(of: slot) {
                return "Holding \(held.name)" + (held.isHoldable ? " (won't evolve)" : "")
            }
            if model.isWaitingForItem(slot), let species = model.species(of: slot) {
                return "Evolves with: \(itemNames(for: species))"
            }
            let status = model.status(of: slot)
            return model.progressText(of: slot).map { "\(status) · \($0)" } ?? status
        }
    }

    @ViewBuilder
    private var pokedex: some View {
        if !model.state.storedAway.isEmpty {
            Divider()
            Text("Stored away").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36)), count: 7), alignment: .leading) {
                    ForEach(Array(model.state.storedAway.enumerated()), id: \.offset) { _, entry in
                        SpriteView(
                            catalog: model.catalog, species: model.catalog[entry.speciesID],
                            shiny: entry.shiny, size: 36)
                    }
                }
            }
            .frame(maxHeight: 120)
        }
    }

    private func itemNames(for species: Species) -> String {
        Set((species.evolutionItems ?? [:]).values)
            .compactMap { model.catalog.item($0)?.name }.sorted().joined(separator: ", ")
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
        }
    }

    // MARK: Box

    private var box: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.state.box.isEmpty {
                Text("The box is empty. Move party members here to pause their progress.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(model.state.box.enumerated()), id: \.offset) { index, slot in
                        HStack(spacing: 10) {
                            SpriteView(
                                catalog: model.catalog, species: model.species(of: slot),
                                shiny: model.isShiny(slot), size: 36)
                            VStack(alignment: .leading) {
                                Text(model.name(of: slot))
                                Text(model.status(of: slot)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if pendingRelease == index {
                                Text("Release for good?").font(.caption)
                                Button("Yes") {
                                    model.release(boxIndex: index)
                                    pendingRelease = nil
                                }
                                Button("No") { pendingRelease = nil }
                            } else {
                                Button("Withdraw") { model.withdraw(boxIndex: index) }
                                    .disabled(model.state.isPartyFull)
                                Button("Release") { pendingRelease = index }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
    }

    // MARK: Bag

    private var bag: some View {
        let owned = model.catalog.items.filter { (model.state.bag[$0.id] ?? 0) > 0 }
        return VStack(alignment: .leading, spacing: 10) {
            if owned.isEmpty {
                Text("Your bag is empty. Buy evolution items in the Shop.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(owned, id: \.id) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        ItemIcon(catalog: model.catalog, item: item, size: 32)
                        Text("\(item.name) ×\(model.state.bag[item.id] ?? 0)")
                    }
                    if item.isHoldable {
                        let holders = model.state.party.enumerated().filter { _, slot in
                            if case .companion(let companion) = slot { return companion.heldItem == nil }
                            return false
                        }
                        if holders.isEmpty {
                            Text("No party member can hold it right now")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(holders, id: \.offset) { index, slot in
                            Button("Give to \(model.name(of: slot))") { model.give(item.id, slot: index) }
                        }
                    }
                    let targets = item.isHoldable ? [] : model.state.party.enumerated().compactMap { index, slot in
                        model.evolutionTarget(using: item.id, slot: slot).map { (index, slot, $0) }
                    }
                    if targets.isEmpty && !item.isHoldable {
                        Text("No effect on your party right now")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(targets, id: \.0) { index, slot, target in
                        Button("Evolve \(model.name(of: slot)) → \(target.name)") {
                            model.use(item.id, slot: index)
                        }
                    }
                }
            }
        }
    }

    // MARK: Dex

    private var dex: some View {
        let species = model.catalog.species
        return VStack(alignment: .leading, spacing: 8) {
            Text("Registered \(model.state.dex.count) of \(species.count)")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 8), alignment: .leading, spacing: 6) {
                    ForEach(species, id: \.id) { entry in
                        let record = model.state.dex[entry.id]
                        ZStack(alignment: .topTrailing) {
                            SpriteView(catalog: model.catalog, species: entry, shiny: false, size: 34)
                                .colorMultiply(record == nil ? .black : .white)
                                .opacity(record == nil ? 0.35 : 1)
                            if record?.shiny == true { Text("✨").font(.system(size: 9)) }
                        }
                        .help(record == nil ? "???" : entry.name)
                    }
                }
            }
            .frame(height: 300)
        }
    }

    // MARK: Shop

    private var shop: some View {
        VStack(alignment: .leading, spacing: 8) {
            stat("Wallet", compact(model.state.wallet))
            HStack {
                Text("🥚").font(.system(size: 26)).frame(width: 32, height: 32)
                VStack(alignment: .leading) {
                    Text("Egg")
                    Text(compact(model.catalog.eggPrice) + (model.state.isPartyFull ? " · goes to Box" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Buy") { model.buyEgg() }
                    .disabled(model.state.wallet < model.catalog.eggPrice)
            }
            ForEach(model.catalog.items, id: \.id) { item in
                HStack {
                    ItemIcon(catalog: model.catalog, item: item, size: 32)
                    VStack(alignment: .leading) {
                        Text(item.name)
                        Text(compact(item.price)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Buy") { model.buy(item.id) }
                        .disabled(model.state.wallet < item.price)
                }
            }
        }
    }
}
