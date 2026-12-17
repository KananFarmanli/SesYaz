import Foundation
import Testing
@testable import SesYazCore

@MainActor
private final class FakeTranscriber: PieceTranscriber {
    var calls: [(samples: Int, context: String)] = []
    var failOnCall: Int?

    func transcribePiece(_ samples: [Float], context: String) async throws -> TranscribedPiece {
        calls.append((samples.count, context))
        if calls.count == failOnCall { throw AppError("сбой сервера") }
        return TranscribedPiece(text: "кусок\(calls.count)", language: "ru")
    }
}

@Suite @MainActor struct LiveTranscriptionTests {
    private func session(_ audio: [Float], _ transcriber: FakeTranscriber) -> LiveTranscription {
        LiveTranscription(
            transcriber: transcriber, config: Config(),
            source: .init(samples: { Array(audio[min($0, audio.count)...]) },
                          frameEnergies: { Segmenter.frameEnergies(audio) }))
    }

    @Test func piecesGoInOrderAndCarryContext() async throws {
        let audio = tone(4) + silence(1) + tone(4) + silence(1) + tone(4)
        let transcriber = FakeTranscriber()
        let live = session(audio, transcriber)
        live.scan() // во время записи: две законченные фразы, третья ещё идёт
        #expect(live.piecesSent == 2)
        let text = try await live.finish(samples: audio)
        #expect(text == "кусок1 кусок2 кусок3")
        #expect(transcriber.calls.map(\.context) == ["", "кусок1", "кусок1 кусок2"])
    }

    /// Короткий хвост с речью («Что думаешь?» — 0.8 с в реальном логе) распознаётся, а не выбрасывается.
    @Test func shortTailWithSpeechIsKept() async throws {
        let audio = tone(4) + silence(1) + tone(0.6)
        let transcriber = FakeTranscriber()
        let live = session(audio, transcriber)
        live.scan()
        let text = try await live.finish(samples: audio)
        #expect(text == "кусок1 кусок2")
    }

    /// Договорили, но держали клавишу ещё пару секунд: на одной тишине Whisper «сочиняет».
    @Test func silentTailIsNotSent() async throws {
        let audio = tone(4) + silence(1) + tone(4) + silence(2.5)
        let transcriber = FakeTranscriber()
        let live = session(audio, transcriber)
        live.scan()
        #expect(live.piecesSent == 2)
        let text = try await live.finish(samples: audio)
        #expect(text == "кусок1 кусок2")
        #expect(transcriber.calls.count == 2)
    }

    @Test func failureSurfacesFromFinish() async {
        let audio = tone(4) + silence(1) + tone(4)
        let transcriber = FakeTranscriber()
        transcriber.failOnCall = 1
        let live = session(audio, transcriber)
        await #expect(throws: AppError.self) {
            try await live.finish(samples: audio)
        }
        #expect(transcriber.calls.count == 1) // после ошибки остальные куски не отправляются
    }

    @Test func cancelStopsQueuedPieces() async {
        let audio = tone(4) + silence(1) + tone(4) + silence(1) + tone(4)
        let transcriber = FakeTranscriber()
        let live = session(audio, transcriber)
        live.scan()
        live.cancel()
        for _ in 0..<10 { await Task.yield() }
        #expect(transcriber.calls.isEmpty)
    }

    @Test func nothingToCutInShortRecording() {
        let transcriber = FakeTranscriber()
        let live = session(tone(2), transcriber)
        live.scan()
        #expect(live.piecesSent == 0)
    }
}
