import AppKit
import SwiftUI

/// Панель внизу экрана, как в Wispr Flow.
/// - ждёт: маленькая тёмная капсула, видна всегда;
/// - запись: раскрывается, эквалайзер двигается в такт голосу;
/// - после отпускания: точки загрузки, пока текст не вставится;
/// - готово: на миг галочка, и снова маленькая капсула.
/// Поверх всех окон и на всех рабочих столах, но не забирает фокус и пропускает клики:
/// текст вставляется туда же, где стоял курсор.
@MainActor
final class OverlayController {
    var position: OverlayPosition = .bottom {
        didSet { if position != oldValue { relayout(force: true) } }
    }
    var alwaysVisible = true {
        didSet { if alwaysVisible != oldValue { relayout(force: false) } }
    }
    /// Откуда брать громкость микрофона (RMS).
    var levelProvider: (() -> Float)?

    private let model = OverlayModel()
    private let meter = LevelMeter()
    private var panel: NSPanel?
    private var meterTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    /// Уровень шума в комнате (дБ): полоски показывают голос относительно него.
    private var noiseFloorDb: Double = -58

    private static let panelSize = NSSize(width: 520, height: 84)

    /// Показать панель при запуске приложения.
    func start() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout(force: true) }
        }
        relayout(force: true)
    }

    // MARK: - Состояния

    func showRecording(structured: Bool) {
        if case .recording = model.phase {
            model.phase = .recording(structured: structured) // поменялся только режим
            return
        }
        meter.level = 0
        noiseFloorDb = -58
        model.phase = .recording(structured: structured)
        startMeter()
        present(moveToMouseScreen: true)
    }

    /// note — пояснение, если ждать придётся дольше обычного («Загружаю модель…»).
    func showProcessing(prompt: Bool, note: String? = nil) {
        stopMeter()
        model.phase = .processing(prompt: prompt, note: note)
        present(moveToMouseScreen: false)
    }

    func flashDone() {
        stopMeter()
        model.phase = .done
        present(moveToMouseScreen: false)
        backToIdle(after: 0.8)
    }

    func flashWarning(_ text: String) {
        stopMeter()
        model.phase = .warning(text)
        present(moveToMouseScreen: false)
        backToIdle(after: 3.0)
    }

    /// Короткое сообщение поверх текущего состояния (например, «ещё обрабатываю»),
    /// потом панель возвращается к тому, что показывала.
    func flashNotice(_ text: String) {
        let previous = model.phase
        model.phase = .warning(text)
        present(moveToMouseScreen: false)
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled, self.model.phase == .warning(text) else { return }
            self.model.phase = previous
            if previous == .idle { self.settleIdle() }
        }
    }

    /// Запись отменили — сразу обратно в маленькую капсулу.
    func cancel() {
        stopMeter()
        model.phase = .idle
        settleIdle()
    }

    // MARK: - Окно

    private func backToIdle(after seconds: Double) {
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.model.phase = .idle
            self.settleIdle()
        }
    }

    /// В покое панель либо остаётся маленькой капсулой, либо (если так настроено) прячется.
    private func settleIdle() {
        if alwaysVisible && position != .off {
            present(moveToMouseScreen: false)
        } else {
            fadeOut()
        }
    }

    private func relayout(force: Bool) {
        guard position != .off else {
            fadeOut()
            return
        }
        if force, let panel { place(panel, onMouseScreen: false) }
        if case .idle = model.phase {
            settleIdle()
        }
    }

    private func present(moveToMouseScreen: Bool) {
        guard position != .off else { return }
        if case .idle = model.phase {} else { resetTask?.cancel() }
        hideTask?.cancel()
        let panel = self.panel ?? makePanel()
        if self.panel == nil {
            self.panel = panel
            place(panel, onMouseScreen: false)
        }
        if moveToMouseScreen { place(panel, onMouseScreen: true) }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }
    }

    private func fadeOut() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 0
        }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.panel?.orderOut(nil)
        }
    }

    /// Ставит панель по центру экрана по горизонтали: внизу (над Dock), посередине или вверху.
    /// Экран — основной, а при начале записи — тот, где сейчас мышь.
    private func place(_ panel: NSPanel, onMouseScreen: Bool) {
        let mouse = NSEvent.mouseLocation
        let screen = (onMouseScreen ? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } : nil)
            ?? NSScreen.screens.first
        guard let area = screen?.visibleFrame else { return }
        let size = Self.panelSize
        let x = area.midX - size.width / 2
        let y: CGFloat
        switch position {
        case .top: y = area.maxY - size.height - 6
        case .center: y = area.midY - size.height / 2
        case .bottom, .off: y = area.minY + 6
        }
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
        model.anchor = position == .top ? .top : (position == .center ? .center : .bottom)
    }

    private func startMeter() {
        stopMeter()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 33_000_000) // ~30 раз в секунду
            }
        }
    }

    private func stopMeter() {
        meterTask?.cancel()
        meterTask = nil
    }

    private func tick() {
        let rms = levelProvider?() ?? 0
        let db = Double(20 * log10(max(rms, 0.000_01)))
        // Шум комнаты: сразу опускаем до самого тихого, поднимаем медленно (~1 дБ/с),
        // чтобы речь не успевала «стать шумом».
        // Цифровую тишину (ниже −70 дБ, бывает в первые миллисекунды) не считаем шумом.
        if db > -70 {
            noiseFloorDb = db < noiseFloorDb ? max(db, -62) : noiseFloorDb + 0.03
        }
        // Голос на 6–30 дБ громче шума → полоски от минимума до максимума.
        // Микрофоны бывают тихими (речь −45…−30 дБ), поэтому считаем от шума, а не от нуля.
        let target = CGFloat(min(1, max(0, (db - noiseFloorDb - 6) / 24)))
        // Быстро поднимается, плавно опускается — как стрелка на пульте.
        let k: CGFloat = target > meter.level ? 0.6 : 0.18
        meter.level += (target - meter.level) * k
    }

    private func makePanel() -> NSPanel {
        let panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // тень рисует сама капсула
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let host = NSHostingView(rootView: OverlayView(model: model, meter: meter))
        host.frame = NSRect(origin: .zero, size: Self.panelSize)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }
}

/// Панель, которая никогда не становится активной: фокус остаётся в вашем окне.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
