import AppKit
import ApplicationServices

/// Вставляет текст в активное окно: кладёт его в буфер обмена и нажимает ⌘V.
/// Нужна галочка «Универсальный доступ» (Accessibility).
enum Paster {
    static var canPostKeys: Bool { AXIsProcessTrusted() }

    /// Возвращает false, если нет доступа и текст остался только в буфере обмена.
    @discardableResult
    static func paste(_ text: String, restoreClipboard: Bool, pressEnter: Bool) -> Bool {
        let pb = NSPasteboard.general
        let saved = restoreClipboard ? snapshot(pb) : []

        pb.clearContents()
        pb.setString(text, forType: .string)
        // Подсказка менеджерам буфера обмена: не сохранять в историю.
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ourChange = pb.changeCount

        guard canPostKeys else { return false }

        postKey(9, flags: .maskCommand) // ⌘V: физическая клавиша V (подходит для русской, азербайджанской и английской раскладок)
        if pressEnter {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { postKey(36, flags: []) } // Return
        }
        if restoreClipboard {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                // Возвращаем старое содержимое, только если за это время буфер никто не менял.
                guard pb.changeCount == ourChange else { return }
                pb.clearContents()
                if !saved.isEmpty { pb.writeObjects(saved) }
            }
        }
        return true
    }

    private static func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
