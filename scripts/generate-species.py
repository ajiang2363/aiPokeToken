#!/usr/bin/env python3 -I
"""Developer-time generator: builds species.json and downloads sprites for Gen 1 plus select later-generation additions from PokéAPI.

The app itself never touches the network. Run: python3 -I scripts/generate-species.py
"""
import json
import os
import urllib.request
from concurrent.futures import ThreadPoolExecutor

MAX_DEX = 151
# Later-generation additions to Gen 1 lines: baby forms Pichu, Cleffa, Igglybuff, Tyrogue,
# Smoochum, Elekid, Magby, Munchlax, Mime Jr., Happiny, and the Porygon evolutions Porygon2
# and Porygon-Z.
EXTRA_DEX = {172, 173, 174, 233, 236, 238, 239, 240, 439, 440, 446, 474}
INCLUDED = set(range(1, MAX_DEX + 1)) | EXTRA_DEX
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sources", "PokeTokenCore")
SPECIES_JSON = os.path.join(ROOT, "Resources", "species.json")
SPRITES = os.path.join(ROOT, "Sprites")
M = 1_000_000
API = "https://pokeapi.co/api/v2"
SPRITE_BASE = "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon"
# A form that evolves by level costs the level gap to its evolution, in millions of tokens
# (Charmander 16, Charmeleon 36 - 16 = 20). Evolutions needing a held/stone item use that
# item from the bag; trade evolutions use a Trade Cord. Anything else (happiness, learning
# a move) costs this many million tokens instead.
NON_LEVEL_COST = 25
ITEM_PRICE = 20 * M
TRADE_CORD = "trade-cord"
# Final forms need no tokens; they can be stored away to the Pokédex at once.
# An egg bought in the shop costs this many tokens.
EGG_PRICE = 10 * M
# A species already in the dex hatches at this percentage of its normal weight.
REPEAT_WEIGHT_PERCENT = 10


def get(url, binary=False):
    request = urllib.request.Request(url, headers={"User-Agent": "aipoketoken-dev"})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                data = response.read()
                return data if binary else json.loads(data)
        except Exception:
            if attempt == 3:
                raise


def dex_of(url):
    return int(url.rstrip("/").rsplit("/", 1)[1])


def rarity_of(members, species):
    if any(species[d]["is_legendary"] or species[d]["is_mythical"] for d in members):
        return "legendary"
    capture = species[members[0]]["capture_rate"]
    if capture >= 120:
        return "common"
    return "uncommon" if capture >= 46 else "rare"


def main():
    with ThreadPoolExecutor(16) as pool:
        ids = sorted(INCLUDED)
        species = dict(zip(ids, pool.map(lambda i: get(f"{API}/pokemon-species/{i}"), ids)))
        chain_ids = sorted({dex_of(s["evolution_chain"]["url"]) for s in species.values()})
        chains = list(pool.map(lambda i: get(f"{API}/evolution-chain/{i}")["chain"], chain_ids))

    children, parents, reqs = {}, set(), {}

    def walk(node):
        dex = dex_of(node["species"]["url"])
        for child in node["evolves_to"]:
            child_dex = dex_of(child["species"]["url"])
            if dex in INCLUDED and child_dex in INCLUDED:
                children.setdefault(dex, []).append(child_dex)
                parents.add(child_dex)
                details = child["evolution_details"]
                found = [d["min_level"] for d in details if d.get("min_level")]
                named = [(d.get("item") or d.get("held_item") or {}).get("name") for d in details]
                named = [n for n in named if n]
                if found:
                    reqs[(dex, child_dex)] = ("level", min(found))
                elif any(d["trigger"]["name"] == "trade" for d in details):
                    reqs[(dex, child_dex)] = ("item", TRADE_CORD)
                elif named:
                    reqs[(dex, child_dex)] = ("item", named[0])
                else:
                    reqs[(dex, child_dex)] = ("other", None)
            walk(child)

    for chain in chains:
        walk(chain)

    # Lines whose first stage falls outside the included set start at their first included form.
    roots = [d for d in sorted(INCLUDED) if d not in parents]
    old = {s["id"]: s for s in json.load(open(SPECIES_JSON))["species"]}
    config = json.load(open(SPECIES_JSON))
    entries = {}

    non_level, items_used = [], set()

    def visit(dex, depth, rarity, level):
        name = species[dex]["name"]
        english = next(n["name"] for n in species[dex]["names"] if n["language"]["name"] == "en")
        kids = children.get(dex, [])
        kid_levels, token_steps, item_map = {}, [], {}
        for kid in kids:
            kind, value = reqs[(dex, kid)]
            if kind == "level":
                kid_levels[kid] = value
                token_steps.append(max(1, value - level))
            elif kind == "item":
                kid_levels[kid] = level + NON_LEVEL_COST
                item_map[species[kid]["name"]] = value
                items_used.add(value)
            else:
                non_level.append(f"{name} -> {species[kid]['name']}")
                kid_levels[kid] = level + NON_LEVEL_COST
                token_steps.append(NON_LEVEL_COST)
        if not kids:
            tokens = 0
        else:
            # Forms that evolve only through items accumulate no token threshold.
            tokens = min(token_steps) * M if token_steps else 0
        entries[dex] = {
            "id": name,
            "name": english,
            "emoji": old.get(name, {}).get("emoji"),
            "rarity": rarity,
            "evolvesTo": [species[k]["name"] for k in kids],
            "tokensToAdvance": tokens,
        }
        if item_map:
            entries[dex]["evolutionItems"] = item_map
        for kid in kids:
            visit(kid, depth + 1, rarity, kid_levels[kid])

    def line(dex):
        out = [dex]
        for kid in children.get(dex, []):
            out += line(kid)
        return out

    for root in roots:
        visit(root, 0, rarity_of(line(root), species), 0)
    print("token evolutions without a level (cost %dM):" % NON_LEVEL_COST, ", ".join(non_level))

    items_used.add("everstone")  # held item: the holder never evolves

    def item_entry(item_id):
        if item_id == TRADE_CORD:
            return {"id": item_id, "name": "Trade Cord", "emoji": "🔗", "price": ITEM_PRICE}
        data = get(f"{API}/item/{item_id}")
        english = next(n["name"] for n in data["names"] if n["language"]["name"] == "en")
        return {"id": item_id, "name": english, "price": ITEM_PRICE}

    config["eggPrice"] = EGG_PRICE
    config["repeatWeightPercent"] = REPEAT_WEIGHT_PERCENT
    config["items"] = [item_entry(i) for i in sorted(items_used, key=lambda i: (i == TRADE_CORD, i))]
    config["species"] = [
        {k: v for k, v in entries[d].items() if v is not None} for d in sorted(entries)]
    with open(SPECIES_JSON, "w") as out:
        json.dump(config, out, indent=1, ensure_ascii=False)

    os.makedirs(SPRITES, exist_ok=True)
    wanted = {}
    for dex, entry in entries.items():
        wanted[f"{entry['id']}.png"] = f"{SPRITE_BASE}/{dex}.png"
        wanted[f"{entry['id']}-shiny.png"] = f"{SPRITE_BASE}/shiny/{dex}.png"
    for item in items_used - {TRADE_CORD}:
        wanted[f"item-{item}.png"] = f"{SPRITE_BASE.rsplit('/', 1)[0]}/items/{item}.png"
    for stale in set(os.listdir(SPRITES)) - set(wanted):
        os.remove(os.path.join(SPRITES, stale))

    def download(item):
        filename, url = item
        path = os.path.join(SPRITES, filename)
        if not os.path.exists(path) or os.path.getsize(path) == 0:
            with open(path, "wb") as out:
                out.write(get(url, binary=True))

    with ThreadPoolExecutor(16) as pool:
        list(pool.map(download, wanted.items()))
    print(f"{len(entries)} species, {len(config['items'])} items, {len(wanted)} sprites")


main()
