import Cocoa

/// Следит за клавишей записи (по умолчанию Fn) через CGEventTap.
/// Нужна галочка «Мониторинг ввода» (Input Monitoring) в настройках конфиденциальности.
///
/// Логика:
/// - нажали основную клавишу → onStart(structured)
/// - пока держите, нажали второй модификатор (Shift и т. п.) → режим «промпт»
/// - отпустили основную клавишу → onStop(structured)
/// - пока держали, нажали обычную клавишу (например, Fn+F5 или Fn+←) → onCancel, это был шорткат
final class HotkeyMonitor {
    var trigger: TriggerKey = .fn
    var modifier: StructureModifier = .shift

    var onStart: ((Bool) -> Void)?
    var onModeChange: ((Bool) -> Void)?
    var onStop: ((Bool) -> Void)?
    var onCancel: (() -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var triggerDown = false
    private var structured = false
    private var cancelled = false

    var isRunning: Bool { tap != nil }

    /// Возвращает false, если macOS не дала создать перехватчик (нет разрешения).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if let refcon {
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handle(type: type, event: event)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        tap = newTap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
        triggerDown = false
    }

    /// Зажата ли вторая клавиша. Если она того же семейства, что и основная
    /// (правый Command + Command), смотрим только на левую клавишу.
    private func modifierActive(_ flags: CGEventFlags) -> Bool {
        if modifier.flag == trigger.familyFlag {
            return flags.rawValue & modifier.leftDeviceMask != 0
        }
        return flags.contains(modifier.flag)
    }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }

        case .flagsChanged:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags

            if keyCode == trigger.keyCode {
                let down = trigger.isDown(flags)
                if down && !triggerDown {
                    triggerDown = true
                    cancelled = false
                    structured = modifierActive(flags)
                    onStart?(structured)
                } else if !down && triggerDown {
                    triggerDown = false
                    if !cancelled { onStop?(structured) }
                }
            } else if triggerDown && !cancelled && !structured && modifierActive(flags) {
                structured = true
                onModeChange?(true)
            }

        case .keyDown:
            // Обычная клавиша во время удержания — значит, это был шорткат, а не диктовка.
            if triggerDown && !cancelled {
                cancelled = true
                onCancel?()
            }

        default:
            break
        }
    }
}
