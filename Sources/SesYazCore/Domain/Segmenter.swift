import Foundation

/// Режет запись на куски по паузам, чтобы у каждого куска язык определялся отдельно.
/// Пример: «Bu tətbiqi aç… (пауза) …и потом open the settings» → три куска, три языка.
/// Те же паузы позволяют распознавать речь, пока клавиша ещё зажата (см. LiveTranscription).
enum Segmenter {
    /// Длина кадра для поиска пауз: 20 мс.
    static let frameLength = 320
    static let framesPerSecond = PCM.sampleRate / frameLength

    struct Analysis {
        /// Границы кусков в сэмплах: [start, end).
        let bounds: [(start: Int, end: Int)]
        /// Порог тишины (громкость 20-мс кадра), посчитанный по этой записи.
        let threshold: Float
    }

    /// Громкость каждого 20-мс кадра (неполный последний кадр не считается).
    static func frameEnergies(_ samples: [Float]) -> [Float] {
        let frameCount = samples.count / frameLength
        var energy = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            var sum: Float = 0
            let base = i * frameLength
            for j in 0..<frameLength {
                let s = samples[base + j]
                sum += s * s
            }
            energy[i] = (sum / Float(frameLength)).squareRoot()
        }
        return energy
    }

    /// Порог тишины: выше шума комнаты (10-й перцентиль) и не ниже настройки.
    /// Считать его надо по всей записи: по нескольким секундам почти сплошной речи
    /// «шум» получается завышенным, и паузами начинают считаться тихие места внутри фраз.
    static func silenceThreshold(_ samples: [Float], silenceFloor: Float) -> Float {
        silenceThreshold(energies: frameEnergies(samples), silenceFloor: silenceFloor)
    }

    /// То же по уже посчитанной громкости кадров (её копит AudioRecorder во время записи).
    static func silenceThreshold(energies: [Float], silenceFloor: Float) -> Float {
        guard energies.count > 10 else { return silenceFloor }
        let sorted = energies.sorted()
        let noise = sorted[max(0, sorted.count / 10)]
        let peak = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        return max(silenceFloor, noise * 2.5, peak * 0.08)
    }

    /// Ищет паузы и возвращает границы кусков. nil — запись слишком короткая, чтобы её резать.
    /// - threshold: порог тишины, посчитанный заранее (по всей записи); nil — посчитать по этим сэмплам.
    /// - live: запись ещё идёт. Тогда долгая пауза в самом конце (человек договорил, но держит клавишу)
    ///   тоже закрывает кусок, а короткий последний кусок не приклеивается к предыдущему:
    ///   последний кусок всё равно ещё не готов и распознаваться не будет.
    static func analyze(_ samples: [Float],
                        minPauseMs: Int,
                        minSegmentSeconds: Double,
                        silenceFloor: Float,
                        threshold knownThreshold: Float? = nil,
                        live: Bool = false) -> Analysis? {
        let energy = frameEnergies(samples)
        let frameCount = energy.count
        guard frameCount > 10 else { return nil }
        let threshold = knownThreshold ?? silenceThreshold(energies: energy, silenceFloor: silenceFloor)

        // Ищем паузы нужной длины и режем посередине каждой.
        let minPauseFrames = max(5, minPauseMs / 20)
        var cuts: [Int] = []
        var runStart: Int? = nil
        for i in 0..<frameCount {
            if energy[i] < threshold {
                if runStart == nil { runStart = i }
            } else if let start = runStart {
                if i - start >= minPauseFrames && start > 0 {
                    cuts.append(((start + i) / 2) * frameLength)
                }
                runStart = nil
            }
        }
        // Запись кончается долгой паузой: фраза договорена, её можно отдавать в Whisper.
        let trailingPauseFrames = max(minPauseFrames, 35) // от 0.7 с
        if live, let start = runStart, start > 0, frameCount - start >= trailingPauseFrames {
            cuts.append((start + minPauseFrames / 2) * frameLength)
        }

        // Границы кусков.
        var bounds: [(start: Int, end: Int)] = []
        var prev = 0
        for c in cuts where c > prev {
            bounds.append((prev, c))
            prev = c
        }
        bounds.append((prev, samples.count))

        // Склеиваем слишком короткие куски с соседями.
        let minLen = PCM.sampleCount(seconds: minSegmentSeconds)
        var merged: [(start: Int, end: Int)] = []
        for b in bounds {
            if let last = merged.last, last.end - last.start < minLen {
                merged[merged.count - 1] = (last.start, b.end)
            } else {
                merged.append(b)
            }
        }
        if !live, merged.count > 1, let last = merged.last, last.end - last.start < minLen {
            merged.removeLast()
            merged[merged.count - 1].end = last.end
        }
        return Analysis(bounds: merged, threshold: threshold)
    }

    /// Больше этого Whisper за один раз не берёт (у него окно 30 с).
    static let maxPieceSeconds = 28

    /// Превращает границы в куски для Whisper: длинные режет по 28 с,
    /// совсем тихие (между фразами) выбрасывает, если не попросили оставить.
    static func pieces(_ samples: [Float],
                       bounds: [(start: Int, end: Int)],
                       threshold: Float,
                       keepSilent: Bool) -> [[Float]] {
        let maxLen = maxPieceSeconds * PCM.sampleRate
        var result: [[Float]] = []
        for (a, b) in bounds {
            var start = a
            while start < b {
                let end = min(b, start + maxLen)
                let piece = samples[start..<end]
                if keepSilent || PCM.rms(piece) >= threshold * 0.8 {
                    result.append(Array(piece))
                }
                start = end
            }
        }
        return result
    }

    /// Вся запись целиком → куски.
    static func split(_ samples: [Float],
                      minPauseMs: Int,
                      minSegmentSeconds: Double,
                      silenceFloor: Float) -> [[Float]] {
        guard let analysis = analyze(samples, minPauseMs: minPauseMs,
                                     minSegmentSeconds: minSegmentSeconds, silenceFloor: silenceFloor)
        else { return [samples] }
        let result = pieces(samples, bounds: analysis.bounds, threshold: analysis.threshold,
                            keepSilent: analysis.bounds.count == 1)
        return result.isEmpty ? [samples] : result
    }

    /// Где резать длинный монолог без нормальных пауз: посередине самой длинной тишины
    /// (хотя бы 100 мс), но не ближе minHead к началу и 1 с к концу. nil — подходящей тишины нет.
    static func longestPauseCut(_ samples: [Float], threshold: Float, minHeadSeconds: Double) -> Int? {
        let energy = frameEnergies(samples)
        let first = Int(minHeadSeconds * Double(framesPerSecond))
        let last = energy.count - framesPerSecond
        guard first < last else { return nil }
        var best: (start: Int, length: Int)? = nil
        var runStart: Int? = nil
        for i in first..<last {
            if energy[i] < threshold {
                if runStart == nil { runStart = i }
            } else if let start = runStart {
                let length = i - start
                if length >= 5, length > (best?.length ?? 0) { best = (start, length) }
                runStart = nil
            }
        }
        guard let best else { return nil }
        return (best.start + best.length / 2) * frameLength
    }

    /// Есть ли в куске речь: хотя бы 100 мс кадров громче порога.
    /// Нужно, чтобы не отправлять в Whisper хвост из одной тишины: на тишине он «сочиняет».
    static func hasSpeech(_ samples: [Float], threshold: Float) -> Bool {
        frameEnergies(samples).lazy.filter { $0 >= threshold }.count >= 5
    }
}
