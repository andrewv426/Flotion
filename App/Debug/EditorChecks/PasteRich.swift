#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkRichPaste(in window: NSWindow, check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func load(_ data: Data, plain: String? = nil, type: NSPasteboard.PasteboardType = .rtf) {
            board.clearContents()
            board.setData(data, forType: type)
            if let plain { board.setString(plain, forType: .string) }
        }
        func read(literal: Bool = false, marks: Marks = []) -> [Block] {
            Clipboard.blocks(from: board, startingAt: 1, literal: literal, marks: marks, link: nil) ?? []
        }
        func rtf(_ text: NSAttributedString) -> Data {
            text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])!
        }
        let bold = NSFont.boldSystemFont(ofSize: 16)
        let italic = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 16), toHaveTrait: .italicFontMask)
        let address = "https://example.org/map"
        let note = NSMutableAttributedString(string: "Walk", attributes: [.font: bold])
        note.append(NSAttributedString(string: " north", attributes: [.font: italic]))
        note.append(NSAttributedString(string: "\u{2028}Past the "))
        note.append(NSAttributedString(string: "bridge", attributes: [.link: address]))
        note.append(NSAttributedString(string: ".\n"))
        let numbers = NSTextList(markerFormat: .init(rawValue: "{decimal}."), options: 0)
        let dots = NSTextList(markerFormat: .disc, options: 0)
        for (text, lists, strike) in [("\t1.\tPack water\n", [numbers], 0), ("\t•\tBoots\n", [numbers, dots], 1),
                                      ("\t2.\tCheck the forecast", [numbers], 0)] {
            let style = NSMutableParagraphStyle()
            style.textLists = lists
            note.append(NSAttributedString(string: text, attributes: [.paragraphStyle: style, .strikethroughStyle: strike]))
        }
        let data = rtf(note)
        func checkNote(_ blocks: [Block], _ name: String) {
            check(blocks.map(\.plainText) == ["Walk north\nPast the bridge.", "Pack water", "Boots", "Check the forecast"],
                  "\(name) keeps paragraphs and soft breaks without marker text")
            check(blocks.map(\.type) == [.paragraph, .numbered, .bullet, .numbered] && blocks.map(\.depth) == [0, 0, 1, 0],
                  "\(name) keeps mixed nested lists")
            check(blocks.first?.runs.first == TextRun("Walk", marks: .bold)
                  && blocks.first?.runs.contains(TextRun("bridge", link: address)) == true
                  && blocks.first?.runs.contains(where: { $0.marks == .italic && $0.text.contains("north") }) == true
                  && blocks.count == 4 && blocks[2].runs == [TextRun("Boots", marks: .strike)], "\(name) keeps marks and link")
        }
        load(data, plain: note.string)
        checkNote(read(), "TextEdit RTF")
        let editor = EditorController()
        editor.scrollView.frame = NSRect(x: 0, y: 0, width: 680, height: 370)
        window.contentView?.addSubview(editor.scrollView)
        defer { editor.scrollView.removeFromSuperview() }
        func paste(_ type: BlockType, matching: Bool = false) -> EditorState {
            let page = EditorState(pageID: "p", blocks: [Block(type: type)])
            editor.show(page, title: "Trail notes", editedAt: Date())
            editor.table.scrollRowToVisible(1)
            editor.scrollView.layoutSubtreeIfNeeded()
            let cell = editor.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as! TextBlockCell
            window.makeFirstResponder(cell.blockTextView)
            check(cell.blockTextView.paste(from: board, matchingStyle: matching), "paste RTF into the editor")
            editor.scrollView.layoutSubtreeIfNeeded()
            return page
        }
        let page = paste(.paragraph)
        checkNote(page.blocks, "Editor")
        snapshot("paste-rich", editor.scrollView, nil)
        page.undo()
        check(page.blocks.count == 1 && page.blocks[0].runs.isEmpty, "Undo removes the whole RTF paste")
        for literal in [paste(.code), paste(.paragraph, matching: true)] {
            check(literal.blocks.count == 1 && literal.blocks[0].runs == [TextRun(note.string)], "code and Match Style use the exact string")
        }

        let image = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { rect in
            NSColor.blue.setFill()
            rect.fill()
            return true
        }
        let file = FileWrapper(regularFileWithContents: image.tiffRepresentation!)
        file.preferredFilename = "pixel.tiff"
        let illustrated = NSMutableAttributedString(attributedString: note)
        illustrated.insert(NSAttributedString(attachment: NSTextAttachment(fileWrapper: file)), at: 4)
        let rtfd = illustrated.rtfd(from: NSRange(location: 0, length: illustrated.length), documentAttributes: [:])!
        load(rtfd, type: .rtfd)
        checkNote(read(), "RTFD only with image")
        let literal = read(literal: true)
        check(literal.first?.plainText.hasPrefix("Walk north\nPast") == true && literal.first?.runs.isPlain == true,
              "RTFD only supplies literal text without the image")
        let folder = FileWrapper(directoryWithFileWrappers: ["public.rtf": FileWrapper(regularFileWithContents: data)])
        load(folder.serializedRepresentation!, type: .rtfd)
        checkNote(read(), "RTFD containing public.rtf")
        load(Data("broken".utf8), plain: "Safe", type: .rtfd)
        check(read().first?.runs == [TextRun("Safe")], "malformed RTFD falls back to plain")
        if let converted = textutilFixture() {
            load(converted, plain: "Walk north\nPast the bridge.\nPack water\nBoots\nCheck the forecast\n")
            checkNote(read(), "textutil RTF")
        } else { check(false, "convert the local HTML fixture with textutil") }

        let rich = rtf(NSAttributedString(string: "Rich", attributes: [.font: bold]))
        load(rich, plain: "Rich")
        check(read().first?.runs == [TextRun("Rich", marks: .bold)], "RTF wins over plain")
        board.setString("<i>HTML</i>", forType: .html)
        check(read().first?.runs == [TextRun("HTML", marks: .italic)], "HTML wins over RTF")
        board.setString("## Title", forType: .string)
        check(read().first?.type == .heading2, "clear Markdown wins over HTML and RTF")
        for type in ["com.microsoft.VSCode.editorData", "com.apple.dt.Xcode.source", "com.jetbrains.editor", "com.apple.Terminal.text"] {
            load(rich, plain: "# source")
            board.setString("{}", forType: .init(type))
            check(read().first?.runs == [TextRun("# source")], "\(type) stays literal with RTF")
        }
        let fixed = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
        load(rtf(NSAttributedString(string: "let x = 1", attributes: [.font: fixed])), plain: "let x = 1")
        check(read().first?.runs == [TextRun("let x = 1")], "a single fixed-width font stays plain")
        let styled = NSAttributedString(string: "Large", attributes: [.font: NSFont.systemFont(ofSize: 36),
                                                                      .foregroundColor: NSColor.red, .underlineStyle: 1])
        load(rtf(styled), plain: "Large\r\n\r\nNext")
        check(read(marks: .italic).map(\.runs) == [[TextRun("Large", marks: .italic)], [TextRun("Next", marks: .italic)]],
              "cosmetic RTF keeps plain paragraph handling and inherited style")
        let destinations: [(String, Bool)] = [
            ("http://example.org", true), (address, true), ("mailto:hi@example.org", true),
            ("https://example.org/%E6%97%A5?q=a%2fb", true),
            ("file:///tmp/a", false), ("javascript:alert(1)", false), ("data:text/plain,x", false),
            ("mailto:bad", false), ("https://user@example.org", false), ("https://example.org:99999", false),
            ("https://a..b", false), ("/relative", false)
        ]
        for (url, allowed) in destinations {
            let expected = [TextRun("Map", marks: .bold, link: allowed ? url : nil)]
            load(rtf(NSAttributedString(string: "Map", attributes: [.font: bold, .link: url])), plain: "Map")
            check(read().first?.runs == expected, "RTF link policy \(url)")
            board.setString("<p><a href='\(url)'><b>Map</b></a></p>", forType: .html)
            check(read().first?.runs == expected, "HTML link policy \(url)")
        }
        let japanese = "https://example.org/日本?next=%2F"
        board.setString("<a href='\(japanese)'>Map</a>", forType: .html)
        check(read().first?.runs == [TextRun("Map", link: japanese)], "HTML keeps the original spelling of a Unicode address")
        let original = [Block(type: .numbered, runs: [TextRun("Map", marks: [.bold, .italic], link: address)]),
                        Block(.bullet, "Pack\nwater", depth: 1), Block(type: .numbered, runs: [TextRun("Boots", marks: .strike)])]
        check(Clipboard.write(original, to: board), "copy list as rich text")
        guard let own = board.data(forType: .rtf) else { return check(false, "copy supplies RTF") }
        check(read() == original, "native blocks win over Markdown and RTF")
        board.setString("<i>HTML</i>", forType: .html)
        board.setString(japanese, forType: .string)
        check(paste(.paragraph).blocks.first?.runs == [TextRun(japanese, link: japanese)],
              "one address wins over native blocks, HTML and RTF without changing its spelling")
        load(own)
        check(read().elementsEqual(original) { $0.runs == $1.runs && $0.type == $1.type && $0.depth == $1.depth },
              "RTF alone round-trips Flotion list depth, soft break, marks and link")

        #if !DEBUG
        let many = Array(repeating: "Follow the river to the old bridge", count: 8000).joined(separator: "\n")
        let bulk = rtf(NSAttributedString(string: many, attributes: [.font: bold]))
        load(bulk, plain: many)
        let start = CACurrentMediaTime()
        let parsed = NSAttributedString(rtf: bulk, documentAttributes: nil)
        let system = (CACurrentMediaTime() - start) * 1000
        let pasteStart = CACurrentMediaTime()
        let blocks = read()
        let elapsed = (CACurrentMediaTime() - pasteStart) * 1000
        check(parsed?.length == many.utf16.count && blocks.count == 8000 && blocks.last?.runs.first?.marks == .bold,
              "8,000 RTF paragraphs, reader \(system) ms, clipboard \(elapsed) ms")
        check(elapsed < 100 || system >= 100, "8,000 RTF paragraphs under 100 ms when the system reader allows it")
        #endif
    }

    private static func textutilFixture() -> Data? {
        let html = """
            <p><b>Walk</b> <i>north</i><br>Past the <a href="https://example.org/map">bridge</a>.</p>
            <ol><li>Pack water<ul><li><s>Boots</s></li></ul></li><li>Check the forecast</li></ol>
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "rtf", "-noload", "-strip", "-stdout", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try html.write(to: url, atomically: true, encoding: .utf8)
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch { return nil }
    }
}
#endif
