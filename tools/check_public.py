#!/usr/bin/env python3 -B
"""Keeps private things out of this public repository.

  python3 -B tools/check_public.py           the staged change (the pre-commit hook, .githooks/pre-commit)
  python3 -B tools/check_public.py --all     every tracked file (CI)
  python3 -B tools/check_public.py --push    the commits a push sends (the pre-push hook, .githooks/pre-push; reads
                                             git's "<local ref> <sha> <remote ref> <sha>" lines on stdin): each one's
                                             message, author and committer, and its added lines
  python3 -B tools/check_public.py --text    a text on stdin, e.g. a pull request's title and description before
                                             `gh pr create` or `gh pr edit`
  python3 -B tools/check_public.py --range A..B   the commits of a range as --push checks them (CI: a pull
                                             request's commits, a push's)
  python3 -B tools/check_public.py --gh-hook the Claude Code PreToolUse hook (.claude/settings.json): a `gh` command's
                                             title, body, comment and fields (pull requests, issues, `gh api`) checked
                                             as --text before it runs; refused, the command does not run

Refused: paths under Private/ and Local.xcconfig (local only), common secret formats (API keys, tokens, private keys),
a personal email address or a Mac's home folder (/Users/<name>/: CI refuses them too),
any word of the local deny list ~/.config/clodex/public-denylist — one case-insensitive regular expression per
line, # for comments (the deny list stays on your Mac: it would publish what it guards) — and Cyrillic letters outside
the language data (owner 28.11.2026: code, comments, docs and the interface in English; the words a spoken language
needs live in CYRILLIC_DATA).

A commit's author and committer email must be a GitHub noreply address (owner 02.12.2026: a personal email and the
Macs' names reached the public history through commits' authors and messages, which the staged-lines check never saw).

In a Swift file's lines (added ones, or all with --all), a dated note outside a // comment: a prompt, a tool's description or a text the app
shows reaches every user, and «(owner 02.12.2026: answers got slower…)» is one user's story there (owner 02.12.2026:
«that part is about me; if it is the general prompt, it must not reach every user»). The reason goes in a comment
beside it; the text says the rule alone.

Also refused: a raw JSONSerialization.data(withJSONObject:) in a Swift file outside Shared/ (the iPhone app compiles
Shared/) without an isValidJSONObject guard on its line or the few before it. NSJSONSerialization raises an Objective-C
exception that try? does not catch for what is not JSON, and the app dies (27.11.2026, 30.11.2026): JSON.data
(Clodex/Keys.swift) checks first. So are other calls that end the app on a bad moment instead of failing: FileHandle's
old methods (an Objective-C exception on an I/O error) and DispatchQueue.main.sync (a trap on the main thread;
onMain in Clodex/Dictation/Support.swift waits safely). Owner 03.12.2026: no uncaught exceptions, Clodex must not fall.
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
# what is personal in anyone's repository, so CI refuses it too (the deny list stays local): a personal email
# address, a Mac's home folder
PERSONAL = [
    (re.compile(r"\b[A-Za-z0-9._%+-]+@(?!(users\.noreply\.)?github\.com\b|anthropic\.com\b|example\.(com|org)\b)"
                r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.(com|net|org|ru|io|me|dev|app|ae|co|uk|de|eu)\b", re.IGNORECASE),
     "a personal email address"),
    (re.compile(r"/Users/(?!Shared\b)[a-z][a-z0-9._-]*/"), "a Mac's home folder (write ~ instead)"),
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
# calls that end the app instead of failing, each with what to use (see the module's description)
CRASHERS = [
    (re.compile(r"\.(readDataToEndOfFile|seekToEndOfFile)\(\)|\.readData\(ofLength:|\.seek\(toFileOffset:|FileHandle\.\w+\.write\(Data\("),
     "FileHandle's old method raises an Objective-C exception on an I/O error that try? does not catch "
     "(use readToEnd, seekToEnd, read(upToCount:), seek(toOffset:), write(contentsOf:))"),
    (re.compile(r"DispatchQueue\.main\.sync\b"), "DispatchQueue.main.sync traps on the main thread (use onMain)"),
]
CRASHERS_OK = {"Clodex/Dictation/Support.swift"}   # onMain itself
DATED = re.compile(r"\b\d{1,2}\.\d{1,2}\.20\d{2}\b")
COMMENT = re.compile(r"(^\s*//|\s//\s).*$")   # a whole-line or trailing comment (not https://)


def dated_note(path, n, line):
    """A dated note in a Swift line's code or text, not in its comment (see the module's description)."""
    if path.endswith(".swift") and DATED.search(COMMENT.sub("", line)):
        return [f"{path}:{n}: a dated note in a text every user's app carries (a prompt, a description): say the rule "
                f"alone there, put the date and the story in a // comment beside it"]
    return []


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
        if everything and not Path(path).is_file():
            continue  # removed from the tree, not yet from the index
        text = Path(path).read_text(encoding="utf-8", errors="replace") if everything else git("show", f":{path}")
        lines = text.splitlines()
        for n, line in enumerate(lines, 1):
            if RAW_JSON.search(line.split("//")[0]) and not any(JSON_GUARD.search(l) for l in lines[max(0, n - 1 - GUARD_LINES):n]):
                problems.append(f"{path}:{n}: JSONSerialization.data(withJSONObject:) without an isValidJSONObject guard (use JSON.data)")
            if path not in CRASHERS_OK:
                problems += [f"{path}:{n}: {why}" for pattern, why in CRASHERS if pattern.search(line.split("//")[0])]
    return problems


NOREPLY = re.compile(r"(@users\.noreply\.github\.com|^noreply@github\.com)$")
ZERO = "0" * 40


def line_problems(path, n, line, words, data_ok=False):
    out = []
    for pattern in SECRETS:
        if pattern.search(line):
            out.append(f"{path}:{n}: looks like a secret ({pattern.pattern[:20]}…)")
    for pattern, what in PERSONAL:
        if pattern.search(line):
            out.append(f"{path}:{n}: {what}")
    for pattern in words:
        if pattern.search(line):
            out.append(f"{path}:{n}: matches the local deny list")
    if CYRILLIC.search(line) and not data_ok:
        out.append(f"{path}:{n}: Cyrillic outside the language data (write it in English, or put the words in Clodex/Voice/Words.swift)")
    return out


def pushed(stdin):
    """The commits a push sends that no remote-tracking branch has yet."""
    commits = []
    for line in stdin.splitlines():
        parts = line.split()
        if len(parts) != 4 or parts[1] == ZERO:
            continue
        commits += git("rev-list", parts[1], "--not", "--remotes").split()
    return list(dict.fromkeys(commits))


def commit_problems(sha, words):
    out = []
    meta = git("show", "-s", "--format=%an%x00%ae%x00%cn%x00%ce%x00%B", sha).split("\0", 4)
    an, ae, cn, ce, body = meta + [""] * (5 - len(meta))
    for who, email in ((an, ae), (cn, ce)):
        if not NOREPLY.search(email.strip()):
            out.append(f"commit {sha[:8]}: the email {email!r} is not a GitHub noreply address")
        out += line_problems(f"commit {sha[:8]} name", 1, who, words)
    for n, line in enumerate(body.splitlines(), 1):
        out += line_problems(f"commit {sha[:8]} message", n, line, words)
    for path in git("diff-tree", "--no-commit-id", "--name-only", "-r", "--root", "--diff-filter=ACMR", sha).splitlines():
        if path == SELF:
            continue
        if any(b.search(path) for b in BLOCKED_PATHS):
            out.append(f"commit {sha[:8]}: {path}: a local-only path")
        diff = git("show", "--format=", "--unified=0", sha, "--", path)
        added = [line[1:] for line in diff.splitlines() if line.startswith("+") and not line.startswith("+++")]
        data_ok = any(d.search(path) for d in CYRILLIC_DATA)
        for n, line in enumerate(added, 1):
            out += line_problems(f"commit {sha[:8]} {path}", n, line, words, data_ok)
            out += dated_note(f"commit {sha[:8]} {path}", n, line) if path.endswith(".swift") else []
    return out


GH_TEXT_FLAGS = {"--title", "-t", "--body", "-b", "--field", "-f", "--raw-field", "--message", "-m"}
GH_FILE_FLAGS = {"--body-file", "-F", "--input"}


def gh_texts(command):
    """The texts a shell command's `gh` calls would publish: their title, body, comment and field values, and the
    files they read them from (owner 02.12.2026: a pull request's description had carried the Macs' names)."""
    import shlex
    try:
        tokens = shlex.split(command, posix=True)
    except ValueError:
        return [command]   # unparsable: the whole command is checked
    out, i, in_gh = [], 0, False
    while i < len(tokens):
        t = tokens[i]
        if t in ("&&", "||", ";", "|"):
            in_gh = False
        elif t == "gh" or t.endswith("/gh"):
            in_gh = True
        elif in_gh:
            flag, eq, value = t.partition("=")
            if flag in GH_TEXT_FLAGS | GH_FILE_FLAGS and not eq and i + 1 < len(tokens):
                value, eq = tokens[i + 1], "="
                i += 1
            if eq and flag in GH_TEXT_FLAGS:
                out.append(value.split("=", 1)[1] if flag in ("--field", "-f", "--raw-field") and "=" in value else value)
            elif eq and flag in GH_FILE_FLAGS:
                if flag == "-F" and "=" in value:   # gh api's typed field: key=value, key=@file
                    value = value.split("=", 1)[1]
                path = Path(value.lstrip("@")).expanduser()
                out.append(path.read_text(encoding="utf-8", errors="replace") if path.is_file() else value)
        i += 1
    return out


def ours(command):
    """The command publishes in this repository: no --repo/-R naming another one, and a `gh api` call names this
    one's path (another repository may be in another language, private, or the owner's own tracker)."""
    try:
        url = git("remote", "get-url", "origin").strip()
    except subprocess.CalledProcessError:
        return True
    name = re.sub(r"\.git$", "", re.sub(r"^.*github\.com[:/]", "", url))
    other = re.search(r"(?:--repo|-R)[= ]+['\"]?([\w.-]+/[\w.-]+)", command)
    if other and other.group(1).lower() != name.lower():
        return False
    if re.search(r"\bgh\s+api\b", command):
        return f"repos/{name}".lower() in command.lower() or "graphql" in command
    return True


def gh_hook(stdin):
    """Claude Code's PreToolUse hook: exit 2 (the command is refused, the reason shown to the agent) when a `gh`
    command would publish what --text refuses."""
    import json
    try:
        command = (json.loads(stdin).get("tool_input") or {}).get("command") or ""
    except ValueError:
        return 0
    if not re.search(r"(^|[\s;&|/])gh\s", command) or not ours(command):
        return 0
    words = denied()
    problems = [p for text in gh_texts(command) for n, line in enumerate(text.splitlines(), 1)
                for p in line_problems("gh text", n, line, words)]
    if problems:
        print("check_public: this gh command would publish private or non-English text; rewrite it —\n  "
              + "\n  ".join(problems), file=sys.stderr)
        return 2
    return 0


def report(problems):
    if problems:
        print("check_public: refused —\n  " + "\n  ".join(problems), file=sys.stderr)
        return 1
    return 0


def main():
    words = denied()
    if "--push" in sys.argv[1:]:
        return report([p for sha in pushed(sys.stdin.read()) for p in commit_problems(sha, words)])
    if "--gh-hook" in sys.argv[1:]:
        return gh_hook(sys.stdin.read())
    if "--range" in sys.argv[1:]:
        span = sys.argv[sys.argv.index("--range") + 1]
        return report([p for sha in git("rev-list", span).split() for p in commit_problems(sha, words)])
    if "--text" in sys.argv[1:]:
        return report([p for n, line in enumerate(sys.stdin.read().splitlines(), 1) for p in line_problems("text", n, line, words)])
    everything = "--all" in sys.argv[1:]
    paths = git("ls-files").splitlines() if everything else git("diff", "--cached", "--name-only").splitlines()
    problems = [f"{p}: a local-only path" for p in paths if any(b.search(p) for b in BLOCKED_PATHS)]
    for path, text in texts(everything):
        if path == SELF:
            continue
        data_ok = any(d.search(path) for d in CYRILLIC_DATA)
        for n, line in enumerate(text.splitlines(), 1):
            problems += line_problems(path, n, line, words, data_ok)
            problems += dated_note(path, n, line)
    problems += raw_json(everything)
    return report(problems)


if __name__ == "__main__":
    sys.exit(main())
