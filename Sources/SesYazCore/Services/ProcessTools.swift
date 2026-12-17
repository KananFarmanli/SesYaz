import Darwin
import Foundation

/// Поиск и остановка процессов — чтобы находить whisper-server, оставшийся от прошлого запуска.
enum ProcessTools {
    /// whisper-server, «осиротевшие» после прошлых запусков SəsYaz: приложение закрыли
    /// принудительно (или оно упало), а сервер остался работать с моделью в памяти.
    /// Признаки: процесс whisper-server, родитель — launchd (pid 1), слушает наш порт.
    static func orphanedWhisperServers(port: Int) -> [pid_t] {
        allPIDs().filter { pid in
            guard pid > 1,
                  let path = executablePath(of: pid),
                  (path as NSString).lastPathComponent == "whisper-server",
                  let parent = parentPID(of: pid),
                  let args = arguments(of: pid)
            else { return false }
            return isOrphanedWhisperServer(path: path, parent: parent, args: args, port: port)
        }
    }

    static func isOrphanedWhisperServer(path: String, parent: pid_t, args: [String], port: Int) -> Bool {
        guard (path as NSString).lastPathComponent == "whisper-server", parent == 1,
              let i = args.firstIndex(of: "--port"), i + 1 < args.count
        else { return false }
        return args[i + 1] == String(port)
    }

    /// SIGTERM, а кто не завершился за timeout — SIGKILL. Блокирует поток: зовите не с главного.
    static func terminate(_ pids: [pid_t], timeout: TimeInterval) {
        guard !pids.isEmpty else { return }
        for pid in pids { kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, pids.contains(where: isAlive) {
            usleep(50_000)
        }
        for pid in pids where isAlive(pid) { kill(pid, SIGKILL) }
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: - Сведения о процессах

    static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let written = pids.withUnsafeMutableBytes { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count))
        }
        return Array(pids.prefix(Int(max(0, written))))
    }

    static func executablePath(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// Аргументы командной строки (argv), включая argv[0].
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }

        // Формат: argc (Int32), путь к программе, нули-выравнивание, argv[0…argc-1], окружение.
        let argc = buf.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var i = MemoryLayout<Int32>.size
        while i < size && buf[i] != 0 { i += 1 }
        while i < size && buf[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc && i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}
