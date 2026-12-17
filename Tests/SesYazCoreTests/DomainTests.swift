import Foundation
import Testing
@testable import SesYazCore

@Suite struct TranscriptCleanerTests {
    @Test func removesTagsAndCollapsesSpaces() {
        #expect(TranscriptCleaner.clean("[BLANK_AUDIO] salam   dostum ") == "salam dostum")
    }

    @Test func dropsKnownHallucinations() {
        #expect(TranscriptCleaner.clean(" Продолжение следует... ") == "")
        #expect(TranscriptCleaner.clean("Субтитры сделал DimaTorzok") == "")
        #expect(TranscriptCleaner.clean("Thanks for watching!") == "")
    }

    @Test func keepsRealTextThatStartsLikeHallucination() {
        let text = "Спасибо за просмотр кода, теперь поправь функцию"
        #expect(TranscriptCleaner.clean(text) == text)
    }
}

@Suite struct TranscriptAccumulatorTests {
    @Test func joinsPartsAndKeepsShortContext() {
        var acc = TranscriptAccumulator()
        acc.add("Привет")
        acc.add("")
        acc.add(String(repeating: "a", count: 300))
        #expect(acc.parts.count == 2)
        #expect(acc.context.count == TranscriptAccumulator.contextLength)
        #expect(acc.text.hasPrefix("Привет a"))
    }
}

@Suite struct SegmenterTests {
    @Test func splitsOnLongPause() {
        let audio = tone(4) + silence(1) + tone(4)
        let chunks = Segmenter.split(audio, minPauseMs: 500, minSegmentSeconds: 3, silenceFloor: 0.003)
        #expect(chunks.count == 2)
    }

    @Test func shortPauseDoesNotSplit() {
        let audio = tone(4) + silence(0.2) + tone(4)
        let chunks = Segmenter.split(audio, minPauseMs: 500, minSegmentSeconds: 3, silenceFloor: 0.003)
        #expect(chunks.count == 1)
    }

    @Test func shortPiecesAreMergedWithNeighbours() {
        let audio = tone(1) + silence(0.8) + tone(4)
        let chunks = Segmenter.split(audio, minPauseMs: 500, minSegmentSeconds: 3, silenceFloor: 0.003)
        #expect(chunks.count == 1)
    }

    @Test func pauseAtTheEndClosesPieceWhileRecording() {
        let audio = tone(4) + silence(0.9)
        let analysis = Segmenter.analyze(audio, minPauseMs: 500, minSegmentSeconds: 3,
                                         silenceFloor: 0.003, live: true)
        #expect(analysis?.bounds.count == 2)
    }

    @Test func longPiecesAreCappedForWhisper() {
        let audio = tone(40)
        let pieces = Segmenter.pieces(audio, bounds: [(0, audio.count)], threshold: 0.01, keepSilent: true)
        #expect(pieces.count == 2)
        #expect(pieces[0].count == Segmenter.maxPieceSeconds * PCM.sampleRate)
    }

    @Test func silenceHasNoSpeech() {
        #expect(!Segmenter.hasSpeech(silence(2), threshold: 0.01))
        #expect(Segmenter.hasSpeech(tone(0.5), threshold: 0.01))
    }

    /// Порог во время записи считается по громкости кадров, которую копит AudioRecorder, —
    /// он должен совпадать с порогом по самим сэмплам.
    @Test func thresholdFromEnergiesMatchesThresholdFromSamples() {
        let audio = tone(3, amplitude: 0.2) + silence(1) + tone(2, amplitude: 0.05)
        let fromSamples = Segmenter.silenceThreshold(audio, silenceFloor: 0.003)
        let fromEnergies = Segmenter.silenceThreshold(energies: Segmenter.frameEnergies(audio), silenceFloor: 0.003)
        #expect(fromSamples == fromEnergies)
    }
}

@Suite struct PCMTests {
    @Test func wavHeaderAndClipping() {
        let wav = PCM.wavData([0, 2, -2, .nan])
        #expect(wav.count == 44 + 8)
        #expect(Array(wav.prefix(4)) == Array("RIFF".utf8))
        #expect(Array(wav[8..<12]) == Array("WAVE".utf8))
        // 0, 32767, −32767, 0 (NaN → 0), little-endian.
        #expect(Array(wav.suffix(8)) == [0x00, 0x00, 0xFF, 0x7F, 0x01, 0x80, 0x00, 0x00])
    }

    @Test func rms() {
        #expect(PCM.rms([Float]()) == 0)
        #expect(abs(PCM.rms([1, -1, 1, -1]) - 1) < 1e-6)
    }
}

@Suite struct LanguagePolicyTests {
    @Test func serverNamesMapToCodes() {
        #expect(LanguagePolicy.code(language: "Russian", probabilities: [:]) == "ru")
        #expect(LanguagePolicy.code(language: "azerbaijani", probabilities: [:]) == "az")
    }

    @Test func probabilitiesWinOverName() {
        #expect(LanguagePolicy.code(language: "russian", probabilities: ["az": 0.7, "ru": 0.2]) == "az")
    }

    @Test func knownConfusionComesFirst() {
        #expect(LanguagePolicy.fallback(detected: "tr", enabled: ["az", "ru"], previous: "ru") == "az")
        #expect(LanguagePolicy.fallback(detected: "uk", enabled: ["az", "ru"], previous: "az") == "ru")
    }

    /// Короткий русский кусок Whisper часто принимает за английский: берём язык прошлого куска
    /// вместо ещё одного прохода «какой это язык» (~2 с).
    @Test func previousLanguageForUnexpectedOne() {
        #expect(LanguagePolicy.fallback(detected: "en", enabled: ["az", "ru"], previous: "ru") == "ru")
    }

    @Test func nothingToGuessFrom() {
        #expect(LanguagePolicy.fallback(detected: "en", enabled: ["az", "ru"], previous: nil) == nil)
        #expect(LanguagePolicy.fallback(detected: "en", enabled: ["az", "ru"], previous: "en") == nil)
    }

    @Test func mostLikelyAmongEnabled() {
        #expect(LanguagePolicy.mostLikely(["az": 0.1, "ru": 0.3, "en": 0.6], among: ["az", "ru"]) == "ru")
    }

    @Test func languageListFromConfig() {
        #expect(SpeechLanguage.normalized(["RU", "xx", "az", "ru"]) == [.az, .ru])
        #expect(SpeechLanguage.normalized([String]()) == SpeechLanguage.allCases)
    }

    @Test func whisperPromptFromParts() {
        #expect(WhisperPrompt.build(base: " Salam ", vocabulary: ["React", " ", "npm"], context: " конец ")
                == "Salam React, npm. конец")
        #expect(WhisperPrompt.build(base: "", vocabulary: [], context: "") == "")
    }
}

@Suite struct PromptTemplateTests {
    @Test func stripsThinkingAndCodeFence() {
        #expect(PromptTemplate.cleanOutput("<think>\nхм\n</think>\n```\nСделай X\n```") == "Сделай X")
    }

    @Test func customPromptReplacesBuiltIn() {
        #expect(PromptTemplate.systemPrompt(language: .ru, custom: " Мой промпт ") == "Мой промпт")
    }

    @Test func languageRuleIsInPrompt() {
        #expect(PromptTemplate.systemPrompt(language: .en, custom: "").contains("in English"))
    }

    @Test func tokenLimitHasFloorAndCeiling() {
        #expect(PromptTemplate.maxTokens(for: "") == 256)
        #expect(PromptTemplate.maxTokens(for: String(repeating: "а", count: 10_000)) == 1_500)
    }

    /// Прогрев отправляет этот префикс заранее — Ollama держит его в кэше.
    @Test func userMessageStartsWithWarmedUpPrefix() {
        #expect(PromptTemplate.userMessage("текст").hasPrefix(PromptTemplate.userPrefix))
    }
}

@Suite struct RecordingGateTests {
    @Test func verdicts() {
        #expect(RecordingGate.verdict(samples: tone(0.2), seconds: 0.2, minSeconds: 0.4, silenceThreshold: 0.003) == .accidental)
        #expect(RecordingGate.verdict(samples: silence(1), seconds: 1, minSeconds: 0.4, silenceThreshold: 0.003) == .silence)
        #expect(RecordingGate.verdict(samples: tone(1), seconds: 1, minSeconds: 0.4, silenceThreshold: 0.003) == .speech)
    }
}
