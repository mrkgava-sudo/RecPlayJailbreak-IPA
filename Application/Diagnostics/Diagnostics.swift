import Foundation

// MARK: - Diagnostics Manager

final class DiagnosticsManager {
    static let shared = DiagnosticsManager()

    private let lock = NSLock()
    private let diskLock = NSLock()
    private var logs: [String] = []
    private let maxLogEntries = 5_000
    private var _onLog: ((String) -> Void)?
    private let logsDirectory: URL?
    private var liveLogHandle: FileHandle? = nil
    private lazy var formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
    private lazy var fileFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {
        let fm = FileManager.default
        var directory: URL?
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let dir = docs.appendingPathComponent("RecPlayLogs", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let live = dir.appendingPathComponent("live.log")
            let previous = dir.appendingPathComponent("previous.log")
            // Журнал прошлого запуска сохраняется: после паники/перезагрузки его
            // можно открыть в «Поделиться логом» и увидеть последние шаги установки.
            if fm.fileExists(atPath: live.path) {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: live, to: previous)
            }
            fm.createFile(atPath: live.path, contents: nil)
            liveLogHandle = try? FileHandle(forWritingTo: live)
            directory = dir
        }
        logsDirectory = directory
    }

    deinit {
        try? liveLogHandle?.close()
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
        let handler = _onLog
        lock.unlock()

        appendToDisk(message: message)
        handler?(entry)
    }

    /// Начинает диагностический запуск с контекстом устройства и приложения.
    /// Не записывает UDID, пути контейнера или пользовательские данные.
    @discardableResult
    func beginDiagnosticSession(profile: DeviceProfile, operation: String) -> String {
        let sessionID = UUID().uuidString.lowercased()
        let info = Bundle.main.infoDictionary ?? [:]
        let appVersion = info["CFBundleShortVersionString"] as? String ?? "unavailable"
        let appBuild = info["CFBundleVersion"] as? String ?? "unavailable"
        let bundleID = Bundle.main.bundleIdentifier ?? "unavailable"
        let lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermalState: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalState = "nominal"
        case .fair: thermalState = "fair"
        case .serious: thermalState = "serious"
        case .critical: thermalState = "critical"
        @unknown default: thermalState = "unknown"
        }

        log("[Diagnostics] ===== session_start id=\(sessionID) schema=1 =====")
        log("[Diagnostics] operation=\(operation)")
        log("[Diagnostics] app_version=\(appVersion) app_build=\(appBuild) bundle_id=\(bundleID)")
        log("[Diagnostics] device_machine=\(profile.machine) hw_model=\(systemInfoValue("hw.model"))")
        log("[Diagnostics] os_version=\(profile.iOSVersion) os_build=\(profile.buildNumber) kernel_release=\(systemInfoValue("kern.osrelease"))")
        log("[Diagnostics] compatibility=\(profile.compatibility.rawValue)")
        log("[Diagnostics] physical_memory_bytes=\(ProcessInfo.processInfo.physicalMemory) low_power_mode=\(lowPowerMode) thermal_state=\(thermalState)")
        log("[Diagnostics] kernel_ready_before_init=\(RPJKrwIsReady())")
        return sessionID
    }

    func endDiagnosticSession(id: String, outcome: String) {
        log("[Diagnostics] session_end id=\(id) outcome=\(outcome)")
    }

    private func systemInfoValue(_ name: String) -> String {
        let value = RPJSystemInfoValue(name).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "unavailable" : value
    }

    /// Записывает все строки, но принудительно синхронизирует на диск важные
    /// этапы Terminus/KASLR/ANE и ошибки, чтобы журнал пережил перезагрузку.
    private func appendToDisk(message: String) {
        guard let handle = liveLogHandle else { return }
        diskLock.lock()
        defer { diskLock.unlock() }
        let line = "[\(fileFormatter.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let lowercased = message.lowercased()
        let installationEvent = message.contains("[Installer]") || message.contains("[TrustCache]")
            || message.contains("[Bootstrap]") || message.contains("[RecPlay]")
            || lowercased.contains("bootstrap") || lowercased.contains("sileo")
        let engineEvent = lowercased.contains("kaslr") || lowercased.contains("krw")
            || lowercased.contains("ane") || message.contains("[Diagnostics]")
        let failureEvent = ["failed", "failure", "error", "cleanup"].contains {
            lowercased.contains($0)
        }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            if installationEvent || engineEvent || failureEvent {
                try handle.synchronize()
            }
        } catch {
            // Дисковая запись журнала не должна влиять на работу приложения.
        }
    }

    /// Полный журнал предыдущего запуска (после перезагрузки/паники), если он есть.
    func previousSessionLog() -> String? {
        guard let dir = logsDirectory else { return nil }
        let url = dir.appendingPathComponent("previous.log")
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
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
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let url = docs?.appendingPathComponent("RecPlay-KRW.log") else { return nil }
        do {
            try formattedLogs().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            log("Не удалось записать файл лога: \(error.localizedDescription)")
            return nil
        }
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
