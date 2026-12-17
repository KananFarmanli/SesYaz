import Testing
@testable import SesYazCore

@Suite struct HotkeyStateMachineTests {
    let fn = TriggerKey.fn.familyMask
    let shift = StructureModifier.shift.mask

    @Test func plainDictation() {
        var m = HotkeyStateMachine()
        #expect(m.flagsChanged(keyCode: 63, flags: fn) == .start(structured: false))
        #expect(m.isHeld)
        #expect(m.flagsChanged(keyCode: 63, flags: 0) == .stop(structured: false))
        #expect(!m.isHeld)
    }

    @Test func shiftWhileHeldSwitchesToPrompt() {
        var m = HotkeyStateMachine()
        _ = m.flagsChanged(keyCode: 63, flags: fn)
        #expect(m.flagsChanged(keyCode: 56, flags: fn | shift) == .modeChange(structured: true))
        #expect(m.flagsChanged(keyCode: 56, flags: fn) == nil) // отпустили Shift — режим остаётся
        #expect(m.flagsChanged(keyCode: 63, flags: 0) == .stop(structured: true))
    }

    @Test func shiftBeforeTriggerStartsInPromptMode() {
        var m = HotkeyStateMachine()
        #expect(m.flagsChanged(keyCode: 63, flags: fn | shift) == .start(structured: true))
    }

    @Test func keyDownWhileHeldIsAShortcut() {
        var m = HotkeyStateMachine()
        _ = m.flagsChanged(keyCode: 63, flags: fn)
        #expect(m.keyDown(flags: fn) == .cancel)
        #expect(m.keyDown(flags: fn) == nil)
        #expect(m.flagsChanged(keyCode: 63, flags: 0) == nil) // шорткат, не диктовка
        #expect(m.flagsChanged(keyCode: 63, flags: fn) == .start(structured: false))
    }

    @Test func missedReleaseIsNoticedOnNextModifierEvent() {
        var m = HotkeyStateMachine()
        _ = m.flagsChanged(keyCode: 63, flags: fn)
        // Отпускание Fn потерялось; потом нажали Shift — Fn в флагах уже нет.
        #expect(m.flagsChanged(keyCode: 56, flags: shift) == .stop(structured: false))
        #expect(!m.isHeld)
    }

    @Test func missedReleaseThenTypingCancels() {
        var m = HotkeyStateMachine()
        _ = m.flagsChanged(keyCode: 63, flags: fn)
        #expect(m.keyDown(flags: 0) == .cancel)
        #expect(!m.isHeld)
        #expect(m.flagsChanged(keyCode: 63, flags: fn) == .start(structured: false))
    }

    @Test func resyncStopsOnlyWhenKeyIsReallyUp() {
        var m = HotkeyStateMachine()
        _ = m.flagsChanged(keyCode: 63, flags: fn)
        #expect(m.resync(flags: fn) == nil)
        #expect(m.resync(flags: 0) == .stop(structured: false))
        #expect(m.resync(flags: 0) == nil)
    }

    @Test func rightOptionIgnoresLeftOption() {
        var m = HotkeyStateMachine()
        m.trigger = .rightOption
        let rightDown = TriggerKey.rightOption.familyMask | 0x40
        #expect(m.flagsChanged(keyCode: 61, flags: rightDown) == .start(structured: false))
        #expect(m.flagsChanged(keyCode: 58, flags: rightDown | 0x20) == nil) // левый Option нажали
        #expect(m.flagsChanged(keyCode: 58, flags: rightDown) == nil)        // и отпустили
        #expect(m.flagsChanged(keyCode: 61, flags: 0) == .stop(structured: false))
    }

    @Test func rightCommandWithLeftCommandAsSecondKey() {
        var m = HotkeyStateMachine()
        m.trigger = .rightCommand
        m.modifier = .command
        let rightDown = TriggerKey.rightCommand.familyMask | 0x10
        #expect(m.flagsChanged(keyCode: 54, flags: rightDown) == .start(structured: false))
        #expect(m.flagsChanged(keyCode: 55, flags: rightDown | 0x08) == .modeChange(structured: true))
    }

    @Test func changingTriggerForgetsHeldState() {
        var m = HotkeyStateMachine()
        _ = m.flagsChanged(keyCode: 63, flags: fn)
        m.trigger = .rightOption
        #expect(!m.isHeld)
    }
}
