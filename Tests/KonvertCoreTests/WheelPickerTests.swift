import CoreGraphics
import Foundation
import Testing
@testable import KonvertCore

/// Click/keyboard mode: the wheel a Finder service or a drop on the menu-bar icon opens.
@Suite struct WheelPickerTests {
    @Test func theSliceUnderTheMouseIsSelectedAtOnceAndAClickPicksIt() {
        var picker = WheelPicker(sliceCount: 5)
        #expect(picker.selected == nil)
        picker.hover(2)
        #expect(picker.selected == 2, "no dwell in click mode")
        #expect(picker.click(2) == .pick(2))
        // A click without a move first (the wheel opened under the cursor) picks too.
        var fresh = WheelPicker(sliceCount: 5)
        #expect(fresh.click(4) == .pick(4))
    }

    @Test func aClickInTheHoleOrOutsideCancels() {
        var picker = WheelPicker(sliceCount: 5)
        picker.hover(1)
        #expect(picker.click(nil) == .cancel)
        #expect(picker.selected == 1, "the click doesn't need to change the selection to cancel")
    }

    /// A drop a little outside the drawn wheel still counts (`hitMargin`); a click there is a click outside.
    @Test func aClickJustOutsideTheDrawnWheelCloses() {
        let layout = WheelLayout(sliceCount: 8)
        let justOutside = clock(0, radius: layout.outerRadius + 10)
        #expect(layout.slice(at: justOutside) == 0, "a drop there lands on slice 0")
        #expect(layout.slice(at: justOutside, margin: 0) == nil)
        #expect(layout.slice(at: clock(0, radius: layout.outerRadius - 1), margin: 0) == 0)
        #expect(layout.slice(at: clock(0, radius: layout.holeRadius - 1), margin: 0) == nil)
        var picker = WheelPicker(sliceCount: 8)
        #expect(picker.click(layout.slice(at: justOutside, margin: 0)) == .cancel)
    }

    @Test func greyedOutSlicesShowButAreNeverSelectedOrPicked() {
        var picker = WheelPicker(sliceCount: 5, unavailable: [2, 3])
        picker.hover(2)
        #expect(picker.selected == nil)
        #expect(picker.click(3) == .none, "a click on a greyed-out slice keeps the wheel open")
        #expect(picker.press(.digit(3)) == .none)
        #expect(picker.press(.confirm) == .none)
        picker.hover(4)
        #expect(picker.press(.confirm) == .pick(4))
    }

    @Test func theProbeGreyingOutTheSelectedSliceDeselectsIt() {
        var picker = WheelPicker(sliceCount: 4)
        picker.hover(1)
        picker.setUnavailable([1])
        #expect(picker.selected == nil)
        #expect(picker.press(.confirm) == .none)
        picker.setUnavailable([3])
        picker.hover(2)
        picker.setUnavailable([3]) // another answer that doesn't touch the selection
        #expect(picker.selected == 2)
    }

    @Test func movingTheHoleOrWithinASliceDoesNotUndoTheArrowKeys() {
        var picker = WheelPicker(sliceCount: 6)
        picker.hover(nil) // the service opened the wheel under the cursor: it sits in the hole
        _ = picker.press(.next)
        _ = picker.press(.next)
        #expect(picker.selected == 1)
        picker.hover(nil) // jitter inside the hole
        #expect(picker.selected == 1)
        picker.hover(4) // crossing into a slice takes over
        #expect(picker.selected == 4)
        _ = picker.press(.previous)
        picker.hover(4) // still the same slice under the mouse
        #expect(picker.selected == 3)
        picker.hover(nil) // into the hole: nothing selected, like leaving a menu
        #expect(picker.selected == nil)
    }

    @Test func arrowsWalkInWheelOrderWrapAndSkipGreyedOutSlices() {
        var picker = WheelPicker(sliceCount: 5, unavailable: [1])
        _ = picker.press(.next)
        #expect(picker.selected == 0, "forward from nothing starts at the first slice")
        _ = picker.press(.next)
        #expect(picker.selected == 2, "slice 1 is greyed out")
        _ = picker.press(.next)
        _ = picker.press(.next)
        #expect(picker.selected == 4)
        _ = picker.press(.next)
        #expect(picker.selected == 0, "wraps around")
        _ = picker.press(.previous)
        #expect(picker.selected == 4, "and back")

        var back = WheelPicker(sliceCount: 5, unavailable: [4])
        _ = back.press(.previous)
        #expect(back.selected == 3, "back from nothing starts at the last usable slice")
    }

    /// 11+ slices make two rings: the walk goes round the inner ring, then the outer one, like the digits.
    @Test func arrowsCrossFromTheInnerToTheOuterRing() {
        let layout = WheelLayout(sliceCount: 12)
        var picker = WheelPicker(sliceCount: layout.sliceCount)
        for _ in 0..<6 { _ = picker.press(.next) }
        #expect(picker.selected == 5)
        #expect(layout.ring(of: 5) == layout.rings[0])
        _ = picker.press(.next)
        #expect(picker.selected == 6)
        #expect(layout.ring(of: 6) == layout.rings[1])
    }

    @Test func nothingUsableMeansTheArrowsSelectNothing() {
        var picker = WheelPicker(sliceCount: 3, unavailable: [0, 1, 2])
        _ = picker.press(.next)
        _ = picker.press(.previous)
        #expect(picker.selected == nil)
        var empty = WheelPicker(sliceCount: 0)
        #expect(empty.press(.next) == .none)
        #expect(empty.selected == nil)
        #expect(empty.click(0) == .none)
    }

    @Test func returnPicksTheSelectionEscCancels() {
        var picker = WheelPicker(sliceCount: 3)
        #expect(picker.press(.confirm) == .none, "nothing selected yet")
        _ = picker.press(.previous)
        #expect(picker.press(.confirm) == .pick(2))
        #expect(picker.press(.cancel) == .cancel)
    }

    @Test func digitsPickAtOnceZeroIsTheTenth() {
        var picker = WheelPicker(sliceCount: 12)
        #expect(picker.press(.digit(1)) == .pick(0))
        #expect(picker.press(.digit(9)) == .pick(8))
        #expect(picker.press(.digit(0)) == .pick(9))
        #expect(picker.selected == 9)
        var short = WheelPicker(sliceCount: 4)
        #expect(short.press(.digit(5)) == .none, "no fifth slice")
        #expect(short.press(.digit(0)) == .none)
        #expect(short.press(.digit(12)) == .none)
        #expect(WheelPicker.digitLabel(of: 0) == "1")
        #expect(WheelPicker.digitLabel(of: 8) == "9")
        #expect(WheelPicker.digitLabel(of: 9) == "0")
        #expect(WheelPicker.digitLabel(of: 10) == nil, "slices past the tenth have no digit")
    }

    @Test func keyDownsMapToKeys() {
        typealias Key = WheelPicker.Key
        #expect(Key(keyCode: 53, characters: "\u{1B}", shift: false) == .cancel)
        #expect(Key(keyCode: 36, characters: "\r", shift: false) == .confirm)
        #expect(Key(keyCode: 76, characters: "\u{3}", shift: false) == .confirm)
        #expect(Key(keyCode: 49, characters: " ", shift: false) == .confirm)
        #expect(Key(keyCode: 124, characters: nil, shift: false) == .next)
        #expect(Key(keyCode: 125, characters: nil, shift: false) == .next)
        #expect(Key(keyCode: 123, characters: nil, shift: false) == .previous)
        #expect(Key(keyCode: 126, characters: nil, shift: false) == .previous)
        #expect(Key(keyCode: 48, characters: "\t", shift: false) == .next)
        #expect(Key(keyCode: 48, characters: "\u{19}", shift: true) == .previous)
        #expect(Key(keyCode: 18, characters: "1", shift: false) == .digit(1))
        #expect(Key(keyCode: 29, characters: "0", shift: false) == .digit(0))
        #expect(Key(keyCode: 92, characters: "9", shift: false) == .digit(9), "keypad")
        // AZERTY: the top row types "&" and "à" without ⇧; the key position still says 1 and 0.
        #expect(Key(keyCode: 18, characters: "&", shift: false) == .digit(1))
        #expect(Key(keyCode: 29, characters: "à", shift: false) == .digit(0))
        #expect(Key(keyCode: 0, characters: "a", shift: false) == nil)
        #expect(Key(keyCode: 0, characters: nil, shift: false) == nil)
    }
}
