import AppKit
import CoreGraphics
import Foundation

/// Which app and window an input would land in.
public struct DesktopWindows: Sendable {
    public struct Window: Sendable, Equatable {
        public var appName: String
        public var bundleID: String?
        public var title: String
        public var processID: pid_t

        public init(appName: String, bundleID: String?, title: String, processID: pid_t) {
            self.appName = appName
            self.bundleID = bundleID
            self.title = title
            self.processID = processID
        }
    }

    public init() {}

    /// The app that has the keyboard, and its front window.
    public func frontmost() -> Window? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let entry = onScreen().first { $0.pid == app.processIdentifier && $0.layer == 0 }
        return Window(
            appName: app.localizedName ?? "?", bundleID: app.bundleIdentifier,
            title: entry?.title ?? "", processID: app.processIdentifier)
    }

    /// The ordinary window a click at `point` would reach. Menus, the Dock and other
    /// overlays sit on higher layers and are looked through.
    public func window(at point: CGPoint) -> Window? {
        onScreen().first { $0.layer == 0 && $0.bounds.contains(point) }.map(window)
    }

    /// Everything a click at `point` might land on: the ordinary window there and
    /// whatever floats above it, such as another app's panel. What covers a whole display
    /// is a tint or a frame, and lets clicks through.
    public func covering(_ point: CGPoint) -> [Window] {
        let displays = Self.displays().map(CGDisplayBounds)
        var found: [Window] = []
        for entry in onScreen() where entry.bounds.contains(point) {
            if entry.layer == 0 { return found + [window(entry)] }
            if !displays.contains(where: entry.bounds.contains) { found.append(window(entry)) }
        }
        return found
    }

    /// An app by its process, with the window it has in front.
    public func window(ofProcess pid: pid_t) -> Window? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return Window(
            appName: app.localizedName ?? "?", bundleID: app.bundleIdentifier,
            title: onScreen().first { $0.pid == pid }?.title ?? "", processID: pid)
    }

    private func window(_ entry: Entry) -> Window {
        Window(
            appName: entry.owner, bundleID: NSRunningApplication(processIdentifier: entry.pid)?.bundleIdentifier,
            title: entry.title, processID: entry.pid)
    }

    /// The display showing the front window, or the one under the pointer.
    public func activeDisplay() -> CGDirectDisplayID {
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let bounds = onScreen().first(where: { $0.pid == pid && $0.layer == 0 && $0.bounds.width > 80 })?.bounds,
           let display = Self.display(at: CGPoint(x: bounds.midX, y: bounds.midY)) {
            return display
        }
        return pointerDisplay()
    }

    public func pointerDisplay() -> CGDirectDisplayID {
        CGEvent(source: nil).flatMap { Self.display(at: $0.location) } ?? CGMainDisplayID()
    }

    /// Every active display, left to right, so "display 2" means the same thing twice.
    public static func displays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [CGMainDisplayID()] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [CGMainDisplayID()] }
        return ids.sorted {
            let (a, b) = (CGDisplayBounds($0), CGDisplayBounds($1))
            return (a.minX, a.minY) < (b.minX, b.minY)
        }
    }

    private static func display(at point: CGPoint) -> CGDirectDisplayID? {
        displays().first { CGDisplayBounds($0).contains(point) }
    }

    private struct Entry {
        var pid: pid_t
        var owner: String
        var title: String
        var layer: Int
        var bounds: CGRect
    }

    /// Front to back, without this app's own windows.
    private func onScreen() -> [Entry] {
        let own = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).compactMap { item in
            guard let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != own,
                  let rect = item[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: rect as CFDictionary),
                  (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return Entry(
                pid: pid, owner: item[kCGWindowOwnerName as String] as? String ?? "?",
                title: item[kCGWindowName as String] as? String ?? "",
                layer: (item[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0, bounds: bounds)
        }
    }
}
