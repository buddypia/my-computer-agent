import CoreGraphics
import Foundation

/// What an input did to the picture.
public enum ScreenChange: Sendable, Equatable {
    case none
    /// Something small: a caret, a tick, a few characters. Or only the clock.
    case slight
    case clear
}

/// A 48 × 30 grey thumbnail of a screen, cheap enough to compare many times a second.
///
/// Answers one question — "did the picture change, and has it stopped changing?" —
/// which a hash cannot: a blinking caret and a new window both change a hash.
public struct LuminanceGrid: Sendable, Equatable {
    static let columns = 48
    static let rows = 30
    /// How far a cell's grey level has to move before it counts (0...255).
    private static let cellThreshold = 10
    /// How many cells have to move. A caret, a clock and a spinner touch one to three.
    private static let changedCells = 4
    /// What a few characters or a tick do to the cell they are in.
    private static let faintThreshold = 3

    let cells: [UInt8]

    init(cells: [UInt8]) { self.cells = cells }

    public init?(_ image: CGImage) {
        var pixels = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: Self.columns, height: Self.rows,
                bitsPerComponent: 8, bytesPerRow: Self.columns,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
            return true
        }
        guard drawn else { return nil }
        cells = pixels
    }

    /// Cells whose grey level moved by more than `threshold` between the two pictures.
    func difference(from other: LuminanceGrid, threshold: Int = LuminanceGrid.cellThreshold) -> Int {
        guard cells.count == other.cells.count else { return Int.max }
        return zip(cells, other.cells).count { abs(Int($0) - Int($1)) > threshold }
    }

    public func isVisiblyDifferent(from other: LuminanceGrid) -> Bool {
        difference(from: other) >= Self.changedCells
    }

    /// How much changed, down to a ticked checkbox or a caret in a field.
    public func change(from other: LuminanceGrid) -> ScreenChange {
        if isVisiblyDifferent(from: other) { return .clear }
        return difference(from: other, threshold: Self.faintThreshold) > 0 ? .slight : .none
    }

    /// Whether a picture taken then still stands for the screen now. A blinking caret or a
    /// clock may differ; a line of text may not.
    public func stillShows(_ other: LuminanceGrid) -> Bool {
        difference(from: other, threshold: Self.faintThreshold) <= 2
    }
}
