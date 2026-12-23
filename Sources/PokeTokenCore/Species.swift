import Foundation

public enum Rarity: String, Codable, CaseIterable {
    case common, uncommon, rare, legendary
}

public struct Species: Codable, Equatable {
    public let id: String
    public let name: String
    /// Fallback shown when no sprite ships for the species.
    public let emoji: String?
    public let rarity: Rarity
    /// Empty for a final form. Several entries mean the evolution branches and one is picked at random.
    public let evolvesTo: [String]
    /// Tokens spent in this form before it evolves, or graduates when it is the final form.
    public let tokensToAdvance: Int
    /// Evolution target id -> item id required to evolve into it. Targets not listed evolve by tokens.
    public let evolutionItems: [String: String]?

    /// Evolutions reached by spending tokens in this form.
    public var tokenEvolutions: [String] { evolvesTo.filter { evolutionItems?[$0] == nil } }
}

public struct Item: Codable, Equatable {
    public let id: String
    public let name: String
    public let emoji: String?
    /// Price in tokens.
    public let price: Int

    /// Held by a party member; a holder never evolves.
    public static let everstoneID = "everstone"
    public var isHoldable: Bool { id == Self.everstoneID }
}

public struct SpeciesCatalog {
    private struct File: Decodable {
        let eggTokens: Int
        let eggPrice: Int
        let repeatWeightPercent: Int
        let shinyOdds: Int
        let rarityWeights: [String: Int]
        let species: [Species]
        let items: [Item]
    }

    public let eggTokens: Int
    /// Shop price of an egg, in tokens.
    public let eggPrice: Int
    /// A species already in the dex hatches at this percentage of its normal weight.
    public let repeatWeightPercent: Int
    public let shinyOdds: Int
    public let species: [Species]
    public let items: [Item]
    private let byID: [String: Species]
    private let weights: [Rarity: Int]
    /// Forms nothing evolves into; the only species an egg can hatch.
    public let hatchable: [Species]
    private let resources: Bundle?

    public init(data: Data, resources: Bundle? = nil) throws {
        self.resources = resources
        let file = try JSONDecoder().decode(File.self, from: data)
        eggTokens = file.eggTokens
        eggPrice = file.eggPrice
        repeatWeightPercent = file.repeatWeightPercent
        shinyOdds = file.shinyOdds
        species = file.species
        items = file.items
        byID = Dictionary(uniqueKeysWithValues: file.species.map { ($0.id, $0) })
        weights = Dictionary(uniqueKeysWithValues: file.rarityWeights.compactMap { key, value in
            Rarity(rawValue: key).map { ($0, value) }
        })
        let evolvedInto = Set(file.species.flatMap(\.evolvesTo))
        hatchable = file.species.filter { !evolvedInto.contains($0.id) }
    }

    public static func bundled() throws -> SpeciesCatalog {
        // Packaged app: the resource bundle sits in Contents/Resources. SwiftPM's
        // generated accessor only checks the app root, so it is the fallback for `swift run`.
        let packaged = Bundle.main.resourceURL?
            .appendingPathComponent("AIPokeToken_PokeTokenCore.bundle")
        let bundle = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: "species", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try SpeciesCatalog(data: Data(contentsOf: url), resources: bundle)
    }

    /// Bundled sprite image, or nil when none ships for the species.
    public func spriteURL(for species: Species, shiny: Bool) -> URL? {
        resources?.url(
            forResource: shiny ? "\(species.id)-shiny" : species.id,
            withExtension: "png", subdirectory: "Sprites")
    }

    public func item(_ id: String) -> Item? { items.first { $0.id == id } }

    /// Bundled item icon, or nil when none ships for the item.
    public func itemSpriteURL(for item: Item) -> URL? {
        resources?.url(forResource: "item-\(item.id)", withExtension: "png", subdirectory: "Sprites")
    }

    public subscript(id: String) -> Species? { byID[id] }

    /// Hatch weight, scaled by 100 so repeats can be a percentage of a new species' weight.
    func weight(of species: Species, alreadyOwned: Bool) -> Int {
        (weights[species.rarity] ?? 0) * (alreadyOwned ? repeatWeightPercent : 100)
    }
}
