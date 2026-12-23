import AppKit
import PokeTokenCore
import SwiftUI

@main
struct PokeTokenBarApp: App {
    @StateObject private var model = AppModel()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            HStack(spacing: 3) {
                MenuBarSprite(
                    catalog: model.catalog, species: model.lead.flatMap(model.species(of:)),
                    shiny: model.lead.map(model.isShiny) ?? false, size: 18)
                Text(compact(model.todayTokens))
            }
        }
        .menuBarExtraStyle(.window)
    }
}

func compact(_ tokens: Int) -> String {
    switch tokens {
    case 1_000_000...: return String(format: "%.1fM", Double(tokens) / 1_000_000)
    case 1_000...: return String(format: "%.0fK", Double(tokens) / 1_000)
    default: return "\(tokens)"
    }
}

/// Millions with up to two decimals, e.g. 2.97M or 3M.
func millions(_ tokens: Int) -> String {
    var text = String(format: "%.2f", Double(tokens) / 1_000_000)
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return text + "M"
}
