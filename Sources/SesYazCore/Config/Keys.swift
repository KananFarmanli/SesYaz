import CoreGraphics

/// Клавиша, которую держат для записи.
enum TriggerKey: String, Codable, CaseIterable, Sendable {
    case fn, rightOption, rightCommand, rightControl

    var title: String {
        switch self {
        case .fn: return "Fn (🌐)"
        case .rightOption: return "Правый Option"
        case .rightCommand: return "Правый Command"
        case .rightControl: return "Правый Control"
        }
    }

    /// Виртуальный код клавиши (Carbon kVK_*).
    var keyCode: Int64 {
        switch self {
        case .fn: return 63            // kVK_Function
        case .rightOption: return 61   // kVK_RightOption
        case .rightCommand: return 54  // kVK_RightCommand
        case .rightControl: return 62  // kVK_RightControl
        }
    }

    /// Общий флаг семейства клавиш (Option, Command, Control): стоит, пока зажата левая или правая.
    var familyMask: UInt64 {
        switch self {
        case .fn: return CGEventFlags.maskSecondaryFn.rawValue
        case .rightOption: return CGEventFlags.maskAlternate.rawValue
        case .rightCommand: return CGEventFlags.maskCommand.rawValue
        case .rightControl: return CGEventFlags.maskControl.rawValue
        }
    }

    /// Нажата ли именно эта клавиша (для правых клавиш смотрим «аппаратный» бит правой стороны).
    func isDown(_ flags: UInt64) -> Bool {
        switch self {
        case .fn: return flags & familyMask != 0
        case .rightOption: return flags & 0x40 != 0    // NX_DEVICERALTKEYMASK
        case .rightCommand: return flags & 0x10 != 0   // NX_DEVICERCMDKEYMASK
        case .rightControl: return flags & 0x2000 != 0 // NX_DEVICERCTLKEYMASK
        }
    }

    /// Зажата ли хоть одна клавиша этого семейства. Если нет — основная клавиша точно отпущена.
    func familyHeld(_ flags: UInt64) -> Bool {
        flags & familyMask != 0
    }
}

/// Вторая клавиша: если она зажата вместе с основной, текст превращается в промпт.
enum StructureModifier: String, Codable, CaseIterable, Sendable {
    case shift, control, option, command

    var title: String {
        switch self {
        case .shift: return "Shift"
        case .control: return "Control"
        case .option: return "Option"
        case .command: return "Command"
        }
    }

    var mask: UInt64 {
        switch self {
        case .shift: return CGEventFlags.maskShift.rawValue
        case .control: return CGEventFlags.maskControl.rawValue
        case .option: return CGEventFlags.maskAlternate.rawValue
        case .command: return CGEventFlags.maskCommand.rawValue
        }
    }

    /// Бит левой клавиши этого семейства — нужен, если основная клавиша того же семейства
    /// (например, правый Command + Command).
    var leftDeviceMask: UInt64 {
        switch self {
        case .shift: return 0x02    // NX_DEVICELSHIFTKEYMASK
        case .control: return 0x01  // NX_DEVICELCTLKEYMASK
        case .option: return 0x20   // NX_DEVICELALTKEYMASK
        case .command: return 0x08  // NX_DEVICELCMDKEYMASK
        }
    }
}
