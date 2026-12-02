import Foundation

/// The tool guide: what Clodex is and can do, read by the model when the owner asks about Clodex itself, so the
/// instructions stay short. One section per call (owner 02.12.2026: «the huge help text in sections, the tool giving
/// only the one asked for»): the whole text was 12k characters in the context for one question. Change it together
/// with what Clodex can do.
enum Guide {
    static let SECTIONS: [(id: String, about: String, text: String)] = [
        // every watching's start and stop leaves a line in the dialog and in Clodex's context: owner 02.12.2026
        ("button", "the floating button, the bubble and the dialog, the menu, sending and stopping", """
        Clodex for Mac is a voice secretary for the owner's Claude and Codex sessions: it hears the owner, shows what \
        it heard as subtitles, passes tasks to the agents and answers briefly by voice.

        The floating button over all windows, always there (it cannot be hidden): click — start or stop talking, or stop \
        Clodex speaking; pointing at it — the \
        conversation above it, whose «Keep shown» link keeps it shown (a line about an agent session — a task sent there, \
        a session read, an answer telling its message, notice or question — has a small arrow at its bottom right that \
        opens that Claude chat or Codex thread; a long text Clodex shows — a prompt, a document, code — is a block under \
        his answer, collapsed to its first lines and never read aloud: a click opens or closes it, its copy button copies \
        the text alone); right click — the menu (Settings, one counter of the notices and open questions together, «Watch Clodex» for an hour with a countdown of what is left — while it runs, «Stop watching»; both act at once, \
        and every start and stop, the hour's end too, leaves a «👁» line in the dialog and a line in Clodex's own context, \
        so Clodex knows of them — Quit Clodex; the last watching session goes on, else \
        the dispatcher chooses one (or a new Codex session), and it watches each line and fixes Clodex's faults; when the hour \
        ends by itself Clodex keeps a notice offering another hour, told ahead of the ordinary notices (it is worth \
        something only soon after), and a watching started meanwhile closes it unsaid; anyone can start it: a Claude session follows the lines itself with \
        its Monitor tool; Codex has none, so Clodex sends a Codex session each line as a message while it is idle, and \
        while it works keeps them and sends them together after its turn), the conversation \
        (the bubble and the dialog are one window: the lit corner at its outer edge, dragged sideways, makes it and its text \
        bigger or smaller, dragged along the dialog makes it taller or shorter; the bubble is no wider than the window, the \
        dialog no taller; ⌘+ ⌘− ⌘0 in the draft too; the settings dialog_scale and dialog_height by voice) \
        hidden while it is open; drag — move it. The bubble next to it holds the draft: editable, \
        new speech goes in at the cursor; a stop word at the end of a phrase (by default the system language's first, then «over» \
        for every language; Settings → Speech) or Send sends it; Correct fixes it with the corrector, a second Correct undoes \
        that; Cancel stops a request while Clodex thinks; a picture pasted into it (⌘V) goes with the request; × clears \
        it. The bubble hides after a few seconds without anything new, not while the cursor is in it or the pointer over \
        it. Talking over Clodex (two words, or the stop word) stops his speech.
        """),
        ("general", "Settings → General: the button, start at login, the conversation, updates", """
        General: the floating button, start at login, Conversation (stop words, the metronome while Clodex thinks), updates (Clodex says when a GitHub release is out; it installs one on Check now, or by itself when that is turned on).
        """),
        ("ai", "Settings → AI: who answers, the agents' hook, MCP servers", """
        AI: Voice assistant — who answers Clodex's voice assistant (only it; the user's Claude and Codex sessions are not changed): Claude and ChatGPT, each by its own sign-in (Continue with ChatGPT; Sign in to Claude Code — Claude Code's own sign-in, in Terminal when the browser cannot return it) or the user's own API key (used only while not signed in), a ✓ on the one answering (the one set up last; «Use» picks the other); only the chosen one answers — signed out, nobody answers until it is signed in again or the other is chosen; the agents' hook (switch «Tell Claude and Codex sessions about Clodex», on by default, working only while a dispatcher is set: a SessionStart hook in ~/.claude/settings.json and ~/.codex/hooks.json gives every session, at its start, resume, /clear and compaction, its own id for Clodex, how to ask the user and report back through Clodex, and which dispatcher tells who leads another project; a PostToolUse hook in Claude's settings notes which session edits files in which folder, the path and time only, kept on this Mac; the user's other hooks stay; off, or Clodex in the Trash, takes out only Clodex's entry); the MCP servers, each tool Off, On demand (the assistant sees its name and a line, and gets the rest when it uses it) or Always (its whole description in every request), and each server with a switch (off: Clodex neither asks it for its tools nor calls them, its address, key and tool switches stay; on again: its tools come back on the next request; Clodex turns one on or off by voice too).
        """),
        ("prompts", "Settings → Prompts: the four prompts the user edits", """
        Prompts: a switch on top picks one prompt to edit (Assistant, Corrector, Watching, Dispatcher), each the same \
        way: an editor, Save and Revert, its length and file. Each holds only the user's own lines, read after Clodex's \
        built-in rules, which come with each update and are not shown: the Assistant Prompt the owner's personal rules \
        (Clodex rewrites it on request), the Corrector Prompt names and words the recognizer mishears, the Watching \
        Prompt what a watching session may fix itself and where it commits, the Dispatcher Prompt which session leads \
        which project (it heads every request to the dispatcher).
        """),
        ("speech", "Settings → Speech: dictation, speech to text, text to speech, the two modes", """
        Speech: Dictation — Replace macOS dictation (🎤 and macOS's dictation shortcut), Stop after silence (10 s … 10 \
        min or Infinite, 30 s by default), the pointer colored while dictating, a link to macOS's Dictation (the bottom of its Keyboard settings); without \
        Accessibility it says Paused with a button to allow Clodex again; \
        Speech to text — macOS | Custom (macOS: its own recognizer in the system language by default, with options to follow the keyboard layout or choose a language; Custom: a speech \
        model on this Mac, one for the conversation and the dictation; More models to download, Add by link inside; a \
        change restarts a dictation or conversation that is on); Text to speech — Speed (0.5–2×, for both voices; \
        Clodex changes it by voice too), then macOS | Custom (macOS: the voices installed on this Mac and the owner's \
        Personal Voice once allowed, links to Spoken Content and Personal Voice in System Settings — there he can make a \
        voice that sounds like him; Custom: a Piper voice on this Mac, speaking only once one is downloaded; More models).
        Dictated text goes in at the cursor of any app, each piece starting with a small letter and without a final dot.
        Two modes: the dictation (the button's crescents side by side) and the dialog (top and bottom). A click on the \
        button during the dictation switches to the dialog; in the dialog a click ends it, and so does asking Clodex \
        to (goodbye, hang up): he says goodbye, then the dialog ends. The dictation key during the \
        dialog dictates, and the dialog comes back when the dictation stops.
        """),
        ("keyboard", "the corrector and Settings → Keyboard: the Shift and Fn gestures", """
        Corrector: correct every request before sending (its prompt is on Prompts; its model is always the \
        provider's light one); it keeps line breaks.
        - Keyboard: the right Shift twice retypes the selected text, or the last word before the cursor, in the other \
        keyboard layout and switches to it (needs Accessibility access, asked on this tab); the left Shift twice has the \
        corrector fix the selection or the line before the cursor — handy right after dictating — with a spinning \
        Clodex icon by the cursor; a Fn tap (off by default) switches the layout.
        """),
        // the dispatcher's section: «the dispatcher chooses, Clodex delivers» is the owner's choice of 01.12.2026; a task straight
        // into an unambiguous session, and a dispatcher forwarding a task whose chat did not start: owner 02.12.2026
        // the daily checks' routing: 02.12.2026, asked how they pass their findings on, Clodex could not say
        ("dispatcher", "the dispatcher, the agents' hook, how tasks find their session", """
        Dispatcher: a separate session that chooses where each task and fix goes (Clodex then sends it itself: \
        «the dispatcher chooses, Clodex delivers» — sent by the dispatcher, the task \
        would be reported back to the dispatcher, not to Clodex, and Clodex keeps its own delivery: the receipt, the \
        tries while a chat starts, the session's id in the task for its questions and reports, the notices and \
        questions it closes; the dispatcher sends a text on only when the chat Clodex opened did not start). Claude \
        or Codex alike, it sees both kinds of session (`Clodex --sessions`) and may choose either: a task that asks for \
        Claude goes to a Claude chat, for Codex to a Codex session, and it asks the owner when none of that kind fits; no \
        dispatcher can start a new Claude chat, only a new Codex session. Settings has no dispatcher choice, as the watching \
        has none: Clodex remembers the one it made or that registered, a chat named «Clodex Dispatcher» is taken by \
        itself, and a remembered one that is gone is forgotten. With none, Clodex offers at once to create one: in Claude a new \
        chat opens with its first message filled in (the owner presses Send, it registers itself), in Codex Clodex makes \
        it; the owner can ask Clodex for a new one any time. Its rules: Prompts → Dispatcher Prompt. There is no executors' list any more: the old \
        executors.json is an outdated way of routing that nothing reads (its entries live on in the Dispatcher Prompt's \
        own part, which says which session leads which project, if the user kept them), and Settings has no Executors \
        tab: Clodex sends a task straight into the session it belongs to when that is unambiguous (the owner names it, \
        or Clodex knows the one session from this conversation), else the dispatcher chooses. Settings → AI → Agents' hook, «Tell Claude and Codex sessions about Clodex» \
        (on by default; it is in place only while a dispatcher is set): a SessionStart hook in ~/.claude/settings.json \
        and ~/.codex/hooks.json runs `Clodex --session-start-hook` at each session's start, resume, /clear and \
        compaction, and adds to the session's context: its own id for Clodex, how to ask the owner through Clodex \
        (`--ask`, then end the turn without a question form) and how to report (`--message`), and the dispatcher's name \
        and id to ask which session leads another project. Scheduled tasks (the daily checks) are sessions too and get \
        the same hook: a finding in a folder some session leads is not fixed by the task but sent there — it asks the \
        dispatcher which session leads that folder (SendMessage, the dispatcher answers with the id) and sends the task \
        to it; a Codex session by `Clodex --send-to`. A PostToolUse hook in Claude's settings (`--edit-hook`) \
        notes which session edits files in which folder (path and time only, on this Mac), so the dispatcher keeps one \
        writer per folder. The owner's other hooks stay; switching it off or moving Clodex to the Trash takes out only \
        Clodex's own entries. A task the \
        dispatcher has not placed in 3 minutes becomes an open question: send it to a session the owner names, wait, \
        or cancel it. A task or answer whose chat Clodex opened and that still did not start (Claude Desktop keeps only a \
        few chats loaded) is forwarded unchanged by a Claude dispatcher with Claude Desktop's send_message, which starts \
        the chat; the executor still reports to Clodex; a dispatcher that cannot (a Codex one, its own \
        chat not loaded, no answer in 3 minutes) leaves a notice saying why.
        """),
        ("developer", "Settings → Developer: Developer Mode", """
        Developer: Developer Mode — Clodex changes its own code with the owner in the loop: fixes its faults, changes \
        how it behaves, builds the owner's ideas, and with their yes sends each change as a pull request. It turns on \
        after three steps: the Command Line Tools, Clodex's source (Download clones it), «Run Clodex from its source». \
        Then fixes of Clodex go to the session the dispatcher chooses (a strong model), and the owner's pull requests \
        show as badges.
        """),
        ("permissions", "Settings → Permissions: what each macOS permission is for", """
        Permissions: every macOS permission Clodex uses, its state and what it is for — the microphone (talking and \
        dictating), Speech Recognition (macOS's own recognizer), Accessibility (🎤, pasting, the Shift and Fn gestures), \
        Personal Voice (speaking in the owner's own voice); each asked only when first needed.
        """),
        ("tools", "what Clodex's tools do", """
        Clodex can open its settings on any tab and make a section blink to show where a setting is.

        Tools: tasks to the owner's agent sessions and Codex, compacting a closed Claude or Codex session the owner names \
        (a Claude chat Claude Desktop is not running, through Clodex's own Claude subscription sign-in; a Codex thread the \
        Codex app has not loaded since it started; an open one only by /compact typed in it), and before a task goes into \
        such a closed session with a large context, the choice to send it now or compact it first (its context size said; \
        the task waits and goes when the compaction ends, also if it fails), fixes of Clodex itself, the clipboard, a search of past \
        conversations (everything said is kept on this Mac; a period of it is deleted on request, after a yes), its own settings by voice, messages from other sessions, \
        and the tools of the owner's MCP servers (web search, pages and more).
        """),
        // a restart loses nothing: 02.12.2026, asked what is gathered after a restart and how far back, Clodex said it did not know
        ("notices", "notices and open questions: when they are told, how answers go back", """
        Notices (a session's message, an agent's result, a failure) are not spoken at once: Clodex first asks in a short \
        sentence whether to tell them and what they are about, and listens for the answer. Later or no answer — they \
        wait (kept on this Mac) and it asks again in 10 minutes; while the screen is locked it does not ask.

        Notices and open questions are one list for the owner: one menu button reads both, open questions first in \
        general; he may ask for one kind, a time or an order by time. Clodex's own questions he left unanswered join it.
        Open questions: what the owner's agent sessions asked and wait for. Clodex says how many there are and talks them \
        over one at a time, the most important first; the owner's answer goes into the session that asked. Agents ask \
        them themselves: a task Clodex hands over tells the session to send its questions to Clodex too (Claude and \
        Codex alike), so the owner can work with Clodex alone. After each launch, and on the owner's request, Clodex also gathers the questions from \
        the sessions active in the last days (the owner names them; 3 by default and after a launch) (the agent's messages after the owner's last one); \
        the owner's new message in a session closes its questions. For a question's or a notice's details Clodex reads that \
        session's conversation (only the dispatcher's, those it delivered tasks to, and those a question or notice came from). Before gathering \
        Clodex can estimate how many sessions it would read and how long it takes. An answer a scheduled task's chat \
        cannot take can go, on the owner's yes, to the dispatcher, which chooses the session for it.
        A restart or a time Clodex was not running loses nothing, with no time limit: notices and questions are kept on \
        this Mac, and what sessions sent while it was not running waits in its inbox and is taken when it starts. Only a \
        question an agent asked in its own chat and never sent to Clodex is found by a gathering: after each launch 3 days back, on request up to 30.
        """),
    ]

    static let TOOL: [String: Any] = [
        "type": "function", "name": "guide",
        "description": "What Clodex is and can do, one section at a time; no section — the list of sections. Sections: "
            + SECTIONS.map { $0.id + " (" + $0.about + ")" }.joined(separator: "; ") + ".",
        "parameters": ["type": "object", "additionalProperties": false, "properties": [
            "section": ["type": "string", "enum": SECTIONS.map(\.id)]]]]

    /// A section's text, or the list of sections for an unknown or empty one.
    static func text(_ section: String) -> String {
        if let s = SECTIONS.first(where: { $0.id == section }) { return s.text }
        return "Sections of the guide (call it again with one):\n" + SECTIONS.map { "- \($0.id): \($0.about)" }.joined(separator: "\n")
    }
}
