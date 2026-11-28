import SwiftUI

/// Clodex can point at a settings section (owner 27.11.2026): it opens the window on it and the section blinks with a
/// red fill for a few seconds.
final class Highlight: ObservableObject {
    static let shared = Highlight()
    @Published private(set) var section: String?

    func show(_ section: String, tab: String = "Executors") {
        self.section = section
        UserDefaults.standard.set(tab, forKey: "settings_tab")   // the agents are on the Executors tab, the provider on AI
        Delegate.showMain()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if self?.section == section { self?.section = nil } }
    }
}

private struct HighlightModifier: ViewModifier {
    let id: String
    @ObservedObject private var highlight = Highlight.shared
    @State private var on = false

    func body(content: Content) -> some View {
        content
            // a grouped Form on macOS draws no list row background: the light is the row's own (owner 28.11.2026)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(highlight.section == id && on ? 0.45 : 0))
                .padding(-6))
            .onChange(of: highlight.section) { _, now in
                guard now == id else { on = false; return }
                blink()
            }
            // owner 28.11.2026: the window and its tab appear after the section was set, so no change is seen there
            .onAppear { if highlight.section == id { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { blink() } } }
    }

    private func blink() {
        withAnimation(.easeInOut(duration: 0.5).repeatCount(7, autoreverses: true)) { on = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { withAnimation { on = false } }
    }
}

extension View {
    func highlighted(_ id: String) -> some View { modifier(HighlightModifier(id: id)) }
}
