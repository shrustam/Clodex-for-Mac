# Security

What Clodex for Mac can reach, what it keeps, and what holds it back. A change of what Clodex can do updates
this page in the same pull request.

## Permissions macOS asks for

Nothing is asked at install or launch; each permission is asked when its feature is first used.

| Permission | Asked when | Used for |
| --- | --- | --- |
| Microphone | the first conversation or dictation | hearing you; nothing is recorded to disk |
| Speech Recognition | the first use of macOS's own recognizer | recognition on the Mac (on-device only) |
| Accessibility | you turn on a Shift, Fn or dictation key feature | hearing those keys, pasting and retyping text |
| Personal Voice | you press Allow (Speech → Voice or Permissions) | speaking in the voice you made in System Settings |

Settings → Permissions shows each one's state and what it is for. Start at login (off by default, Settings → General)
needs no permission: macOS lists Clodex in Login Items and says so in a notification.

The keyboard features are off after install and stay off without Accessibility. While on, Clodex watches Shift, Fn
and its dictation key; it never writes typed text to its log, only lengths. Two of them change a macOS setting while
on and give it back when turned off or when Clodex goes to the Trash: switching the layout by Fn sets «Press 🌐 key to»
to Do Nothing (else macOS would switch too), and Clodex's dictation key turns macOS's own dictation shortcut off (else
both dictations would start).

## Network

Clodex talks only to:

- your AI provider: OpenAI (`auth.openai.com`, `api.openai.com`) after you sign in to ChatGPT or set your OpenAI API
  key — your requests, the conversation's context and pictures you paste go there; or Anthropic through its own Claude
  Code CLI (`claude` from Claude Desktop) — Clodex runs `claude -p` without its built-in tools, settings, MCP servers
  or saved sessions, in an empty folder, with a Claude Code config folder of its own
  (`~/Library/Application Support/Clodex/claude/config`, so none of your own Claude Code state goes with it), with its
  non-essential traffic off. The Claude sign-in is Claude Code's own (`claude auth login`, kept by Claude Code in your
  Keychain under that folder): Clodex never sees or stores it, it only runs `claude auth status`; with your Anthropic
  API key instead, Clodex gives the key to that CLI process only; it starts at the first request
  and ends with Clodex; the
  conversation, its context and pasted pictures go to Anthropic;
- GitHub (`api.github.com`, `github.com`) — «Check for Updates» (`git fetch` of this repository's `main`); on the Developer tab once its steps are done, the public list
  of your pull requests to this repository, by your GitHub login (read from gh's `hosts.yml` — only its `user:` line — or from a
  fork's remote in your clone), and the source clone (`git clone`) when you press Download; the speech catalogs from
  this repository (`raw.githubusercontent.com`), and the pronunciation packs and voices published in its releases that
  you choose to download, each file checked by the SHA-256 its catalog gives;
- Hugging Face (`huggingface.co`) — speech models and voices you choose to download, each file checked by the
  SHA-256 its catalog gives;
- `fonts.gstatic.com` — Google's animated emoji for the floating button;
- MCP servers you add in Settings → AI. Only that panel can change the saved servers and which of their tools the
  model can use. An API key is bound to the full server URL, including its path. Editing the URL clears the key field,
  and requests with a key do not follow redirects. Migration keeps existing keys with one saved URL per server ID.

No analytics, no telemetry, no server of the authors.

## What is kept on the Mac

- `~/Library/Application Support/Clodex`: the conversation history and its search index (`database.db`,
  `history.json`, `brain.json`), each model call's token counts (no text), the notices waiting to be told, your agent sessions' open questions and your answers to them, the corrector's text before and after each correction, tasks and answers waiting for a chat that is not open, your prompts, settings files, downloaded
  models and voices. Clodex can delete a period of the history on request, after your yes.
- `~/Library/Application Support/Clodex/Secrets`: the ChatGPT sign-in, your API keys and MCP keys, encrypted (AES-GCM) with a key held by
  the Mac's Secure Enclave, so a copy of the folder cannot be read elsewhere; any app running as you on this Mac could
  still have them decrypted. Clodex does not use the Keychain: older versions' items are moved here once, without a
  password prompt, and removed.
- `~/Library/Logs/Clodex`: the app's and the updater's logs — events and lengths, not your words.

Dragging Clodex to the Trash signs it out and removes its login item and its hooks from Claude's and Codex's settings.
Removed any other way (not running, deleted by another app), its hooks take themselves out of those two files the next
time Claude or Codex runs them: with the app gone, the hook's command runs macOS's `osascript` on that one file, which
removes only Clodex's entries.

## What Clodex can make other programs do

- **Agent sessions.** Clodex can pass a task to a Claude Desktop chat or a Codex thread — one you name, or the one
  your dispatcher chooses (Settings → AI) — and start a Codex job in a project folder inside your home folder (not the home itself, not Library;
  the folder's Codex thread, or a new one made with the Codex app's own defaults, approvals «on request»). The task is put
  in the thread's queue (`codex queue`) and the Codex app is woken (`codex://threads/wake/…`): the app runs the turn
  itself, with its own settings, so it shows there and any approval Codex asks for is yours to give in the app. Clodex
  follows the turn by reading the app's thread history and state in `~/.codex` (read-only; an ordinary connection only
  when the app has closed its WAL files, and still only reads). Only when the queue refuses does the turn run in
  Clodex's own `codex app-server` (Codex's `workspace-write` sandbox, network as your Codex settings say, no approvals
  asked).
- **Bringing a waiting session up.** A Codex turn that likely waits for your approval, or a Claude Desktop chat held by
  its own question form or a permission for a minute, is brought up in front in its app once (not while you dictate or
  Clodex speaks, at most once in 10 minutes per chat), and Clodex says which; nothing is clicked or answered there.
- **An answer a scheduled task's chat cannot take** goes, after your yes, with its question to the dispatcher, which
  chooses the session that takes it.
  These run **only in a turn that your own request began, with nothing from
  outside read in it**; a task suggested by a web page, the clipboard, an MCP tool's answer or a message of another
  program is held until you say yes in your next request. This is checked in code, not left to the model.
- **Answers to your agent sessions' questions** go into the session that asked, under the same rule as tasks: your
  words as you said them and the decision in a line.
- **Gathering your agent sessions' open questions:** only when you ask, Clodex looks at the Claude and Codex sessions
  active in the last days (3 unless you name more) and changed since its last look; of each, only the agent's messages after your last one, text only, keys and tokens
  cut out, at most 4 KB, go to your AI subscription's quick model to find what the agent waits for from you. The
  questions are kept on this Mac. Before it, Clodex can estimate
  the gathering (at the first answer through your subscription it offers one, once): it reads those sessions'
  transcripts on this Mac only, sends nothing anywhere, and gathers only after your yes. An answer a scheduled task's
  chat cannot take goes to the dispatcher only after your yes to that.
- **Checking open questions and old notices in their sessions:** every 10 minutes, after a gathering, before a
  question is put to you and when you ask, Clodex reads, for each open question older than a few minutes whose session
  changed since its last look, that session's messages after the question (text only, keys and tokens cut out, at
  most 10 KB) and the subjects of the commits made since in that session's folder's git or Mercurial repository, and
  sends them to your AI subscription's quick model, one call per session. A question is closed only when the model
  quotes a later line that shows it settled and the quote is found in that line; the quote is kept with the question
  on this Mac. Nothing is answered for you and nothing is sent to the session. A notice older than a few minutes is
  checked the same way, once, before Clodex offers to tell it; one shown outdated is not offered.
- **The dispatcher** (Settings → AI): a task you agreed to pass on without naming a session, and a fix of
  Clodex in Developer Mode, go first as a short request to your dispatcher chat — the Dispatcher Prompt, the task's
  text, its folder, the session editing that folder now, and a one-time key. The dispatcher only chooses; Clodex itself
  delivers the original text to the session chosen. A Claude dispatcher answers with `Clodex --route <id> <key>
  <target> "<why>"`: the running Clodex takes an answer only for a request it keeps pending and only with that
  request's key (128 random bits, compared in constant time, good once); any other is refused and nothing is sent. A
  Codex dispatcher answers in its reply, which Clodex reads from its own job. A fix goes only to a session with a strong
  model. A kept task or answer whose chat Clodex opened and that still did not start (Claude Desktop keeps only a few
  chats loaded) is given to a Claude dispatcher whole, with a one-time key, to send on unchanged with Claude Desktop's
  own send_message; until it answers `Clodex --forwarded`, or for 3 minutes, Clodex sends it no other way. Pending tasks are kept on this Mac (the app's defaults) until delivered or cancelled; one not placed within 3
  minutes becomes your open question. With no dispatcher Clodex sends nothing in its place and offers to create one, on
  your yes only: in Claude it opens Claude Desktop's new-chat link with a first message filled in (nothing is sent
  until you press Send); that chat becomes the dispatcher only by running `Clodex --dispatcher-register` with the
  one-time key in that message (single use, compared in constant time; its id is taken from its own environment). In
  Codex Clodex makes one session «Clodex Dispatcher» in its own folder `~/Library/Application Support/Clodex/Dispatcher`
  (the Claude chat opens in the home folder). A new Codex session that watches Clodex works in `…/Clodex/Watch`. These
  two folders are the only ones outside your projects a Codex session of Clodex's may get, and only Clodex itself gives
  them, never an agent's or the model's choice. When it makes such a session, Clodex marks that folder trusted in your
  Codex config (`[projects."…/Clodex/Watch"] trust_level = "trusted"`, written by Codex's own `config/value/write`; the
  entry stays when Clodex is removed) and gives the session Clodex's inbox as a second workspace: its turns write there
  and in the temporary folders without asking (its notes, its reports through `Clodex --message`), read everything
  else, have no network, and anything more is asked in the Codex app as usual.
- **Listing your sessions** (`Clodex --sessions [--json]`, for a dispatcher without its own list): read only — this
  Mac's Claude chats and Codex threads of the last 3 days with id, title, folder, model, whether open, why one can't
  take messages and when last active, from the same local records Clodex reads; nothing is changed or sent.
- **Compacting a Codex thread you name** (only in a turn your own request began): Clodex runs `codex app-server` on
  this Mac, resumes that thread with its own settings and asks Codex to compact it (`thread/compact/start`): Codex
  sums up the thread's context with your Codex account, as the Codex app's own /compact does; the history stays in the
  Codex app, nothing else is sent, no tool runs; it cannot be undone. A thread the Codex app or another program holds open (its writer lock
  in `~/.codex/thread-writer-locks`, checked with `lsof`) is not touched; a Claude chat is never compacted from outside.
- **Reading an agent session** (to explain a question or a notice, or to say what an agent is doing): only the
  dispatcher's, the last 20 it delivered tasks to, the last fix's session, those a question or a notice came from, and one you name (in a turn your own request began); only your messages and the agent's answers — no
  commands, their output or files — with anything like a key, a token or a password cut out, at most 6 KB at a time.
  What it reads goes to your AI subscription, like the conversation, and counts as text from outside: tasks to agents
  in that turn wait for your yes.
- **Changing its settings and deleting history** happen only in a turn your own request began.
- **Developer Mode** (Settings → Developer, off until its steps are done) is the only way Clodex hands work on its own
  code to an agent: faults, your ideas, watching. Off, nothing of Clodex's own goes to any session.
- **Fixes, the dispatcher and watching** must use Sol or Astra in Codex, or Opus, Fable or Mythos in Claude. A weaker
  or unknown model is rejected when the dispatcher chooses it and before fixes or watching use it; a new Codex session for
  watching starts only when Codex's default model is one of those. Codex's model is read from its current local
  thread record and checked again before each watching message; a downgrade stops watching. Ordinary tasks have no
  model threshold.
- **Closed Claude chats.** A task or an answer for a chat that is not open waits on this Mac; Clodex opens that chat
  with Claude Desktop's own link (`claude://code/continue?session=…`) to deliver it — once for each task or answer,
  never a scheduled task's chat or a Bypass permissions chat (they cannot take messages), never while Claude Desktop runs
  no chat (not running or signed out) — and tells you once when it cannot.
- **Claude Desktop's channel.** To hand a task to an open Claude chat Clodex uses Claude Desktop's local channel: it
  reads that chat's socket address and key from `~/.claude/sessions` (your own files) and refuses chats in Bypass
  permissions mode. After each write it reads that chat's transcript on this Mac for up to 10 minutes, only to find
  the message's id (or the chat's queue row with its text) and tell you if the task may not have arrived; nothing of
  it is kept or sent anywhere.
- **The agents' hook** (on by default; turn it off in Settings → AI; installed only while a dispatcher is set)
  adds one SessionStart hook to `~/.claude/settings.json` and `~/.codex/hooks.json` that tells new sessions their own
  id for Clodex and whom to ask which session leads another project, and one PostToolUse hook to
  Claude's settings for its file edits (Edit, Write, MultiEdit, NotebookEdit): it keeps only the session's id, the
  edited file's path and the time in Clodex's database (`area_claims`), so Clodex knows which session writes in which
  folder; nothing of the edit's content is read or kept, and nothing is sent anywhere. To tell whether a session's
  edits are committed, Clodex runs `git status` (without optional locks) or `hg status` on those files.
- **Compaction limits** (Settings → AI, under each provider, or by voice): only when you set one, Clodex writes
  `autoCompactWindow` into `~/.claude/settings.json` (taking out `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` in its `env` and
  the per-model windows of `/autocompact`, which would move the point) or `model_auto_compact_token_limit` into
  `~/.codex/config.toml`; each agent reads it when its process starts (a new Claude chat, the Codex app started
  again); nothing else in those files changes.

## Local messages

`Clodex --message` (with `--session <id>`, naming the session it comes from), `Clodex --ask <session id>` (an agent's
question for you), `Clodex --route` (a dispatcher's choice, taken only with its request's one-time key), `Clodex --forwarded` (a
dispatcher saying it forwarded a kept task, taken only with that forward's one-time key) and
`Clodex --send-to` let other programs and agent sessions on your Mac talk to Clodex, and
`Clodex --show-settings` and `--show-welcome` bring its windows forward. `Clodex --watch` prints the conversation, the
corrector's text before and after and notable log lines while watching is on (an hour, started from the menu in the
last watching session or the one the dispatcher chooses, which runs it, so those lines reach that session and its AI provider). When
that session is a Codex session, Clodex sends it the same lines itself, as its next turns. Any
program running as you can use them, as it could talk to those sessions directly. A message or a question is told
and may be answered, but it cannot by itself start a task, change a setting or delete anything (see above).

## Updates

Clodex updates by hand only (Settings → General → Updates): «Check for Updates» fetches this repository's `main` into
your checkout and sends the titles and descriptions of the new commits (public text) to your AI subscription's quick
model, which writes what is new for you; «Update» merges `main` into your checkout and rebuilds it. An update is as
trustworthy as this repository's `main`: it takes only pull requests whose builds pass, and nobody pushes to it
directly. Before a new build replaces the installed app, `tools/build-clt.sh` runs its offline self-tests (no
network, no model, nothing written to your data); a failing one stops the install and the running version stays.

Every build is signed with a certificate of Clodex's own, made once on your Mac (`tools/signing.sh`): self-signed,
in a keychain of its own (`~/Library/Application Support/Clodex/Signing`, its random password in the file beside it,
readable by you alone), so macOS keeps the microphone, Speech Recognition and Accessibility permissions across
updates. A program running as you could sign its own code with it and inherit those permissions — but such a program
could as well change Clodex's source before the next build, so the boundary is the same: your user account. When the
certificate is made, Clodex's earlier permissions are reset (`tccutil`) and asked for once more. `Local.xcconfig` may
name your Apple developer team instead.

## Changing your own Clodex

Clodex lives in a git checkout (an app built elsewhere becomes one on Settings → Developer: Download clones this
repository into `~/Developer/Clodex-for-Mac`, «Run Clodex from its source» rebuilds Clodex there with `./run.sh` and the
Command Line Tools). You and your AI agents may change that code; it runs with Clodex's permissions,
so change it only with agents you trust. Your commits stay on your local branch `main`; an update merges GitHub's `main` into
them, and a conflict leaves the running version untouched.

## Reporting

Open an issue at <https://github.com/shrustam/Clodex-for-Mac/issues>; for something that should not be public, say so
there without details and a maintainer will reach you.
