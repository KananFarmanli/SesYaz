import Foundation

/// Решает, что значит очередное событие клавиатуры. Без CGEventTap — чтобы проверять тестами.
///
/// - нажали основную клавишу → start(structured)
/// - пока держите, нажали второй модификатор (Shift и т. п.) → режим «промпт»
/// - отпустили основную клавишу → stop(structured)
/// - пока держали, нажали обычную клавишу (например, Fn+F5 или Fn+←) → cancel, это был шорткат
///
/// Флаги — это `CGEventFlags.rawValue`.
struct HotkeyStateMachine {
    enum Action: Equatable {
        case start(structured: Bool)
        case modeChange(structured: Bool)
        case stop(structured: Bool)
        case cancel
    }

    var trigger: TriggerKey = .fn {
        didSet { if trigger != oldValue { reset() } }
    }
    var modifier: StructureModifier = .shift

    /// Основная клавиша сейчас зажата (по нашим сведениям).
    private(set) var isHeld = false
    private var structured = false
    private var cancelled = false

    /// Событие «изменились модификаторы».
    mutating func flagsChanged(keyCode: Int64, flags: UInt64) -> Action? {
        if keyCode == trigger.keyCode {
            let down = trigger.isDown(flags)
            if down && !isHeld {
                isHeld = true
                cancelled = false
                structured = modifierActive(flags)
                return .start(structured: structured)
            }
            if !down && isHeld { return release() }
            return nil
        }
        // Пришло событие другой клавиши, а клавиши записи в флагах нет совсем —
        // значит, её отпускание мы пропустили.
        if isHeld && !trigger.familyHeld(flags) { return release() }
        if isHeld && !cancelled && !structured && modifierActive(flags) {
            structured = true
            return .modeChange(structured: true)
        }
        return nil
    }

    /// Нажата обычная клавиша.
    mutating func keyDown(flags: UInt64) -> Action? {
        guard isHeld else { return nil }
        // Отпускание пропущено, а человек уже печатает дальше: запись не нужна.
        if !trigger.familyHeld(flags) { isHeld = false }
        guard !cancelled else { return nil }
        cancelled = true
        return .cancel
    }

    /// Сверка с настоящим состоянием клавиатуры: события могли потеряться
    /// (экран заблокировали, перехватчик отключался из-за задержки).
    mutating func resync(flags: UInt64) -> Action? {
        guard isHeld, !trigger.familyHeld(flags) else { return nil }
        return release()
    }

    mutating func reset() {
        isHeld = false
        structured = false
        cancelled = false
    }

    private mutating func release() -> Action? {
        isHeld = false
        return cancelled ? nil : .stop(structured: structured)
    }

    /// Зажата ли вторая клавиша. Если она того же семейства, что и основная
    /// (правый Command + Command), смотрим только на левую клавишу.
    private func modifierActive(_ flags: UInt64) -> Bool {
        if modifier.mask == trigger.familyMask {
            return flags & modifier.leftDeviceMask != 0
        }
        return flags & modifier.mask != 0
    }
}
