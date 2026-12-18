import Testing
@testable import SesYazCore

/// Клавиатура с часами: каждое событие по умолчанию через секунду после предыдущего,
/// чтобы обычные нажатия не складывались в двойное.
private struct Keyboard {
    var machine = HotkeyStateMachine()
    var now = 100.0

    mutating func flags(_ keyCode: Int64, _ flags: UInt64, after seconds: Double = 1) -> HotkeyStateMachine.Action? {
        now += seconds
        return machine.flagsChanged(keyCode: keyCode, flags: flags, now: now)
    }

    mutating func key(_ flags: UInt64) -> HotkeyStateMachine.Action? {
        machine.keyDown(flags: flags)
    }
}

@Suite struct HotkeyStateMachineTests {
    let fn = TriggerKey.fn.familyMask
    let shift = StructureModifier.shift.mask

    @Test func plainDictation() {
        var k = Keyboard()
        #expect(k.flags(63, fn) == .start(structured: false))
        #expect(k.machine.isHeld)
        #expect(k.flags(63, 0) == .stop(structured: false))
        #expect(!k.machine.isHeld)
    }

    @Test func shiftWhileHeldSwitchesToPrompt() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        #expect(k.flags(56, fn | shift) == .modeChange(structured: true))
        #expect(k.flags(56, fn) == nil) // отпустили Shift — режим остаётся
        #expect(k.flags(63, 0) == .stop(structured: true))
    }

    @Test func shiftBeforeTriggerStartsInPromptMode() {
        var k = Keyboard()
        #expect(k.flags(63, fn | shift) == .start(structured: true))
    }

    @Test func keyDownWhileHeldIsAShortcut() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        #expect(k.key(fn) == .cancel)
        #expect(k.key(fn) == nil)
        #expect(k.flags(63, 0) == nil) // шорткат, не диктовка
        #expect(k.flags(63, fn) == .start(structured: false))
    }

    @Test func missedReleaseIsNoticedOnNextModifierEvent() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        // Отпускание Fn потерялось; потом нажали Shift — Fn в флагах уже нет.
        #expect(k.flags(56, shift) == .stop(structured: false))
        #expect(!k.machine.isHeld)
    }

    @Test func missedReleaseThenTypingCancels() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        #expect(k.key(0) == .cancel)
        #expect(!k.machine.isHeld)
        #expect(k.flags(63, fn) == .start(structured: false))
    }

    @Test func resyncStopsOnlyWhenKeyIsReallyUp() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        #expect(k.machine.resync(flags: fn) == nil)
        #expect(k.machine.resync(flags: 0) == .stop(structured: false))
        #expect(k.machine.resync(flags: 0) == nil)
    }

    @Test func rightOptionIgnoresLeftOption() {
        var k = Keyboard()
        k.machine.trigger = .rightOption
        let rightDown = TriggerKey.rightOption.familyMask | 0x40
        #expect(k.flags(61, rightDown) == .start(structured: false))
        #expect(k.flags(58, rightDown | 0x20) == nil) // левый Option нажали
        #expect(k.flags(58, rightDown) == nil)        // и отпустили
        #expect(k.flags(61, 0) == .stop(structured: false))
    }

    @Test func rightCommandWithLeftCommandAsSecondKey() {
        var k = Keyboard()
        k.machine.trigger = .rightCommand
        k.machine.modifier = .command
        let rightDown = TriggerKey.rightCommand.familyMask | 0x10
        #expect(k.flags(54, rightDown) == .start(structured: false))
        #expect(k.flags(55, rightDown | 0x08) == .modeChange(structured: true))
    }

    @Test func changingTriggerForgetsHeldState() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        k.machine.trigger = .rightOption
        #expect(!k.machine.isHeld)
    }

    // MARK: - Двойное нажатие — смена языка

    @Test func doubleTapSwitchesLanguage() {
        var k = Keyboard()
        #expect(k.flags(63, fn) == .start(structured: false))
        #expect(k.flags(63, 0, after: 0.12) == .stop(structured: false)) // короткая — выбросится
        #expect(k.flags(63, fn, after: 0.15) == .switchLanguage)
        #expect(k.flags(63, 0, after: 0.1) == nil) // отпускание второго нажатия — не запись
        #expect(!k.machine.isHeld)
    }

    @Test func pressAfterDoubleTapIsDictationAgain() {
        var k = Keyboard()
        _ = k.flags(63, fn); _ = k.flags(63, 0, after: 0.1)
        _ = k.flags(63, fn, after: 0.1); _ = k.flags(63, 0, after: 0.1)
        // Третье нажатие сразу следом — уже обычная запись, а не ещё одна смена языка.
        #expect(k.flags(63, fn, after: 0.1) == .start(structured: false))
    }

    @Test func slowSecondPressIsNotDoubleTap() {
        var k = Keyboard()
        _ = k.flags(63, fn); _ = k.flags(63, 0, after: 0.1)
        #expect(k.flags(63, fn, after: 0.5) == .start(structured: false))
    }

    @Test func longFirstPressIsNotATap() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        _ = k.flags(63, 0, after: 2) // настоящая диктовка
        #expect(k.flags(63, fn, after: 0.1) == .start(structured: false))
    }

    @Test func typingBetweenTapsBreaksDoubleTap() {
        var k = Keyboard()
        _ = k.flags(63, fn); _ = k.flags(63, 0, after: 0.1)
        _ = k.key(0)
        #expect(k.flags(63, fn, after: 0.1) == .start(structured: false))
    }

    @Test func shortcutIsNotATap() {
        var k = Keyboard()
        _ = k.flags(63, fn)
        _ = k.key(fn) // Fn+F5 и т. п.
        _ = k.flags(63, 0, after: 0.1)
        #expect(k.flags(63, fn, after: 0.1) == .start(structured: false))
    }

    @Test func promptModeTapIsNotDoubleTap() {
        var k = Keyboard()
        _ = k.flags(63, fn | shift); _ = k.flags(63, shift, after: 0.1)
        #expect(k.flags(63, fn | shift, after: 0.1) == .start(structured: true))
    }
}
