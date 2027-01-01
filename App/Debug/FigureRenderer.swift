#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import WebKit

/// Renders `.flow` files off-screen to PNGs using the real `DiagramSandbox` and player.
/// Used by `Scripts/figures.sh` so every form can be inspected visually without opening a database
/// or putting anything on screen.
@MainActor
enum FigureRenderer {
    /// With `motion`, renders what plays between steps instead: frames through every change of step, at the
    /// first width only. With `point`, renders rest plus one PNG per interactive lens part.
    static func run(input: String, output: String, motion: Bool = false, point: Bool = false, widths: [Double] = [708, 390]) async -> Int32 {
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
            for width in motion ? Array(widths.prefix(1)) : widths {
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
                let config = WKSnapshotConfiguration()
                config.rect = NSRect(x: 0, y: 0, width: totalWidth, height: height)
                func write(_ name: String) async {
                    guard let image = try? await web.takeSnapshot(configuration: config),
                          let png = Self.flattenPNG(image, background: bgColor) else {
                        fputs("figures: snapshot failed for \(name)\n", stderr)
                        exitCode = 1
                        return
                    }
                    do {
                        try png.write(to: outputURL.appendingPathComponent(name + ".png"))
                    } catch {
                        fputs("figures: failed writing \(name).png: \(error.localizedDescription)\n", stderr)
                        exitCode = 1
                    }
                }
                if motion {
                    _ = try? await web.evaluateJavaScript(
                        "document.documentElement.style.background = document.body.style.background = '\(bg)';" + Self.heldClock)
                    let count = scene.steps.count
                    // Every step forward, then back to the first, as pressing Play at the end does.
                    for step in count > 1 ? Array(1..<count) + [0] : [] {
                        let from = step == 0 ? count - 1 : step - 1
                        _ = try? await web.evaluateJavaScript("window.flotion.go(\(step)); heldClock.start()")
                        let sends = step > 0 && !scene.steps[step].sends.isEmpty
                        for time in sends ? Self.sendFrames : Self.changeFrames {
                            _ = try? await web.evaluateJavaScript("heldClock.advance(\(time))")
                            await write("\(stem)-\(from)to\(step)-\(String(format: "%04d", time))ms-\(appearance)")
                        }
                        _ = try? await web.evaluateJavaScript("heldClock.advance(4000)")
                    }
                    continue
                }
                if point {
                    _ = try? await web.evaluateJavaScript("""
                        (() => {
                          document.documentElement.style.background = '\(bg)';
                          document.body.style.background = '\(bg)';
                          document.getElementById('stage').classList.add('no-anim');
                          window.flotion.release();
                          document.getAnimations().forEach(a => a.finish());
                          document.getElementById('stage').getBoundingClientRect();
                        })()
                        """)
                    try? await Task.sleep(for: .milliseconds(40))
                    await write("\(stem)-rest-\(appearance)-\(Int(width))")
                    guard let parts = scene.lens?.parts else { continue }
                    for part in parts {
                        let safe = part.key.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: "-")
                        let didPoint = (try? await web.evaluateJavaScript("window.flotion.point('\(part.key.replacingOccurrences(of: "'", with: "\\'"))')") as? Bool) ?? false
                        guard didPoint else { continue }
                        _ = try? await web.evaluateJavaScript("document.getAnimations().forEach(a => a.finish())")
                        try? await Task.sleep(for: .milliseconds(40))
                        await write("\(stem)-point-\(safe)-\(appearance)-\(Int(width))")
                    }
                    _ = try? await web.evaluateJavaScript("window.flotion.release(); document.getElementById('stage').classList.remove('no-anim');")
                    continue
                }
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
                    await write(scene.stepped
                        ? "\(stem)-step\(step)-\(appearance)-\(Int(width))"
                        : "\(stem)-\(appearance)-\(Int(width))")
                }
            }
        }
        return exitCode
    }

    /// Milliseconds after the change at which a frame is taken.
    private static let changeFrames = [0, 50, 100, 150, 220, 320, 450, 700]
    private static let sendFrames = [0, 100, 200, 350, 500, 700, 900, 1100, 1300]

    /// Replaces the page's clock with one that moves only when told to, so a frame shows an exact moment
    /// however slowly snapshots are taken. It drives the player's own frames, CSS transitions and Web Animations.
    private static let heldClock = """
        window.heldClock = (() => {
          let now = 0, began = 0, frames = [];
          const starts = new Map();
          performance.now = () => now;
          window.requestAnimationFrame = f => frames.push(f);
          const place = () => {
            for (const a of document.getAnimations()) {
              if (!starts.has(a)) { a.pause(); starts.set(a, now); }
              const t = now - starts.get(a);
              if (t >= a.effect.getComputedTiming().endTime) a.finish(); else a.currentTime = t;
            }
          };
          return {
            start() { began = now; place(); },
            advance(time) {
              while (now < began + time) {
                now = Math.min(now + 1000 / 60, began + time);
                const due = frames;
                frames = [];
                due.forEach(f => f(now));
                place();
              }
            },
          };
        })();
        """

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
