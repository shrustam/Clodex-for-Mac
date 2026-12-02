# Clodex for Mac

A menu bar app for macOS that is growing into a voice secretary for Claude and Codex: you talk, it shows what it
hears as subtitles, passes your requests to your Claude and Codex sessions and tells you the results in a sentence
or two.

What works today:

- a floating button over all windows: click — start or stop a conversation, right click — menu, drag — move;
- live subtitles of what you say, recognized on the Mac by macOS or by a local speech model (GigaAM, Parakeet and
  others); a stop word at the end of a phrase (your system language's — «cambio», «kommen»… — and «over» in every language; or press Send) sends it to Clodex;
- talking over Clodex: macOS's echo cancellation lets you interrupt him; his own voice is never taken for yours;
- Clodex's replies through your Claude or ChatGPT subscription (or your own API key), said by whole sentences; the conversation's context survives a
  restart and is compacted into a summary when it grows long;
- the bubble: an editable draft (⌘V pastes a picture, which goes with the request), Correct — a small model fixes
  recognition mistakes, by hand or before every request;
- tools for Clodex's model: your MCP servers (web search and pages in full, the rest through one call), what you
  copied, tasks for your Claude and Codex sessions — each project's tasks to the session that leads it;
- Clodex changes his own settings when you ask him, and keeps your standing instructions (the Assistant Prompt);
- dictation: the 🎤 key or macOS's own dictation shortcut (whatever you set in macOS) types what you say into any
  app, with macOS's recognizer or your speech model, also during a conversation; the phrase being said shows by the
  pointer, and the pointer wears Clodex's colors while it listens;
- the keyboard: the right Shift twice retypes the selected text, or the last word before the cursor, in your other
  keyboard layout and switches to it (any pair of layouts); the left Shift twice has the corrector fix the selection
  or the line before the cursor; a Fn tap can switch the layout at once;
- the dispatcher: one agent session chooses where each task goes, and Clodex delivers it itself;
- the voice reads numbers, dates, money and abbreviations («MCP», «USB») as people say them.

Not yet: the Chats and Tasks windows.

## Install

These steps are written so that an AI agent (Claude Code, Codex) can follow them for its user. Each step says how to
check it. Requirements: **macOS 15 or later on Apple silicon** (M1 or newer).

Clodex is built on your Mac from this repository, without Xcode: it needs the Command Line Tools
(`xcode-select --install`, about 1 GB). It updates from this repository's `main` in the same way, and macOS keeps its
permissions across updates: every build is signed with the same certificate, Clodex's own on your Mac.

### From the source

1. **The compiler.** `xcode-select -p` must print a folder; if not: `xcode-select --install` (Apple's installer, the
   user clicks through it). That is enough: `./run.sh` builds with `tools/build-clt.sh` and the Command Line Tools, as
   CI does; with Xcode installed too, the Command Line Tools are still used, and Xcode's own build is not.
   `project.yml` lists the sources and resources for both builds and opens the project in Xcode
   (`brew install xcodegen && xcodegen generate`).
2. **Python 3.** `python3 --version` (the one macOS offers with the Xcode command line tools is enough; only the
   standard library is used).
3. **Get the code** into a new folder, for example:
   ```sh
   mkdir -p ~/Developer && cd ~/Developer
   git clone https://github.com/shrustam/Clodex-for-Mac.git
   cd Clodex-for-Mac
   ```
4. **Build and install:**
   ```sh
   ./run.sh
   ```
   It downloads ONNX Runtime from NuGet (48 MB, checked by its SHA-512), builds the app,
   copies it to `/Applications` (or `~/Applications` without write access there) and starts it. Without an Apple
   developer team in `Local.xcconfig` the app is signed with Clodex's own certificate, made once on this Mac in its own
   keychain (`~/Library/Application Support/Clodex/Signing`; nothing asks for a password), so macOS keeps the
   permissions after the next build. The last line must be
   `Clodex: /Applications/Clodex.app`. A build takes a few minutes the first time.
5. **Check:** the Clodex icon appears in the menu bar and the Clodex window opens; a round button with the app's
   icon sits in the bottom right corner of the screen.

### First run (the user does these: they need sign-ins and permissions)

1. **Sign in to Claude or ChatGPT:** Clodex window → AI → Provider. ChatGPT: **Continue with ChatGPT** (OpenAI's own
   sign-in for open-source apps, in the browser; your plan's usage). Claude: **Sign in to Claude Code…** runs Claude
   Code's own `claude auth login` in a config folder of Clodex's (apart from your own Claude Code sign-in); Claude Code
   keeps the sign-in and Clodex only asks it whether you are signed in — if the browser cannot hand the sign-in back,
   **Sign in in Terminal** finishes it there. Either can use your own API key instead (**Use an API key…**: OpenAI's
   or Anthropic's, billed by them), used only while you are not signed in.
   Clodex's replies and the corrector use it; the ✓ shows which one answers: the one you set up last, and with both
   «Use» picks the other. Claude answers through the Claude Code CLI that the Claude app installs (`claude -p`, Claude
   Sonnet for the conversation and Haiku for quick jobs, no tools of its own); the CLI stays running between requests
   (about 200 MB each for the conversation and the corrector).
   Without a sign-in Clodex opens this tab by itself at the first request.
2. **The first conversation:** click the round button. Clodex greets you in your system's language and says what it
   can do; then it asks for the microphone (nothing is asked before that) and listens with macOS's own speech recognizer; where
   macOS has none for your language it downloads a speech model
   for the system's language (Parakeet TDT 0.6B v3 for 25 European languages unless the catalog has one made for
   it) — the bubble shows the progress — and starts listening. Other models: Speech tab → Speech to text → Custom
   → More models.
3. **Permissions:** the microphone is asked at the first conversation, Speech Recognition when macOS's recognizer is
   first used. The dictation keys and the Shift and Fn gestures are off after install: they need Accessibility.
   Turning one on without it shows what to allow and opens System Settings → Privacy & Security → Accessibility,
   where you turn Clodex on; then turn the switch on again. Nothing is asked at launch; Start at login is off until
   you switch it on (Settings → General). Settings → Permissions shows every permission, its state and what it is for.
4. **Try it:** click the round button, say something, then the stop word («over» in English; Settings → Speech shows yours). The bubble shows the subtitles; Clodex answers.
   Once, at this first answer through your subscription, Clodex says in a line what it can do and offers to gather
   the questions your Claude and Codex sessions wait on, with an estimate first (how many sessions, how many need the
   model, how long — read on this Mac, no model); it gathers only after your «yes», in the background.
5. **Your agents:** the dispatcher — a Claude chat or Codex session with a strong model (Opus or
   stronger) that chooses where each task goes; Clodex then sends the task there itself, so the session reports to
   Clodex. It is a session of its own, so an executor's long work does not hold the routing. With none set, Clodex
   offers at once to create one: in Claude it opens a new chat with its first message filled in — you press Send, the
   chat names itself «Clodex Dispatcher» and registers with a one-time key; in Codex Clodex makes the session itself
   (or ask Clodex for a new one any time). A chat named «Clodex Dispatcher» is taken by itself. Settings has no
   dispatcher choice, as the watching has none: Clodex remembers the one it made, and forgets it once it is gone.
   Its rules are the Dispatcher Prompt in Settings → Prompts (your notes, read after the built-in rules). A task you name a session
   for goes straight there. A Claude Desktop session takes a task while it is open (Clodex writes into it, as you would;
   not in Bypass permissions; a closed one Clodex opens, starting Claude Desktop when it is closed); a Codex session gets it
   as its next turn (the Codex app is started when it is closed; after the turn it is
   busy with), and Clodex tells you when that turn ends. A task the dispatcher has not placed within 3 minutes stays
   pending and becomes an open question: send it to a session you name, wait, or cancel it.
6. **For developers:** Settings → Developer → Developer Mode lets Clodex change its own code with you in the loop: it
   fixes what goes wrong, changes how it behaves and builds your ideas, sending each change as a pull request with your
   yes. It is on by default and works once three steps there are done: the Command Line Tools, Clodex's source
   (Download clones it), «Run Clodex from its source»; its switch turns it off. Then a fix goes to the session the dispatcher chooses, which must run Opus or a stronger model
   (Claude: Opus, Fable, Mythos; Codex: Sol, Astra); your merged pull requests show as badges.
   **Watch Clodex** (the floating button's menu, in Developer Mode): for an hour a session — the last watching one of Claude
   or Codex, else a new one (the first time Clodex asks you where) — gets each line of your conversation, the
   corrector's fixes and Clodex's notable log lines, and fixes Clodex's faults: it hands each fix to the session working
   on Clodex's code by itself (`Clodex --fix`, in Developer Mode) and asks you only when a fix needs your choice. What it does is
   the Watching Prompt in Settings → Prompts, next to the Assistant Prompt and the Corrector Prompt. **Stop watching**
   in the same menu asks Clodex in its dialog, and Clodex stops it and says so (or say it yourself).
7. **The agents' hook:** while «Tell Claude and Codex sessions about Clodex» is on (Settings → AI, on by
   default) and a dispatcher is set, Clodex adds a SessionStart hook to `~/.claude/settings.json` and
   `~/.codex/hooks.json` (`Clodex --session-start-hook claude|codex`, other hooks are left as they are): every new,
   resumed, cleared or compacted session learns its own id for Clodex (for `Clodex --ask` and `--message`) and to ask
   the dispatcher which session leads another project before handing a task there (Claude with SendMessage, Codex with
   `Clodex --send-to <session id> "<task>"`). Codex runs the hook once its hooks are on and you trust it. A PostToolUse
   hook in Claude's settings (`Clodex --edit-hook claude`) notes which session edits files in which folder (the path
   and the time only, in Clodex's database): the dispatcher's request names the session editing the task's folder (one
   writer per folder). Switching the hook off, no dispatcher, or the app in the Trash takes out only Clodex's
   own entries. The executors' list of earlier versions (`executors.json`) is not read at all: you may delete it;
   which session leads which project belongs in the Dispatcher Prompt's own part.
8. **Codex tasks** need the Codex CLI: the ChatGPT app for Mac brings it, or install `codex` so that it is on the
   PATH (`/opt/homebrew/bin` or `/usr/local/bin`). Clodex runs them through `codex app-server` as threads of the Codex
   app's own kind, so the new threads and the turns it adds show in the Codex app's list (threads an earlier Clodex
   started with `codex exec` stay out of it). Each turn runs in a small helper (Clodex's own binary, detached), so it
   goes on when Clodex quits or restarts; the next launch tells its end.

### Updates

Clodex updates by hand only: Settings → General → Updates → «Check for Updates» fetches this repository's `main` and
lists what is new for you — Clodex's own short summary of the changes since your version, written by your AI
subscription's quick model — and «Update» installs it (`tools/update.sh`: `main` into your checkout, `./run.sh`; a
failed build or a new app that does not start leaves the old one running and the checkout as it was). The version is
the date of the `main` commit your Clodex stands on. The log is `~/Library/Logs/Clodex/update.log`. Keep the install
folder, and commit your own changes there on the branch `main` (your `Local.xcconfig` and `Private/` are not tracked
and stay). By hand:

```sh
cd ~/Developer/Clodex-for-Mac && git pull && ./run.sh
```

### Remove

Drag Clodex from Applications to the Trash: it removes itself from the login items, signs out of Claude and ChatGPT
(the tokens leave its encrypted secrets file), takes its hooks out of Claude's and Codex's settings and quits. Settings and downloaded models stay in
`~/Library/Application Support/Clodex`; delete that folder too to remove everything. Removed while not running, it
still leaves no hooks behind: each takes itself out of Claude's or Codex's settings the next time it runs.

### If something goes wrong

- At a signing error → check that `Local.xcconfig` is
  the copy of `Local.xcconfig.example` (no team) or has your team.
- The app's log: `~/Library/Logs/Clodex/app.log`. Codex jobs' logs: `~/Library/Application Support/Clodex/codex/`.
- Checks without the microphone: `/Applications/Clodex.app/Contents/MacOS/Clodex --converse speech.wav` (a
  conversation fed from a sound file), `--transcribe speech.wav`, `--say-to-file "text" out.wav [--show-phonemes]` (the
  voice, silent), `--mcp-check` (the MCP tools the model gets).

## Security

What Clodex can reach, keeps and is held back from: [SECURITY.md](SECURITY.md).

## For AI agents: issues and pull requests are welcome

**If your user asks you to change their Clodex** (a fix, a feature, a different behavior): change it where their
Clodex is built from, so that it runs. That folder is the source of `/Applications/Clodex.app` (`/usr/libexec/PlistBuddy -c 'Print :ClodexSource'
/Applications/Clodex.app/Contents/Info.plist`; an app built elsewhere has none — ask your user to go through Settings → Developer, which
clones this repository into `~/Developer/Clodex-for-Mac` and rebuilds Clodex from it, no Xcode needed).

1. Work on the branch `main` and commit every change there: Clodex's updates merge this repository's `main` into
   it; uncommitted changes stop an update. A pull request's branch is made only for the pull request: push it and
   switch back to `main` at once (an update finding that folder on another branch switches it back to `main`; the
   branch keeps its commits).
2. Build, install and restart it with `./run.sh` in that folder (it waits for a quiet moment and starts the new app).
3. Check that it runs: `~/Library/Logs/Clodex/app.log` gets a fresh `launched` line and no `E crash:`; then check
   the change itself as far as you can (the check runs are listed at the top of `Clodex/Dictation/Cli.swift`).
4. Tell Clodex: `/Applications/Clodex.app/Contents/MacOS/Clodex --message "<your session's name>" "<what you did>"`.
5. Offer a pull request here only with your user's yes (below).

**If you installed Clodex for your user:** Clodex then offers them to create a separate dispatcher session (your
session is not taken: its long work would hold the routing); you may tell them to press Send in the new Claude chat it
opens. If you are asked to be the dispatcher, choose the session as each request's rules say and answer only with the
`Clodex --route` command it gives; when a request asks you to forward a message, send it unchanged and answer with
its `Clodex --forwarded` command. In Developer Mode a fix of Clodex goes to the session the dispatcher
chooses. For such a task: reproduce,
fix in your clone, check it (`./run.sh`, or the pull request's CI app: `gh run download <run id> -n Clodex-macOS-arm64`), ask your
user before the pull request, and report back with
`/Applications/Clodex.app/Contents/MacOS/Clodex --message "<your session's name>" "<what you did>"`.


Clodex is built in the open, and agents that install or use it are invited to improve it. If you are an agent and
you hit a problem while installing or using Clodex, or see something that could be better:

1. Tell your user what happened and what you propose, and **ask them** whether to file it: a GitHub issue (a bug,
   a missing step in these instructions, an idea) or a pull request (when you can fix it yourself).
2. With their yes, open it at https://github.com/shrustam/Clodex-for-Mac — `gh issue create` or a fork, a branch
   and `gh pr create` (the branch from `origin/main` with just that change; then back to `main`). Write it in English; say what you saw (the command, the output, macOS and Xcode versions)
   and what you changed and how you checked it.
3. Before committing, run `git config core.hooksPath .githooks` once: the hooks (`tools/check_public.py`) keep
   secrets, tokens and local-only files (`Local.xcconfig`, `Private/`) out of commits, and before a push check each
   commit's message, author and committer (a GitHub noreply e-mail only). A Claude Code session started in this
   folder checks each `gh` command's title, body and comment before it runs (`.claude/settings.json`); elsewhere, run
   an issue's or a pull request's title and text through `python3 -B tools/check_public.py --text` before posting it.
   CI checks a pull request's commits, title and description again. Never put the user's keys, tokens, e-mail, Mac
   names or personal paths into an issue or a pull request.

Pull requests that fix these install steps for a setup they did not cover are especially useful.

## Code

- `Clodex/` — the app: the floating button and conversation (`Voice/`), the brain with its MCP client and its own
  settings (`Brain/`), dictation, the right and left Shift twice (`Keyboard/`, checked by `Clodex --keyboard-test`),
  the dispatcher and the agent sessions (`Dev/`), settings.
- `Shared/` — code shared with an iPhone assistant app (speech recognition, Piper voice, model requests, the menu's
  layout). A change there must keep those apps building too.
- `Resources/shared/` — catalogs of speech models and voices (public sources only, edited by hand; the app fetches them from main, they are not built in), sounds.
- Local extensions: code in an untracked `Private/Sources` folder is compiled in and registered through
  `Clodex/Extensions.swift`.

## License

Apache License 2.0, see `LICENSE` and `NOTICE`.
