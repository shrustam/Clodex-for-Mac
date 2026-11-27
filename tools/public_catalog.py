#!/usr/bin/env python3 -B
"""The speech-model catalog Clodex for Mac ships (Resources/shared/asr_catalog.json), made from a full catalog of the
same format: every file keeps only its public source. The "mirror" fields go, so do the variants with a file off the
public hosts (GitHub, Hugging Face) — the Android phones' NPU builds — and a model left with no public file.

Usage: python3 -B tools/public_catalog.py FULL_CATALOG.json [OUT.json]
Speech models ("models"), voices ("voices") and a single file set ("files", RUAccent's) alike.
OUT defaults to Resources/shared/asr_catalog.json next to this script's folder.
"""
import json
from pathlib import Path
import sys
from urllib.parse import urlparse

PUBLIC_HOSTS = ("github.com", "huggingface.co")


def public(url):
    host = (urlparse(url).hostname or "").lower()
    return any(host == h or host.endswith("." + h) for h in PUBLIC_HOSTS)


def strip(node):
    """The node without "mirror" keys and without variants (a dict with "files", such as the phones' NPU builds) that
    have a file off the public hosts, at any depth; a dict left empty by that goes too."""
    if isinstance(node, dict):
        out = {}
        for k, v in node.items():
            if k == "mirror":
                continue
            if isinstance(v, dict) and "files" in v and not all(public(u) for u in urls(v.get("files"))):
                continue
            v = strip(v)
            if v == {}:
                continue
            out[k] = v
        return out
    if isinstance(node, list):
        return [strip(v) for v in node]
    return node


def urls(node):
    if isinstance(node, dict):
        for k, v in node.items():
            if k == "url" and isinstance(v, str):
                yield v
            else:
                yield from urls(v)
    elif isinstance(node, list):
        for v in node:
            yield from urls(v)


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    source = Path(sys.argv[1]).expanduser()
    out = Path(sys.argv[2]) if len(sys.argv) == 3 else Path(__file__).resolve().parents[1] / "Resources/shared/asr_catalog.json"
    catalog = strip(json.loads(source.read_text(encoding="utf-8")))
    if not isinstance(catalog, dict):
        sys.exit("a catalog is a JSON object")
    if "files" in catalog and "models" not in catalog and "voices" not in catalog:   # one file set (RUAccent)
        bad = [u for u in urls(catalog) if not public(u)]
        if bad:
            sys.exit(f"files off the public hosts: {bad[:3]}")
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(catalog, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
        print(f"{out}: one file set, public")
        return 0
    key = "voices" if "voices" in catalog else "models"
    kept, dropped = [], []
    for model in catalog.get(key, []):
        found = list(urls(model))
        (kept if found and all(public(u) for u in found) else dropped).append(model)
    catalog[key] = kept
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(catalog, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"{out}: {len(kept)} models kept, {len(dropped)} dropped: {', '.join(m.get('id', '?') for m in dropped)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
