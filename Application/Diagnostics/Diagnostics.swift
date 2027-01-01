import Foundation
import Darwin

// MARK: - Crash signal log

/// Дескриптор файла лога для обработчика сигналов (async-signal-safe путь).
private var gDiagnosticsCrashFD: Int32 = -1

private func rpjWriteSignal(_ text: StaticString) {
    let fd = gDiagnosticsCrashFD
    guard fd >= 0 else { return }
    text.withUTF8Buffer { buffer in
        if let base = buffer.baseAddress {
            _ = Darwin.write(fd, base, buffer.count)
        }
    }
}

/// Если приложение упадёт (SIGSEGV/SIGBUS/SIGILL/SIGTRAP/SIGABRT), последняя
/// строка с причиной уйдёт в файл лога с fsync — переживёт ребут устройства.
private func rpjCrashSignalHandler(_ sig: Int32) {
    switch sig {
    case SIGSEGV: rpjWriteSignal("!!! APP CRASH: SIGSEGV (signal 11)\n")
    case SIGBUS: rpjWriteSignal("!!! APP CRASH: SIGBUS (signal 10)\n")
    case SIGILL: rpjWriteSignal("!!! APP CRASH: SIGILL (signal 4)\n")
    case SIGTRAP: rpjWriteSignal("!!! APP CRASH: SIGTRAP (signal 5)\n")
    case SIGABRT: rpjWriteSignal("!!! APP CRASH: SIGABRT (signal 6)\n")
    default: rpjWriteSignal("!!! APP CRASH: signal\n")
    }
    let fd = gDiagnosticsCrashFD
    if fd >= 0 { _ = Darwin.fsync(fd) }
    Darwin._exit(1)
}

// MARK: - Diagnostics Manager

final class DiagnosticsManager {
    static let shared = DiagnosticsManager()

    private let lock = NSLock()
    private var logs: [String] = []
    private let maxLogEntries = 5_000
    private let logFileName = "RecPlay-KRW.log"
    private var _onLog: ((String) -> Void)?
    private var fileDescriptor: Int32 = -1
    private lazy var formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// Разделитель запусков: при панике ядра устройство перезагружается, а лог
    /// прошлого запуска остаётся на диске и продолжается ниже этого разделителя.
    static let runSeparator = "──────── новый запуск ────────"

    private var logFileURL: URL? {
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(logFileName)
    }

    private init() {
        loadPersistedLogs()
        openLogFile()
        if logs.last == Self.runSeparator {
            appendToDisk("\(Self.runSeparator)")
        }
        installCrashHandlers()
    }

    private func installCrashHandlers() {
        gDiagnosticsCrashFD = fileDescriptor
        signal(SIGSEGV, rpjCrashSignalHandler)
        signal(SIGBUS, rpjCrashSignalHandler)
        signal(SIGILL, rpjCrashSignalHandler)
        signal(SIGTRAP, rpjCrashSignalHandler)
        signal(SIGABRT, rpjCrashSignalHandler)
        NSSetUncaughtExceptionHandler { exception in
            let reason = "\(exception.name.rawValue): \(exception.reason ?? "?")"
            DiagnosticsManager.shared.log("!!! APP CRASH: NSException \(reason)")
        }
    }

    var onLog: ((String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onLog
        }
        set {
            lock.lock()
            _onLog = newValue
            lock.unlock()
        }
    }

    func log(_ message: String) {
        lock.lock()
        let entry = "[\(formatter.string(from: Date()))] \(message)"
        logs.append(entry)
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
        // Пишем каждую строку на диск сразу и с fsync: если ядро паникует
        // следующими строками кода, последняя запись уже переживёт перезагрузку.
        appendToDisk(entry)
        let handler = _onLog
        lock.unlock()

        handler?(entry)
    }

    func getLogs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return logs
    }

    func formattedLogs() -> String {
        getLogs().joined(separator: "\n")
    }

    func clearLogs() {
        lock.lock()
        logs.removeAll()
        if fileDescriptor >= 0 {
            gDiagnosticsCrashFD = -1
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
        if let url = logFileURL {
            try? Data().write(to: url, options: .atomic)
        }
        openLogFile()
        lock.unlock()
    }

    func diagnoseSystem() -> [String: Any] {
        let profile = DeviceProfile.current()
        let logCount = getLogs().count
        return [
            "jailbreakStatus": RPJKrwIsReady(),
            "iOSVersion": profile.iOSVersion,
            "buildNumber": profile.buildNumber,
            "machine": profile.machine,
            "compatibility": profile.compatibility.rawValue,
            "logCount": logCount,
        ]
    }

    /// Сохраняет логи в Documents, откуда их можно забрать через Files / 3uTools / UIFileSharingEnabled.
    func writeLogsToDocuments() -> URL? {
        lock.lock()
        let text = logs.joined(separator: "\n") + "\n"
        let url = logFileURL
        lock.unlock()
        guard let url = url else { return nil }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            lock.lock()
            // Атомарная запись заменяет файл (новый inode) — переоткрываем дескриптор.
            if fileDescriptor >= 0 {
                gDiagnosticsCrashFD = -1
                Darwin.close(fileDescriptor)
                fileDescriptor = -1
            }
            openLogFile()
            lock.unlock()
            return url
        } catch {
            log("Не удалось записать файл лога: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Persistent log file

    /// Подхватывает лог прошлых запусков (в том числе оборванный паникой ядра),
    /// чтобы он был виден в приложении и в «Поделиться логами» после ребута.
    private func loadPersistedLogs() {
        guard let url = logFileURL,
              let data = try? Data(contentsOf: url),
              !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else { return }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let wasTrimmed = lines.count > maxLogEntries
        if wasTrimmed {
            lines.removeFirst(lines.count - maxLogEntries)
        }
        logs = lines
        logs.append(Self.runSeparator)
        if wasTrimmed || data.count > 1_500_000 {
            let compacted = logs.joined(separator: "\n") + "\n"
            try? compacted.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func openLogFile() {
        guard fileDescriptor < 0, let url = logFileURL else { return }
        fileDescriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path = path else { return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        }
        if fileDescriptor >= 0 { gDiagnosticsCrashFD = fileDescriptor }
    }

    /// Дописывает строку в файл лога и делает fsync (вызывается под lock).
    private func appendToDisk(_ line: String) {
        if fileDescriptor < 0 { openLogFile() }
        guard fileDescriptor >= 0 else { return }
        let data = Data((line + "\n").utf8)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fileDescriptor, base.advanced(by: offset), data.count - offset)
                if written <= 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += written
            }
        }
        Darwin.fsync(fileDescriptor)
    }
}

// MARK: - Error Types

enum JailbreakError: Error, LocalizedError {
    case incompatibleVersion
    case kernelAccessFailed
    case cleanupFailed
    case bootstrapInstallFailed
    case bootstrapPayloadMissing
    case tweakInjectionUnavailable
    case invalidAddress
    case invalidSize
    case unsupportedDevice

    var errorDescription: String? {
        switch self {
        case .incompatibleVersion:
            return "Версия iOS устройства не поддерживается Terminus (нужна iOS 27.0–27.2.1; исправлено в 27.3 beta 1, 24C5037i)."
        case .kernelAccessFailed:
            return "Не удалось установить доступ к ядру через Terminus backend."
        case .cleanupFailed:
            return "Не удалось восстановить состояние ядра через krw_deinit."
        case .bootstrapInstallFailed:
            return "Установка bootstrap не выполнена."
        case .bootstrapPayloadMissing:
            return "Rootless-бутстрап (/var/jb) не входит в Terminus и не встроен в приложение."
        case .tweakInjectionUnavailable:
            return "Внедрение твиков требует компонента RemoteCall/launchd внедрения и подписи — одной записи krw_kwritebuf недостаточно."
        case .invalidAddress:
            return "Некорректный адрес ядра."
        case .invalidSize:
            return "Некорректный размер буфера."
        case .unsupportedDevice:
            return "Модель устройства не поддерживается."
        }
    }
}
