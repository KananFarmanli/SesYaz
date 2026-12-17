import Foundation

/// Распознаёт речь, пока клавиша ещё зажата. Как только фраза закончилась паузой,
/// она сразу уходит в Whisper. Когда клавишу отпускают, остаётся распознать только
/// последнюю фразу: ждать секунду-две, а не столько, сколько говорили.
///
/// Куски берутся крупные (от minSegmentSeconds, по паузам от minPauseMs): на коротких
/// обрывках Whisper теряет контекст и ошибается, а работы по времени почти не экономится —
/// он в любом случае обрабатывает окно в 30 секунд.
@MainActor
final class LiveTranscription {
    private let whisper: WhisperService
    /// Что уже записано, начиная с указанного сэмпла (запись при этом продолжается).
    private let snapshot: (Int) -> [Float]
    private let config: Config

    /// До какого сэмпла запись уже нарезана и отдана в распознавание.
    private var committed = 0
    /// Порог тишины по всей записи на момент последнего разбора.
    private var lastThreshold: Float
    private var poller: Task<Void, Never>?
    /// Куски распознаются строго по очереди: каждый ждёт предыдущий.
    private var tasks: [Task<Void, Never>] = []
    private var parts: [String] = []
    private var context = ""
    private var failure: Error?
    private var total = 0
    private var done = 0
    /// Что получилось по кускам — для сохранённых записей и отладки.
    private(set) var report: [String] = []

    /// (готово, всего).
    var onProgress: ((Int, Int) -> Void)?

    /// Монолог без нормальных пауз дольше этого режем по самой длинной паузе, что есть.
    private static let maxLiveChunkSeconds = 20.0

    init(whisper: WhisperService, config: Config, snapshot: @escaping (Int) -> [Float]) {
        self.whisper = whisper
        self.snapshot = snapshot
        self.config = config
        self.lastThreshold = config.silenceRMSThreshold
    }

    func start() {
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                self.scan()
            }
        }
    }

    /// Смотрит, что записано после последнего разреза, и отдаёт законченные фразы.
    private func scan() {
        let all = snapshot(0)
        guard committed < all.count else { return }
        let tail = Array(all[committed...])
        let rate = Double(Segmenter.sampleRate)
        // Пока записано меньше, чем на кусок с паузой, резать нечего.
        guard Double(tail.count) >= (config.minSegmentSeconds + 0.5) * rate else { return }

        let threshold = Segmenter.silenceThreshold(all, silenceFloor: config.silenceRMSThreshold)
        lastThreshold = threshold
        guard let analysis = Segmenter.analyze(tail,
                                               minPauseMs: config.minPauseMs,
                                               minSegmentSeconds: config.minSegmentSeconds,
                                               silenceFloor: config.silenceRMSThreshold,
                                               threshold: threshold,
                                               live: true)
        else { return }

        if analysis.bounds.count >= 2 {
            // Последний кусок ещё может продолжиться — его не трогаем.
            let closed = Array(analysis.bounds.dropLast())
            Segmenter.pieces(tail, bounds: closed, threshold: threshold, keepSilent: false).forEach(enqueue)
            committed += closed[closed.count - 1].end
        } else if Double(tail.count) > Self.maxLiveChunkSeconds * rate,
                  let cut = Segmenter.longestPauseCut(tail, threshold: threshold,
                                                      minHeadSeconds: config.minSegmentSeconds) {
            // Долго говорят без пауз: режем по самой длинной из коротких пауз, чтобы не копилось.
            let head = Array(tail[..<cut])
            if Segmenter.hasSpeech(head, threshold: threshold) { enqueue(head) }
            committed += cut
        }
    }

    private func enqueue(_ piece: [Float]) {
        total += 1
        let number = total
        onProgress?(done, total)
        let previous = tasks.last
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.failure == nil else { return }
            do {
                let result = try await self.whisper.transcribePiece(piece, context: self.context)
                let line = "Кусок \(number) (\(String(format: "%.1f", Double(piece.count) / Double(Segmenter.sampleRate))) с, \(result.language)): \(result.text)"
                Log.write(line)
                self.report.append(line)
                if !result.text.isEmpty {
                    self.parts.append(result.text)
                    self.context = String((self.context + " " + result.text).suffix(220))
                }
            } catch {
                if !Task.isCancelled { self.failure = error }
            }
            self.done += 1
            self.onProgress?(self.done, self.total)
        }
        tasks.append(task)
    }

    /// Клавишу отпустили: дораспознаём остаток записи и собираем текст по порядку.
    func finish(samples: [Float]) async throws -> String {
        poller?.cancel()
        poller = nil

        if committed < samples.count {
            let tail = Array(samples[committed...])
            let threshold = Segmenter.silenceThreshold(samples, silenceFloor: config.silenceRMSThreshold)
            if let analysis = Segmenter.analyze(tail,
                                                minPauseMs: config.minPauseMs,
                                                minSegmentSeconds: config.minSegmentSeconds,
                                                silenceFloor: config.silenceRMSThreshold,
                                                threshold: threshold) {
                var pieces = Segmenter.pieces(tail, bounds: analysis.bounds, threshold: threshold, keepSilent: true)
                // Хвост после последней паузы бывает просто тишиной: на ней Whisper «сочиняет».
                pieces = pieces.filter { Segmenter.hasSpeech($0, threshold: threshold) }
                // Пауз не было вовсе, а речь тихая — отдаём всё как есть, лучше так, чем ничего.
                if pieces.isEmpty && total == 0 { pieces = [tail] }
                pieces.forEach(enqueue)
            } else if total == 0 || Segmenter.hasSpeech(tail, threshold: lastThreshold) {
                enqueue(tail)
            }
        }

        for task in tasks { await task.value }
        if let failure { throw failure }
        return WhisperService.clean(parts.joined(separator: " "))
    }

    /// Запись отменили (шорткат, слишком короткое нажатие, тишина).
    func cancel() {
        poller?.cancel()
        poller = nil
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
    }
}
