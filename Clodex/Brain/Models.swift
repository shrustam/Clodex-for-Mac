import AppKit
import Foundation

/// The models Clodex takes by the provider: Clodex's own short replies and the corrector take the light end
/// (owner 27.11.2026).
enum Models {
    /// The AI chosen in Settings → AI is not signed in (nor has an API key).
    struct NotSignedIn: Error, CustomStringConvertible {
        var description: String { "\(Models.chosenName), the AI chosen in Settings → AI, is not signed in: sign in to it there, or choose another" }
    }

    /// The provider that answers (owner 28.11.2026: Claude too): the chosen one when it is signed in or has an API key;
    /// nil — it is not. Never another one in its place (owner 02.12.2026: «only the chosen provider answers»). The ids
    /// keep their old names: «claude_subscription» and «chatgpt_subscription» stand for Claude and ChatGPT by either way
    /// (owner 30.11.2026: a subscription or an API key).
    static var answering: String? {
        answering(chosen: Settings.shared.provider, claude: ClaudeSignIn.shared.signedIn, chatgpt: ChatGptSignIn.shared.signedIn)
    }

    /// The rule alone, for Settings → AI, which passes the sign-ins it observes.
    static func answering(chosen: String, claude: Bool, chatgpt: Bool) -> String? {
        switch chosen {
        case "claude_subscription": return claude ? chosen : nil
        case "chatgpt_subscription": return chatgpt ? chosen : nil
        default: return nil
        }
    }

    /// The chosen provider's name: Claude or ChatGPT.
    static var chosenName: String { Settings.providers.first { $0.0 == Settings.shared.provider }?.1 ?? "The AI" }

    static var usesClaude: Bool { answering == "claude_subscription" }

    /// The answering model's own web search and page reading (owner 01.12.2026: «through the built-in mechanisms of
    /// Codex and Claude»): ChatGPT's web_search tool, which searches and opens pages on OpenAI's side, and Claude Code's
    /// WebSearch and WebFetch. Only on a subscription, where they cost nothing apart: with an API key every search is
    /// billed, and a web search among the user's MCP servers' tools (Settings → AI), if they have one, does it instead.
    static var builtInWeb: Bool {
        switch answering {
        case "claude_subscription": return !ClaudeSignIn.shared.usesKey
        case "chatgpt_subscription": return !ChatGptSignIn.shared.usesKey
        default: return false
        }
    }

    /// The instructions' line on the web, by what the model has for it.
    static func webLine(builtIn: Bool, claude: Bool) -> String {
        let spoken = " Name a source by its site; never read out a link."
        if !builtIn { return "Fresh facts and pages: a web search or page tool of the user's MCP servers, if there is one; if not, say you cannot look it up." + spoken }
        return (claude ? "Fresh facts: search the web (WebSearch); a page: read it (WebFetch). These two are your own "
                    + "tools: call them directly, not in «calls»."
                : "Fresh facts and web pages: your built-in web search, which opens pages too.") + spoken
    }

    /// Who answers, in words (the menu, Settings → AI).
    static var answeringLabel: String {
        switch answering {
        case "claude_subscription": return ClaudeSignIn.shared.usesKey ? "Claude (API key)" : "Claude (subscription)"
        case "chatgpt_subscription": return ChatGptSignIn.shared.usesKey ? "OpenAI (API key)" : "ChatGPT (subscription)"
        default: return ""
        }
    }

    /// The ChatGPT profile (Claude's calls go through ClaudeCli, see usesClaude).
    static func profile() async throws -> AiProfile {
        switch answering {
        case "chatgpt_subscription":
            if await ChatGptSignIn.shared.usesKey {
                // the user's own OpenAI API key, only while not signed in to ChatGPT
                return AiProfile(provider: .chatgpt_key, model: "gpt-6.1-terra", effort: "low", base: ChatGptSignIn.RESOURCE,
                                 key: await ChatGptSignIn.shared.apiKey)
            }
            let token = try await ChatGptSignIn.shared.token()
            // the light end for the voice: fast and enough for short replies and routing
            return AiProfile(provider: .chatgpt_subscription, model: "gpt-6.1-terra", effort: "low", base: ChatGptSignIn.RESOURCE, key: token)
        default:
            throw NotSignedIn()
        }
    }
}
