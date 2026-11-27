import Foundation

/// The AI provider and its model, as the phone app's Settings → AI (owner 17.11.2026): three providers —
/// OpenAI API Key, OpenAI Subscription (ChatGPT sign-in), Custom Provider — each with its own Auto, Model and Effort.
/// The ids are the phone app's: ai_provider (chatgpt_key | chatgpt_subscription | custom), <id>_auto, <id>_model_id,
/// <id>_effort, custom_url, assistant_prompt, context_minutes, mcp_servers — rows of the assistant's settings table. Keys are in
/// the Keychain: "OpenAI" (the reference openai.key), "custom_key", "mcp:<server id>"; the ChatGPT session too.
enum AiProvider: String, CaseIterable, Identifiable {
    case chatgpt_key, chatgpt_subscription, custom
    var id: String { rawValue }
    var label: String {
        switch self { case .chatgpt_key: return "OpenAI API Key"; case .chatgpt_subscription: return "OpenAI Subscription"
        case .custom: return "Custom Provider" }
    }
    /// Auto's model and effort: the assistant's own (openai_answer.py: gpt-6.1-terra, low) for both OpenAI, none for a custom one
    var autoModel: String { self == .custom ? "" : "gpt-6.1-terra" }
    var autoEffort: String { self == .custom ? "" : "low" }
}

struct AiProfile {
    let provider: AiProvider
    let model: String
    let effort: String
    /// the base URL of the requests: OpenAI's or the custom provider's
    let base: String
    /// what authorizes them: the API key, the ChatGPT access token, the custom key (nil: none set)
    let key: String?
}
