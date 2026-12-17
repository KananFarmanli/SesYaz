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
            Task { @MainActor in self?.relayout(force: true) }
        }
        relayout(force: true)
    }

    // MARK: - Состояния

    func showRecording(structured: Bool) {
        if case .recording = model.phase {
            model.phase = .recording(structured: structured) // поменялся только режим
            return
        }
        model.level = 0
        noiseFloorDb = -58
        model.phase = .recording(structured: structured)
        startMeter()
        present(moveToMouseScreen: true)
    }

    func showProcessing(prompt: Bool) {
        stopMeter()
        model.phase = .processing(prompt: prompt)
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
        let k: CGFloat = target > model.level ? 0.6 : 0.18
        model.level += (target - model.level) * k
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

        let host = NSHostingView(rootView: OverlayView(model: model))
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

@MainActor
final class OverlayModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording(structured: Bool)
        case processing(prompt: Bool)
        case done
        case warning(String)
    }

    enum Anchor { case bottom, center, top }

    @Published var phase: Phase = .idle
    /// Громкость голоса 0…1, уже сглаженная.
    @Published var level: CGFloat = 0
    /// К какому краю панели прижата капсула: растёт от него.
    @Published var anchor: Anchor = .bottom
}

// MARK: - Вид

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        capsule
            .animation(.spring(response: 0.34, dampingFraction: 0.78), value: model.phase)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .environment(\.colorScheme, .dark)
    }

    private var alignment: Alignment {
        switch model.anchor {
        case .bottom: return .bottom
        case .center: return .center
        case .top: return .top
        }
    }

    private var isIdle: Bool { model.phase == .idle }

    private var capsule: some View {
        content
            .frame(width: width, height: isIdle ? 10 : 34)
            .background(
                Capsule().fill(Color.black.opacity(isIdle ? 0.55 : 0.88))
            )
            .overlay(
                Capsule().strokeBorder(Color.white.opacity(isIdle ? 0.28 : 0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(isIdle ? 0.15 : 0.35), radius: isIdle ? 3 : 10, y: 2)
    }

    /// Ширина капсулы в каждом состоянии (у предупреждения — по тексту).
    private var width: CGFloat? {
        switch model.phase {
        case .idle: return 44
        case .recording(let structured): return structured ? 150 : 126
        case .processing(let prompt): return prompt ? 96 : 74
        case .done: return 52
        case .warning: return nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            HStack(spacing: 4) {
                ForEach(0..<5, id: \.self) { _ in
                    Circle().fill(Color.white.opacity(0.35)).frame(width: 2.5, height: 2.5)
                }
            }
            .transition(.opacity)
        case .recording(let structured):
            HStack(spacing: 8) {
                if structured {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.75, green: 0.6, blue: 1.0))
                }
                Equalizer(level: model.level)
            }
            .transition(.opacity)
        case .processing(let prompt):
            HStack(spacing: 8) {
                if prompt {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.75, green: 0.6, blue: 1.0))
                }
                LoadingDots()
            }
            .transition(.opacity)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.green)
                .transition(.opacity)
        case .warning(let text):
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                Text(text).lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .fixedSize()
            .transition(.opacity)
        }
    }
}

/// Эквалайзер: полоски пляшут, пока вы говорите, и почти замирают в тишине.
private struct Equalizer: View {
    let level: CGFloat
    private static let bars = 13

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<Self.bars, id: \.self) { i in
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 3, height: height(bar: i, time: t))
                }
            }
        }
        .frame(height: 24)
    }

    private func height(bar i: Int, time t: Double) -> CGFloat {
        let middle = Double(Self.bars - 1) / 2
        // Посередине выше, к краям ниже.
        let envelope = 1 - abs(Double(i) - middle) / (middle + 2)
        // У каждой полоски свой темп — так похоже на настоящий эквалайзер.
        let wave = 0.5 + 0.5 * sin(t * (7 + Double(i % 5) * 1.7) + Double(i) * 1.9)
        let live = Double(level) * envelope * (0.35 + 0.65 * wave)
        return 3 + CGFloat(live) * 21
    }
}

/// Три точки по очереди подпрыгивают — «распознаю».
private struct LoadingDots: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = (t * 1.6 - Double(i) * 0.18).truncatingRemainder(dividingBy: 1)
                    let bump = max(0, sin((phase < 0 ? phase + 1 : phase) * 2 * .pi))
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .opacity(0.35 + 0.65 * bump)
                        .offset(y: -3 * bump)
                }
            }
        }
    }
}
