#if DEBUG
    import AppKit
    import SwiftUI

    /// Debug builds only: lets a test copy of the Mac app run without showing up on his screen.
    /// `-offscreen YES` moves every window to -20000,-20000 at alpha 0; `-snapshot <path>` draws the window into a PNG
    /// after a few seconds and quits.
    enum TestCopy {
        static var offscreen: Bool { UserDefaults.standard.bool(forKey: "offscreen") }
        static var snapshotPath: String? { UserDefaults.standard.string(forKey: "snapshot") }
        static var active: Bool { offscreen || snapshotPath != nil }

        static func configure(_ window: NSWindow) {
            if offscreen {
                window.alphaValue = 0
                window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            }
            guard let path = snapshotPath else { return }
            // `-snapshotAfter <seconds>` waits longer, so a change made elsewhere has time to arrive.
            let wait = UserDefaults.standard.double(forKey: "snapshotAfter")
            DispatchQueue.main.asyncAfter(deadline: .now() + (wait > 0 ? wait : 6)) {
                if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// Finds the hosting window once the view is in it.
    struct TestCopyWindow: NSViewRepresentable {
        func makeNSView(context _: Context) -> NSView {
            let view = NSView()
            DispatchQueue.main.async { if let window = view.window { TestCopy.configure(window) } }
            return view
        }

        func updateNSView(_: NSView, context _: Context) {}
    }
#endif
