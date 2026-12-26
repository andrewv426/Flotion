#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import WebKit

/// Renders `.flow` files off-screen to PNGs using the real `DiagramSandbox` and player.
/// Used by `Scripts/figures.sh` so every form can be inspected visually without opening a database
/// or putting anything on screen.
@MainActor
enum FigureRenderer {
    static func run(input: String, output: String, widths: [Double] = [708, 390]) async -> Int32 {
        let fm = FileManager.default
        let inputURL = URL(fileURLWithPath: input)
        let outputURL = URL(fileURLWithPath: output)
        let appearance = ProcessInfo.processInfo.environment["FLOTION_APPEARANCE"] == "dark" ? "dark" : "light"

        do {
            try fm.createDirectory(at: outputURL, withIntermediateDirectories: true)
        } catch {
            fputs("figures: cannot create output folder: \(error.localizedDescription)\n", stderr)
            return 1
        }

        let files: [URL]
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: inputURL.path, isDirectory: &isDir) else {
            fputs("figures: input does not exist: \(input)\n", stderr)
            return 1
        }
        if isDir.boolValue {
            let entries = (try? fm.contentsOfDirectory(at: inputURL, includingPropertiesForKeys: nil)) ?? []
            files = entries.filter { $0.pathExtension == "flow" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } else {
            files = [inputURL]
        }
        guard !files.isEmpty else {
            fputs("figures: no .flow files found in \(input)\n", stderr)
            return 1
        }

        let rules = await withCheckedContinuation { continuation in
            DiagramSandbox.prepare { continuation.resume(returning: $0) }
        }
        let web = DiagramSandbox.makeWebView(rules: rules)
        let win = NSWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 800, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        win.isRestorable = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.contentView = web
        win.orderBack(nil)

        var exitCode: Int32 = 0
        for file in files {
            let stem = file.deletingPathExtension().lastPathComponent
            let source: String
            do {
                source = try String(contentsOf: file, encoding: .utf8)
            } catch {
                fputs("figures: failed reading \(file.lastPathComponent): \(error.localizedDescription)\n", stderr)
                exitCode = 1
                continue
            }
            let scene: FlowScene
            do {
                scene = try FlowScene(source: source)
            } catch {
                fputs("figures: \(file.lastPathComponent): \(error.localizedDescription)\n", stderr)
                exitCode = 1
                continue
            }

            let html = DiagramTemplate.flowDocument(scene)
            for width in widths {
                let totalWidth = width + 2 * DiagramTemplate.flowBleed
                let height = max(40, scene.displayHeight(forWidth: width))
                win.setContentSize(NSSize(width: totalWidth, height: height))
                web.frame = NSRect(x: 0, y: 0, width: totalWidth, height: height)
                web.loadHTMLString(html, baseURL: nil)

                var ready = false
                for _ in 0..<150 {
                    if (try? await web.evaluateJavaScript("!!window.flotion && !!document.getElementById('stage')") as? Bool) == true {
                        ready = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                guard ready else {
                    fputs("figures: timed out loading \(file.lastPathComponent)\n", stderr)
                    exitCode = 1
                    continue
                }

                let bg = appearance == "dark" ? "#181715" : "#FCFBF8"
                let bgColor = appearance == "dark"
                    ? NSColor(srgbRed: 0x18 / 255.0, green: 0x17 / 255.0, blue: 0x15 / 255.0, alpha: 1)
                    : NSColor(srgbRed: 0xFC / 255.0, green: 0xFB / 255.0, blue: 0xF8 / 255.0, alpha: 1)
                for step in 0..<max(1, scene.steps.count) {
                    _ = try? await web.evaluateJavaScript("""
                        (() => {
                          document.documentElement.style.background = '\(bg)';
                          document.body.style.background = '\(bg)';
                          document.getElementById('stage').classList.add('no-anim');
                          if (window.flotion.count > 1) window.flotion.go(\(step));
                          document.getAnimations().forEach(a => a.finish());
                          document.getElementById('stage').getBoundingClientRect();
                          document.getElementById('stage').classList.remove('no-anim');
                        })()
                        """)
                    try? await Task.sleep(for: .milliseconds(60))
                    // Finish any rAF-driven morph that started on the step change.
                    _ = try? await web.evaluateJavaScript("document.getAnimations().forEach(a => a.finish())")
                    let config = WKSnapshotConfiguration()
                    config.rect = NSRect(x: 0, y: 0, width: totalWidth, height: height)
                    guard let image = try? await web.takeSnapshot(configuration: config),
                          let png = Self.flattenPNG(image, background: bgColor) else {
                        fputs("figures: snapshot failed for \(stem) step \(step)\n", stderr)
                        exitCode = 1
                        continue
                    }
                    let name = scene.stepped
                        ? "\(stem)-step\(step)-\(appearance)-\(Int(width)).png"
                        : "\(stem)-\(appearance)-\(Int(width)).png"
                    do {
                        try png.write(to: outputURL.appendingPathComponent(name))
                    } catch {
                        fputs("figures: failed writing \(name): \(error.localizedDescription)\n", stderr)
                        exitCode = 1
                    }
                }
            }
        }
        return exitCode
    }

    private static func flattenPNG(_ image: NSImage, background: NSColor) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: cg.width, pixelsHigh: cg.height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let rect = NSRect(x: 0, y: 0, width: cg.width, height: cg.height)
        background.setFill()
        rect.fill()
        ctx.cgContext.draw(cg, in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
#endif
