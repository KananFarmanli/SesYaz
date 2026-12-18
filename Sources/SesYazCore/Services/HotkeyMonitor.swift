import Cocoa

/// Следит за клавишей записи (по умолчанию Fn) через CGEventTap.
/// Нужна галочка «Мониторинг ввода» (Input Monitoring) в настройках конфиденциальности.
/// Что значит каждое событие, решает HotkeyStateMachine; здесь — только подключение к системе.
@MainActor
final class HotkeyMonitor {
    var trigger: TriggerKey {
        get { machine.trigger }
        set { machine.trigger = newValue }
    }
    var modifier: StructureModifier {
        get { machine.modifier }
        set { machine.modifier = newValue }
    }
    var onAction: ((HotkeyStateMachine.Action) -> Void)?

    private var machine = HotkeyStateMachine()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watchdog: Task<Void, Never>?

    /// Возвращает false, если macOS не дала создать перехватчик (нет разрешения).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)

        // Перехватчик висит на главном цикле событий, поэтому колбэк приходит в главном потоке.
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if let refcon {
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags.rawValue
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                MainActor.assumeIsolated {
                    monitor.handle(type: type, keyCode: keyCode, flags: flags)
                }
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

    /// Забыть, что клавиша зажата (экран заблокировали, Mac уснул).
    func reset() {
        machine.reset()
        updateWatchdog()
    }

    private func handle(type: CGEventType, keyCode: Int64, flags: UInt64) {
        let action: HotkeyStateMachine.Action?
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Пока перехватчик был выключен, отпускание клавиши могло пройти мимо.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            action = machine.resync(flags: Self.currentFlags())
        case .flagsChanged:
            action = machine.flagsChanged(keyCode: keyCode, flags: flags, now: ProcessInfo.processInfo.systemUptime)
        case .keyDown:
            action = machine.keyDown(flags: flags)
        default:
            action = nil
        }
        updateWatchdog()
        if let action { onAction?(action) }
    }

    /// Пока клавиша зажата, раз в 0.3 с сверяемся с клавиатурой: если отпускание потерялось,
    /// запись всё равно остановится, а не будет идти до следующего нажатия.
    private func updateWatchdog() {
        if !machine.isHeld {
            watchdog?.cancel()
            watchdog = nil
            return
        }
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            var releasedChecks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self, !Task.isCancelled else { return }
                // Два раза подряд «не зажата» — чтобы не ошибиться на дребезге.
                let held = self.trigger.familyHeld(Self.currentFlags())
                releasedChecks = held ? 0 : releasedChecks + 1
                guard releasedChecks >= 2 else { continue }
                self.watchdog = nil
                if let action = self.machine.resync(flags: Self.currentFlags()) {
                    Log.write("Отпускание клавиши потерялось — останавливаю запись по состоянию клавиатуры")
                    self.onAction?(action)
                }
                return
            }
        }
    }

    private static func currentFlags() -> UInt64 {
        CGEventSource.flagsState(.hidSystemState).rawValue
    }
}
