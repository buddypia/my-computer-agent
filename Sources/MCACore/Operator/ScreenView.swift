import CoreGraphics

/// How a model names a point on the picture it was given.
public enum OperatorCoordinateSpace: Sendable, Equatable {
    /// Pixels of the image as sent.
    case pixels
    /// 0...1000 along both edges, whatever the image size.
    case normalized1000
}

/// The patch of desktop one picture shows, and the size of that picture.
///
/// The two travel together because a point is meaningless without both: the same
/// `(640, 400)` is a different place on another display, on a zoomed crop, or on
/// a picture that was scaled down before it was sent.
public struct ScreenView: Sendable, Equatable {
    public var displayID: UInt32
    /// Global Quartz coordinates: points, origin at the top-left of the primary display.
    public var region: CGRect
    public var imageWidth: Int
    public var imageHeight: Int

    public init(displayID: UInt32, region: CGRect, imageWidth: Int, imageHeight: Int) {
        self.displayID = displayID
        self.region = region
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    /// Where on the desktop a point of the picture is, or `nil` when it is not on
    /// the picture at all.
    ///
    /// The far edges are pulled in by one point: `x == imageWidth` is the first
    /// column *outside* the display, and on a two-display desk it belongs to the
    /// other screen.
    public func desktopPoint(x: Double, y: Double, in space: OperatorCoordinateSpace) -> CGPoint? {
        guard let extent = extent(in: space), x.isFinite, y.isFinite,
              x >= 0, y >= 0, x <= extent.width, y <= extent.height else { return nil }
        return CGPoint(
            x: min(region.minX + x / extent.width * region.width, region.maxX - 1),
            y: min(region.minY + y / extent.height * region.height, region.maxY - 1))
    }

    /// Where on the picture a desktop point is, or `nil` when the picture does not show it.
    public func imagePoint(for point: CGPoint, in space: OperatorCoordinateSpace) -> CGPoint? {
        guard let extent = extent(in: space), region.contains(point) else { return nil }
        return CGPoint(
            x: ((point.x - region.minX) / region.width * extent.width).rounded(),
            y: ((point.y - region.minY) / region.height * extent.height).rounded())
    }

    /// The desktop rectangle under a rectangle of the picture, cut to what the picture shows.
    public func desktopRect(_ rect: CGRect, in space: OperatorCoordinateSpace) -> CGRect? {
        guard let extent = extent(in: space) else { return nil }
        let mapped = CGRect(
            x: region.minX + rect.minX / extent.width * region.width,
            y: region.minY + rect.minY / extent.height * region.height,
            width: rect.width / extent.width * region.width,
            height: rect.height / extent.height * region.height)
        let visible = mapped.standardized.intersection(region)
        return visible.isNull || visible.isEmpty ? nil : visible
    }

    private func extent(in space: OperatorCoordinateSpace) -> CGSize? {
        guard region.width > 0, region.height > 0, imageWidth > 0, imageHeight > 0 else { return nil }
        return switch space {
        case .pixels: CGSize(width: imageWidth, height: imageHeight)
        case .normalized1000: CGSize(width: 1000, height: 1000)
        }
    }

    /// The largest picture of `size` whose long edge is at most `maximumEdge`.
    /// Never enlarges.
    public static func fittedSize(for size: CGSize, maximumEdge: Int) -> (width: Int, height: Int) {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return (1, 1) }
        let factor = min(1, Double(maximumEdge) / longest)
        return (max(Int((size.width * factor).rounded()), 1), max(Int((size.height * factor).rounded()), 1))
    }
}
