import Foundation
import Testing
@testable import SesYazCore

/// Жизненный цикл whisper-server на настоящих процессах, но с фальшивым сервером
/// (отвечает 200 на всё), чтобы не грузить модель на 3 ГБ. Запуск:
///   SESYAZ_FAKE_WHISPER=/путь/к/фальшивому/whisper-server ./test.sh --filter Integration
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SESYAZ_FAKE_WHISPER"] != nil))
@MainActor struct WhisperServerIntegrationTests {
    let port = 18_178

    private func makeServer(unloadAfterSeconds: Double = 0) throws -> WhisperServer {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sesyaz-it-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = dir.appendingPathComponent("ggml-fake.bin")
        FileManager.default.createFile(atPath: model.path, contents: Data())
        var cfg = Config()
        cfg.whisperServerPath = ProcessInfo.processInfo.environment["SESYAZ_FAKE_WHISPER"]!
        cfg.whisperModelPath = model.path
        cfg.whisperPort = port
        cfg.whisperUnloadMinutes = unloadAfterSeconds / 60
        return WhisperServer(config: cfg, logURL: dir.appendingPathComponent("server.log"))
    }

    private func ourServers() -> [pid_t] {
        ProcessTools.allPIDs().filter { pid in
            guard ProcessTools.executablePath(of: pid)?.hasSuffix("/whisper-server") == true,
                  let args = ProcessTools.arguments(of: pid) else { return false }
            return args.contains(String(port))
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    /// Сервер от «прошлого запуска» (родитель — launchd) находится и останавливается.
    @Test func orphanFromPreviousRunIsStopped() async throws {
        let server = try makeServer()
        let exe = server.config.whisperServerPath
        // Запускаем через sh в фоне: sh сразу выходит, и родителем сервера становится launchd.
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "\"$0\" -m x --port \(port) >/dev/null 2>&1 &", exe]
        try sh.run()
        sh.waitUntilExit()
        #expect(await waitUntil { await server.client.isHealthy() })
        let orphans = ProcessTools.orphanedWhisperServers(port: port)
        #expect(orphans.count == 1)

        await server.cleanUpOrphans()
        #expect(await waitUntil { !(await server.client.isHealthy()) })
        #expect(ourServers().isEmpty)
    }

    /// Свой сервер: запускается, после падения поднимается сам, при выходе останавливается.
    @Test func ownServerLifecycle() async throws {
        let server = try makeServer()
        try await server.ensureRunning()
        #expect(server.isReady)
        let first = ourServers()
        #expect(first.count == 1)

        // Падение (kill -9): сервер должен подняться снова без нашего участия.
        kill(first[0], SIGKILL)
        #expect(await waitUntil {
            let now = self.ourServers()
            return now.count == 1 && now[0] != first[0] && server.isReady
        })

        // Перезапуск (смена модели и т. п.) — снова ровно один сервер, уже другой.
        let beforeRestart = ourServers()
        try await server.restart()
        let afterRestart = ourServers()
        #expect(afterRestart.count == 1)
        #expect(afterRestart != beforeRestart)

        // Выход из приложения.
        server.stopAndWait(timeout: 2)
        #expect(ourServers().isEmpty)
        #expect(!(await server.client.isHealthy()))
    }

    /// Долго не диктуют — сервер останавливается сам и не поднимается, пока не понадобится.
    @Test func idleServerIsUnloadedAndComesBack() async throws {
        let server = try makeServer(unloadAfterSeconds: 0.5)
        var unloaded = 0
        server.onEvent = { if case .unloaded = $0 { unloaded += 1 } }
        try await server.ensureRunning()
        #expect(ourServers().count == 1)

        #expect(await waitUntil { self.ourServers().isEmpty })
        #expect(!server.isReady)
        #expect(unloaded == 1)
        // Это не падение: сам он подниматься не должен.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(ourServers().isEmpty)

        // Нажали клавишу — модель загружается снова.
        server.warmUp()
        #expect(await waitUntil { server.isReady })
        #expect(ourServers().count == 1)
        server.stopAndWait(timeout: 2)
    }

    /// Пока идёт распознавание, модель не выгружается, даже если таймер простоя истёк.
    @Test func busyServerIsNotUnloaded() async throws {
        let server = try makeServer(unloadAfterSeconds: 0.3)
        let pids = try await server.withServer { _ in
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return self.ourServers()
        }
        #expect(pids.count == 1)
        // Простой отсчитывается от конца распознавания.
        #expect(ourServers() == pids)
        #expect(await waitUntil { self.ourServers().isEmpty })
    }

    /// Несколько одновременных запросов «нужен сервер» запускают только один процесс.
    @Test func concurrentCallersShareOneStart() async throws {
        let server = try makeServer()
        async let a: Void = server.ensureRunning()
        async let b: Void = server.ensureRunning()
        async let c: Void = server.ensureRunning()
        _ = try await (a, b, c)
        #expect(ourServers().count == 1)
        server.stopAndWait(timeout: 2)
        #expect(ourServers().isEmpty)
    }
}
