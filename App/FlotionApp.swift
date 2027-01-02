import AppKit
import FlotionCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    /// SwiftUI's `openWindow(id: "main")`. Only views can read it, so the main window hands it over.
    var openMainWindow: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG || SELFTEST
        TestHost.willFinishLaunching()
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG || SELFTEST
        TestHost.didFinishLaunching()
        #endif
    }

    func applicationDidUpdate(_ notification: Notification) {
        if NSApp.isActive { FormatMenu.shared.update(in: NSApp.keyWindow) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG || SELFTEST
        if TestHost.isBackground { return false }
        #endif
        //false means handled. With only Settings open AppKit sees a visible window and leaves main closed
        if let window = Self.mainWindow(in: sender.windows, currentMain: sender.mainWindow) {
            sender.activate()
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let openMainWindow {
            sender.activate()
            openMainWindow()
        } else {
            return true
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.flushNow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    struct ReopenWindow {
        let identifier: String?
        let isPanel: Bool
        let hasParent: Bool
        let canBecomeMain: Bool
        let isTitled: Bool
        let isVisible: Bool
        let isMiniaturized: Bool

        @MainActor
        init(_ window: NSWindow) {
            identifier = window.identifier?.rawValue
            isPanel = window is NSPanel
            hasParent = window.parent != nil
            canBecomeMain = window.canBecomeMain
            isTitled = window.styleMask.contains(.titled)
            isVisible = window.isVisible
            isMiniaturized = window.isMiniaturized
        }

        init(identifier: String?, isPanel: Bool = false, hasParent: Bool = false,
             canBecomeMain: Bool, isTitled: Bool = true, isVisible: Bool, isMiniaturized: Bool = false) {
            self.identifier = identifier
            self.isPanel = isPanel
            self.hasParent = hasParent
            self.canBecomeMain = canBecomeMain
            self.isTitled = isTitled
            self.isVisible = isVisible
            self.isMiniaturized = isMiniaturized
        }
    }

    @MainActor
    static func mainWindow(in windows: [NSWindow], currentMain: NSWindow?) -> NSWindow? {
        let currentIndex = currentMain.flatMap { target in windows.firstIndex { $0 === target } }
        guard let index = reopenTargetIndex(in: windows.map(ReopenWindow.init), currentMainIndex: currentIndex) else {
            return nil
        }
        return windows[index]
    }

    static func reopenTargetIndex(in windows: [ReopenWindow], currentMainIndex: Int?) -> Int? {
        //minimized windows report canBecomeMain == false on macOS, while closed SwiftUI windows
        //stay in NSApp.windows with both isVisible and isMiniaturized false
        let candidates = windows.indices.filter { i in
            let w = windows[i]
            return !w.isPanel && !w.hasParent && !isSettingsWindow(w.identifier)
                && (w.canBecomeMain || (w.isMiniaturized && w.isTitled))
        }
        if let main = candidates.first(where: {
            windows[$0].identifier == "main" || windows[$0].identifier?.hasPrefix("main-") == true
        }) {
            return main
        }
        if let currentMainIndex, candidates.contains(currentMainIndex) {
            return currentMainIndex
        }
        return candidates.first { windows[$0].isVisible || windows[$0].isMiniaturized } ?? candidates.first
    }

    private static func isSettingsWindow(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return identifier.localizedCaseInsensitiveContains("settings")
    }
}

@main
struct FlotionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var sidebarHidden = false
    @State private var fitsBothPanels = true

    private var sidebarFits: Bool { fitsBothPanels || model.ai?.isPanelOpen != true }
    private var showsSidebar: Bool { sidebarFits && !sidebarHidden }

    var body: some Scene {
        let minimum = Theme.minimumWidthForBothPanels
        Window("Flotion", id: "main") {
            RootView(model: model, showsSidebar: showsSidebar)
                .onGeometryChange(for: Bool.self) { $0.size.width >= minimum } action: { fitsBothPanels = $0 }
                .frame(minWidth: 820, minHeight: 520)
                .modifier(MainWindowOpener(delegate: delegate))
                .task {
                    let reopened = delegate.model != nil
                    delegate.model = model
                    await model.start()
                    #if DEBUG || SELFTEST
                    //a reopened main window must not start a second test run
                    if reopened { return }
                    if let dir = ProcessInfo.processInfo.environment["FLOTION_MEMTEST"] {
                        await SelfTest.runMemory(model: model, output: URL(fileURLWithPath: dir))
                    } else if let dir = ProcessInfo.processInfo.environment["FLOTION_PERFTEST"] {
                        await SelfTest.runPerformance(model: model, output: URL(fileURLWithPath: dir))
                    } else if let dir = ProcessInfo.processInfo.environment["FLOTION_SELFTEST"] {
                        //the Dock test closes this window, which cancels its SwiftUI task
                        Task { await SelfTest.run(model: model, output: URL(fileURLWithPath: dir)) }
                    }
                    #endif
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Page") { Task { await model.newPage() } }
                    .keyboardShortcut("n")
            }
            CommandGroup(replacing: .importExport) {
                Button("Export Page as Markdown…") { model.exportMarkdown() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo(in: NSApp.keyWindow) }
                    .keyboardShortcut("z")
                Button("Redo") { model.redo(in: NSApp.keyWindow) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .pasteboard) {
                Button("Paste and Match Style") { Clipboard.matchStyle(in: NSApp.keyWindow, from: .general) }
                    .keyboardShortcut("v", modifiers: [.command, .option, .shift])
                FindCommands(find: model.pageFind).disabled(model.selectedPageID == nil)
            }
            CommandGroup(replacing: .sidebar) {
                Button(showsSidebar ? "Hide Sidebar" : "Show Sidebar") { sidebarHidden.toggle() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(!sidebarFits)
                AssistantMenuItem(model: model)
            }
            FormatCommands(model: model)
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

extension AppModel {
    // A field editor owns its entire undo history, including the empty stack.
    func undo(in window: NSWindow?) {
        if let text = window?.firstResponder as? NSTextView, text.isFieldEditor {
            text.undoManager?.undo()
        } else {
            editor?.undo()
        }
    }

    func redo(in window: NSWindow?) {
        if let text = window?.firstResponder as? NSTextView, text.isFieldEditor {
            text.undoManager?.redo()
        } else {
            editor?.redo()
        }
    }
}

/// Keep selection changes local to the menus that share Command-K.
private struct FormatCommands: Commands {
    let model: AppModel
    @ObservedObject private var format = FormatMenu.shared

    var body: some Commands {
        let canLink = format.selection.canLink
        CommandGroup(after: .toolbar) {
            Button("Search Pages") {
                model.editor?.markedText?.commit()
                model.showQuickFind.toggle()
            }
            .keyboardShortcut(canLink ? nil : KeyboardShortcut("k"))
        }
        CommandMenu("Format") {
            Button("Link…") { _ = EditorController.editLink(in: NSApp.keyWindow) }
                .keyboardShortcut(canLink ? KeyboardShortcut("k") : nil)
                .disabled(!canLink)
            Divider()
            format.item("Bold", .bold, #selector(BlockTextView.toggleBold(_:)))
                .keyboardShortcut("b")
            format.item("Italic", .italic, #selector(BlockTextView.toggleItalic(_:)))
                .keyboardShortcut("i")
            format.item("Inline Code", .code, #selector(BlockTextView.toggleCode(_:)))
                .keyboardShortcut("e")
            format.item("Strikethrough", .strike, #selector(BlockTextView.toggleStrike(_:)))
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Open or Close Toggle") { NSApp.sendAction(#selector(BlockTextView.toggleFolding(_:)), to: nil, from: nil) }
                .keyboardShortcut(.return)
        }
    }
}

/// Reads the panel state itself, so only this item updates when the panel opens or closes.
private struct AssistantMenuItem: View {
    let model: AppModel

    var body: some View {
        Button(model.ai?.isPanelOpen == true ? "Hide Assistant" : "Show Assistant") {
            model.editor?.markedText?.commit()
            model.ai?.isPanelOpen.toggle()
        }
        .keyboardShortcut("j")
    }
}

private struct MainWindowOpener: ViewModifier {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { delegate.openMainWindow = { openWindow(id: "main") } }
    }
}

struct RootView: View {
    let model: AppModel
    let showsSidebar: Bool

    var body: some View {
        if let error = model.startupError {
            Text(error).padding(40)
        } else {
            HStack(spacing: 0) {
                if showsSidebar {
                    SidebarView(model: model)
                        .frame(width: Theme.sidebarWidth)
                    Rectangle().fill(Color(nsColor: Theme.rule)).frame(width: 1)
                }
                VStack(spacing: 0) {
                    PageBar(model: model, showsSidebar: showsSidebar)
                    if model.selectedPageID != nil {
                        EditorView(model: model, generation: model.editorGeneration, diagramGeneration: model.diagramGeneration)
                    } else {
                        Text("No page selected")
                            .foregroundStyle(Color(nsColor: Theme.secondary))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .background(Color(nsColor: Theme.page))
                if let ai = model.ai, ai.isPanelOpen {
                    Rectangle().fill(Color(nsColor: Theme.rule)).frame(width: 1)
                    AIPanelView(model: model, ai: ai)
                        .frame(width: Theme.assistantWidth)
                        .modifier(RestoreEditorFocus(model: model))
                }
            }
            .overlay(alignment: .top) {
                if model.showQuickFind {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.12)
                            .contentShape(Rectangle())
                            .onTapGesture { model.showQuickFind = false }
                        QuickFindView(model: model).padding(.top, 110)
                    }
                }
            }
            .background(Color(nsColor: Theme.page))
            .tint(Color(nsColor: Theme.accent))
            .ignoresSafeArea()
        }
    }
}

struct RestoreEditorFocus: ViewModifier {
    let model: AppModel
    var changingPage: Binding<Bool> = .constant(false)
    @State private var panel = NSView()

    func body(content: Content) -> some View {
        content
            .background(PanelBounds(view: panel).allowsHitTesting(false))
            .onDisappear {
                guard !changingPage.wrappedValue, !model.showQuickFind, let editor = model.pageFind.editor,
                      let window = editor.table.window else { return }
                if let responder = window.firstResponder, responder !== window,
                   !owns(responder, editor: editor) { return }
                editor.syncPageSelection()
                editor.applyFocus()
            }
    }

    // The field editor can disappear one turn after the panel. Check its control now.
    private func owns(_ responder: NSResponder, editor: EditorController) -> Bool {
        let control: NSView?
        if let text = responder as? NSTextView, text.isFieldEditor {
            control = text.delegate as? NSControl
        } else {
            control = responder as? NSView
        }
        // Search can cover the title or note while either still has the keyboard.
        guard let control, let window = panel.window, control.window === window,
              !control.isDescendant(of: editor.scrollView), control !== model.pageFind.field else { return false }
        let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
        return panel.bounds.contains(panel.convert(center, from: control))
    }

    private struct PanelBounds: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}
