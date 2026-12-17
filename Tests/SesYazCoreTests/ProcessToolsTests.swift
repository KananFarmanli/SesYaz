import Foundation
import Testing
@testable import SesYazCore

@Suite struct ProcessToolsTests {
    @Test func readsOwnProcess() {
        let pid = getpid()
        #expect(ProcessTools.allPIDs().contains(pid))
        #expect(ProcessTools.executablePath(of: pid) != nil)
        #expect(ProcessTools.parentPID(of: pid) == getppid())
        #expect(ProcessTools.arguments(of: pid) == CommandLine.arguments)
        #expect(ProcessTools.isAlive(pid))
    }

    @Test func recognisesOnlyOurOrphanedServer() {
        let path = "/opt/homebrew/bin/whisper-server"
        let args = ["/opt/homebrew/bin/whisper-server", "-m", "model.bin", "--host", "127.0.0.1", "--port", "8178"]
        #expect(ProcessTools.isOrphanedWhisperServer(path: path, parent: 1, args: args, port: 8178))
        // Запущен вручную из терминала — родитель не launchd: не трогаем.
        #expect(!ProcessTools.isOrphanedWhisperServer(path: path, parent: 4242, args: args, port: 8178))
        // Другой порт — чужой сервер.
        #expect(!ProcessTools.isOrphanedWhisperServer(path: path, parent: 1, args: args, port: 9000))
        // Не whisper-server.
        #expect(!ProcessTools.isOrphanedWhisperServer(path: "/usr/bin/python3", parent: 1, args: args, port: 8178))
        // Без --port.
        #expect(!ProcessTools.isOrphanedWhisperServer(path: path, parent: 1, args: ["whisper-server"], port: 8178))
    }

    @Test func terminateStopsAProcess() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let pid = p.processIdentifier
        ProcessTools.terminate([pid], timeout: 2)
        p.waitUntilExit()
        #expect(!p.isRunning)
    }
}
