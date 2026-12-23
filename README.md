# AIPokeToken

A local-only macOS menu bar app that turns your AI coding token usage into a party of Pokémon. Tokens hatch eggs and evolve Pokémon, and you spend them in a shop on eggs and evolution items. It reads usage from Claude Code and OpenCode, and it never touches the network.

The menu bar shows your lead Pokémon and today's token count. Clicking it opens a dropdown with five tabs:

| Tab | What it does |
|---|---|
| **Party** | Up to 6 eggs and Pokémon, each with progress toward its next stage |
| **Box** | Stored Pokémon and eggs that keep their progress; withdraw or release them |
| **Bag** | Evolution items and the Everstone |
| **Shop** | Buy eggs and items with tokens |
| **Dex** | Every species you have ever owned, with silhouettes for the rest |

## Requirements

- macOS 14 (Sonoma) or later, on Apple Silicon or Intel
- Swift 6 toolchain. The Xcode Command Line Tools are enough; full Xcode is not required.
- `codesign` (ships with the Command Line Tools) to sign the app locally
- Python 3 (included with the Command Line Tools) to download the sprites once. Species data is checked in; sprites are not, because the artwork belongs to Nintendo / Game Freak / The Pokémon Company.

Check your toolchain:

```bash
swift --version          # expect Swift 6.x
xcode-select -p          # expect a Developer directory; run `xcode-select --install` if not
```

## Build and run

```bash
git clone https://github.com/ajiang2363/aiPokeToken.git
cd aiPokeToken
./scripts/fetch-sprites.py     # once; downloads sprites from PokéAPI, needs internet
./scripts/build-app.sh
open build/AIPokeToken.app
```

Sprites are bundled into the app at build time, so run the fetch step before building. Without them the app still works and shows emoji. The finished app never touches the network; only the fetch step does.

### What the sprite script does

`scripts/fetch-sprites.py` is about 80 lines of Python using only the standard library (no `pip install`), so you can read it in a couple of minutes before running it.

- **Reads:** only `Sources/PokeTokenCore/Resources/species.json` in this repo, for the list of species and item names.
- **Connects to:** two public hosts, nothing else. `pokeapi.co` (about 160 small lookups, one per species, to find each Pokémon's Pokédex number) and `raw.githubusercontent.com/PokeAPI/sprites` (about 330 PNG downloads, a few hundred KB in total).
- **Sends:** the URL, which contains a species name or number, and a `User-Agent` of `aipoketoken-fetch-sprites`. No credentials, no cookies, no tokens, and nothing about you, your machine or your usage.
- **Writes:** only `.png` files into `Sources/PokeTokenCore/Sprites/`. It skips files that are already there, so re-running it is safe and cheap.
- **Does not touch:** your home directory, Claude Code or OpenCode data, your saved game, or any file outside that one folder. It installs nothing and doesn't run any downloaded code; it only saves image files.

If a sprite can't be found, the script lists it and the app shows an emoji for that Pokémon instead.

`build-app.sh` builds in release mode, assembles `build/AIPokeToken.app`, and signs it ad hoc with the sandbox entitlements in `scripts/AIPokeToken.entitlements`. It finishes by printing the number of network entitlements found in the signed app. That number must be `0`.

The app has no Dock icon. Look for the sprite and token count at the top right of the menu bar, next to the clock. Quit it with the **Quit** button at the bottom of its dropdown.

To pick up a new build, quit from the dropdown first, rebuild, then reopen. Quitting does a final sync, so you don't lose the last few minutes of usage.

### Updating to a new version

Your game is saved outside the project folder, so pulling and rebuilding keeps your progress.

1. Choose **Quit** in the dropdown (this does a final sync).
2. In the project folder, pull and rebuild:

   ```bash
   git pull
   ./scripts/build-app.sh
   open build/AIPokeToken.app
   ```

Run the app only from this one folder's `build/AIPokeToken.app`. Don't keep other copies (for example in `/Applications`); they share the same save file and must never run at the same time.

Optional safety copy before rebuilding: `cp ~/Library/Containers/local.aipoketoken/Data/Library/Application\ Support/AIPokeToken/state.json ~/Desktop/state-backup.json`

### Running tests

```bash
swift test
```

If you only have the Command Line Tools (no accepted Xcode license), `swift test` cannot find the Testing framework. Point it at the Command Line Tools copy:

```bash
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib
```

## How tokens are counted

- **Sources:** Claude Code (`~/.claude/projects/**/*.jsonl`) and OpenCode (`~/.local/share/opencode/opencode.db`). Both feed the same party. For OpenCode it reads the legacy `message` table and the newer `session_message` table (OpenCode 2.x), whichever your version writes.
- **What counts:** input + output + reasoning + cache-creation tokens. Cache reads are excluded because they re-count the whole context every turn.
- **When it counts:** the app re-reads usage every 5 minutes while it is open, when you press **Sync now**, and when you quit.
- **Only while open:** each launch skips past everything already recorded, so usage while the app is closed never counts. A first launch starts at zero with one free egg. Your party, Box, Bag, wallet and Dex are saved and kept while it is closed.
- **Streaming:** messages are rewritten as they stream, so only growth over the highest count already seen for a message is added.

## Game rules

- **Hatching:** an egg hatches after 3M tokens into a first-stage form only (so Bulbasaur, never Venusaur). Odds follow rarity, which follows the capture rate of the line's first form. There is a 1 in 100 shiny chance.
- **Repeats are rare:** a species already in your Dex hatches at 10% of its normal weight, including ones you released. Once you own nearly everything, repeats become likely again.
- **Token split:** earned tokens divide evenly among party members that can still grow. Final forms, Pokémon waiting for an item, and Everstone holders get none.
- **Evolution by level:** a form costs the gap between its evolution levels, in millions of tokens (Charmander 16M, then Charmeleon 36 − 16 = 20M).
- **Evolution by happiness or a learned move:** 25M tokens.
- **Evolution by item:** stones and held items (Fire, Water, Thunder, Leaf, Moon and Oval Stone) and **Trade Cords** (for trade evolutions) cost 20M tokens each. The Pokémon evolves when you use the item from the Bag, which also chooses the branch (Water, Thunder or Fire Stone for Eevee).
- **Everstone:** 20M tokens. Give it to a party member from the Bag and that member stops receiving tokens and cannot evolve by any route until you take it back from its `…` menu.
- **Wallet:** all tokens earned minus what you have spent. Spending never reduces hatch or evolve progress.
- **Eggs:** 10M tokens each. A bought egg goes to the party, or to the Box when the party is full.
- **Box:** moves keep progress. The last party member cannot be moved. **Release** deletes a boxed entry for good, after a confirmation; the species stays in your Dex.
- **Final forms:** release one at any time from its `…` menu. It moves to the "Stored away" shelf on the Party tab. This is permanent and starts a fresh egg if it was your last party member.

## Data and privacy

- **Reads token numbers only.** Prompt and response text is never decoded or queried, and the other OpenCode tables are never touched (only assistant rows of `message` and `session_message`, token numbers only).
- **No network.** The app contains no network code, and the signed app has no network entitlement.
- **Sandboxed, read-only access** to `~/.claude/projects/` and to the three OpenCode database files (`opencode.db`, `-wal`, `-shm`). Access is granted per file rather than for the folder, because that folder also holds OpenCode's credentials.
- **Saved state** lives in `~/Library/Containers/local.aipoketoken/Data/Library/Application Support/AIPokeToken/state.json`. It is written after every change and replaced atomically.
- **Pokémon artwork** is not in this repo. It is Nintendo / Game Freak / The Pokémon Company IP, downloaded to your machine by `scripts/fetch-sprites.py` from PokéAPI's public sprite repository. This project is an unofficial fan project and is not affiliated with them.

## Project layout

```
Package.swift                      Swift package: library, app, tests
Sources/PokeTokenCore/             All logic, no UI
  UsageParser, UsageScanner        Incremental Claude Code log reader
  OpenCodeScanner                  Read-only OpenCode SQLite reader
  UsageSource                      Protocol both readers implement
  GameState, GameEngine, Shop      State, token split and evolution, party/box/shop actions
  Species, StateStore              Catalog loader, save file
  Resources/species.json           Generated species, items and prices
  Sprites/                         Filled by scripts/fetch-sprites.py (not committed)
Sources/PokeTokenBar/              SwiftUI menu bar app
Tests/PokeTokenCoreTests/          Unit tests
scripts/
  build-app.sh                     Builds and signs build/AIPokeToken.app
  AIPokeToken.entitlements         Sandbox and read-only file access
  fetch-sprites.py                 Downloads sprites from PokéAPI (run once before building)
  generate-species.py              Regenerates species.json and sprites from PokeAPI
```

## Tuning the game

Most numbers live in `scripts/generate-species.py`. Edit them, then regenerate and rebuild:

```bash
python3 -I scripts/generate-species.py    # needs network, runs once at dev time
./scripts/build-app.sh
```

| Setting | Meaning | Default |
|---|---|---|
| `MAX_DEX` / `EXTRA_DEX` | Which species are included (Gen 1 plus select baby forms and Porygon evolutions) | 151 + extras |
| `NON_LEVEL_COST` | Millions of tokens for happiness and move-learning evolutions | 25 |
| `ITEM_PRICE` | Price of stones, the Trade Cord and the Everstone | 20M |
| `EGG_PRICE` | Price of an egg | 10M |
| `REPEAT_WEIGHT_PERCENT` | How likely an owned species is to hatch again | 10 |

The egg hatch cost (3M), shiny odds and rarity weights are in `Sources/PokeTokenCore/Resources/species.json`.

## Development

For quick iteration you can run the unsandboxed build directly with `swift run PokeTokenBar`. These environment variables redirect its inputs and are ignored by nothing else:

| Variable | Purpose |
|---|---|
| `AIPOKETOKEN_LOGS` | Claude Code log directory |
| `AIPOKETOKEN_OPENCODE_DB` | OpenCode database path |
| `AIPOKETOKEN_STATE` | Save file path |
| `AIPOKETOKEN_SYNC_SECONDS` | Sync interval in seconds (default 300) |

Point all three paths at a scratch directory to test without touching your real game.

## Troubleshooting

- **No icon in the menu bar:** run `pgrep -x PokeTokenBar`. If it prints a number the app is running, and the icon is probably hidden behind the notch or crowded out by other menu bar items.
- **macOS says the app can't be opened** (usually only after copying it to another Mac): the app is ad-hoc signed, not notarized. Right-click it and choose **Open** once, or run `xattr -dr com.apple.quarantine build/AIPokeToken.app`.
- **`You have not agreed to the Xcode license agreements`:** use the Command Line Tools command in *Running tests*, or accept the license with `sudo xcodebuild -license`.
- **`could not load resource bundle` at launch:** run the app from the `.app` that `build-app.sh` produced, not by copying the bare binary elsewhere.
- **"OpenCode data found but it can't be read":** the sandbox could not open the database. Check the file exists at the path above and rebuild with `build-app.sh` so the entitlements are applied.
- **Reset the game:** quit the app, delete `state.json` (path above), and reopen. You start fresh with one egg.
- **Uninstall:** quit the app, delete `build/AIPokeToken.app`, and remove `~/Library/Containers/local.aipoketoken`.

## Known limitations

- The app does not launch at login, so reopen it after a restart. Usage while it is closed does not count.
- A crash or forced quit loses up to 5 minutes of usage; the saved game itself is not affected.
- There is no backup of `state.json`. If it is deleted or cannot be read, the app starts a new game.
- There are no notifications; hatches and evolutions show as a line in the dropdown.
- Only Claude Code and OpenCode are read.
