import CoreGraphics
import Foundation
import MCACore

/// One look at a display: the picture, encoded for a model, and where it maps to.
public struct ScreenShot: Sendable {
    public let view: ScreenView
    public let jpeg: Data
    public let grid: LuminanceGrid
    public let takenAt: ContinuousClock.Instant

    public init(view: ScreenView, jpeg: Data, grid: LuminanceGrid, takenAt: ContinuousClock.Instant = .now) {
        self.view = view
        self.jpeg = jpeg
        self.grid = grid
        self.takenAt = takenAt
    }
}

/// How long a screen is given to react to an input before it is looked at.
///
/// Too short and the model sees the page it has just left and clicks again; a
/// fixed long wait is what makes an operator feel slow. So: never before `least`,
/// then as soon as two looks in a row agree, and never after `most`.
public struct SettleTime: Sendable, Equatable {
    public var least: Duration
    public var most: Duration

    public init(least: Duration, most: Duration) {
        self.least = least
        self.most = most
    }

    /// Return, and anything that submits: a page or a dialog usually follows.
    public static let submit = SettleTime(least: .milliseconds(350), most: .milliseconds(1500))
    /// Opening an app or a URL.
    public static let open = SettleTime(least: .milliseconds(500), most: .milliseconds(2500))
    /// A click, a shortcut, typed text.
    public static let input = SettleTime(least: .milliseconds(180), most: .milliseconds(900))
    /// Scrolling and pointer moves.
    public static let light = SettleTime(least: .milliseconds(120), most: .milliseconds(500))
}

/// Takes pictures of a display and waits for it to calm down.
public struct ScreenObserver: Sendable {
    /// Small interface text stays legible at this size, and it is the largest edge the
    /// vision models read without scaling the picture down themselves.
    public static let maximumEdge = 2048

    private let capturer: ScreenCapturer
    private let maximumEdge: Int
    private let quality: Double

    public init(capturer: ScreenCapturer = ScreenCapturer(), maximumEdge: Int = ScreenObserver.maximumEdge, quality: Double = 0.72) {
        self.capturer = capturer
        self.maximumEdge = maximumEdge
        self.quality = quality
    }

    public func look(at displayID: CGDirectDisplayID) async throws -> ScreenShot {
        try encode(await capture(displayID), of: displayID)
    }

    private func capture(_ displayID: CGDirectDisplayID, with capturer: ScreenCapturer? = nil) async throws -> CGImage {
        let capturer = capturer ?? self.capturer
        for pause in [80, 200, 500] {
            do {
                return try await capturer.captureDisplay(displayID: displayID, excluding: Self.isOwnWindow)
            } catch let error as ScreenCapturer.CaptureError where Self.isPassing(error) {
                try await Task.sleep(for: .milliseconds(pause))
            }
        }
        return try await capturer.captureDisplay(displayID: displayID, excluding: Self.isOwnWindow)
    }

    /// Whether the next picture is probably fine. A window the user has hidden opened or closed
    /// while this one was being taken, or a busy system refused to begin.
    private static func isPassing(_ error: ScreenCapturer.CaptureError) -> Bool {
        switch error {
        case .excluded, .captureFailed: true
        // What the capturer says whenever it cannot list the windows.
        case .permissionDenied: CGPreflightScreenCaptureAccess()
        default: false
        }
    }

    /// The model must not see the operator's own panels and click on them.
    /// `sharingType = .none` alone no longer keeps a window out of a capture.
    private static let isOwnWindow: ScreenCapturer.WindowExclusion = { bundleID, _ in
        bundleID != nil && bundleID == Bundle.main.bundleIdentifier
    }

    /// Looks repeatedly until the display has stopped changing.
    ///
    /// Still is not settled when nothing has happened yet: a busy app may take half a second
    /// to react at all. It gets half the time there is to begin.
    ///
    /// - Returns: the last look, and how it differs from `before`.
    public func settledLook(
        at displayID: CGDirectDisplayID, after time: SettleTime, comparedTo before: LuminanceGrid?
    ) async throws -> (shot: ScreenShot, change: ScreenChange) {
        let clock = ContinuousClock()
        let start = clock.now
        try await Task.sleep(for: time.least)
        var image = try await capture(displayID)
        var grid = LuminanceGrid(image)
        while clock.now - start < time.most {
            try await Task.sleep(for: .milliseconds(70))
            let next = try await capture(displayID)
            let nextGrid = LuminanceGrid(next)
            let calm = if let grid, let nextGrid { !nextGrid.isVisiblyDifferent(from: grid) } else { true }
            (image, grid) = (next, nextGrid)
            let hasReacted = if let before, let nextGrid { nextGrid.change(from: before) != .none } else { true }
            if calm, hasReacted || clock.now - start >= (time.least + time.most) / 2 { break }
        }
        let shot = try encode(image, of: displayID)
        return (shot, before.map(shot.grid.change) ?? .clear)
    }

    /// A closer look at part of the display, at the panel's own resolution.
    public func zoom(into region: CGRect, of displayID: CGDirectDisplayID) async throws -> ScreenShot {
        let bounds = CGDisplayBounds(displayID)
        let sharp = ScreenCapturer(scale: Self.pixelsPerPoint(of: displayID))
        let whole = try await capture(displayID, with: sharp)
        let scale = Double(whole.width) / bounds.width
        let pixels = region.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let part = ScreenCapturer.crop(image: whole, to: pixels) else {
            throw ScreenCapturer.CaptureError.noMatchingWindow
        }
        return try encode(part, of: displayID, region: region)
    }

    private func encode(_ image: CGImage, of displayID: CGDirectDisplayID, region: CGRect? = nil) throws -> ScreenShot {
        let size = ScreenView.fittedSize(for: CGSize(width: image.width, height: image.height), maximumEdge: maximumEdge)
        guard let picture = ImageEncoder.encodedJPEG(image, width: size.width, height: size.height, quality: quality),
              let grid = LuminanceGrid(image)
        else {
            throw ScreenCapturer.CaptureError.captureFailed(NSError(
                domain: "com.buddypia.mca.capture", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "The screenshot could not be encoded"]))
        }
        let view = ScreenView(
            displayID: displayID, region: region ?? CGDisplayBounds(displayID),
            imageWidth: picture.width, imageHeight: picture.height)
        return ScreenShot(view: view, jpeg: picture.data, grid: grid)
    }

    private static func pixelsPerPoint(of displayID: CGDirectDisplayID) -> Double {
        guard let mode = CGDisplayCopyDisplayMode(displayID), mode.width > 0 else { return 2 }
        return max(1, Double(mode.pixelWidth) / Double(mode.width))
    }
}
