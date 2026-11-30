#!/usr/bin/env python3 -B
"""Keeps private things out of this public repository.

  python3 -B tools/check_public.py           the staged change (the pre-commit hook, .githooks/pre-commit)
  python3 -B tools/check_public.py --all     every tracked file (CI)

Refused: paths under Private/ and Local.xcconfig (local only), common secret formats (API keys, tokens, private keys),
any word of the local deny list ~/.config/clodex/public-denylist — one case-insensitive regular expression per
line, # for comments (the deny list stays on your Mac: it would publish what it guards) — and Cyrillic letters outside
the language data (owner 28.11.2026: code, comments, docs and the interface in English; the words a spoken language
needs live in CYRILLIC_DATA).

Also refused: a raw JSONSerialization.data(withJSONObject:) in a Swift file outside Shared/ (the iPhone app compiles
Shared/) without an isValidJSONObject guard on its line or the few before it. NSJSONSerialization raises an Objective-C
exception that try? does not catch for what is not JSON, and the app dies (27.11.2026, 30.11.2026): JSON.data
(Clodex/Keys.swift) checks first.
"""
from pathlib import Path
import re
import subprocess
import sys

BLOCKED_PATHS = [re.compile(r"^Private(/|$)"), re.compile(r"(^|/)Local\.xcconfig$")]
SECRETS = [
    re.compile(p) for p in (
        r"sk-ant-[A-Za-z0-9_-]{10,}", r"sk-proj-[A-Za-z0-9_-]{10,}", r"\bsk-[A-Za-z0-9]{32,}",
        r"\bgh[pousr]_[A-Za-z0-9]{30,}", r"github_pat_[A-Za-z0-9_]{30,}", r"\bAKIA[0-9A-Z]{16}\b",
        r"\bxox[abprs]-[A-Za-z0-9-]{10,}", r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
    )
]
DENYLIST = Path.home() / ".config/clodex/public-denylist"
CYRILLIC = re.compile("[\u0400-\u04FF]")
# the language data: Russian speech's text norm, phonemes and stress, the voice's warm-up; the stop words, greetings
# and words Clodex listens for; the keyboard layouts' checks; the models' and voices' catalogs
CYRILLIC_DATA = [re.compile(p) for p in (
    r"^Shared/Speech/Speech/(TextNorm|G2p|RuAccent|Piper)\.swift$",
    r"^Clodex/Voice/(StopWords|Greeting|Words)\.swift$",
    r"^Clodex/Keyboard/Layouts\.swift$",
    r"^Resources/shared/[^/]+\.json$",
)]
SELF = "tools/check_public.py"
RAW_JSON = re.compile(r"JSONSerialization\.data\(withJSONObject:")
JSON_GUARD = re.compile(r"JSONSerialization\.isValidJSONObject\(")
GUARD_LINES = 5   # how far above the call its guard may stand


def git(*args):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout


def denied():
    if not DENYLIST.exists():
        return []
    lines = [line.strip() for line in DENYLIST.read_text(encoding="utf-8").splitlines()]
    return [re.compile(line, re.IGNORECASE) for line in lines if line and not line.startswith("#")]


def texts(everything):
    """(path, text) of each file to check: the staged added lines, or every tracked file whole."""
    if everything:
        for path in git("ls-files").splitlines():
            data = Path(path).read_bytes() if Path(path).is_file() else b""
            if b"\0" not in data[:8000]:
                yield path, data.decode("utf-8", "replace")
        return
    for path in git("diff", "--cached", "--name-only", "--diff-filter=ACMR").splitlines():
        diff = git("diff", "--cached", "--unified=0", "--", path)
        added = [line[1:] for line in diff.splitlines() if line.startswith("+") and not line.startswith("+++")]
        yield path, "\n".join(added)


def raw_json(everything):
    """A raw JSONSerialization.data(withJSONObject:) without its guard, in each Swift file to check (whole: the guard
    stands before the call, so a staged file is read from the index, not from its added lines alone)."""
    if everything:
        paths = git("ls-files", "*.swift").splitlines()
    else:
        paths = [p for p in git("diff", "--cached", "--name-only", "--diff-filter=ACMR").splitlines() if p.endswith(".swift")]
    problems = []
    for path in paths:
        if path.startswith("Shared/") or any(b.search(path) for b in BLOCKED_PATHS):
            continue
        text = Path(path).read_text(encoding="utf-8", errors="replace") if everything else git("show", f":{path}")
        lines = text.splitlines()
        for n, line in enumerate(lines, 1):
            if RAW_JSON.search(line.split("//")[0]) and not any(JSON_GUARD.search(l) for l in lines[max(0, n - 1 - GUARD_LINES):n]):
                problems.append(f"{path}:{n}: JSONSerialization.data(withJSONObject:) without an isValidJSONObject guard (use JSON.data)")
    return problems


def main():
    everything = "--all" in sys.argv[1:]
    paths = git("ls-files").splitlines() if everything else git("diff", "--cached", "--name-only").splitlines()
    problems = [f"{p}: a local-only path" for p in paths if any(b.search(p) for b in BLOCKED_PATHS)]
    words = denied()
    for path, text in texts(everything):
        if path == SELF:
            continue
        for n, line in enumerate(text.splitlines(), 1):
            for pattern in SECRETS:
                if pattern.search(line):
                    problems.append(f"{path}:{n}: looks like a secret ({pattern.pattern[:20]}…)")
            for pattern in words:
                if pattern.search(line):
                    problems.append(f"{path}:{n}: matches the local deny list")
            if CYRILLIC.search(line) and not any(d.search(path) for d in CYRILLIC_DATA):
                problems.append(f"{path}:{n}: Cyrillic outside the language data (write it in English, or put the words in Clodex/Voice/Words.swift)")
    problems += raw_json(everything)
    if problems:
        print("check_public: refused —\n  " + "\n  ".join(problems), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
