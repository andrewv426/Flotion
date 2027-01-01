import FlotionCore
import SwiftUI

/// ⌘K: jump to any page by title or content. Results update on every keystroke.
struct QuickFindView: View {
    let model: AppModel
    let restoreFocus: () -> Void
    @State private var changingPage = false
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var index = 0
    @FocusState private var focused: Bool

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
            TextField("Search pages", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundStyle(Color(nsColor: Theme.ink))
                .focused($focused)
                .onSubmit { open(index) }
                .accessibilityIdentifier("quick-find-field")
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
        .onAppear { focused = true }
        .onDisappear { if !changingPage { restoreFocus() } }
        .onChange(of: query) { search() }
        .onKeyPress(.downArrow) { index = min(index + 1, max(0, rows.count - 1)); return .handled }
        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
        .onKeyPress(.escape) { model.showQuickFind = false; return .handled }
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
