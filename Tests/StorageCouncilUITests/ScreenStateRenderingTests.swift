import AppKit
import Foundation
import SwiftUI
import Testing
@testable import StorageCouncilCore
@testable import StorageCouncilUI

/// Draws the window in its empty and error states, and the scanning view, in
/// light and dark appearance, to PNG files for a person to look at. It checks
/// nothing on its own and overwrites files of the same names. The error state
/// is hard to reach in the app, whose scan of the Data volume rarely fails.
/// The sidebar list does not draw offscreen, so only the detail column shows.
/// The empty state reads the Data volume's capacity, as the app does. Run with
/// `STORAGE_COUNCIL_RENDER_DIR=/some/folder swift test --filter ScreenStateRendering`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] != nil))
struct ScreenStateRenderingTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] ?? "/dev/null")

    @Test func empty() throws {
        try render(ScanModel(), as: "empty")
    }

    @Test func error() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "StorageCouncilTests-missing-\(UUID().uuidString)", directoryHint: .isDirectory)
        let model = ScanModel(root: missing, scanner: DirectoryScanner(folderLabels: [:]))
        await model.scan()
        guard case .failed = model.phase else {
            Issue.record("Expected a failure, got \(model.phase)")
            return
        }
        try render(model, as: "error")
    }

    @Test func scanning() throws {
        try render(ScanningView(progress: nil), as: "scanning-starting")
        let progress = ScanProgress(directoriesScanned: 1_204, filesFound: 48_312, allocatedSizeFound: 12_884_901_888, issueCount: 3,
                                    currentDirectory: URL(fileURLWithPath: "/Users/example/Library/Caches/com.example.app/data"))
        try render(ScanningView(progress: progress), as: "scanning-progress")
    }

    private func render(_ model: ScanModel, as name: String) throws {
        try render(ContentView(model: model), as: name)
    }

    private func render(_ view: some View, as name: String) throws {
        _ = NSApplication.shared
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 520), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            // Swift owns the window; closing must not release it a second time.
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: view.frame(width: 900, height: 520))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            // Lets SwiftUI finish its first update before drawing.
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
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
            try png.write(to: output.appending(path: "\(name)-\(suffix).png"))
        }
    }
}
