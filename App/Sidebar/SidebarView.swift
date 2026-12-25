import FlotionCore
import SwiftUI

/// The sidebar: search and a new page, the page tree, then trash and settings.
/// In the tree a thin line runs down an open page's children, and a dot on it marks the open page.
struct SidebarView: View {
    let model: AppModel
    @State private var showTrash = false

    /// Where a row's text starts, from the sidebar's edge.
    static func textX(depth: Int) -> CGFloat { 18 + 16 * CGFloat(depth) }
    /// The line beside the rows at `depth`, and the dot on it for the open page.
    static func lineX(depth: Int) -> CGFloat { textX(depth: depth) - 10 }
    /// A page's own icon. There is no stand-in for pages without one.
    static func icon(for page: Page) -> String? { page.icon.flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Theme.barHeight) // room for the window's traffic lights
            SidebarCommand(label: "Search", shortcut: "⌘K") { model.showQuickFind = true }
            SidebarCommand(label: "New page", shortcut: "⌘N") { Task { await model.newPage() } }
            Text("Pages")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(nsColor: Theme.secondary))
                .padding(.leading, Self.textX(depth: 0))
                .padding(.top, 18)
                .padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.children(of: nil)) { page in
                        PageRow(model: model, page: page, depth: 0)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            SidebarCommand(label: "Trash") { showTrash.toggle() }
                .popover(isPresented: $showTrash, arrowEdge: .trailing) { TrashView(model: model) }
            SettingsLink { SidebarCommandLabel(label: "Settings", shortcut: nil) }
                .buttonStyle(.plain)
        }
        .padding(.bottom, 10)
        .background(Color(nsColor: Theme.sidebar))
    }
}

private struct PageRow: View {
    let model: AppModel
    let page: Page
    let depth: Int
    @State private var hovering = false

    var body: some View {
        let children = model.children(of: page.id)
        let isOpen = model.expanded.contains(page.id)
        let isSelected = model.selectedPageID == page.id

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if let icon = SidebarView.icon(for: page) {
                    Text(icon).font(.system(size: 13))
                }
                Text(page.title.isEmpty ? "Untitled" : page.title)
                    .font(.system(size: 14, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(Color(nsColor: isSelected ? Theme.ink : Theme.secondary))
                    .lineLimit(1)
                if !children.isEmpty {
                    Button {
                        if isOpen { model.expanded.remove(page.id) } else { model.expanded.insert(page.id) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: Theme.secondary))
                    .help(isOpen ? "Hide the pages inside" : "Show the pages inside")
                    .accessibilityLabel(isOpen ? "Collapse" : "Expand")
                }
                Spacer(minLength: 0)
                if hovering {
                    Button { Task { await model.newPage(under: page.id) } } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: Theme.secondary))
                    .help("Add a page inside")
                }
            }
            .padding(.leading, SidebarView.textX(depth: depth) - 8)
            .padding(.trailing, 4)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: hovering && !isSelected ? Theme.wash : .clear)))
            .overlay(alignment: .leading) {
                if isSelected {
                    Circle().fill(Color(nsColor: Theme.accent)).frame(width: 7, height: 7)
                        .offset(x: SidebarView.lineX(depth: depth) - 8 - 3.5)
                }
            }
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .onTapGesture { Task { await model.open(page.id) } }
            .onHover { hovering = $0 }
            .contextMenu {
                Button("New page inside") { Task { await model.newPage(under: page.id) } }
                Divider()
                Button("Move to trash") { Task { await model.archive(page.id) } }
            }
            .accessibilityIdentifier("page-row-\(page.title)")

            if isOpen, !children.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(children) { child in
                        PageRow(model: model, page: child, depth: depth + 1)
                    }
                }
                .background(alignment: .leading) {
                    Rectangle().fill(Color(nsColor: Theme.rule)).frame(width: 1)
                        .padding(.vertical, 4)
                        .offset(x: SidebarView.lineX(depth: depth + 1) - 0.5)
                }
            }
        }
    }
}

/// A row of the sidebar that is a command, with its shortcut on the right.
private struct SidebarCommand: View {
    let label: String
    var shortcut: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) { SidebarCommandLabel(label: label, shortcut: shortcut) }
            .buttonStyle(.plain)
    }
}

private struct SidebarCommandLabel: View {
    let label: String
    let shortcut: String?
    @State private var hovering = false

    var body: some View {
        HStack {
            Text(label).font(.system(size: 14))
            Spacer()
            if let shortcut {
                Text(shortcut).font(.system(size: 12))
            }
        }
        .foregroundStyle(Color(nsColor: hovering ? Theme.ink : Theme.secondary))
        .padding(.leading, SidebarView.textX(depth: 0) - 8)
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: hovering ? Theme.wash : .clear)))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct TrashView: View {
    let model: AppModel
    @State private var pendingDelete: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Trash").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(nsColor: Theme.ink))
                .padding(.bottom, 2)
            if model.trash.isEmpty {
                Text("Pages you delete appear here.").font(.system(size: 13)).foregroundStyle(Color(nsColor: Theme.secondary))
            }
            ForEach(model.trash) { page in
                HStack {
                    Text(page.title.isEmpty ? "Untitled" : page.title).font(.system(size: 13)).lineLimit(1)
                        .foregroundStyle(Color(nsColor: Theme.ink))
                    Spacer()
                    Button("Restore") { Task { await model.restore(page.id) } }
                    Button("Delete") { pendingDelete = page }
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(Color(nsColor: Theme.raised))
        .tint(Color(nsColor: Theme.accent))
        .confirmationDialog("Delete “\(pendingDelete.map { $0.title.isEmpty ? "Untitled" : $0.title } ?? "")” permanently?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete permanently", role: .destructive) {
                if let page = pendingDelete { Task { await model.deleteForever(page.id) } }
                pendingDelete = nil
            }
        } message: {
            Text("The page and its sub-pages will be removed for good. This cannot be undone.")
        }
    }
}
