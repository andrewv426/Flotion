import FlotionCore
import SwiftUI

/// The bar above the page: where the page sits in the tree, and the way into the assistant.
/// The page scrolls under nothing: the editor starts below it. Dragging the bar moves the window.
struct PageBar: View {
    let model: AppModel
    let showsSidebar: Bool

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 12) {
                // A top-level page's name would only repeat the title under it.
                if let pageID = model.selectedPageID, case let trail = Self.ancestors(of: pageID, in: model.pages), !trail.isEmpty {
                    Breadcrumb(model: model, trail: trail)
                }
                Spacer(minLength: 0)
                if model.pageFind.isOpen {
                    PageFindField(find: model.pageFind)
                } else if let ai = model.ai, !ai.isPanelOpen {
                    TextButton(title: "Assistant", help: "Open the assistant (⌘J)") { ai.isPanelOpen = true }
                }
            }
            .padding(.leading, max(Theme.contentColumn(in: geometry.size.width).x, showsSidebar ? 0 : Theme.windowControlsWidth))
            .padding(.trailing, 8)
            .frame(maxHeight: .infinity)
        }
        .frame(height: Theme.barHeight)
        .background {
            Color(nsColor: Theme.page)
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        }
    }

    /// The pages above `pageID`, from the top of the tree down.
    static func ancestors(of pageID: String, in pages: [Page]) -> [Page] {
        var trail: [Page] = []
        var cursor = pages.first { $0.id == pageID }?.parentID
        while let id = cursor, let page = pages.first(where: { $0.id == id }), !trail.contains(where: { $0.id == id }) {
            trail.insert(page, at: 0)
            cursor = page.parentID
        }
        return trail
    }
}

/// "Distributed systems / Caching": each page above is a link back to it, the open page is ink.
private struct Breadcrumb: View {
    let model: AppModel
    let trail: [Page]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(trail) { page in
                Crumb(title: page.title.isEmpty ? "Untitled" : page.title) { Task { await model.reveal(page.id) } }
                    .accessibilityIdentifier("breadcrumb-\(page.title)")
                Text(" / ").foregroundStyle(Color(nsColor: Theme.secondary)).fixedSize()
            }
            Text(model.title.isEmpty ? "Untitled" : model.title)
                .fontWeight(.medium)
                .foregroundStyle(Color(nsColor: Theme.ink))
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
                .accessibilityIdentifier("breadcrumb-current")
        }
        .font(.system(size: 13))
    }
}

private struct Crumb: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(Color(nsColor: hovering ? Theme.ink : Theme.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open \(title)")
    }
}

/// A plain text button in secondary that turns ink on hover ("New chat", "Assistant").
struct TextButton: View {
    let title: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: hovering ? Theme.ink : Theme.secondary))
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: hovering ? Theme.wash : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
