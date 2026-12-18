import SwiftUI

@MainActor
final class OverlayModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording(structured: Bool)
        case processing(prompt: Bool, note: String?)
        case done
        case warning(String)
    }

    enum Anchor { case bottom, center, top }

    @Published var phase: Phase = .idle
    /// К какому краю панели прижата капсула: растёт от него.
    @Published var anchor: Anchor = .bottom

    /// Включённые языки — кнопки переключателя.
    @Published var languages: [SpeechLanguage] = []
    /// Выбранный язык (уже «по сути»: «авто» с одним языком — этот язык).
    @Published var language: DictationLanguage = .auto
    /// Показать кнопки языков (мышь над капсулой или язык только что переключили).
    @Published var showsLanguages = false
    var onSelectLanguage: ((DictationLanguage) -> Void)?

    /// Кнопки: включённые языки и «авто», если языков больше одного.
    var choices: [DictationLanguage] {
        languages.map { .only($0) } + (languages.count > 1 ? [.auto] : [])
    }
}

/// Размеры переключателя языков: по ним панель знает, где кнопки, ещё до анимации.
enum LanguagePickerMetrics {
    static let chipHeight: CGFloat = 22
    static let spacing: CGFloat = 3
    static let padding: CGFloat = 4
    /// Отступ капсулы от края панели (.padding(.vertical) в OverlayView).
    static let edgeInset: CGFloat = 8

    static func chipWidth(_ choice: DictationLanguage) -> CGFloat {
        choice == .auto ? 46 : 32
    }

    static func size(_ choices: [DictationLanguage]) -> CGSize {
        let chips = choices.map(chipWidth).reduce(0, +)
        let gaps = CGFloat(max(choices.count - 1, 0)) * spacing
        return CGSize(width: chips + gaps + padding * 2, height: chipHeight + padding * 2)
    }
}

/// Громкость голоса 0…1, уже сглаженная. Нарочно не @Published: эквалайзер и так
/// перерисовывается 30 раз в секунду и читает её сам, а публикация заставляла бы
/// пересчитывать всю капсулу (с тенью) на каждое изменение.
@MainActor
final class LevelMeter {
    var level: CGFloat = 0
}

// MARK: - Вид

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    let meter: LevelMeter

    var body: some View {
        capsule
            .animation(.spring(response: 0.34, dampingFraction: 0.78), value: model.phase)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: model.showsLanguages)
            .animation(.easeOut(duration: 0.15), value: model.language)
            .padding(.vertical, LanguagePickerMetrics.edgeInset)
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
    private var showsPicker: Bool { isIdle && model.showsLanguages && !model.choices.isEmpty }
    /// Подпись языка в капсуле: при «авто» с несколькими языками во время записи её нет.
    private var languageTag: String? {
        model.languages.isEmpty ? nil : model.language.label
    }

    private var height: CGFloat {
        if showsPicker { return LanguagePickerMetrics.size(model.choices).height }
        return isIdle ? 16 : 34
    }

    private var capsule: some View {
        content
            .frame(width: width, height: height)
            .background(
                Capsule().fill(Color.black.opacity(isIdle ? 0.55 : 0.88))
            )
            .overlay(
                Capsule().strokeBorder(Color.white.opacity(isIdle ? 0.28 : 0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(isIdle ? 0.15 : 0.35), radius: isIdle ? 3 : 10, y: 2)
    }

    /// Ширина капсулы в каждом состоянии (у текста — по тексту).
    private var width: CGFloat? {
        switch model.phase {
        case .idle: return showsPicker ? LanguagePickerMetrics.size(model.choices).width : (languageTag == nil ? 44 : nil)
        case .recording(let structured): return (structured ? 150 : 126) + (recordingTag == nil ? 0 : 30)
        case .processing(let prompt, let note): return note != nil ? nil : (prompt ? 96 : 74)
        case .done: return 52
        case .warning: return nil
        }
    }

    private static let promptTint = Color(red: 0.75, green: 0.6, blue: 1.0)

    /// Во время записи язык показываем, только если он выбран (при «авто» его ещё никто не знает).
    private var recordingTag: String? {
        if case .only = model.language, let tag = languageTag { return tag }
        return nil
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            if showsPicker {
                LanguagePicker(model: model)
                    .transition(.opacity)
            } else if let tag = languageTag {
                Text(tag)
                    .font(.system(size: 9.5, weight: .bold))
                    .kerning(0.4)
                    .foregroundColor(.white.opacity(0.75))
                    .padding(.horizontal, 9)
                    .fixedSize()
                    .transition(.opacity)
            } else {
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { _ in
                        Circle().fill(Color.white.opacity(0.35)).frame(width: 2.5, height: 2.5)
                    }
                }
                .transition(.opacity)
            }
        case .recording(let structured):
            HStack(spacing: 8) {
                if let tag = recordingTag {
                    Text(tag)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                }
                if structured {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Self.promptTint)
                }
                Equalizer(meter: meter)
            }
            .transition(.opacity)
        case .processing(let prompt, let note):
            HStack(spacing: 8) {
                if prompt {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Self.promptTint)
                }
                LoadingDots()
                if let note {
                    Text(note).lineLimit(1)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .padding(.horizontal, note != nil ? 14 : 0)
            .fixedSize()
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

/// Кнопки языков: AZ · RU · EN · АВТО. Нажатие не забирает фокус у вашего окна.
private struct LanguagePicker: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        HStack(spacing: LanguagePickerMetrics.spacing) {
            ForEach(model.choices, id: \.self) { choice in
                let selected = choice == model.language
                Text(choice.label)
                    .font(.system(size: 11, weight: .bold))
                    .kerning(0.3)
                    .foregroundColor(selected ? .black : .white.opacity(0.75))
                    .frame(width: LanguagePickerMetrics.chipWidth(choice), height: LanguagePickerMetrics.chipHeight)
                    .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.001)))
                    .contentShape(Capsule())
                    .onTapGesture { model.onSelectLanguage?(choice) }
            }
        }
        .padding(LanguagePickerMetrics.padding)
    }
}

/// 30 кадров в секунду: глазу хватает, а на экранах 120 Гц это вчетверо меньше работы.
private let animationSchedule = AnimationTimelineSchedule(minimumInterval: 1.0 / 30)

/// Эквалайзер: полоски пляшут, пока вы говорите, и почти замирают в тишине.
private struct Equalizer: View {
    let meter: LevelMeter
    private static let bars = 13

    var body: some View {
        TimelineView(animationSchedule) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let level = meter.level
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<Self.bars, id: \.self) { i in
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 3, height: Self.height(bar: i, time: t, level: level))
                }
            }
        }
        .frame(height: 24)
    }

    private static func height(bar i: Int, time t: Double, level: CGFloat) -> CGFloat {
        let middle = Double(bars - 1) / 2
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
        TimelineView(animationSchedule) { timeline in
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
