import AppKit
import PokeTokenCore
import SwiftUI

/// Bundled sprite for a species, falling back to its emoji.
struct SpriteView: View {
    let catalog: SpeciesCatalog
    let species: Species?
    var shiny = false
    let size: CGFloat

    var body: some View {
        if let species, let url = catalog.spriteURL(for: species, shiny: shiny),
            let image = NSImage(contentsOf: url)
        {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Text(species == nil ? "🥚" : (species?.emoji ?? "❔")).font(.system(size: size * 0.8))
                .frame(width: size, height: size)
        }
    }
}

/// Sprite pre-scaled to a fixed point size; menu bar labels ignore SwiftUI sizing.
struct MenuBarSprite: View {
    let catalog: SpeciesCatalog
    let species: Species?
    var shiny = false
    let size: CGFloat

    var body: some View {
        if let species, let url = catalog.spriteURL(for: species, shiny: shiny),
            let source = NSImage(contentsOf: url)
        {
            let scaled = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                source.draw(in: rect)
                return true
            }
            Image(nsImage: scaled)
        } else {
            Text(species == nil ? "🥚" : (species?.emoji ?? "❔")).font(.system(size: size * 0.8))
        }
    }
}

/// Bundled item icon, falling back to its emoji.
struct ItemIcon: View {
    let catalog: SpeciesCatalog
    let item: Item
    let size: CGFloat

    var body: some View {
        if let url = catalog.itemSpriteURL(for: item), let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Text(item.emoji ?? "🎁").font(.system(size: size * 0.8))
                .frame(width: size, height: size)
        }
    }
}
