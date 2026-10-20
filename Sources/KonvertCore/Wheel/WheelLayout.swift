import CoreGraphics
import Foundation

/// Geometry of the ⇧ / ⇧⌥ wheel: one ring for up to 10 slices, two rings above that, with the first six slices
/// (the most used formats, which each converter lists first) on the inner ring and the rest outside, so no slice gets
/// too thin to hit. Slices pinned in Settings → Wheel (T17t, `pinned`, always the first ones) make up the inner ring
/// instead: 3 to 8 of them, the next slices filling up to 3, and never more than 14 outside.
/// Slice 0 of each ring is centred at 12 o'clock, the others follow clockwise.
/// Pure math: `WheelView` draws it, the tests check it.
public struct WheelLayout: Sendable, Equatable {
    public struct Ring: Sendable, Equatable {
        /// The slice indices on this ring.
        public let slices: Range<Int>
        public let innerRadius: CGFloat
        public let outerRadius: CGFloat

        /// Angle of one slice, in radians.
        public var step: CGFloat { 2 * .pi / CGFloat(max(slices.count, 1)) }
        public var labelRadius: CGFloat { (innerRadius + outerRadius) / 2 }
    }

    /// More slices than this get a second ring.
    public static let maxSingleRing = 10
    /// Slices on the inner ring when there are two and none are pinned.
    public static let innerRingCount = 6
    /// The inner ring's size with pinned slices: at least this many (the next slices fill up)…
    public static let minInnerRing = 3
    /// …and at most this many (more pins go outside, still first there).
    public static let maxInnerRing = 8
    /// The outer ring never takes more than this (`maxSlices` - `innerRingCount`).
    public static let maxOuterRing = 14
    /// The wheel shows at most this many slices (6 inside, 14 outside).
    public static let maxSlices = 20
    /// Margin around the drawn wheel that still belongs to the view, and so still counts as a hit on the outer ring.
    public static let hitMargin: CGFloat = 45

    public let rings: [Ring]
    /// The cancel hole: dropping inside this radius does nothing.
    public let holeRadius: CGFloat
    /// Side of the square view: the outer ring plus `hitMargin` on every side.
    public let diameter: CGFloat

    /// - Parameter pinned: how many of the first slices are pinned to the inner ring (Settings → Wheel); 0 = the first
    ///   `innerRingCount`. Only matters with two rings.
    public init(sliceCount: Int, pinned: Int = 0) {
        let count = min(max(sliceCount, 0), Self.maxSlices)
        holeRadius = 50
        if count > Self.maxSingleRing {
            let inner = Self.innerCount(sliceCount: count, pinned: pinned)
            rings = [
                Ring(slices: 0..<inner, innerRadius: 50, outerRadius: 125),
                Ring(slices: inner..<count, innerRadius: 129, outerRadius: 205),
            ]
        } else {
            rings = [Ring(slices: 0..<count, innerRadius: 50, outerRadius: 165)]
        }
        diameter = 2 * (rings[rings.count - 1].outerRadius + Self.hitMargin)
    }

    /// Slices on the inner ring of a two-ring wheel with `pinned` pinned slices first.
    public static func innerCount(sliceCount: Int, pinned: Int) -> Int {
        guard pinned > 0 else { return innerRingCount }
        return max(min(max(pinned, minInnerRing), maxInnerRing), sliceCount - maxOuterRing)
    }

    public var sliceCount: Int { rings[rings.count - 1].slices.upperBound }
    public var outerRadius: CGFloat { rings[rings.count - 1].outerRadius }

    public func ring(of index: Int) -> Ring? {
        rings.first { $0.slices.contains(index) }
    }

    /// Centre angle of a slice in radians, counter-clockwise from 3 o'clock (the CoreGraphics convention).
    public func midAngle(of index: Int) -> CGFloat {
        guard let ring = ring(of: index) else { return .pi / 2 }
        return .pi / 2 - CGFloat(index - ring.slices.lowerBound) * ring.step
    }

    /// Where a slice's label goes, relative to the wheel's centre.
    public func labelCenter(of index: Int) -> CGPoint {
        guard let ring = ring(of: index) else { return .zero }
        let angle = midAngle(of: index)
        let radius = ring.labelRadius + (rings.count == 1 ? 6 : 0)
        return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }

    /// The slice under a point given relative to the wheel's centre (y up); nil for the cancel hole and for points
    /// more than `margin` outside the wheel. Slices are bigger targets than they look: the gap between the rings
    /// goes to the nearer ring, and for a drop up to `hitMargin` beyond the outer ring still counts for it. The click
    /// wheel passes 0: a click outside the drawn wheel closes it.
    public func slice(at offset: CGPoint, margin: CGFloat = WheelLayout.hitMargin) -> Int? {
        let radius = hypot(offset.x, offset.y)
        guard sliceCount > 0, radius >= holeRadius, radius <= outerRadius + max(margin, 0) else { return nil }
        let ring = rings.indices.dropLast()
            .first { radius < (rings[$0].outerRadius + rings[$0 + 1].innerRadius) / 2 }
            .map { rings[$0] } ?? rings[rings.count - 1]
        let step = ring.step
        // Clockwise from 12 o'clock, shifted by half a slice so slice 0 is centred at the top.
        var angle = (.pi / 2 - atan2(offset.y, offset.x) + step / 2).truncatingRemainder(dividingBy: 2 * .pi)
        if angle < 0 { angle += 2 * .pi }
        return ring.slices.lowerBound + Int(angle / step) % ring.slices.count
    }
}
