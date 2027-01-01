import AppKit
import FlotionCore
import SwiftUI

/// ⌘K: jump to any page by title or content. Results update on every keystroke.
struct QuickFindView: View {
    let model: AppModel
    @State private var changingPage = false
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var index = 0

    /// With nothing typed, offer the most recently edited pages.
    private var rows: [SearchHit] {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return hits }
        return model.pages.sorted { $0.updatedAt > $1.updatedAt }.prefix(7).map {
            SearchHit(pageID: $0.id, pageTitle: $0.title, blockID: nil, snippet: "")
        }
    }

    private var isRecent: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The page above a hit's page, shown on the right of its row.
    private func parentTitle(of pageID: String) -> String? {
        guard let parentID = model.pages.first(where: { $0.id == pageID })?.parentID else { return nil }
        return model.title(of: parentID)
    }

    var body: some View {
        VStack(spacing: 0) {
            Input(search: self)
                .padding(.bottom, 1)
                .padding(.horizontal, 16)
                .frame(height: 48)

            if !rows.isEmpty {
                Rectangle().fill(Color(nsColor: Theme.rule)).frame(height: 1)
                VStack(alignment: .leading, spacing: 0) {
                    if isRecent {
                        Text("Recent")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: Theme.secondary))
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                            .padding(.bottom, 4)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, hit in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.pageTitle.isEmpty ? "Untitled" : hit.pageTitle)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color(nsColor: Theme.ink))
                                    .lineLimit(1)
                                if !hit.snippet.isEmpty {
                                    Text(hit.snippet).font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.secondary)).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if let parent = parentTitle(of: hit.pageID) {
                                Text(parent).font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.secondary)).lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: i == index ? Theme.accentWash : .clear)))
                        .contentShape(Rectangle())
                        .onTapGesture { open(i) }
                    }
                }
                .padding(6)
            } else if !query.isEmpty {
                Rectangle().fill(Color(nsColor: Theme.rule)).frame(height: 1)
                Text("No pages match").font(.system(size: 13)).foregroundStyle(Color(nsColor: Theme.secondary))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: Theme.raised)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: Theme.rule), lineWidth: 1))
        .menuShadow()
        .modifier(RestoreEditorFocus(model: model, changingPage: $changingPage))
        .onChange(of: query) { search() }
    }

    private struct Input: NSViewRepresentable {
        let search: QuickFindView

        func makeCoordinator() -> Coordinator { Coordinator(search) }

        func makeNSView(context: Context) -> NSTextField {
            let field = FindInput(placeholder: "Search pages", size: 16)
            field.setAccessibilityLabel("Search pages")
            field.setAccessibilityIdentifier("quick-find-field")
            field.delegate = context.coordinator
            return field
        }

        func updateNSView(_ field: NSTextField, context: Context) {
            context.coordinator.search = search
        }

        final class Coordinator: NSObject, NSTextFieldDelegate {
            var search: QuickFindView

            init(_ search: QuickFindView) { self.search = search }

            func controlTextDidChange(_ notification: Notification) {
                guard let field = notification.object as? NSTextField,
                      (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
                search.query = field.stringValue
            }

            func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
                guard !textView.hasMarkedText() else { return false }
                switch selector {
                case #selector(NSResponder.moveDown(_:)): search.index = min(search.index + 1, max(0, search.rows.count - 1))
                case #selector(NSResponder.moveUp(_:)): search.index = max(search.index - 1, 0)
                case #selector(NSResponder.insertNewline(_:)): search.open(search.index)
                case #selector(NSResponder.cancelOperation(_:)): search.model.showQuickFind = false
                default: return false
                }
                return true
            }
        }
    }

    private func search() {
        guard let workspace = model.workspace else { return }
        let current = query
        Task {
            let interval = signposter.beginInterval("search")
            let found = (try? await Task.detached { try workspace.search(current, limit: 8) }.value) ?? []
            signposter.endInterval("search", interval)
            // A slower, older query must not overwrite the results of a newer one.
            if current == query {
                hits = found
                index = 0
            }
        }
    }

    private func open(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        let pageID = rows[i].pageID
        changingPage = pageID != model.selectedPageID
        model.showQuickFind = false
        Task { await model.reveal(pageID) }
    }
}
