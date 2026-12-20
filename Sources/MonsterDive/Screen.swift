import AppKit
import ScreenCaptureKit

/// A JPEG of the main display, only when the model asks to look.
enum Screen {
    /// The main display in global points (top-left origin).
    static var bounds: CGRect {
        let id = CGMainDisplayID()
        return CGDisplayBounds(id)
    }

    static func jpeg(maxWidth: Int = 1280, quality: Double = 0.6, includeSelf: Bool = false) async -> Data? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first
            else { return nil }
            // Leave our own windows (the pill) out of the picture.
            let mine = includeSelf ? [] : content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            let scale = min(1, Double(maxWidth) / Double(display.width))
            cfg.width = Int(Double(display.width) * scale)
            cfg.height = Int(Double(display.height) * scale)
            cfg.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            let rep = NSBitmapImageRep(cgImage: image)
            return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        } catch {
            Trace.log("screen_error", ["error": error.localizedDescription])
            return nil
        }
    }

    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }
}
