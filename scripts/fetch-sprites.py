#!/usr/bin/env python3
"""Downloads Pokémon and item sprites from PokéAPI's public sprite repository into
Sources/PokeTokenCore/Sprites. Run it once before build-app.sh; it needs internet and
skips files already present. The built app never touches the network.

Sprites are Nintendo / Game Freak / The Pokémon Company artwork and are not part of this repo.
"""
import json
import os
import sys
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sources", "PokeTokenCore")
SPECIES_JSON = os.path.join(ROOT, "Resources", "species.json")
SPRITES = os.path.join(ROOT, "Sprites")
API = "https://pokeapi.co/api/v2"
BASE = "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites"


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": "aipoketoken-fetch-sprites"})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            if attempt == 3:
                raise
        except Exception:
            if attempt == 3:
                raise


def main():
    with open(SPECIES_JSON) as file:
        catalog = json.load(file)
    os.makedirs(SPRITES, exist_ok=True)

    def dex_number(species_id):
        data = get(f"{API}/pokemon-species/{species_id}")
        return json.loads(data)["id"] if data else None

    wanted = {}
    with ThreadPoolExecutor(16) as pool:
        numbers = list(pool.map(dex_number, [s["id"] for s in catalog["species"]]))
    for species, dex in zip(catalog["species"], numbers):
        if dex is None:
            print(f"warning: no PokéAPI species named {species['id']}", file=sys.stderr)
            continue
        wanted[f"{species['id']}.png"] = f"{BASE}/pokemon/{dex}.png"
        wanted[f"{species['id']}-shiny.png"] = f"{BASE}/pokemon/shiny/{dex}.png"
    for item in catalog["items"]:
        if item.get("emoji"):
            continue
        wanted[f"item-{item['id']}.png"] = f"{BASE}/items/{item['id']}.png"

    failures = []

    def download(entry):
        filename, url = entry
        path = os.path.join(SPRITES, filename)
        if os.path.exists(path) and os.path.getsize(path) > 0:
            return
        data = get(url)
        if data is None:
            failures.append(filename)
            return
        with open(path, "wb") as out:
            out.write(data)

    with ThreadPoolExecutor(16) as pool:
        list(pool.map(download, wanted.items()))
    print(f"{len(wanted) - len(failures)} of {len(wanted)} sprites in {os.path.normpath(SPRITES)}")
    if failures:
        print("not found (the app shows an emoji instead): " + ", ".join(sorted(failures)), file=sys.stderr)


main()
