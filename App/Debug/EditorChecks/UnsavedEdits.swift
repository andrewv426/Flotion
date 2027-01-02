#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor
import GRDB

extension SelfTest {
    static func checkUnsavedEdits(_ model: AppModel, findController: () -> EditorController?, output: URL,
                                  check: (Bool, String) -> Void) async {
        guard let db = model.workspace else { return check(false, "save test has an editor") }
        func row(_ index: Int) -> BlockTextView? {
            guard let table = findController()?.table else { return nil }
            table.scrollRowToVisible(index)
            let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true)
            return (cell as? TitleCell)?.textView ?? (cell as? TextBlockCell)?.blockTextView
        }
        func waitForEditor() async {
            for _ in 0..<100 {
                if findController()?.state === model.editor { return }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        func snapshot(_ name: String, _ view: NSView?) {
            guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
        }
        do {
            let a = try db.createPage(title: "A", blocks: [Block(.paragraph, "alpha"), Block(.paragraph, "tail")])
            let b = try db.createPage(title: "B", blocks: [Block(.paragraph, "beta")])
            await model.reloadPages()
            await model.open(a.id)
            await waitForEditor()
            guard let title = row(0) else { return check(false, "save test found the title") }
            title.window?.makeFirstResponder(title)
            title.setSelectedRange(NSRange(location: 0, length: 1))
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("TitleAlpha", forType: .string)
            check(title.readSelection(from: board, type: .string) && model.title == "TitleAlpha", "paste a title")
            await model.refreshFromDisk()
            try? await Task.sleep(for: .milliseconds(30))
            check(model.title == "TitleAlpha" && model.title(of: a.id) == "TitleAlpha" && row(0)?.string == "TitleAlpha",
                  "refresh keeps the pending title in the editor and sidebar")
            snapshot("save-refresh", title.window?.contentView)
            await model.open(b.id)
            check(try db.requirePage(id: a.id).title == "TitleAlpha", "switch writes the outgoing title")
            model.setTitle("TitleBeta")
            await model.flush()
            check(try db.requirePage(id: b.id).title == "TitleBeta", "flush writes a title without body edits")
            try? await Task.sleep(for: .milliseconds(400))
            check(try db.requirePage(id: a.id).title == "TitleAlpha" && db.requirePage(id: b.id).title == "TitleBeta",
                  "two rapid renames both persist")

            model.setTitle("Archived")
            await model.archive(b.id)
            check(try db.requirePage(id: b.id).title == "Archived" && model.trash.contains { $0.id == b.id && $0.title == "Archived" },
                  "archiving saves the title in Trash")
            await model.restore(b.id)
            await model.open(a.id)
            await waitForEditor()
            guard let outgoing = model.editor, let controller = findController(),
                  controller.state === outgoing, let body = row(1) else {
                return check(false, "save test found the body")
            }
            body.window?.makeFirstResponder(body)
            body.setSelectedRange(NSRange(location: 0, length: 0))
            body.insertText("before-", replacementRange: body.selectedRange())
            check(outgoing.blocks[0].plainText == "before-alpha", "the first edit reached page A")
            let during = Task { @MainActor in
                guard model.editor === outgoing, controller.state === outgoing else { return "missed window" }
                body.setSelectedRange(NSRange(location: 0, length: 0))
                body.insertText("during-", replacementRange: body.selectedRange())
                return outgoing.blocks[0].plainText
            }
            await model.open(b.id)
            let live = await during.value
            check(live == "during-before-alpha", "the outgoing editor accepted typing during the switch (\(live))")
            await model.flush()
            check(try db.blocks(pageID: a.id).first?.plainText == "during-before-alpha" &&
                  db.blocks(pageID: b.id).map(\.plainText) == ["beta"], "late typing persists on the outgoing page only")

            model.setTitle("Quit now")
            model.flushNow()
            let reopened = try Workspace(url: db.url)
            check(try reopened.requirePage(id: b.id).title == "Quit now", "immediate quit writes the title for reopening")

            guard let current = model.editor else { return check(false, "page B is open") }
            current.setRuns([TextRun("B only")], for: current.blocks[0].id, caret: 6)
            let back = Task { @MainActor in await model.open(b.id) }
            await model.open(a.id)
            await back.value
            check(model.selectedPageID == b.id && model.editor?.pageID == b.id, "a quick switch back wins over an older open")
            await model.open(a.id)
            guard let editor = model.editor else { return check(false, "page A is open") }

            // Abort the transaction after its block writes, leaving the database readable.
            func rejectWrites(_ columns: String = "") async throws {
                try await db.pool.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER reject_save BEFORE UPDATE \(columns) ON pages
                        BEGIN SELECT RAISE(ABORT, 'test write failure'); END
                        """)
                }
            }
            func allowWrites() async throws {
                try await db.pool.write { try $0.execute(sql: "DROP TRIGGER reject_save") }
            }
            let id = editor.blocks[0].id
            try await rejectWrites()
            editor.setRuns([TextRun("retry")], for: id, caret: 5)
            model.setTitle("Retry title")
            await model.flush()
            check(try db.block(id: id)?.plainText != "retry", "the database rejected the asynchronous save")
            await model.refreshFromDisk()
            check(editor.blocks[0].plainText == "retry" && model.title == "Retry title", "refresh preserves a failed save")
            try await allowWrites()
            for _ in 0..<100 {
                if try db.block(id: id)?.plainText == "retry" { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            check(try db.block(id: id)?.plainText == "retry" && db.requirePage(id: a.id).title == "Retry title",
                  "a failed save retries automatically without another keystroke")

            model.setTitle("Older")
            editor.setRuns([TextRun("older")], for: id, caret: 5)
            let quitting = Task { @MainActor in
                model.setTitle("Newer")
                editor.setRuns([TextRun("newer")], for: id, caret: 5)
                model.flushNow()
            }
            await model.flush()
            await quitting.value
            check(try reopened.requirePage(id: a.id).title == "Newer" && reopened.block(id: id)?.plainText == "newer",
                  "quitting during an asynchronous save writes the latest title and body last")

            try await rejectWrites("OF title")
            model.setTitle("Together")
            editor.setRuns([TextRun("together")], for: id, caret: 8)
            model.flushNow { alert in
                check(alert.buttons.map(\.title) == ["Try Again", "Quit Without Saving"] && alert.buttons.last?.hasDestructiveAction == true,
                      "a failed quit save offers retry before discarding changes")
                alert.layout()
                snapshot("save-quit", alert.window.contentView)
                return false
            }
            check(try db.block(id: id)?.plainText != "together", "a rejected title also rolls back the body")
            try await allowWrites()
            model.flushNow()
            check(try reopened.block(id: id)?.plainText == "together" && reopened.requirePage(id: a.id).title == "Together",
                  "a second quit flush retries the whole page")

            try await rejectWrites()
            model.setTitle("Pending A")
            editor.setRuns([TextRun("first")], for: id, caret: 5)
            editor.delete(editor.blocks[1].id)
            model.flushNow { _ in false }
            check(try db.blocks(pageID: a.id).count == 2, "the database rejected the synchronous save")
            check(!model.isSaveFailing, "one failed attempt does not show a persistent save error")
            editor.setRuns([TextRun("newest")], for: id, caret: 6)
            await model.open(b.id)
            check(model.isSaveFailing, "a second failure exposes the save error across page switches")
            try? await Task.sleep(for: .milliseconds(200))
            let table = controller.table
            table.scrollRowToVisible(0)
            let label = (table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TitleCell)?.editedLabel
            let firstRow = table.rect(ofRow: 1)
            check(table.window?.attachedSheet == nil && label?.stringValue == "Not saved. Retrying…",
                  "the save error replaces the edited line without a sheet")
            check(label?.accessibilityValue() as? String == "Not saved. Retrying…", "the save error is accessible")
            snapshot("save-failure", table.window?.contentView)
            try await allowWrites()
            model.setTitle("Pending B")
            check(model.isSaveFailing, "new edits keep the save error visible until the retry commits")
            model.flushNow()
            check(!model.isSaveFailing, "a successful retry clears the save error")
            try? await Task.sleep(for: .milliseconds(100))
            check(label?.stringValue.hasPrefix("Edited ") == true && firstRow == table.rect(ofRow: 1),
                  "the edited line returns without moving the page")
            check(try reopened.requirePage(id: a.id).title == "Pending A" && reopened.requirePage(id: b.id).title == "Pending B",
                  "quit writes pending titles from both pages")
            check(try reopened.blocks(pageID: a.id).map(\.plainText) == ["newest"] &&
                  reopened.blocks(pageID: b.id).map(\.plainText) == ["B only"],
                  "quit retries failed changes after a switch, keeping the deletion and newest text on their own page")

            // Each scratch model uses the same synthetic database without inheriting a failed quit.
            func canQuit(_ scratch: AppModel) -> Bool {
                var warned = false
                scratch.flushNow { _ in warned = true; return false }
                return !warned
            }

            let tree = AppModel()
            let parent = try db.createPage(title: "Parent")
            let child = try db.createPage(title: "Child", parentID: parent.id)
            await tree.reloadPages()
            await tree.open(parent.id)
            try await rejectWrites("OF title")
            tree.setTitle("Pending parent")
            await tree.open(child.id)
            tree.setTitle("Pending child")
            try db.archivePage(id: parent.id)
            await tree.refreshFromDisk()
            check(!canQuit(tree), "archiving a subtree retains its failed writes")
            check(tree.isSaveFailing, "unsaved pages in Trash still report a save error")
            await tree.deleteForever(parent.id)
            check(!tree.isSaveFailing, "deleting the last unsaved subtree clears the error immediately")
            check(try db.page(id: parent.id) == nil && db.page(id: child.id) == nil && canQuit(tree),
                  "Delete Forever clears pending changes for the whole subtree")
            try await allowWrites()

            let external = AppModel()
            let removed = try db.createPage(title: "Removed", blocks: [Block(.paragraph, "old")])
            await external.open(removed.id)
            external.setTitle("Gone")
            try db.deletePagePermanently(id: removed.id)
            await external.refreshFromDisk()
            check(canQuit(external), "a missing page row ends retries for its title")

            let bodyOnly = AppModel()
            let gone = try db.createPage(title: "Gone", blocks: [Block(.paragraph, "before")])
            await bodyOnly.open(gone.id)
            guard let block = bodyOnly.editor?.blocks.first else { return check(false, "found the outgoing block") }
            bodyOnly.editor?.setRuns([TextRun("after")], for: block.id, caret: 5)
            try db.deletePagePermanently(id: gone.id)
            await bodyOnly.refreshFromDisk()
            check(try canQuit(bodyOnly) && db.block(id: block.id) == nil, "a body save cannot recreate a permanently deleted block")

            let archived = try db.createPage(title: "Archive", blocks: [Block(.paragraph, "before")])
            await bodyOnly.open(archived.id)
            guard let kept = bodyOnly.editor?.blocks.first else { return check(false, "found the archived block") }
            bodyOnly.setTitle("Still here")
            bodyOnly.editor?.setRuns([TextRun("after")], for: kept.id, caret: 5)
            try db.archivePage(id: archived.id)
            await bodyOnly.refreshFromDisk()
            check(try canQuit(bodyOnly) && db.requirePage(id: archived.id).title == "Still here" && db.block(id: kept.id)?.plainText == "after",
                  "a page missing from the sidebar but still in Trash saves its title and body")
        } catch {
            check(false, "save test failed: \(error)")
        }
    }
}
#endif
