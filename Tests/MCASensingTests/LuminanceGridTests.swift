import CoreGraphics
import Testing
@testable import MCASensing

@Suite struct LuminanceGridTests {
    private func grid(_ changed: Int = 0, by step: Int = 0) -> LuminanceGrid {
        var cells = [UInt8](repeating: 100, count: LuminanceGrid.columns * LuminanceGrid.rows)
        for index in 0..<changed { cells[index] = UInt8(100 + step) }
        return LuminanceGrid(cells: cells)
    }

    @Test func aCaretOrAClockIsNotAChange() {
        #expect(!grid(3, by: 100).isVisiblyDifferent(from: grid()))
        #expect(grid(4, by: 100).isVisiblyDifferent(from: grid()))
    }

    @Test func faintNoiseEverywhereIsNotAChange() {
        #expect(!grid(1440, by: 10).isVisiblyDifferent(from: grid()))
        #expect(!grid(1440, by: -10).isVisiblyDifferent(from: grid()))
        #expect(grid(1440, by: -11).isVisiblyDifferent(from: grid()))
    }

    @Test func aFewCharactersAreASlightChange() {
        #expect(grid().change(from: grid()) == .none)
        #expect(grid(1, by: 3).change(from: grid()) == .none)
        #expect(grid(1, by: 4).change(from: grid()) == .slight)
        #expect(grid(4, by: 11).change(from: grid()) == .clear)
    }

    @Test func aPictureStandsForTheScreenUntilALineOfTextDiffers() {
        #expect(grid(2, by: 100).stillShows(grid()))
        #expect(!grid(3, by: 4).stillShows(grid()))
    }

    @Test func gridsOfDifferentShapesAreDifferent() {
        #expect(grid().isVisiblyDifferent(from: LuminanceGrid(cells: [0])))
    }

    private func picture(window: CGRect?) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 960, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 960, height: 600))
        if let window {
            context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1))
            context.fill(window)
        }
        return try #require(context.makeImage())
    }

    @Test func aNewWindowShowsAndACaretDoesNot() throws {
        let empty = try #require(LuminanceGrid(picture(window: nil)))
        let caret = try #require(LuminanceGrid(picture(window: CGRect(x: 400, y: 300, width: 2, height: 18))))
        let window = try #require(LuminanceGrid(picture(window: CGRect(x: 200, y: 100, width: 400, height: 300))))
        #expect(!caret.isVisiblyDifferent(from: empty))
        #expect(window.isVisiblyDifferent(from: empty))
    }
}
