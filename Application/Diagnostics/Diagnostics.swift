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

// MARK: - Отправка журнала с тестовых устройств

/// Загружает журнал на публичный файловый хостинг (envs.sh — тот же, что
/// использует CI проекта) и отправляет короткую строку со ссылкой в канал
/// ntfy.sh, чтобы журналы со всех тестируемых устройств можно было собрать
/// без доступа к самому устройству.
enum DiagnosticsUploader {
    static let notifyTopicURL = URL(string: "https://ntfy.sh/recplay-jailbreak-logs-8f3a91c2")!
    static let fileHostURL = URL(string: "https://envs.sh")!

    struct Result {
        let success: Bool
        let link: String?
        let message: String
    }

    private static let queue = DispatchQueue(label: "com.recplay.diagnostics.upload", qos: .utility)

    /// Собирает текст отчёта: устройство, версия приложения, журнал прошлого и
    /// текущего запусков.
    static func buildReport(reason: String) -> Data {
        let profile = DeviceProfile.current()
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        var text = "RecPlayJailbreak log report\n"
        text += "reason=\(reason)\n"
        text += "machine=\(profile.machine)\n"
        text += "ios=\(profile.iOSVersion) (\(profile.buildNumber))\n"
        text += "compatibility=\(profile.compatibility.rawValue)\n"
        text += "app=\(version) (\(build))\n"
        text += "date=\(ISO8601DateFormatter().string(from: Date()))\n"
        if let previous = DiagnosticsManager.shared.previousSessionLog() {
            text += "--- previous session ---\n" + previous
            if !previous.hasSuffix("\n") { text += "\n" }
        }
        let current = DiagnosticsManager.shared.getLogs()
        if !current.isEmpty {
            text += "--- current session ---\n" + current.joined(separator: "\n") + "\n"
        }
        return Data(text.utf8)
    }

    /// Отправляет журнал: файл — на envs.sh, уведомление со ссылкой — в ntfy.sh.
    static func upload(reason: String, completion: ((Result) -> Void)? = nil) {
        queue.async {
            let payload = buildReport(reason: reason)
            let profile = DeviceProfile.current()
            let link = postFile(payload)
            let header = "\(profile.machine) iOS \(profile.iOSVersion) (\(profile.buildNumber)) — \(reason)"
            let line: String
            if let link = link {
                line = "\(header) → \(link)"
            } else {
                let excerpt = String(decoding: payload.prefix(1500), as: UTF8.self)
                line = "\(header); envs.sh недоступен; журнал:\n\(excerpt)"
            }
            let notified = postText(line, to: notifyTopicURL)
            let result: Result
            if let link = link {
                result = Result(success: true, link: link,
                                message: "Журнал отправлен: \(link) (ntfy \(notified ? "ok" : "fail"))")
            } else {
                result = Result(success: false, link: nil,
                                message: "Журнал не отправлен: envs.sh недоступен (ntfy \(notified ? "ok" : "fail"))")
            }
            DiagnosticsManager.shared.log("[Analytics] \(result.message)")
            if let completion = completion {
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    private static func postFile(_ data: Data) -> String? {
        let boundary = "----RecPlayBoundary\(UUID().uuidString)"
        var body = Data()
        func add(_ text: String) { body.append(Data(text.utf8)) }
        add("--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"file\"; filename=\"recplay-log.txt\"\r\n")
        add("Content-Type: text/plain\r\n\r\n")
        body.append(data)
        add("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: fileHostURL)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 30

        let semaphore = DispatchSemaphore(value: 0)
        var link: String?
        URLSession.shared.dataTask(with: request) { responseData, response, error in
            defer { semaphore.signal() }
            guard error == nil,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let responseData = responseData,
                  let text = String(data: responseData, encoding: .utf8)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  text.hasPrefix("https://"), text.count <= 512 else { return }
            link = text
        }.resume()
        _ = semaphore.wait(timeout: .now() + 35)
        return link
    }

    private static func postText(_ text: String, to url: URL) -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(text.utf8)
        request.timeoutInterval = 20
        let semaphore = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.dataTask(with: request) { _, response, error in
            if error == nil, let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) { ok = true }
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 25)
        return ok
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
