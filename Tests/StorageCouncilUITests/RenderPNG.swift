import AppKit
import SwiftUI
import Testing

/// Draws a view offscreen in light and dark appearance and writes
/// `<name>-light.png` and `<name>-dark.png` into `folder`, replacing files of
/// those names. Needs a logged-in window server.
@MainActor
func renderPNG(_ view: some View, size: CGSize, to folder: URL, as name: String) throws {
    _ = NSApplication.shared
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        // Swift owns the window; closing must not release it a second time.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Lets SwiftUI finish its first update, and short animations, before drawing.
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // Offscreen drawing leaves out the window background, so paint it
        // underneath in the same appearance.
        let canvas = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide, pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        canvas.size = bitmap.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        window.appearance?.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: bitmap.size).fill()
        }
        bitmap.draw(in: NSRect(origin: .zero, size: bitmap.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        let png = try #require(canvas.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: "\(name)-\(suffix).png"))
    }
}
