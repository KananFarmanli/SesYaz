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
    /// Откуда брать записанный звук (запись при этом продолжается).
    struct Source {
        /// Что записано, начиная с указанного сэмпла.
        let samples: (Int) -> [Float]
        /// Громкость 20-мс кадров всей записи (для порога тишины).
        let frameEnergies: () -> [Float]
    }

    private let transcriber: any PieceTranscriber
    private let source: Source
    private let config: Config

    /// До какого сэмпла запись уже нарезана и отдана в распознавание.
    private var committed = 0
    /// Порог тишины по всей записи на момент последнего разбора.
    private var lastThreshold: Float
    private var poller: Task<Void, Never>?
    /// Куски распознаются строго по очереди: каждый ждёт предыдущий.
    private var tasks: [Task<Void, Never>] = []
    private var transcript = TranscriptAccumulator()
    private var failure: Error?
    /// Сколько кусков отдано в распознавание.
    private(set) var piecesSent = 0
    /// Что получилось по кускам — для сохранённых записей и отладки.
    private(set) var report: [String] = []

    /// Монолог без нормальных пауз дольше этого режем по самой длинной паузе, что есть.
    private static let maxLiveChunkSeconds = 20.0

    init(transcriber: any PieceTranscriber, config: Config, source: Source) {
        self.transcriber = transcriber
        self.source = source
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
    func scan() {
        let tail = source.samples(committed)
        // Пока записано меньше, чем на кусок с паузой, резать нечего.
        guard PCM.seconds(tail.count) >= config.minSegmentSeconds + 0.5 else { return }

        let threshold = Segmenter.silenceThreshold(energies: source.frameEnergies(),
                                                   silenceFloor: config.silenceRMSThreshold)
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
        } else if PCM.seconds(tail.count) > Self.maxLiveChunkSeconds,
                  let cut = Segmenter.longestPauseCut(tail, threshold: threshold,
                                                      minHeadSeconds: config.minSegmentSeconds) {
            // Долго говорят без пауз: режем по самой длинной из коротких пауз, чтобы не копилось.
            let head = Array(tail[..<cut])
            if Segmenter.hasSpeech(head, threshold: threshold) { enqueue(head) }
            committed += cut
        }
    }

    private func enqueue(_ piece: [Float]) {
        piecesSent += 1
        let number = piecesSent
        let previous = tasks.last
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.failure == nil else { return }
            do {
                let result = try await self.transcriber.transcribePiece(piece, context: self.transcript.context)
                let line = "Кусок \(number) (\(String(format: "%.1f", PCM.seconds(piece.count))) с, \(result.language)): \(result.text)"
                Log.write(line)
                self.report.append(line)
                self.transcript.add(result.text)
            } catch {
                if !Task.isCancelled { self.failure = error }
            }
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
                // Короткие хвосты с речью («Что думаешь?») при этом остаются.
                pieces = pieces.filter { Segmenter.hasSpeech($0, threshold: threshold) }
                // Пауз не было вовсе, а речь тихая — отдаём всё как есть, лучше так, чем ничего.
                if pieces.isEmpty && piecesSent == 0 { pieces = [tail] }
                pieces.forEach(enqueue)
            } else if piecesSent == 0 || Segmenter.hasSpeech(tail, threshold: lastThreshold) {
                enqueue(tail)
            }
        }

        for task in tasks { await task.value }
        if let failure { throw failure }
        return transcript.text
    }

    /// Запись отменили (шорткат, слишком короткое нажатие, тишина, отмена обработки).
    func cancel() {
        poller?.cancel()
        poller = nil
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
    }
}
