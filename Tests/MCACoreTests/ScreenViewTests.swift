import CoreGraphics
import Testing
@testable import MCACore

@Suite struct ScreenViewTests {
    /// A second display to the left of and above the primary one.
    private let second = ScreenView(
        displayID: 2, region: CGRect(x: -1920, y: -200, width: 1920, height: 1080), imageWidth: 960, imageHeight: 540)

    @Test func pixelsMapOntoADisplayWithANegativeOrigin() {
        #expect(second.desktopPoint(x: 0, y: 0, in: .pixels) == CGPoint(x: -1920, y: -200))
        #expect(second.desktopPoint(x: 480, y: 270, in: .pixels) == CGPoint(x: -960, y: 340))
        #expect(second.imagePoint(for: CGPoint(x: -960, y: 340), in: .pixels) == CGPoint(x: 480, y: 270))
    }

    @Test func aZoomedRegionMapsIntoThatRegionOnly() {
        let zoomed = ScreenView(
            displayID: 1, region: CGRect(x: 100, y: 200, width: 320, height: 200), imageWidth: 640, imageHeight: 400)
        #expect(zoomed.desktopPoint(x: 320, y: 200, in: .pixels) == CGPoint(x: 260, y: 300))
        #expect(zoomed.imagePoint(for: CGPoint(x: 99, y: 300), in: .pixels) == nil)
    }

    /// `x == imageWidth` would be the first column of the neighbouring screen.
    @Test func theFarEdgeStaysOnTheDisplay() {
        #expect(second.desktopPoint(x: 960, y: 540, in: .pixels) == CGPoint(x: -1, y: 879))
        #expect(second.desktopPoint(x: 1000, y: 1000, in: .normalized1000) == CGPoint(x: -1, y: 879))
    }

    @Test func normalizedPointsIgnoreTheImageSize() {
        #expect(second.desktopPoint(x: 500, y: 500, in: .normalized1000) == CGPoint(x: -960, y: 340))
        #expect(second.imagePoint(for: CGPoint(x: -960, y: 340), in: .normalized1000) == CGPoint(x: 500, y: 500))
    }

    @Test(arguments: [(-1.0, 10.0), (10.0, -1.0), (961.0, 10.0), (10.0, 541.0), (.nan, 1.0), (1.0, .infinity)])
    func pointsOffThePictureAreRefused(x: Double, y: Double) {
        #expect(second.desktopPoint(x: x, y: y, in: .pixels) == nil)
    }

    @Test func aViewWithoutSizeMapsNothing() {
        var empty = second
        empty.imageWidth = 0
        #expect(empty.desktopPoint(x: 0, y: 0, in: .pixels) == nil)
        #expect(empty.desktopRect(CGRect(x: 0, y: 0, width: 1, height: 1), in: .normalized1000) == nil)
    }

    @Test(arguments: [OperatorCoordinateSpace.pixels, .normalized1000])
    func aPointSurvivesTheRoundTrip(space: OperatorCoordinateSpace) {
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 37, y: 411), CGPoint(x: 900, y: 500)] {
            let desktop = second.desktopPoint(x: point.x, y: point.y, in: space)
            #expect(desktop.flatMap { second.imagePoint(for: $0, in: space) } == point)
        }
    }

    @Test func rectanglesAreCutToWhatThePictureShows() {
        #expect(second.desktopRect(CGRect(x: 900, y: 500, width: 200, height: 200), in: .pixels)
            == CGRect(x: -120, y: 800, width: 120, height: 80))
        #expect(second.desktopRect(CGRect(x: 2000, y: 0, width: 10, height: 10), in: .pixels) == nil)
    }

    @Test func picturesAreShrunkButNeverEnlarged() {
        #expect(ScreenView.fittedSize(for: CGSize(width: 4096, height: 2304), maximumEdge: 2048) == (2048, 1152))
        #expect(ScreenView.fittedSize(for: CGSize(width: 800, height: 600), maximumEdge: 2048) == (800, 600))
        #expect(ScreenView.fittedSize(for: .zero, maximumEdge: 2048) == (1, 1))
    }
}
