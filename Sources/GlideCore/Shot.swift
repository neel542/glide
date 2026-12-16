import AppKit
import ScreenCaptureKit

/// A picture of the main display for the button-finder, used only when the element list does not have the thing.
public enum Shot {
    /// PNG of the main display, 1024 pixels on the long side (the size the button-finder scored 10 of 10 at), and the display's size in points.
    /// With `full` the picture is the display's own size instead, for a screenshot the person keeps.
    public static func main(full: Bool = false) throws -> (png: Data, size: CGSize) {
        // asked without prompting: turning Screen Recording on is the owner's choice
        guard CGPreflightScreenCaptureAccess() else {
            throw Fail("Screen Recording is off for Glide, so it cannot take pictures of the screen. Turn it on in System Settings, Privacy & Security, Screen Recording.")
        }
        let done = DispatchSemaphore(value: 0)
        var image: CGImage?
        var failure: Error?
        var size = CGSize.zero
        Task.detached {
            defer { done.signal() }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                // shortcut: main display only, a target on a second monitor is not found; capture the display under the front window when that matters
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                    throw Fail("no display to capture")
                }
                size = CGSize(width: display.width, height: display.height)
                // Glide's own overlay is left out: its step text ("click Send") must never be mistaken for a button
                let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
                let cfg = SCStreamConfiguration()
                let scale = full ? Double(filter.pointPixelScale) : 1024.0 / Double(max(display.width, display.height))
                cfg.width = Int(Double(display.width) * scale)
                cfg.height = Int(Double(display.height) * scale)
                cfg.showsCursor = false
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            } catch {
                failure = error
            }
        }
        done.wait()
        guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Fail("could not capture the screen: \(failure.map { "\($0)" } ?? "unknown")")
        }
        return (png, size)
    }
}
