import AppKit
import FlotionAI
import SwiftUI

/// The side chat. It knows the open page and selection, and reaches the rest of the
/// workspace through the same MCP tools external clients use.
struct AIPanelView: View {
    let model: AppModel
    @Bindable var ai: AIController
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if let status = ai.status, !ai.isReady {
                ConnectCard(status: status, ai: ai)
            } else if ai.status == nil, ai.failedStatusChecks.contains(ai.selectedModel.service) {
                StatusCheckFailedCard(ai: ai)
            }
            messages
            composer
        }
        .background(Color(nsColor: Theme.page))
        .task { await ai.refreshStatus() }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("Assistant").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(nsColor: Theme.ink))
            Spacer()
            TextButton(title: "New chat", help: "Start a new chat") { ai.newChat() }
            IconButton(symbol: "xmark", help: "Close the assistant (⌘J)") { ai.isPanelOpen = false }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: Theme.barHeight)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if ai.chat.messages.isEmpty {
                        EmptyChat(workspaceTools: ai.provider.supportsWorkspaceTools, ask: send)
                    }
                    ForEach(Array(ai.chat.messages.enumerated()), id: \.element.id) { index, message in
                        // A rule between exchanges, above each question but the first.
                        if message.role == .user, index > 0 {
                            Rectangle().fill(Color(nsColor: Theme.rule)).frame(height: 1).padding(.vertical, 18)
                        }
                        MessageView(message: message) { Task { await ai.chat.undo(message.id) } }
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .onChange(of: ai.chat.messages.last?.text) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: ai.chat.messages.count) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    /// What the empty composer suggests, naming the page (or selection) the message will be about.
    static func placeholder(pageTitle: String?, hasSelection: Bool, workspaceTools: Bool) -> String {
        func hint(_ subject: String) -> String {
            workspaceTools ? "Ask about \(subject), or say what to change" : "Ask about \(subject)"
        }
        if hasSelection { return hint("the selected text") }
        guard let pageTitle else { return workspaceTools ? "Ask, or say what to change" : "Ask a question" }
        // A title that would wrap the hint onto a second line is left out.
        let named = hint(pageTitle)
        let fits = !pageTitle.isEmpty && (named as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width <= composerTextWidth
        return fits ? named : hint("this page")
    }

    /// The composer's text width: the panel less its margins and the field's padding.
    private static let composerTextWidth = Theme.assistantWidth - 2 * 12 - 2 * 12 - 4

    private var placeholder: String {
        Self.placeholder(pageTitle: model.selectedPageID == nil ? nil : model.title, hasSelection: model.selection != nil,
                         workspaceTools: ai.provider.supportsWorkspaceTools)
    }

    private var canSend: Bool {
        ai.isReady && !ai.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(placeholder, text: $ai.draft,
                      prompt: Text(placeholder).foregroundStyle(Color(nsColor: Theme.quiet)), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...6)
                .focused($composerFocused)
                .onKeyPress(.return, phases: .down) { press in
                    // Return sends (through onSubmit). Shift-Return breaks the line, the same as
                    // Option-Return: the field editor inserts it at the caret, so undo still works.
                    guard press.modifiers.contains(.shift),
                          let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return .ignored }
                    editor.insertNewlineIgnoringFieldEditor(nil)
                    return .handled
                }
                .onSubmit { send(ai.draft) }
                .accessibilityIdentifier("ai-composer")
                .background {
                    ComposerFocus(focus: focusComposer).id(ai.composeRequest).allowsHitTesting(false)
                }
            HStack(spacing: 8) {
                Menu {
                    Picker("Assistant model", selection: Binding(get: { ai.selectedModel.id }, set: { ai.selectModel($0) })) {
                        ForEach(ai.visibleModels) { model in
                            Text(model.label).tag(model.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 4) {
                        Text(ai.selectedModel.label).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: Theme.secondary))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(ai.chat.isRunning)
                .help("The selected provider receives the recent conversation and the open page.")
                .accessibilityIdentifier("assistant-model")
                Spacer(minLength: 0)
                if ai.chat.isRunning {
                    SendButton(symbol: "stop.fill", help: "Stop", enabled: true) { ai.chat.stop() }
                } else {
                    SendButton(symbol: "arrow.up", help: "Send", enabled: canSend) { send(ai.draft) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Theme.raised)))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color(nsColor: composerFocused ? Theme.accent : Theme.rule), lineWidth: 1))
        .padding(12)
        .onChange(of: ai.status) { old, status in
            guard old == nil, status != nil, !ai.isReady, ai.draft.isEmpty, composerFocused,
                  let editor = model.pageFind.editor else { return }
            editor.syncPageSelection()
            editor.applyFocus()
        }
    }

    /// Focuses the composer with the caret after the text, not the whole draft selected, so typing
    /// finishes a prefilled request instead of replacing it.
    private func focusComposer(in window: NSWindow) {
        guard ai.isPanelOpen, ai.isReady || ai.status == nil || ai.composeRequest > 0,
              let field = Self.composerField(in: window.contentView, placeholder: placeholder) else { return }
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    }

    // onAppear can run before the composer has a window. Wait for AppKit to attach the field.
    private struct ComposerFocus: NSViewRepresentable {
        let focus: (NSWindow) -> Void

        func makeNSView(context: Context) -> Anchor { Anchor() }
        func updateNSView(_ view: Anchor, context: Context) { view.focus = focus }

        final class Anchor: NSView {
            var focus: ((NSWindow) -> Void)?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard window != nil else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, let window else { return }
                    focus?(window)
                }
            }
        }
    }

    // SwiftUI keeps the accessibility identifier on its own element, not the underlying text field.
    static func composerField(in view: NSView?, placeholder: String) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable, field.placeholderText == placeholder { return field }
        for child in view.subviews {
            if let field = composerField(in: child, placeholder: placeholder) { return field }
        }
        return nil
    }

    private func send(_ text: String) {
        guard ai.isReady, !ai.chat.isRunning, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ai.draft = ""
        Task { await model.sendChat(text) }
    }
}

private struct EmptyChat: View {
    let workspaceTools: Bool
    let ask: (String) -> Void

    private var suggestions: [String] {
        ["Summarize this page", "List the action items on this page"]
            + (workspaceTools ? ["Draw a figure of this page"] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(workspaceTools ? "Ask about this page or your other pages, or say what to change."
                     : "Ask about the open page or draft text to paste into your notes.")
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Theme.secondary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 10)
            ForEach(suggestions, id: \.self) { suggestion in
                SuggestionRow(title: suggestion) { ask(suggestion) }
            }
        }
        .padding(.top, 4)
    }
}

private struct SuggestionRow: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: Theme.ink))
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: hovering ? Theme.wash : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { hovering = $0 }
    }
}

private struct MessageView: View {
    let message: ChatMessage
    let undo: () -> Void

    var body: some View {
        if message.role == .user {
            Text(message.text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color(nsColor: Theme.ink))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !message.tools.isEmpty || message.modelLabel != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        if !message.tools.isEmpty { ActivityRail(tools: message.tools) }
                        if let modelLabel = message.modelLabel {
                            Text(modelLabel)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(nsColor: Theme.secondary))
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(Self.rendered(message.text))
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .tint(Color(nsColor: Theme.accent))
                        .textSelection(.enabled)
                        .foregroundStyle(Color(nsColor: Theme.ink))
                } else if message.isStreaming, message.tools.isEmpty {
                    ProgressView().controlSize(.small)
                }
                if let notice = message.notice {
                    HStack(spacing: 8) {
                        Text(notice).font(.system(size: 12.5)).foregroundStyle(Color(nsColor: Theme.secondary))
                        if message.failure == .notSignedIn || message.failure == .notInstalled {
                            SettingsLink { Text("Open Settings").font(.system(size: 12.5)) }
                        }
                    }
                }
                if message.changeCount > 0, !message.isStreaming {
                    HStack(spacing: 10) {
                        Text(message.isUndone ? "Undone" : "\(message.changeCount) change\(message.changeCount == 1 ? "" : "s") to your notes")
                            .foregroundStyle(Color(nsColor: Theme.secondary))
                        if !message.isUndone {
                            UnderlinedButton(title: "Undo", action: undo)
                        }
                    }
                    .font(.system(size: 12.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func rendered(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// What the assistant did, on a line with a dot per step: quiet dots, the latest one in the accent.
private struct ActivityRail: View {
    let tools: [ToolActivity]
    private static let rowHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
                HStack(spacing: 11) {
                    Circle()
                        .fill(Color(nsColor: index == tools.count - 1 ? Theme.accent : Theme.quiet))
                        .frame(width: 7, height: 7)
                    Text(tool.isError ? "\(tool.label), failed" : tool.label)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: Theme.secondary))
                        .lineLimit(1)
                }
                .frame(height: Self.rowHeight)
            }
        }
        .background(alignment: .topLeading) {
            if tools.count > 1 {
                Rectangle().fill(Color(nsColor: Theme.rule))
                    .frame(width: 1, height: CGFloat(tools.count - 1) * Self.rowHeight)
                    .offset(x: 3, y: Self.rowHeight / 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shown when the selected provider needs setup.
struct ConnectCard: View {
    let status: AIProviderStatus
    let ai: AIController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let service = ai.selectedModel.service
            Text(status == .notInstalled ? "Install \(service.cliName) to use the assistant." : "Sign in to \(service.label) to use the assistant.")
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Theme.ink))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if status == .notInstalled {
                    Link("Installation guide", destination: service.installURL)
                } else {
                    Button("Sign in…") { ai.openSignIn(service) }
                }
                Button("Check again") { Task { await ai.refreshStatus(force: true) } }
            }
            .controlSize(.small)
        }
        .modifier(CardStyle())
    }
}

/// Shown on cold launch when the first status check for the selected provider fails.
private struct StatusCheckFailedCard: View {
    let ai: AIController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let service = ai.selectedModel.service
            Text("Could not check \(service.label). Make sure \(service.cliName) is installed, then check again.")
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Theme.ink))
                .fixedSize(horizontal: false, vertical: true)
            Button("Check again") { Task { await ai.refreshStatus(force: true) } }
                .controlSize(.small)
        }
        .modifier(CardStyle())
    }
}

/// A rule-bordered card without a fill, in the panel's margins.
private struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: Theme.rule), lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
    }
}

/// The 24 pt accent circle that sends (or stops) a message.
private struct SendButton: View {
    let symbol: String
    let help: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(nsColor: enabled ? Theme.onAccent : Theme.quiet))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color(nsColor: enabled ? Theme.accent : Theme.wash)))
                .opacity(enabled && hovering ? 0.85 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Undo after an assistant's changes: ink text on a quiet underline.
private struct UnderlinedButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .underline(true, color: Color(nsColor: hovering ? Theme.ink : Theme.quiet))
                .foregroundStyle(Color(nsColor: Theme.ink))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

extension NSTextField {
    /// The hint, however SwiftUI set it (a styled prompt arrives as an attributed placeholder).
    var placeholderText: String? { placeholderString ?? placeholderAttributedString?.string }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: hovering ? Theme.wash : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(nsColor: hovering ? Theme.ink : Theme.secondary))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
