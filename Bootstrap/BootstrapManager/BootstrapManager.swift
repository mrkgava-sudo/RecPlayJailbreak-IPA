import Foundation
import UIKit
import Compression
import Darwin
import CryptoKit

// MARK: - Kernel activity gate

/// Флаг «сейчас идёт krw_init или krw_deinit». Terminus держит общий
/// NSRecursiveLock на всё время инициализации (включая скачивание kernelcache
/// и KASLR-раскрытие — десятки секунд), и любой вызов krw_is_ready() с главного
/// потока (таймеры экранов) блокирует UI до конца init. Системный watchdog
/// убивает зависшее приложение, а смерть процесса с уже запущенным эксплойтом
/// Terminus роняет ядро (ребут). Пока флаг установлен, главный поток не трогает
/// krw_is_ready().
final class KernelActivityGate {
    static let shared = KernelActivityGate()
    private let lock = NSLock()
    private var depth = 0

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return depth > 0
    }

    func begin() {
        lock.lock()
        depth += 1
        lock.unlock()
    }

    func end() {
        lock.lock()
        if depth > 0 { depth -= 1 }
        lock.unlock()
    }
}

// MARK: - Bootstrap Manager

/// Отвечает за проверку окружения /var/jb.
/// ВАЖНО (по коду upstream Terminus): Terminus даёт только kernel read/write
/// (ANE -> KASLR -> socket carrier). Он НЕ включает rootless bootstrap `/var/jb`,
/// launchd-injection, trust-cache подмену или ElleKit, которые есть в Dopamine.
/// Поэтому менеджер больше не рисует "/var/jb installed = true" по таймеру.
final class BootstrapManager {
    private let lock = NSLock()
    private let kernelReadyProvider: () -> Bool
    private var _lastErrorMessage: String?
    private var _environmentPath: String = ""

    private let jbRoot = "/var/jb"

    init(kernelReadyProvider: @escaping () -> Bool = { RPJKrwIsReady() }) {
        self.kernelReadyProvider = kernelReadyProvider
    }

    var lastErrorMessage: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastErrorMessage
    }

    private func setError(_ message: String?) {
        lock.lock()
        _lastErrorMessage = message
        lock.unlock()
    }

    /// Честная подготовка окружения /var/jb. Если каталог уже есть — окружение
    /// доступно. Иначе при активной сессии Terminus каталог создаётся тем же
    /// механизмом, что и установщик Sileo: sandbox-escape через kernel R/W
    /// (RPKBeginRootFileWrite) или временный ucred launchd. Procursus bootstrap
    /// (dpkg/apt) скачивается и раскладывается установщиком Sileo на главном экране.
    func installBootstrap(completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion(false) }
                return
            }

            guard self.kernelReadyProvider() else {
                let message = "Сначала запустите сессию ядра Terminus (Kernel R/W), затем повторите проверку."
                self.setError(message)
                DiagnosticsManager.shared.log("[Bootstrap] \(message)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            let fm = FileManager.default
            if fm.fileExists(atPath: self.jbRoot) {
                let hasDpkg = fm.fileExists(atPath: "\(self.jbRoot)/usr/bin/dpkg")
                let message = hasDpkg
                    ? "Каталог \(self.jbRoot) уже существует, Procursus bootstrap (dpkg) на месте."
                    : "Каталог \(self.jbRoot) уже существует. Procursus bootstrap (dpkg/apt) " +
                        "устанавливается кнопкой «Установить Sileo» на главном экране."
                self.setError(message)
                DiagnosticsManager.shared.log("[Bootstrap] Окружение \(self.jbRoot) присутствует на устройстве (dpkg: \(hasDpkg)).")
                DispatchQueue.main.async { completion(true) }
                return
            }

            // Создаём /var/jb тем же механизмом, что и установщик Sileo: сначала
            // временный ucred launchd (uid 0, одна проверяемая запись указателя),
            // затем резервно sandbox-escape RPK* через kernel R/W.
            var rootWriteOpen = false
            var elevation: KernelPrivilegeEscalation.Session?
            if RPJKrwIsReady() {
                let (session, reason) = KernelPrivilegeEscalation.acquire()
                if let session = session {
                    elevation = session
                    DiagnosticsManager.shared.log("[Bootstrap] Временный uid 0 через ucred \(session.donorName) (pid \(session.donorPID)).")
                } else {
                    let why = reason ?? "неизвестная причина"
                    DiagnosticsManager.shared.log("[Bootstrap] ucred недоступен: \(why); пробуем sandbox-escape.")
                    var rootWriteError: NSString?
                    if RPKBeginRootFileWrite(&rootWriteError) {
                        rootWriteOpen = true
                        let info = RPKRootFileWriteInfo()
                        if !info.isEmpty {
                            DiagnosticsManager.shared.log("[Bootstrap] Доступ к \(self.jbRoot) открыт: \(info)")
                        }
                    } else if let rootError = rootWriteError {
                        DiagnosticsManager.shared.log("[Bootstrap] Прямая запись в \(self.jbRoot) недоступна: \(rootError)")
                    }
                }
            }
            defer {
                if let session = elevation {
                    let restored = KernelPrivilegeEscalation.release(session)
                    DiagnosticsManager.shared.log(restored
                        ? "[Bootstrap] Исходный ucred возвращён процессу."
                        : "[Bootstrap] ВНИМАНИЕ: не удалось вернуть исходный ucred.")
                }
                if rootWriteOpen { RPKEndRootFileWrite() }
            }

            do {
                try fm.createDirectory(atPath: self.jbRoot, withIntermediateDirectories: true)
            } catch {
                let reason = SileoInstaller.cleanError(error)
                let message = "Каталог \(self.jbRoot) не создан: \(reason). Terminus обеспечивает kernel R/W " +
                    "и persistent socket carrier; если sandbox не пустил в /var, установщик Sileo разложит файлы " +
                    "в Documents/jbroot. Procursus bootstrap (dpkg/apt) устанавливается кнопкой «Установить Sileo»."
                self.setError(message)
                DiagnosticsManager.shared.log("[Bootstrap] \(message)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            let message = "Каталог \(self.jbRoot) создан через kernel R/W. Procursus bootstrap (dpkg/apt) " +
                "устанавливается кнопкой «Установить Sileo» на главном экране."
            self.setError(message)
            DiagnosticsManager.shared.log("[Bootstrap] \(message)")
            DispatchQueue.main.async { completion(true) }
        }
    }

    func removeBootstrap(completion: @escaping (Bool) -> Void) {
        // Никакого фейкового удаления: проверяем реальное состояние каталога.
        let stillExists = FileManager.default.fileExists(atPath: jbRoot)
        lock.lock()
        _environmentPath = stillExists ? jbRoot : ""
        _lastErrorMessage = stillExists
            ? "Каталог \(jbRoot) присутствует, но удаление без реального менеджера bootstrap не выполнялось."
            : nil
        lock.unlock()
        DiagnosticsManager.shared.log("[Bootstrap] removeBootstrap: /var/jb present=\(stillExists)")
        DispatchQueue.main.async { completion(!stillExists) }
    }

    func isBootstrapInstalled() -> Bool {
        // В обычном sandbox iOS доступ к /var/jb может быть закрыт даже на взломанном
        // устройстве — поэтому это лишь индикатор видимости файловой системы.
        let exists = FileManager.default.fileExists(atPath: jbRoot)
        lock.lock()
        _environmentPath = exists ? jbRoot : ""
        lock.unlock()
        return exists
    }

    func getEnvironmentPath() -> String {
        lock.lock()
        defer { lock.unlock() }
        return _environmentPath
    }

    func verifyEnvironment() -> Bool {
        guard isBootstrapInstalled() else { return false }
        return FileManager.default.isExecutableFile(atPath: "\(jbRoot)/usr/bin/dpkg")
    }
}



// MARK: - Sileo Installer

/// Этап установки Sileo — отображается на экране установщика и в логе.
enum SileoInstallStage: Int, CaseIterable {
    case kernel = 0
    case bootstrap
    case download
    case unpack
    case install
    case trustCache
    case respring
    case launch

    var title: String {
        switch self {
        case .kernel:
            return "Сессия Terminus (Kernel R/W)"
        case .bootstrap:
            return "Procursus bootstrap (dpkg, apt, coreutils)"
        case .download:
            return "Подготовка Sileo 2.5.1 (встроенный .deb)"
        case .unpack:
            return "Распаковка пакета (ar → tar/xz/gzip)"
        case .install:
            return "Установка Sileo в /var/jb"
        case .trustCache:
            return "Trust cache (Sileo, dpkg)"
        case .respring:
            return "Респринг SpringBoard"
        case .launch:
            return "Запуск Sileo и процесс"
        }
    }
}

/// Делегат загрузки .deb с прогрессом.
final class SileoDownloadDelegate: NSObject, URLSessionDataDelegate {
    var onProgress: ((Double) -> Void)?
    var onFinish: ((Data?, Error?) -> Void)?

    private var buffer = Data()
    private var expectedLength: Int64 = -1
    private var httpError: String?

    func start(request: URLRequest, session: URLSession) {
        let task = session.dataTask(with: request)
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            httpError = "HTTP \(http.statusCode)"
            completionHandler(.cancel)
            return
        }
        expectedLength = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        if expectedLength > 0 {
            onProgress?(min(1.0, Double(buffer.count) / Double(expectedLength)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let failure: Error?
        if let httpError = httpError {
            failure = NSError(domain: "SileoInstaller", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Сервер вернул \(httpError)"])
        } else {
            failure = error
        }
        let data: Data? = (failure == nil) ? buffer : nil
        onFinish?(data, failure)
        session.finishTasksAndInvalidate()
    }
}

/// Установщик Sileo: скачивает официальный rootless .deb (2.5.1, iphoneos-arm64),
/// разбирает ar-контейнер, распаковывает data.tar (tar / tar.gz) и раскладывает
/// файлы в /var/jb. Никаких «успехов по таймеру»: каждый шаг возвращает реальный
/// результат, ошибки честно попадают в лог и на экран установщика.
final class SileoInstaller {
    static let packageVersion = "2.5.1"
    static let packageIdentifier = "org.coolstar.sileo"
    /// CFBundleIdentifier установленного Sileo.app (не совпадает с именем .deb-пакета).
    static let appBundleIdentifier = "org.coolstar.SileoStore"
    static let embeddedPackageAsset = "SileoDeb"
    static let embeddedBootstrapAsset = "ProcursusBootstrap"
    static let sileoPackageURL = URL(string: "https://github.com/Sileo/Sileo/releases/download/2.5.1/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb")!
    static let installRoot = "/var/jb"
    /// Смена владельца файлов через APFS fsnode (kernel R/W). Отключено после
    /// паники ядра `zone bound checks` на iOS 27 во время установки Sileo:
    /// файлы остаются владельцем mobile, права из tar (755 и т.п.) сохраняются.
    static let fsnodeOwnershipEnabled = false
    static let expectedArchitecture = "iphoneos-arm64"
    /// SHA-256 официального ассета org.coolstar.sileo_2.5.1_iphoneos-arm64.deb с GitHub Releases.
    static let packageSHA256 = "8e3c90e5a7d32f4ca207a0ac30d3cfa8a13dca86a2b4e11cb3f9e5c68d7bc97a"
    /// Rootless Procursus bootstrap (ветка 1900): официальный архив apt.procurs.us
    /// с раскладкой ./var/jb/... — dpkg, apt-get, coreutils (20 772 810 байт, tar 108 103 680 байт).
    static let bootstrapVersion = "1900"
    static let bootstrapURL = URL(string: "https://apt.procurs.us/bootstraps/1900/bootstrap-iphoneos-arm64.tar.zst")!
    static let bootstrapSHA256 = "8354c3aa1ecdad8ebc47d9a76dfca6f830a2b757278068bd33b98bf1d638a9cb"
    /// Минимум свободного места на томе: архив + staging + распакованная копия + Sileo.
    static let bootstrapRequiredFreeBytes: Int64 = 384 * 1024 * 1024

    let workDirectory: URL

    private var downloadSession: URLSession?
    private var downloadDelegate: SileoDownloadDelegate?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        workDirectory = base.appendingPathComponent("SileoInstaller", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    // MARK: Скачивание .deb

    /// Подготавливает официальный .deb Sileo: сначала из встроенного в приложение
    /// Data Set (офлайн, без сети), затем из кэша, и только если их нет — скачивает.
    func downloadPackage(progress: @escaping (Double) -> Void,
                         completion: @escaping (URL?, String?) -> Void) {
        let fileURL = workDirectory.appendingPathComponent("sileo-\(Self.packageVersion).deb")
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path),
           let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber,
           size.intValue > 1_000_000 {
            DiagnosticsManager.shared.log("[Installer] Sileo: используется локальный .deb \(fileURL.path) (\(size.intValue) байт)")
            progress(1.0)
            completion(fileURL, nil)
            return
        }
        if let asset = NSDataAsset(name: Self.embeddedPackageAsset) {
            let data = asset.data
            DispatchQueue.global(qos: .userInitiated).async {
                guard data.count >= 8, Data(data.prefix(8)) == Data("!<arch>\n".utf8) else {
                    DispatchQueue.main.async { completion(nil, "Встроенный Sileo .deb повреждён (нет сигнатуры ar)") }
                    return
                }
                let digest = Self.sha256Hex(data)
                guard digest == Self.packageSHA256 else {
                    DispatchQueue.main.async {
                        completion(nil, "SHA-256 встроенного .deb Sileo не совпал: \(digest)")
                    }
                    return
                }
                do {
                    try data.write(to: fileURL, options: .atomic)
                    DiagnosticsManager.shared.log("[Installer] Sileo: встроенный .deb подготовлен без сети (\(data.count) байт)")
                    DispatchQueue.main.async {
                        progress(1.0)
                        completion(fileURL, nil)
                    }
                } catch {
                    DispatchQueue.main.async {
                        completion(nil, "Не удалось сохранить встроенный .deb: \(error.localizedDescription)")
                    }
                }
            }
            return
        }
        let delegate = SileoDownloadDelegate()
        delegate.onProgress = { value in
            DispatchQueue.main.async { progress(value) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 900
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        downloadSession = session
        downloadDelegate = delegate
        delegate.onFinish = { [weak self] data, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.downloadSession = nil
                self.downloadDelegate = nil
                if let error = error {
                    completion(nil, "Сеть: \(error.localizedDescription)")
                    return
                }
                guard let data = data, data.count >= 8,
                      Data(data.prefix(8)) == Data("!<arch>\n".utf8) else {
                    completion(nil, "Сервер вернул не .deb (нет сигнатуры ar)")
                    return
                }
                let digest = Self.sha256Hex(data)
                guard digest == Self.packageSHA256 else {
                    completion(nil, "SHA-256 скачанного .deb не совпал: \(digest)")
                    return
                }
                let fileURL = self.workDirectory.appendingPathComponent("sileo-\(Self.packageVersion).deb")
                do {
                    try data.write(to: fileURL, options: .atomic)
                    completion(fileURL, nil)
                } catch {
                    completion(nil, "Не удалось сохранить .deb: \(error.localizedDescription)")
                }
            }
        }
        var request = URLRequest(url: Self.sileoPackageURL)
        request.timeoutInterval = 300
        delegate.start(request: request, session: session)
    }

    // MARK: Разбор ar-контейнера .deb

    static func arMembers(of data: Data) -> [(name: String, payload: Data)]? {
        guard data.count >= 8, Data(data.prefix(8)) == Data("!<arch>\n".utf8) else { return nil }
        var members: [(name: String, payload: Data)] = []
        var offset = 8
        let total = data.count
        while offset + 60 <= total {
            let header = data.subdata(in: offset..<(offset + 60))
            guard let text = String(data: header, encoding: .ascii), text.count >= 58 else { return nil }
            let nameField = String(text.prefix(16)).trimmingCharacters(in: .whitespaces)
            let sizeField = String(text.dropFirst(48).prefix(10)).trimmingCharacters(in: .whitespaces)
            guard let size = Int(sizeField), size >= 0 else { return nil }
            let name = nameField.hasSuffix("/") ? String(nameField.dropLast()) : nameField
            let start = offset + 60
            guard start + size <= total else { return nil }
            members.append((name: name, payload: data.subdata(in: start..<(start + size))))
            offset = start + size
            if size % 2 == 1 { offset += 1 }
        }
        return members
    }

    // MARK: Метаданные и контроль целостности .deb

    static func sha256Hex(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Распаковывает член .deb (data.tar.* / control.tar.*) по расширению суффикса.
    static func decompressTarMember(name: String, payload: Data) -> Data? {
        if name.hasSuffix(".gz") || name.hasSuffix(".tgz") {
            return gunzip(payload)
        }
        if name.hasSuffix(".xz") || name.hasSuffix(".txz") {
            return unxz(payload)
        }
        if name.hasSuffix(".zst") || name.hasSuffix(".zstd") {
            guard let raw = unzstd([UInt8](payload)), !raw.isEmpty else { return nil }
            return Data(raw)
        }
        if name.hasSuffix(".tar") {
            return payload
        }
        return nil
    }

    /// Распаковывает tar-член (zstd/zst, xz, gzip или несжатый tar) сразу в файл
    /// на диске, частями по 4 МБ: распакованный Procursus tar (~103 МБ) не
    /// держится в памяти целиком, а читается потом с диска при извлечении.
    static func decompressTarToFile(name: String, payload: Data, destination: URL,
                                    log: (String) -> Void) -> Bool {
        let bytes: [UInt8]
        if name.hasSuffix(".zst") || name.hasSuffix(".zstd") {
            guard let raw = unzstd([UInt8](payload)), !raw.isEmpty else { return false }
            bytes = raw
        } else if let decoded = decompressTarMember(name: name, payload: payload), !decoded.isEmpty {
            bytes = [UInt8](decoded)
        } else {
            return false
        }
        let fm = FileManager.default
        fm.createFile(atPath: destination.path, contents: nil, attributes: nil)
        guard let handle = try? FileHandle(forWritingTo: destination) else {
            log("bootstrap: файл tar не открыт для записи: \(destination.path)")
            return false
        }
        defer { try? handle.close() }
        do {
            let chunk = 4 << 20
            var index = 0
            while index < bytes.count {
                let end = min(index + chunk, bytes.count)
                try handle.write(contentsOf: Data(bytes[index..<end]))
                index = end
            }
        } catch {
            log("bootstrap: tar не записан: \(error.localizedDescription)")
            return false
        }
        return true
    }

    /// Текущий phys_footprint процесса в МБ (для журнала — видно, близко ли jetsam).
    static func memoryFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        let count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size /
                                           MemoryLayout<natural_t>.size)
        var countVar = count
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &countVar)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    /// Находит обычный файл с указанным нормализованным путём в tar-архиве.
    static func tarEntry(named wanted: String, in data: Data) -> Data? {
        var offset = 0
        let total = data.count
        var longName: String?
        var paxPath: String?
        while offset + 512 <= total {
            let h = [UInt8](data.subdata(in: offset..<(offset + 512)))
            if h.allSatisfy({ $0 == 0 }) { break }
            let rawName = tarString(h, 0, 100)
            let size = tarOctal(h, 124, 12) ?? 0
            let type = h[156]
            let prefix = tarString(h, 345, 155)
            let payloadStart = offset + 512
            guard payloadStart + size <= total else { return nil }
            let payload = data.subdata(in: payloadStart..<(payloadStart + size))
            offset = payloadStart + ((size + 511) / 512) * 512

            if type == 76 {
                longName = String(data: payload, encoding: .utf8)?
                    .replacingOccurrences(of: "\0", with: "")
                continue
            }
            if type == 120 || type == 103 {
                if let s = String(data: payload, encoding: .utf8) {
                    for line in s.split(separator: "\n") {
                        if let range = line.range(of: " path=") {
                            paxPath = String(line[range.upperBound...])
                        }
                    }
                }
                continue
            }
            var entryName = prefix.isEmpty ? rawName : prefix + "/" + rawName
            if let name = longName { entryName = name; longName = nil }
            if let name = paxPath { entryName = name; paxPath = nil }
            guard let rel = normalizeTarPath(entryName), rel == wanted else { continue }
            if type == 48 || type == 0 {
                return payload
            }
        }
        return nil
    }

    /// Разбирает DEBIAN/control (строки «Key: Value») в словарь.
    static func parseControl(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, fields[key] == nil else { continue }
            fields[key] = value
        }
        return fields
    }

    /// Проверяет control.tar(.xz/.gz) до распаковки data.tar: имя пакета и архитектура
    /// должны совпадать с ожидаемым официальным Sileo. Возвращает текст ошибки или nil.
    static func verifyControl(members: [(name: String, payload: Data)],
                              log: (String) -> Void) -> String? {
        guard let controlMember = members.first(where: { $0.name.hasPrefix("control.tar") }) else {
            return "В .deb нет члена control.tar — метаданные пакета не проверены"
        }
        guard let controlTar = decompressTarMember(name: controlMember.name,
                                                   payload: controlMember.payload),
              let controlData = tarEntry(named: "control", in: controlTar),
              let text = String(data: controlData, encoding: .utf8) else {
            return "Не удалось прочитать control из \(controlMember.name)"
        }
        let fields = parseControl(text)
        let package = fields["Package"] ?? "?"
        let version = fields["Version"] ?? "?"
        let architecture = fields["Architecture"] ?? "?"
        log("control: Package=\(package) Version=\(version) Architecture=\(architecture)")
        guard package == packageIdentifier else {
            return "Неожиданный пакет в .deb: \(package) вместо \(packageIdentifier)"
        }
        guard architecture == expectedArchitecture else {
            return "Неожиданная архитектура пакета: \(architecture) вместо \(expectedArchitecture)"
        }
        if version != packageVersion {
            log("предупреждение: версия в control \(version), ожидалась \(packageVersion)")
        }
        return nil
    }

    // MARK: Распаковка data.tar в staging

    func unpackPackage(at debURL: URL,
                       log: @escaping (String) -> Void,
                       completion: @escaping (URL?, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.unpackPackageSync(at: debURL, log: log)
            DispatchQueue.main.async { completion(result.0, result.1) }
        }
    }

    private func unpackPackageSync(at debURL: URL, log: (String) -> Void) -> (URL?, String?) {
        do {
            let data = try Data(contentsOf: debURL)
            guard let members = Self.arMembers(of: data) else {
                return (nil, "Не удалось разобрать ar-контейнер .deb")
            }
            log("deb: \(data.count) байт; члены ar: \(members.map { $0.name }.joined(separator: ", "))")
            if let controlError = Self.verifyControl(members: members, log: log) {
                return (nil, controlError)
            }
            guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
                return (nil, "В .deb нет члена data.tar")
            }
            let tarData: Data
            if dataMember.name.hasSuffix(".gz") {
                guard let inflated = Self.gunzip(dataMember.payload) else {
                    return (nil, "gzip data.tar не распаковался")
                }
                tarData = inflated
            } else if dataMember.name.hasSuffix(".xz") {
                let bytes = [UInt8](dataMember.payload)
                guard let inflated = Self.unxz(dataMember.payload), !inflated.isEmpty else {
                    return (nil, "xz-поток data.tar.xz не декодировался (LZMA2)")
                }
                log("xz: \(bytes.count) → \(inflated.count) байт (LZMA2)")
                tarData = inflated
            } else if dataMember.name.hasSuffix(".zst") {
                let bytes = [UInt8](dataMember.payload)
                guard let raw = Self.unzstd(bytes), !raw.isEmpty else {
                    return (nil, "zstd-поток data.tar.zst не декодировался")
                }
                log("zstd: \(bytes.count) → \(raw.count) байт")
                tarData = Data(raw)
            } else if dataMember.name.hasSuffix(".tar") {
                tarData = dataMember.payload
            } else {
                let suffix = dataMember.name.replacingOccurrences(of: "data.tar", with: "")
                return (nil, "Сжатие data.tar\(suffix) пока не поддерживается (поддерживаются xz, gzip, zstd и несжатый tar)")
            }
            log("\(dataMember.name): \(dataMember.payload.count) байт → tar \(tarData.count) байт")
            let staging = self.workDirectory.appendingPathComponent("staging", isDirectory: true)
            try? FileManager.default.removeItem(at: staging)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let files = try Self.extractTar(tarData, into: staging, log: log)
            log("staging готов: \(files) файлов")
            return (staging, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    // MARK: gzip и xz (через Compression framework)

    static func gunzip(_ gz: Data) -> Data? {
        let bytes = [UInt8](gz)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var pos = 10
        if flags & 0x04 != 0 {
            guard pos + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8)
            pos += 2 + xlen
        }
        if flags & 0x08 != 0 {
            while pos < bytes.count, bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x10 != 0 {
            while pos < bytes.count, bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x02 != 0 { pos += 2 }
        guard pos < bytes.count else { return nil }
        return inflateRawDeflate(Data(bytes[pos...]))
    }

    static func inflateRawDeflate(_ input: Data) -> Data? {
        return decompress(input, algorithm: COMPRESSION_ZLIB)
    }

    /// Разжимает поток .xz (LZMA2 в контейнере xz) чистым Swift-декодером
    /// (порт XZ for Java): проверен на официальном Sileo 2.5.1 — вывод
    /// побайтно совпадает с эталонным декодером.
    static func unxz(_ xz: Data) -> Data? {
        guard let raw = unxz([UInt8](xz)), !raw.isEmpty else { return nil }
        return Data(raw)
    }

    /// Потоковая распаковка через libcompression: COMPRESSION_ZLIB — сырой
    /// DEFLATE (RFC 1951).
    static func decompress(_ input: Data, algorithm: compression_algorithm) -> Data? {
        guard !input.isEmpty else { return nil }
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { scratch.deallocate() }
        var stream = compression_stream(dst_ptr: scratch, dst_size: 0,
                                        src_ptr: UnsafePointer(scratch), src_size: 0,
                                        state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }
        let chunk = 64 * 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }
        var output = Data()
        var status = COMPRESSION_STATUS_OK
        var failed = false
        input.withUnsafeBytes { raw in
            guard let srcBase = raw.bindMemory(to: UInt8.self).baseAddress else {
                failed = true
                return
            }
            stream.src_ptr = srcBase
            stream.src_size = input.count
            while true {
                stream.dst_ptr = dst
                stream.dst_size = chunk
                let srcBefore = stream.src_size
                status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.dst_size
                if produced > 0 {
                    output.append(dst, count: produced)
                }
                if status == COMPRESSION_STATUS_END { break }
                if status == COMPRESSION_STATUS_ERROR {
                    failed = true
                    break
                }
                // COMPRESSION_STATUS_OK без прогресса — не зацикливаемся на обрезанных данных.
                if produced == 0 && stream.src_size == srcBefore { break }
            }
        }
        if failed { return nil }
        if status != COMPRESSION_STATUS_END && status != COMPRESSION_STATUS_OK { return nil }
        return output
    }

    // MARK: tar

    private static func tarString(_ header: [UInt8], _ start: Int, _ length: Int) -> String {
        let end = min(start + length, header.count)
        guard start < end else { return "" }
        let bytes = header[start..<end].prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static func tarOctal(_ header: [UInt8], _ start: Int, _ length: Int) -> Int? {
        let end = min(start + length, header.count)
        guard start < end else { return nil }
        var text = ""
        for b in header[start..<end] {
            if b == 0 || b == 32 { continue }
            text.append(Character(UnicodeScalar(b)))
        }
        return text.isEmpty ? nil : Int(text, radix: 8)
    }

    private static func normalizeTarPath(_ raw: String) -> String? {
        var path = raw
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasPrefix("/") { path.removeFirst(1) }
        if path == "var" || path == "var/jb" { return nil }
        if path.hasPrefix("var/jb/") { path = String(path.dropFirst("var/jb/".count)) }
        if path.isEmpty { return nil }
        let comps = path.split(separator: "/")
        if comps.contains(where: { $0 == ".." }) { return nil }
        return comps.joined(separator: "/")
    }

    /// Извлекает tar в каталог root; пути вида var/jb/... трактуются относительно /var/jb.
    static func extractTar(_ data: Data, into root: URL, log: (String) -> Void,
                           progress: ((Double) -> Void)? = nil) throws -> Int {
        let fm = FileManager.default
        var offset = 0
        let total = data.count
        var files = 0
        var dirs = 0
        var longName: String?
        var paxPath: String?
        var lastReported = -1.0
        while offset + 512 <= total {
            if let progress = progress {
                let fraction = min(1.0, Double(offset) / Double(max(total, 1)))
                if fraction - lastReported >= 0.02 {
                    lastReported = fraction
                    progress(fraction)
                }
            }
            let headerData = data.subdata(in: offset..<(offset + 512))
            let h = [UInt8](headerData)
            if h.allSatisfy({ $0 == 0 }) { break }

            let rawName = tarString(h, 0, 100)
            let mode = tarOctal(h, 100, 8) ?? 0o644
            let size = tarOctal(h, 124, 12) ?? 0
            let type = h[156]
            let linkName = tarString(h, 157, 100)
            let prefix = tarString(h, 345, 155)

            let payloadStart = offset + 512
            guard payloadStart + size <= total else {
                throw NSError(domain: "SileoInstaller", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Обрезанный tar: запись выходит за пределы архива"])
            }
            let payload = data.subdata(in: payloadStart..<(payloadStart + size))
            offset = payloadStart + ((size + 511) / 512) * 512

            // GNU longname (L = 76) и PAX-заголовки (x = 120, g = 103)
            if type == 76 {
                if let s = String(data: payload, encoding: .utf8) {
                    longName = s.replacingOccurrences(of: "\0", with: "")
                }
                continue
            }
            if type == 120 || type == 103 {
                if let s = String(data: payload, encoding: .utf8) {
                    for line in s.split(separator: "\n") {
                        if let range = line.range(of: " path=") {
                            paxPath = String(line[range.upperBound...])
                        }
                    }
                }
                continue
            }

            var entryName = prefix.isEmpty ? rawName : prefix + "/" + rawName
            if let name = longName { entryName = name; longName = nil }
            if let name = paxPath { entryName = name; paxPath = nil }
            guard let relPath = normalizeTarPath(entryName) else { continue }
            let destination = root.appendingPathComponent(relPath)

            switch type {
            case 48, 0: // '0' — обычный файл, 0 — старый формат
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try payload.write(to: destination, options: .atomic)
                try? fm.setAttributes([.posixPermissions: NSNumber(value: mode & 0o7777)],
                                      ofItemAtPath: destination.path)
                files += 1
            case 53: // '5' — каталог
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                dirs += 1
            case 50: // '2' — символическая ссылка
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: linkName)
                files += 1
            case 49: // '1' — жёсткая ссылка: копируем уже распакованную цель
                if let targetRel = normalizeTarPath(linkName) {
                    let src = root.appendingPathComponent(targetRel)
                    try? fm.removeItem(at: destination)
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.copyItem(at: src, to: destination)
                    files += 1
                }
            default:
                break
            }
        }
        log("tar: файлов \(files), каталогов \(dirs)")
        return files
    }

    /// Потоковая распаковка tar из файла: читает архив блоками и пишет файлы
    /// сразу на диск. Не держит 100+ МБ tar в памяти: при активной сессии
    /// Terminus jetsam-убийство приложения без krw_deinit роняет ядро и
    /// устройство перезагружается.
    static func extractTarFile(at url: URL, into root: URL, log: (String) -> Void,
                               progress: (Double) -> Void) throws -> Int {
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let total = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard total > 0 else {
            throw NSError(domain: "SileoInstaller", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Пустой tar"])
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var consumed = 0
        var files = 0
        var dirs = 0
        var entryIndex = 0
        var longName: String?
        var paxPath: String?
        var lastReported = -1.0

        func readExact(_ count: Int) throws -> Data {
            var result = Data()
            if count <= 0 { return result }
            while result.count < count {
                guard let chunk = try handle.read(upToCount: count - result.count),
                      !chunk.isEmpty else {
                    throw NSError(domain: "SileoInstaller", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "Обрезанный tar"])
                }
                result.append(chunk)
            }
            return result
        }
        func skip(_ count: Int) throws {
            var remaining = count
            while remaining > 0 {
                let step = min(remaining, 1 << 20)
                guard let chunk = try handle.read(upToCount: step), !chunk.isEmpty else {
                    throw NSError(domain: "SileoInstaller", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "Обрезанный tar"])
                }
                remaining -= chunk.count
            }
        }
        func copyPayload(to destination: URL, size: Int) throws {
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
            guard fm.createFile(atPath: destination.path, contents: nil) else {
                throw NSError(domain: "SileoInstaller", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Не удалось создать \(destination.path)"])
            }
            let out = try FileHandle(forWritingTo: destination)
            defer { try? out.close() }
            var remaining = size
            while remaining > 0 {
                let chunk = try readExact(min(remaining, 64 * 1024))
                try out.write(contentsOf: chunk)
                remaining -= chunk.count
            }
            try out.synchronize()
        }

        while consumed + 512 <= total {
            let fraction = min(1.0, Double(consumed) / Double(max(total, 1)))
            if fraction - lastReported >= 0.02 {
                lastReported = fraction
                progress(fraction)
            }
            let header = try autoreleasepool { try readExact(512) }
            consumed += 512
            let h = [UInt8](header)
            if h.allSatisfy({ $0 == 0 }) { break }
            entryIndex += 1
            if entryIndex % 200 == 0 {
                log("tar: записей \(entryIndex), смещение \(consumed)/\(total)")
            }
            let rawName = tarString(h, 0, 100)
            let mode = tarOctal(h, 100, 8) ?? 0o644
            let size = tarOctal(h, 124, 12) ?? 0
            let type = h[156]
            let linkName = tarString(h, 157, 100)
            let prefix = tarString(h, 345, 155)
            guard size <= total - consumed else {
                throw NSError(domain: "SileoInstaller", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Обрезанный tar: запись выходит за пределы архива"])
            }
            let padded = ((size + 511) / 512) * 512
            if type == 76 {
                let payload = try readExact(size)
                if let s = String(data: payload, encoding: .utf8) {
                    longName = s.replacingOccurrences(of: "\0", with: "")
                }
                try skip(padded - size)
                consumed += padded
                continue
            }
            if type == 120 || type == 103 {
                let payload = try readExact(size)
                if let s = String(data: payload, encoding: .utf8) {
                    for line in s.split(separator: "\n") {
                        if let range = line.range(of: " path=") {
                            paxPath = String(line[range.upperBound...])
                        }
                    }
                }
                try skip(padded - size)
                consumed += padded
                continue
            }
            var entryName = prefix.isEmpty ? rawName : prefix + "/" + rawName
            if let name = longName { entryName = name; longName = nil }
            if let name = paxPath { entryName = name; paxPath = nil }
            var payloadConsumed = false
            try autoreleasepool {
                guard let relPath = normalizeTarPath(entryName) else { return }
                let destination = root.appendingPathComponent(relPath)
                switch type {
                case 48, 0:
                    try copyPayload(to: destination, size: size)
                    try? fm.setAttributes([.posixPermissions: NSNumber(value: mode & 0o7777)],
                                          ofItemAtPath: destination.path)
                    payloadConsumed = true
                    files += 1
                case 53:
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    dirs += 1
                case 50:
                    try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try? fm.removeItem(at: destination)
                    try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: linkName)
                    files += 1
                case 49:
                    if let targetRel = normalizeTarPath(linkName) {
                        let src = root.appendingPathComponent(targetRel)
                        try? fm.removeItem(at: destination)
                        try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
                        try? fm.copyItem(at: src, to: destination)
                        files += 1
                    }
                default:
                    break
                }
            }
            if !payloadConsumed { try skip(size) }
            consumed += size
            try skip(padded - size)
            consumed += padded - size
        }
        log("tar: файлов \(files), каталогов \(dirs)")
        return files
    }

    // MARK: Раскладка в /var/jb

    /// Результат установки: при недоступности /var/jb файлы честно
    /// раскладываются в резервный каталог внутри контейнера приложения.
    struct InstallOutcome {
        let success: Bool
        let installRoot: String
        let usedFallback: Bool
        /// Причина ошибки или причина перехода на резервный каталог.
        let message: String?
    }

    /// Резервный корень в Documents приложения (виден в Files благодаря UIFileSharingEnabled).
    static var fallbackInstallRoot: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return docs.appendingPathComponent("jbroot", isDirectory: true)
    }

    func installToJB(stagingDir: URL,
                     log: @escaping (String) -> Void,
                     completion: @escaping (InstallOutcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.performInstall(stagingDir: stagingDir, log: log)
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    // MARK: Procursus bootstrap (dpkg, apt, coreutils)

    /// Установлен ли rootless Procursus bootstrap в /var/jb: есть dpkg и apt-get.
    func isBootstrapInstalled() -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: "\(Self.installRoot)/usr/bin/dpkg")
            && fm.fileExists(atPath: "\(Self.installRoot)/usr/bin/apt-get")
    }

    /// Корень, в котором уже лежит установленный Sileo.app (Info.plist и бинарник),
    /// или nil, если Sileo не установлен. Нужен для продолжения установки после сбоя.
    func installedSileoRoot() -> String? {
        let fm = FileManager.default
        for root in [Self.installRoot, Self.fallbackInstallRoot.path] {
            let bundle = "\(root)/Applications/Sileo.app"
            if fm.fileExists(atPath: "\(bundle)/Info.plist"),
               fm.fileExists(atPath: "\(bundle)/Sileo") {
                return root
            }
        }
        return nil
    }

    // MARK: Проверка и восстановление установки

    struct InstallCheckItem {
        let title: String
        let passed: Bool
        let detail: String
    }

    struct InstallCheckReport {
        let root: String?
        let items: [InstallCheckItem]
        let missingBootstrapFiles: [String]
        let missingSileoFiles: [String]
        let cdhashMismatch: Bool
        let bootstrapArchiveURL: URL?
        let packageArchiveURL: URL?

        var needsRestore: Bool {
            !missingBootstrapFiles.isEmpty || !missingSileoFiles.isEmpty || cdhashMismatch
        }

        var canRestore: Bool {
            (!missingBootstrapFiles.isEmpty && bootstrapArchiveURL != nil) ||
            ((!missingSileoFiles.isEmpty || cdhashMismatch) && packageArchiveURL != nil)
        }

        /// Чего не хватает для восстановления без повторной загрузки.
        var missingArchivesNote: String? {
            var notes: [String] = []
            if !missingBootstrapFiles.isEmpty && bootstrapArchiveURL == nil {
                notes.append("архив Procursus bootstrap (procursus-\(SileoInstaller.bootstrapVersion).tar.zst) не найден")
            }
            if (!missingSileoFiles.isEmpty || cdhashMismatch) && packageArchiveURL == nil {
                notes.append("скачанный .deb Sileo (sileo-\(SileoInstaller.packageVersion).deb) не найден")
            }
            return notes.isEmpty ? nil : notes.joined(separator: "; ")
        }
    }

    struct RestoreOutcome {
        let success: Bool
        let message: String
    }

    /// Проверяет реальные файлы установки в /var/jb или Documents/jbroot:
    /// dpkg, apt-get, Sileo.app, право на исполнение, владельца root:wheel и
    /// cdhash установленного Sileo против скачанного .deb.
    func checkInstallation() -> InstallCheckReport {
        let fm = FileManager.default
        let roots = [Self.installRoot, Self.fallbackInstallRoot.path]
        func hasAnyInstall(_ root: String) -> Bool {
            fm.fileExists(atPath: root + "/usr/bin/dpkg") ||
            fm.fileExists(atPath: root + "/usr/bin/apt-get") ||
            fm.fileExists(atPath: root + "/Applications/Sileo.app")
        }
        let chosenRoot = roots.first(where: hasAnyInstall)
        let root = chosenRoot ?? Self.installRoot
        func notFound(_ name: String) -> String {
            if let chosen = chosenRoot {
                return "не найден в \(chosen)"
            }
            return "не найден ни в \(roots[0]), ни в \(roots[1])"
        }

        var items: [InstallCheckItem] = []
        var missingBootstrap: [String] = []
        var missingSileo: [String] = []

        let dpkgPath = root + "/usr/bin/dpkg"
        let aptPath = root + "/usr/bin/apt-get"
        let appPath = root + "/Applications/Sileo.app"
        let infoPath = appPath + "/Info.plist"
        let sileoPath = appPath + "/Sileo"

        let dpkgExists = fm.fileExists(atPath: dpkgPath)
        if !dpkgExists { missingBootstrap.append("usr/bin/dpkg") }
        items.append(InstallCheckItem(title: "usr/bin/dpkg", passed: dpkgExists,
                                      detail: dpkgExists ? "найден: \(dpkgPath)" : notFound("usr/bin/dpkg")))

        let aptExists = fm.fileExists(atPath: aptPath)
        if !aptExists { missingBootstrap.append("usr/bin/apt-get") }
        items.append(InstallCheckItem(title: "usr/bin/apt-get", passed: aptExists,
                                      detail: aptExists ? "найден: \(aptPath)" : notFound("usr/bin/apt-get")))

        let infoExists = fm.fileExists(atPath: infoPath)
        let binaryExists = fm.fileExists(atPath: sileoPath)
        let appFound = infoExists && binaryExists
        if !appFound { missingSileo.append("Applications/Sileo.app") }
        let appDetail: String
        if appFound {
            appDetail = "найден: \(appPath) (Info.plist и Sileo)"
        } else if fm.fileExists(atPath: appPath) {
            var missingParts: [String] = []
            if !infoExists { missingParts.append("Info.plist") }
            if !binaryExists { missingParts.append("Sileo") }
            appDetail = "бандл \(appPath) неполный: нет \(missingParts.joined(separator: ", "))"
        } else {
            appDetail = notFound("Applications/Sileo.app")
        }
        items.append(InstallCheckItem(title: "Applications/Sileo.app", passed: appFound, detail: appDetail))

        // Право на исполнение и владелец: dpkg, apt-get и бинарник Sileo.
        let executables: [(name: String, path: String)] = [
            ("usr/bin/dpkg", dpkgPath),
            ("usr/bin/apt-get", aptPath),
            ("Applications/Sileo.app/Sileo", sileoPath),
        ]
        var notExecutable: [String] = []
        var missingExecutables: [String] = []
        for target in executables {
            if !fm.fileExists(atPath: target.path) {
                missingExecutables.append(target.name)
            } else if !Self.hasExecutePermission(target.path) {
                notExecutable.append(target.name)
            }
        }
        let execOK = notExecutable.isEmpty && missingExecutables.isEmpty
        var execParts: [String] = []
        if !notExecutable.isEmpty {
            execParts.append("нет права на исполнение: \(notExecutable.joined(separator: ", "))")
        }
        if !missingExecutables.isEmpty {
            execParts.append("файлы отсутствуют: \(missingExecutables.joined(separator: ", "))")
        }
        items.append(InstallCheckItem(title: "Право на исполнение", passed: execOK,
                                      detail: execOK ? "dpkg, apt-get и Sileo исполняемые"
                                                     : execParts.joined(separator: "; ")))

        var wrongOwners: [String] = []
        var ownedCount = 0
        for target in executables where fm.fileExists(atPath: target.path) {
            ownedCount += 1
            guard let attrs = try? fm.attributesOfItem(atPath: target.path),
                  let owner = attrs[.ownerAccountID] as? NSNumber,
                  let group = attrs[.groupOwnerAccountID] as? NSNumber else {
                wrongOwners.append("\(target.name): владелец не определён")
                continue
            }
            if owner.intValue != 0 || group.intValue != 0 {
                let ownerName = (attrs[.ownerAccountName] as? String) ?? "\(owner.intValue)"
                let groupName = (attrs[.groupOwnerAccountName] as? String) ?? "\(group.intValue)"
                wrongOwners.append("\(target.name): \(ownerName):\(groupName) (\(owner.intValue):\(group.intValue))")
            }
        }
        let ownerOK: Bool
        let ownerDetail: String
        if ownedCount == 0 {
            ownerOK = false
            ownerDetail = "файлы не найдены — владелец не проверен"
        } else if wrongOwners.isEmpty {
            ownerOK = true
            ownerDetail = "root:wheel у dpkg, apt-get и Sileo"
        } else {
            ownerOK = false
            ownerDetail = "не root:wheel: \(wrongOwners.joined(separator: ", "))"
        }
        items.append(InstallCheckItem(title: "Владелец root:wheel", passed: ownerOK, detail: ownerDetail))

        // cdhash установленного Sileo против скачанного .deb.
        let debURL = workDirectory.appendingPathComponent("sileo-\(Self.packageVersion).deb")
        let debExists = fm.fileExists(atPath: debURL.path)
        var cdhashMismatch = false
        let cdhashTitle = "cdhash Sileo (установленный / .deb)"
        let cdhashItem: InstallCheckItem
        if !binaryExists {
            cdhashItem = InstallCheckItem(title: cdhashTitle, passed: false,
                                          detail: "установленный Sileo не найден")
        } else {
            let installed = BinaryCodeSignature.inspect(binaryAt: sileoPath)
            if let installedInfo = installed.info {
                let installedHex = Self.hexString(installedInfo.cdhash20)
                if !debExists {
                    cdhashItem = InstallCheckItem(title: cdhashTitle, passed: false,
                                                  detail: "установленный cdhash \(installedHex); скачанный .deb не найден — сравнение невозможно")
                } else {
                    let expected = Self.sileoBinaryFromDeb(debURL: debURL)
                    if let expectedInfo = expected.info {
                        let expectedHex = Self.hexString(expectedInfo.cdhash20)
                        if expectedInfo.cdhash20 == installedInfo.cdhash20 {
                            cdhashItem = InstallCheckItem(title: cdhashTitle, passed: true,
                                                          detail: "совпадает с .deb: \(installedHex)")
                        } else {
                            cdhashMismatch = true
                            cdhashItem = InstallCheckItem(title: cdhashTitle, passed: false,
                                                          detail: "не совпадает: установленный \(installedHex), в .deb \(expectedHex)")
                        }
                    } else {
                        cdhashMismatch = true
                        cdhashItem = InstallCheckItem(title: cdhashTitle, passed: false,
                                                      detail: "cdhash из .deb не вычислен: \(expected.error ?? "ошибка")")
                    }
                }
            } else {
                cdhashMismatch = debExists
                cdhashItem = InstallCheckItem(title: cdhashTitle, passed: false,
                                              detail: "cdhash установленного Sileo не вычислен: \(installed.error ?? "ошибка")")
            }
        }
        items.append(cdhashItem)

        let bootstrapArchive = workDirectory.appendingPathComponent("procursus-\(Self.bootstrapVersion).tar.zst")
        let bootstrapURL = fm.fileExists(atPath: bootstrapArchive.path) ? bootstrapArchive : nil
        let packageURL = debExists ? debURL : nil
        return InstallCheckReport(root: chosenRoot, items: items,
                                  missingBootstrapFiles: missingBootstrap,
                                  missingSileoFiles: missingSileo,
                                  cdhashMismatch: cdhashMismatch,
                                  bootstrapArchiveURL: bootstrapURL,
                                  packageArchiveURL: packageURL)
    }

    /// Восстанавливает недостающие файлы bootstrap и Sileo из уже скачанных
    /// архивов (без повторной загрузки из сети) и честно возвращает результат.
    func restoreInstallation(from report: InstallCheckReport,
                             log: @escaping (String) -> Void,
                             completion: @escaping (RestoreOutcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.performRestore(report: report, log: log)
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    private func performRestore(report: InstallCheckReport, log: @escaping (String) -> Void) -> RestoreOutcome {
        let needBootstrap = !report.missingBootstrapFiles.isEmpty
        let needSileo = !report.missingSileoFiles.isEmpty || report.cdhashMismatch
        guard needBootstrap || needSileo else {
            return RestoreOutcome(success: true, message: "Файлы на месте — восстанавливать нечего.")
        }
        log("восстановление: bootstrap=\(needBootstrap ? "да" : "нет"), Sileo=\(needSileo ? "да" : "нет")")
        var restored: [String] = []
        var errors: [String] = []

        if needBootstrap {
            if let archive = report.bootstrapArchiveURL {
                log("восстановление bootstrap из \(archive.lastPathComponent)…")
                let outcome = performBootstrapInstall(archiveURL: archive, log: { log($0) }) { _ in }
                if outcome.success {
                    restored.append("bootstrap (\(outcome.installRoot))")
                    log("восстановление bootstrap: файлы разложены в \(outcome.installRoot)")
                } else {
                    let reason = outcome.message ?? "ошибка установки bootstrap"
                    errors.append("bootstrap: \(reason)")
                    log("восстановление bootstrap: ошибка — \(reason)")
                }
            } else {
                let reason = "скачанный архив bootstrap (procursus-\(Self.bootstrapVersion).tar.zst) не найден"
                errors.append(reason)
                log("восстановление bootstrap: \(reason)")
            }
        }

        if needSileo {
            if let debURL = report.packageArchiveURL {
                log("восстановление Sileo из \(debURL.lastPathComponent)…")
                let unpacked = unpackPackageSync(at: debURL, log: { log($0) })
                if let error = unpacked.1 {
                    errors.append("Sileo: \(error)")
                    log("восстановление Sileo: распаковка не удалась — \(error)")
                } else if let staging = unpacked.0 {
                    let outcome = performInstall(stagingDir: staging, log: { log($0) })
                    if outcome.success {
                        restored.append("Sileo (\(outcome.installRoot))")
                        log("восстановление Sileo: файлы разложены в \(outcome.installRoot)")
                    } else {
                        let reason = outcome.message ?? "ошибка установки Sileo"
                        errors.append("Sileo: \(reason)")
                        log("восстановление Sileo: ошибка — \(reason)")
                    }
                }
            } else {
                let reason = "скачанный .deb Sileo (sileo-\(Self.packageVersion).deb) не найден"
                errors.append(reason)
                log("восстановление Sileo: \(reason)")
            }
        }

        if errors.isEmpty {
            let message = restored.isEmpty
                ? "Восстановление завершено."
                : "Восстановлено: \(restored.joined(separator: ", "))."
            return RestoreOutcome(success: true, message: message)
        }
        let prefix = restored.isEmpty ? "" : "Восстановлено: \(restored.joined(separator: ", ")). "
        return RestoreOutcome(success: false, message: prefix + "Ошибки: " + errors.joined(separator: "; "))
    }

    private static func hasExecutePermission(_ path: String) -> Bool {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let permissions = attrs[.posixPermissions] as? NSNumber {
            return (permissions.intValue & 0o111) != 0
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    private static func hexString(_ data: Data) -> String {
        return data.map { String(format: "%02x", $0) }.joined()
    }

    /// cdhash бинарника Sileo внутри скачанного .deb (для сверки с установленным).
    private static func sileoBinaryFromDeb(debURL: URL) -> (info: BinaryCodeSignature.Info?, error: String?) {
        let data: Data
        do {
            data = try Data(contentsOf: debURL)
        } catch {
            return (nil, "не удалось прочитать .deb: \(cleanError(error))")
        }
        guard let members = arMembers(of: data) else { return (nil, "не разобран ar-контейнер .deb") }
        guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
            return (nil, "в .deb нет члена data.tar")
        }
        guard let tarData = decompressTarMember(name: dataMember.name, payload: dataMember.payload) else {
            return (nil, "\(dataMember.name) не распаковался")
        }
        guard let binary = tarEntry(named: "Applications/Sileo.app/Sileo", in: tarData) else {
            return (nil, "в data.tar нет Applications/Sileo.app/Sileo")
        }
        return BinaryCodeSignature.inspect(binaryData: binary, label: "Sileo из .deb")
    }

    /// Свободное место на томе для пути (по ближайшему существующему каталогу).
    static func availableBytes(forPath path: String) -> Int64? {
        let fm = FileManager.default
        var url = URL(fileURLWithPath: path)
        while !fm.fileExists(atPath: url.path) && url.path != "/" {
            url = url.deletingLastPathComponent()
        }
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                               .volumeAvailableCapacityKey]) else {
            return nil
        }
        if let capacity = values.volumeAvailableCapacityForImportantUsage { return capacity }
        if let capacity = values.volumeAvailableCapacity { return Int64(capacity) }
        return nil
    }

    /// Скачивает официальный Procursus bootstrap (.tar.zst, apt.procurs.us),
    /// проверяет сигнатуру zstd и SHA-256 архива и сохраняет файл в рабочий каталог.
    /// Длинные таймауты и до трёх попыток: на мобильной сети загрузка 20 МБ
    /// может занимать несколько минут.
    func downloadBootstrap(progress: @escaping (Double) -> Void,
                           completion: @escaping (URL?, String?) -> Void) {
        let fileURL = workDirectory.appendingPathComponent("procursus-\(Self.bootstrapVersion).tar.zst")
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path),
           let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber,
           size.intValue > 10_000_000 {
            DiagnosticsManager.shared.log("[Installer] bootstrap: используется локальный архив \(fileURL.path) (\(size.intValue) байт)")
            progress(1.0)
            completion(fileURL, nil)
            return
        }
        if let asset = NSDataAsset(name: Self.embeddedBootstrapAsset) {
            let data = asset.data
            DispatchQueue.global(qos: .userInitiated).async {
                let magic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
                guard data.count > 8, Array(data.prefix(4)) == magic else {
                    DispatchQueue.main.async { completion(nil, "Встроенный Procursus bootstrap повреждён (нет сигнатуры zstd)") }
                    return
                }
                let digest = Self.sha256Hex(data)
                guard digest == Self.bootstrapSHA256 else {
                    DispatchQueue.main.async {
                        completion(nil, "SHA-256 встроенного bootstrap не совпал: \(digest)")
                    }
                    return
                }
                do {
                    try data.write(to: fileURL, options: .atomic)
                    DiagnosticsManager.shared.log("[Installer] bootstrap: встроенный архив подготовлен без сети (\(data.count) байт)")
                    DispatchQueue.main.async {
                        progress(1.0)
                        completion(fileURL, nil)
                    }
                } catch {
                    DispatchQueue.main.async {
                        completion(nil, "Не удалось сохранить встроенный bootstrap: \(error.localizedDescription)")
                    }
                }
            }
            return
        }
        downloadBootstrapAttempt(1, maxAttempts: 3, progress: progress, completion: completion)
    }

    private func downloadBootstrapAttempt(_ attempt: Int, maxAttempts: Int,
                                          progress: @escaping (Double) -> Void,
                                          completion: @escaping (URL?, String?) -> Void) {
        let delegate = SileoDownloadDelegate()
        var lastLoggedPercent = -1
        delegate.onProgress = { value in
            DispatchQueue.main.async { progress(value) }
            let percent = Int(value * 100)
            if percent >= lastLoggedPercent + 20 {
                lastLoggedPercent = percent
                DiagnosticsManager.shared.log("[Installer] bootstrap: загружено \(percent)%")
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        downloadSession = session
        downloadDelegate = delegate
        delegate.onFinish = { [weak self] data, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.downloadSession = nil
                self.downloadDelegate = nil
                if let error = error {
                    let reason = "Сеть (bootstrap): \(error.localizedDescription)"
                    if attempt < maxAttempts {
                        DiagnosticsManager.shared.log("[Installer] bootstrap: попытка \(attempt) не удалась: \(reason). Повтор…")
                        self.downloadBootstrapAttempt(attempt + 1, maxAttempts: maxAttempts,
                                                      progress: progress, completion: completion)
                    } else {
                        completion(nil, reason)
                    }
                    return
                }
                guard let data = data, data.count > 8 else {
                    completion(nil, "Сервер вернул пустой Procursus bootstrap")
                    return
                }
                let magic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
                guard Array(data.prefix(4)) == magic else {
                    completion(nil, "Procursus bootstrap не в формате zstd (нет сигнатуры кадра)")
                    return
                }
                let digest = Self.sha256Hex(data)
                guard digest == Self.bootstrapSHA256 else {
                    completion(nil, "SHA-256 Procursus bootstrap не совпал: \(digest)")
                    return
                }
                let fileURL = self.workDirectory.appendingPathComponent("procursus-\(Self.bootstrapVersion).tar.zst")
                do {
                    try data.write(to: fileURL, options: .atomic)
                    completion(fileURL, nil)
                } catch {
                    completion(nil, "Не удалось сохранить bootstrap: \(error.localizedDescription)")
                }
            }
        }
        var request = URLRequest(url: Self.bootstrapURL)
        request.timeoutInterval = 600
        delegate.start(request: request, session: session)
    }

    /// Распаковывает Procursus bootstrap в /var/jb (или в резервный Documents/jbroot):
    /// проверка целостности архива и свободного места, распаковка tar и раскладка файлов.
    func installBootstrap(archiveURL: URL,
                          log: @escaping (String) -> Void,
                          progress: @escaping (Double) -> Void,
                          startKernelAfterExtraction: Bool = false,
                          completion: @escaping (InstallOutcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.performBootstrapInstall(archiveURL: archiveURL, log: log,
                                                       startKernelAfterExtraction: startKernelAfterExtraction) { value in
                DispatchQueue.main.async { progress(value) }
            }
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    private func performBootstrapInstall(archiveURL: URL,
                                         log: @escaping (String) -> Void,
                                         progress: @escaping (Double) -> Void,
                                         startKernelAfterExtraction: Bool = false) -> InstallOutcome {
        func fail(_ message: String, root: String = SileoInstaller.installRoot,
                  fallback: Bool = false) -> InstallOutcome {
            InstallOutcome(success: false, installRoot: root, usedFallback: fallback, message: message)
        }
        let fm = FileManager.default
        let systemRoot = URL(fileURLWithPath: Self.installRoot, isDirectory: true)

        // Пока идёт userspace-этап (чтение архива, zstd, распаковка tar), сессия
        // Terminus не нужна. Её socket carrier остаётся в ядре без работы, а при
        // аварийном завершении приложения (jetsam/краш) закрытие сокета carrier
        // без krw_deinit роняет ядро. Поэтому штатно останавливаем ядро на время
        // распаковки и поднимаем Terminus заново перед записью в /var/jb.
        let kernelWasReady = RPJKrwIsReady()
        if kernelWasReady {
            log("bootstrap: krw_deinit перед распаковкой (userspace-этап без активного ядра)")
            KernelActivityGate.shared.begin()
            _ = RPJKrwDeinit()
            KernelActivityGate.shared.end()
            log("bootstrap: krw_deinit выполнен, готов=\(RPJKrwIsReady())")
        }
        var kernelRestarted = !(kernelWasReady || startKernelAfterExtraction)
        func restartKernelAfterExtraction() {
            guard !kernelRestarted else { return }
            kernelRestarted = true
            guard !RPJKrwIsReady() else {
                log("bootstrap: Terminus уже активен")
                return
            }
            log("bootstrap: запуск Terminus (krw_init) после распаковки…")
            KernelActivityGate.shared.begin()
            defer { KernelActivityGate.shared.end() }
            // Heartbeat: видно, что krw_init жив и сколько длится, даже когда
            // Terminus молчит между своими строками лога.
            let startedAt = Date()
            let heartbeatQueue = DispatchQueue(label: "com.recplay.krw.init.heartbeat")
            let heartbeat = DispatchSource.makeTimerSource(queue: heartbeatQueue)
            heartbeat.schedule(deadline: .now() + 3, repeating: 3)
            heartbeat.setEventHandler {
                let elapsed = Int(Date().timeIntervalSince(startedAt))
                DiagnosticsManager.shared.log("[KRW] krw_init идёт \(elapsed) с, память \(SileoInstaller.memoryFootprintMB()) МБ")
            }
            heartbeat.resume()
            let status = RPJKrwInit { line in
                DiagnosticsManager.shared.log("[KRW] \(line)")
            }
            heartbeat.cancel()
            let ready = RPJKrwIsReady()
            log("bootstrap: Terminus после распаковки: krw_init статус \(status), готов=\(ready)")
        }

        // 1. Целостность скачанного архива: сигнатура zstd и SHA-256.
        let archive: Data
        do {
            archive = try Data(contentsOf: archiveURL)
        } catch {
            return fail("Не удалось прочитать архив bootstrap: \(Self.cleanError(error))")
        }
        let zstdMagic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
        guard archive.count > 4, Array(archive.prefix(4)) == zstdMagic else {
            return fail("Архив bootstrap повреждён: нет сигнатуры zstd")
        }
        let digest = Self.sha256Hex(archive)
        guard digest == Self.bootstrapSHA256 else {
            return fail("Архив bootstrap повреждён: SHA-256 \(digest) не совпал с ожидаемым")
        }
        log("bootstrap: \(archive.count) байт, SHA-256 подтверждён (Procursus \(Self.bootstrapVersion))")
        progress(0.05)

        // 2. Свободное место под staging и распаковку.
        let neededBytes = Self.bootstrapRequiredFreeBytes
        let neededMB = neededBytes / (1024 * 1024)
        if let freeSystem = Self.availableBytes(forPath: Self.installRoot), freeSystem < neededBytes {
            let freeMB = freeSystem / (1024 * 1024)
            return fail("Недостаточно места для bootstrap на томе \(Self.installRoot): свободно \(freeMB) МБ, нужно \(neededMB) МБ")
        }
        if let freeWork = Self.availableBytes(forPath: workDirectory.path), freeWork < neededBytes {
            let freeMB = freeWork / (1024 * 1024)
            return fail("Недостаточно места для распаковки bootstrap: свободно \(freeMB) МБ, нужно \(neededMB) МБ")
        }
        if let freeSystem = Self.availableBytes(forPath: Self.installRoot) {
            let freeMB = freeSystem / (1024 * 1024)
            log("bootstrap: свободно \(freeMB) МБ, требуется \(neededMB) МБ")
        }

        // 3. Распаковка zstd → tar-файл на диске → staging.
        //
        // Распакованный tar Procursus — около 103 МБ. Держим его в файле и
        // извлекаем потоково: пик памяти при распаковке снижается с сотен
        // мегабайт до единиц, и приложение с активной сессией Terminus
        // (открытый сокет carrier) не рискует быть убитым jetsam.
        let tarURL = workDirectory.appendingPathComponent("bootstrap-\(Self.bootstrapVersion).tar")
        try? fm.removeItem(at: tarURL)
        guard Self.decompressTarToFile(name: archiveURL.lastPathComponent,
                                       payload: archive,
                                       destination: tarURL,
                                       log: log) else {
            try? fm.removeItem(at: tarURL)
            return fail("Procursus bootstrap не распаковался (zstd → tar)")
        }
        let tarAttrs = try? fm.attributesOfItem(atPath: tarURL.path)
        let tarBytes = (tarAttrs?[.size] as? NSNumber)?.intValue ?? 0
        log("bootstrap: tar \(tarBytes) байт, память \(Self.memoryFootprintMB()) МБ")
        let staging = workDirectory.appendingPathComponent("bootstrap-staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            var lastLoggedExtractionPercent = -2
            let files = try Self.extractTarFile(at: tarURL, into: staging, log: log) { fraction in
                let overallProgress = 0.05 + 0.70 * fraction
                let percent = Int((overallProgress * 100).rounded())
                if lastLoggedExtractionPercent < 0 || percent >= lastLoggedExtractionPercent + 2 {
                    lastLoggedExtractionPercent = percent
                    log("bootstrap extraction checkpoint: \(percent)% (tar \(Int((fraction * 100).rounded()))%), память \(Self.memoryFootprintMB()) МБ")
                }
                progress(overallProgress)
            }
            log("bootstrap tar extraction complete: files \(files), память \(Self.memoryFootprintMB()) МБ")
        } catch {
            try? fm.removeItem(at: tarURL)
            restartKernelAfterExtraction()
            return fail("Распаковка bootstrap: \(Self.cleanError(error))")
        }
        try? fm.removeItem(at: tarURL)
        let stagedDpkg = staging.appendingPathComponent("usr/bin/dpkg")
        let stagedApt = staging.appendingPathComponent("usr/bin/apt-get")
        guard fm.fileExists(atPath: stagedDpkg.path), fm.fileExists(atPath: stagedApt.path) else {
            restartKernelAfterExtraction()
            return fail("В архиве bootstrap нет usr/bin/dpkg или usr/bin/apt-get")
        }
        log("bootstrap staging verified: usr/bin/dpkg and usr/bin/apt-get are present")
        restartKernelAfterExtraction()
        progress(0.78)

        // 4. Раскладка bootstrap: сначала временный ucred launchd (uid 0, одна
        // проверяемая запись указателя в proc_ro), затем резервно sandbox-escape
        // через kernel R/W (RPK*). Так меньше рискованных записей в структуры ядра.
        // Резервный путь вычисляем до смены uid: при uid 0 его нельзя пересчитывать.
        let fallback = Self.fallbackInstallRoot
        var elevation: KernelPrivilegeEscalation.Session?
        var rootWriteOpen = false
        var rootWriteError: NSString?
        if RPJKrwIsReady() {
            log("bootstrap: ucred elevation attempt begins")
            let (session, reason) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                elevation = session
                log("bootstrap: повышение прав через ucred \(session.donorName) (pid \(session.donorPID))")
            } else {
                let why = reason ?? "неизвестная причина"
                log("bootstrap: ucred недоступен: \(why); пробуем sandbox-escape")
                log("bootstrap: RPK root-write attempt begins")
                if RPKBeginRootFileWrite(&rootWriteError) {
                    rootWriteOpen = true
                    let info = RPKRootFileWriteInfo()
                    if !info.isEmpty {
                        log("bootstrap: доступ к /var/jb открыт: \(info)")
                    }
                } else if let rootReason = rootWriteError {
                    log("bootstrap: прямая запись в /var/jb недоступна: \(rootReason)")
                }
            }
        }
        defer {
            if let session = elevation {
                let restored = KernelPrivilegeEscalation.release(session)
                log(restored ? "bootstrap: исходный ucred возвращён"
                             : "bootstrap: ВНИМАНИЕ: ucred не возвращён: \(RPJKrwLastError())")
            }
            if rootWriteOpen {
                RPKEndRootFileWrite()
            }
        }
        func acquireElevation() {
            guard elevation == nil, RPJKrwIsReady() else { return }
            let (session, reason) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                elevation = session
                log("bootstrap: повышение прав через ucred \(session.donorName) (pid \(session.donorPID))")
            } else {
                let why = reason ?? "неизвестная причина"
                log("bootstrap: повышение прав недоступно: \(why)")
            }
        }
        if elevation == nil && !rootWriteOpen {
            acquireElevation()
        }

        func copyTree(into targetRoot: URL) throws -> Int {
            guard let enumerator = fm.enumerator(at: staging, includingPropertiesForKeys: nil) else {
                throw NSError(domain: "SileoInstaller", code: 13,
                              userInfo: [NSLocalizedDescriptionKey: "staging bootstrap пуст"])
            }
            var totalEntries = 0
            if let counter = fm.enumerator(at: staging, includingPropertiesForKeys: nil) {
                while counter.nextObject() != nil { totalEntries += 1 }
            }
            let prefix = staging.standardizedFileURL.path + "/"
            var copied = 0
            var seen = 0
            while let src = enumerator.nextObject() as? URL {
                // Свой autoreleasepool на запись: десятки тысяч файлов bootstrap
                // не должны копить autoreleased объекты Foundation до jetsam.
                try autoreleasepool {
                    let srcPath = src.standardizedFileURL.path
                    guard srcPath.hasPrefix(prefix) else { return }
                    let rel = String(srcPath.dropFirst(prefix.count))
                    let dst = targetRoot.appendingPathComponent(rel)
                    var isDir: ObjCBool = false
                    let exists = fm.fileExists(atPath: srcPath, isDirectory: &isDir)
                    if exists && isDir.boolValue {
                        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                    } else if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: srcPath) {
                        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? fm.removeItem(at: dst)
                        try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: linkTarget)
                    } else {
                        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                        try fm.copyItem(at: src, to: dst)
                        copied += 1
                    }
                    seen += 1
                    if totalEntries > 0 {
                        let share = Double(seen) / Double(totalEntries)
                        progress(0.80 + 0.19 * min(1.0, share))
                    }
                }
            }
            return copied
        }

        var fallbackReason: String?
        var systemRootPrepared = false
        do {
            _ = try Self.prepareInstallRoot(systemRoot)
            systemRootPrepared = true
        } catch {
            let reason = Self.cleanError(error)
            fallbackReason = reason
            let mode = (rootWriteOpen || elevation != nil) ? "даже с доступом через kernel R/W" : "из sandbox"
            log("\(Self.installRoot) недоступен \(mode): \(reason)")
        }

        // 5. Копирование staging → /var/jb (с повтором под uid 0 при отказе),
        // иначе — в резервный каталог в контейнере приложения.
        if systemRootPrepared {
            for attempt in 0..<2 {
                do {
                    let copied = try copyTree(into: systemRoot)
                    log("bootstrap: скопировано файлов в \(systemRoot.path): \(copied)")
                    let installedDpkg = systemRoot.appendingPathComponent("usr/bin/dpkg")
                    let installedApt = systemRoot.appendingPathComponent("usr/bin/apt-get")
                    if fm.fileExists(atPath: installedDpkg.path), fm.fileExists(atPath: installedApt.path) {
                        do {
                            try self.registerDpkgEntries(root: systemRoot, sileoControl: nil, log: log)
                        } catch {
                            return fail("dpkg status: \(Self.cleanError(error))")
                        }
                        // Архив bootstrap остаётся в workDirectory: из него работает
                        // восстановление установки без повторной загрузки.
                        try? fm.removeItem(at: staging)
                        progress(1.0)
                        log("bootstrap установлен в \(systemRoot.path): dpkg и apt-get на месте")
                        return InstallOutcome(success: true, installRoot: systemRoot.path,
                                              usedFallback: false, message: nil)
                    }
                    fallbackReason = "После копирования в \(systemRoot.path) не найдены usr/bin/dpkg и usr/bin/apt-get"
                    break
                } catch {
                    let reason = Self.cleanError(error)
                    let hadElevation = elevation != nil
                    log("bootstrap: запись в \(systemRoot.path) не удалась\(hadElevation ? " (uid 0)" : ""): \(reason)")
                    fallbackReason = reason
                    if attempt == 0 && !hadElevation {
                        acquireElevation()
                        continue
                    }
                    break
                }
            }
        }

        if RPJKrwIsReady() {
            let reason = fallbackReason ?? "каталог \(Self.installRoot) недоступен для записи"
            log("bootstrap: установка остановлена: \(reason)")
            return fail("Не удалось записать Procursus bootstrap в \(Self.installRoot): \(reason)")
        }
        log("bootstrap: используется резервный каталог \(fallback.path)")
        do {
            try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
            let copied = try copyTree(into: fallback)
            log("bootstrap: скопировано файлов в \(fallback.path): \(copied)")
            let installedDpkg = fallback.appendingPathComponent("usr/bin/dpkg")
            let installedApt = fallback.appendingPathComponent("usr/bin/apt-get")
            guard fm.fileExists(atPath: installedDpkg.path), fm.fileExists(atPath: installedApt.path) else {
                return fail("После копирования в \(fallback.path) не найдены usr/bin/dpkg и usr/bin/apt-get",
                            root: fallback.path, fallback: true)
            }
            try? fm.removeItem(at: staging)
            progress(1.0)
            log("bootstrap установлен в \(fallback.path): dpkg и apt-get на месте")
            return InstallOutcome(success: true, installRoot: fallback.path,
                                  usedFallback: true, message: fallbackReason)
        } catch {
            let prefix = fallbackReason.map { "\($0); " } ?? ""
            return fail("\(prefix)запись bootstrap в \(fallback.path): \(Self.cleanError(error))",
                        root: fallback.path, fallback: true)
        }
    }

    private static func prepareInstallRoot(_ root: URL) throws -> URL {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: root.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw NSError(domain: "SileoInstaller", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "\(root.path) существует, но это не каталог"])
            }
        } else {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        guard fm.isWritableFile(atPath: root.path) else {
            throw NSError(domain: "SileoInstaller", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "каталог \(root.path) недоступен для записи"])
        }
        return root
    }

    /// Убирает завершающую точку/переводы строк из системного текста ошибки,
    /// чтобы сообщение в интерфейсе не заканчивалось двойной точкой.
    static func cleanError(_ error: Error) -> String {
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    /// Копирует распакованный staging в targetRoot; при необходимости выставляет
    /// владельца root:wheel файлам в /var/jb (через APFS fsnode).
    private func copyStaging(_ stagingDir: URL, to targetRoot: URL,
                             setRootOwnership: Bool, log: (String) -> Void) throws -> Int {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: stagingDir, includingPropertiesForKeys: nil) else {
            throw NSError(domain: "SileoInstaller", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "staging-каталог пуст"])
        }
        let prefix = stagingDir.standardizedFileURL.path + "/"
        var copied = 0
        var giveMeRootPath: String?
        while let src = enumerator.nextObject() as? URL {
            let srcPath = src.standardizedFileURL.path
            guard srcPath.hasPrefix(prefix) else { continue }
            let rel = String(srcPath.dropFirst(prefix.count))
            let dst = targetRoot.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: srcPath, isDirectory: &isDir)
            if exists && isDir.boolValue {
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                continue
            }
            if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: srcPath) {
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: dst)
                try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: linkTarget)
                continue
            }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try fm.copyItem(at: src, to: dst)
            if rel == "Applications/Sileo.app/giveMeRoot" {
                giveMeRootPath = dst.path
            }
            copied += 1
            if copied % 50 == 0 {
                log("скопировано файлов Sileo: \(copied)…")
            }
        }
        if setRootOwnership, let giveMeRoot = giveMeRootPath {
            // giveMeRoot должен быть root:wheel с setuid-битом (4755), иначе
            // Sileo не сможет устанавливать пакеты через dpkg от root.
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o4755)],
                                 ofItemAtPath: giveMeRoot)
            if Self.fsnodeOwnershipEnabled {
                var ownerError: NSString?
                if RPKSetFileOwner(giveMeRoot, 0, 0, &ownerError) {
                    log("giveMeRoot: владелец root:wheel, режим 4755")
                } else {
                    let reason = ownerError.map { $0 as String } ?? "неизвестная ошибка"
                    throw NSError(domain: "SileoInstaller", code: 14,
                                  userInfo: [NSLocalizedDescriptionKey:
                                    "не удалось выставить giveMeRoot root:wheel: \(reason)"])
                }
            } else {
                log("giveMeRoot: режим 4755 выставлен; смена владельца через fsnode отключена (iOS 27 SPTM)")
            }
        }
        log("скопировано файлов в \(targetRoot.path): \(copied)")
        return copied
    }

    private func performInstall(stagingDir: URL, log: (String) -> Void) -> InstallOutcome {
        let fm = FileManager.default
        let systemRoot = URL(fileURLWithPath: Self.installRoot, isDirectory: true)
        let kernelReady = RPJKrwIsReady()

        // Штатный путь iOS 27: временное повышение прав через ucred launchd
        // (uid 0, одна проверяемая запись p_ucred в proc_ro), а если ucred
        // недоступен — резервно sandbox-escape RPK* и APFS fsnode. Права
        // возвращаются в defer. Резервный путь вычисляем до смены uid.
        let fallback = Self.fallbackInstallRoot
        var elevation: KernelPrivilegeEscalation.Session?
        var rootWriteOpen = false
        var rootWriteError: NSString?
        if RPJKrwIsReady() {
            let (session, reason) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                elevation = session
                log("Повышение прав на время установки: ucred \(session.donorName) (uid \(session.donorUID)), pid \(session.donorPID)")
            } else {
                let why = reason ?? "неизвестная причина"
                log("ucred недоступен: \(why); пробуем sandbox-escape через kernel R/W")
                if RPKBeginRootFileWrite(&rootWriteError) {
                    rootWriteOpen = true
                    let info = RPKRootFileWriteInfo()
                    if !info.isEmpty {
                        log("Доступ к /var/jb открыт: \(info)")
                    }
                } else if let rootReason = rootWriteError {
                    log("Прямая запись в /var/jb недоступна: \(rootReason)")
                }
            }
        }
        defer {
            if let session = elevation {
                let restored = KernelPrivilegeEscalation.release(session)
                log(restored ? "Исходный ucred возвращён процессу."
                             : "ВНИМАНИЕ: не удалось вернуть исходный ucred: \(RPJKrwLastError())")
            }
            if rootWriteOpen {
                RPKEndRootFileWrite()
            }
        }
        func acquireElevation() {
            guard elevation == nil, RPJKrwIsReady() else { return }
            let (session, reason) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                elevation = session
                log("Повышение прав на время установки: ucred \(session.donorName) (uid \(session.donorUID)), pid \(session.donorPID)")
            } else {
                log("Повышение прав недоступно: \(reason ?? "неизвестная причина") — установка пойдёт от sandbox приложения")
            }
        }
        if elevation == nil && !rootWriteOpen {
            acquireElevation()
        }

        // 1. Цель — /var/jb. Если запись не удалась (например, после установки
        // от uid 0 каталоги /var/jb принадлежат root и не перезаписываются из
        // sandbox), один раз повторяем с правами launchd (uid 0).
        var fallbackReason: String?
        var systemRootPrepared = false
        do {
            _ = try Self.prepareInstallRoot(systemRoot)
            systemRootPrepared = true
        } catch {
            let reason = Self.cleanError(error)
            fallbackReason = reason
            log("\(Self.installRoot) недоступен\(elevation != nil ? " даже с правами launchd" : " из sandbox"): \(reason)")
        }

        if systemRootPrepared {
            for attempt in 0..<2 {
                do {
                    let copied = try copyStaging(stagingDir, to: systemRoot,
                                                 setRootOwnership: rootWriteOpen,
                                                 log: log)
                    let appInfo = systemRoot.appendingPathComponent("Applications/Sileo.app/Info.plist")
                    if fm.fileExists(atPath: appInfo.path) {
                        let control = self.packageControlFromCachedDeb()
                        do {
                            try self.registerDpkgEntries(root: systemRoot, sileoControl: control, log: log)
                        } catch {
                            let reason = Self.cleanError(error)
                            log("dpkg status Sileo: \(reason)")
                            return InstallOutcome(success: false, installRoot: systemRoot.path,
                                                  usedFallback: false,
                                                  message: "Sileo скопирован, но зависимости не зарегистрированы: \(reason)")
                        }
                        return InstallOutcome(success: true, installRoot: systemRoot.path,
                                              usedFallback: false, message: nil)
                    }
                    fallbackReason = "Файлы скопированы (\(copied)), но Applications/Sileo.app не найден в \(systemRoot.path)"
                    break
                } catch {
                    let nsError = error as NSError
                    if nsError.domain == "SileoInstaller", nsError.code == 14 {
                        log("giveMeRoot: \(nsError.localizedDescription)")
                        return InstallOutcome(success: false, installRoot: systemRoot.path,
                                              usedFallback: false,
                                              message: nsError.localizedDescription)
                    }
                    let reason = Self.cleanError(error)
                    let hadElevation = elevation != nil
                    log("Запись в \(systemRoot.path) не удалась\(hadElevation ? " (uid 0)" : ""): \(reason)")
                    fallbackReason = reason
                    if attempt == 0 && !hadElevation {
                        // Повтор под uid 0: каталоги /var/jb могли остаться
                        // root-овыми после установки с повышенными правами.
                        acquireElevation()
                        continue
                    }
                    break
                }
            }
        }

        // 2. Резервный каталог в контейнере приложения (Documents/jbroot).
        // Это честный резерв только без активной сессии Terminus (диагностика
        // и тесты). При активном ядре установка в контейнер не является
        // рабочим джейлбрейком: Sileo оттуда не запустится, поэтому сообщаем ошибку.
        if kernelReady {
            let reason = fallbackReason ?? "каталог \(Self.installRoot) недоступен для записи"
            log("Установка Sileo остановлена: \(reason)")
            return InstallOutcome(success: false, installRoot: Self.installRoot,
                                  usedFallback: false,
                                  message: "Не удалось записать Sileo в \(Self.installRoot): \(reason)")
        }
        log("Сессия Terminus не активна: резервный каталог \(fallback.path)")
        do {
            // Содержимое не удаляем: там может уже лежать Procursus bootstrap.
            try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
            _ = try copyStaging(stagingDir, to: fallback, setRootOwnership: false, log: log)
            let appInfo = fallback.appendingPathComponent("Applications/Sileo.app/Info.plist")
            if fm.fileExists(atPath: appInfo.path) {
                return InstallOutcome(success: true, installRoot: fallback.path,
                                      usedFallback: true, message: fallbackReason)
            }
            return InstallOutcome(
                success: false,
                installRoot: fallback.path,
                usedFallback: true,
                message: "Файлы скопированы в \(fallback.path), но Applications/Sileo.app не найден"
            )
        } catch {
            let prefix = fallbackReason.map { "\($0); " } ?? ""
            return InstallOutcome(success: false, installRoot: fallback.path,
                                  usedFallback: true,
                                  message: "\(prefix)резервный каталог: \(Self.cleanError(error))")
        }
    }

    // MARK: Зависимости Sileo и база dpkg

    /// Читает DEBIAN/control из уже сохранённого официального .deb Sileo.
    private func packageControlFromCachedDeb() -> [String: String]? {
        let debURL = workDirectory.appendingPathComponent("sileo-\(Self.packageVersion).deb")
        guard let data = try? Data(contentsOf: debURL),
              let members = Self.arMembers(of: data),
              let controlMember = members.first(where: { $0.name.hasPrefix("control.tar") }),
              let controlTar = Self.decompressTarMember(name: controlMember.name,
                                                        payload: controlMember.payload),
              let controlData = Self.tarEntry(named: "control", in: controlTar),
              let text = String(data: controlData, encoding: .utf8) else {
            return nil
        }
        let fields = Self.parseControl(text)
        return fields.isEmpty ? nil : fields
    }

    /// Регистрирует в /var/jb/Library/dpkg/status (админ-каталог dpkg в Procursus
    /// rootless) виртуальный пакет firmware (его требует Sileo и многие rootless-пакеты)
    /// и сам org.coolstar.sileo, чтобы dpkg и Sileo видели установленные зависимости:
    /// coreutils, dpkg, apt, libzstd1 (они уже есть в Procursus bootstrap).
    private func registerDpkgEntries(root: URL, sileoControl: [String: String]?,
                                     log: (String) -> Void) throws {
        let fm = FileManager.default
        let libraryURL = root.appendingPathComponent("Library/dpkg/status")
        let legacyURL = root.appendingPathComponent("var/lib/dpkg/status")
        let statusURL: URL
        if fm.fileExists(atPath: libraryURL.path) {
            statusURL = libraryURL
        } else if fm.fileExists(atPath: legacyURL.path) {
            statusURL = legacyURL
        } else {
            statusURL = libraryURL
        }
        try fm.createDirectory(at: statusURL.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        var text = (try? String(contentsOf: statusURL, encoding: .utf8)) ?? ""

        func hasPackage(_ name: String) -> Bool {
            for line in text.split(separator: "\n") where String(line) == "Package: \(name)" {
                return true
            }
            return false
        }
        func appendStanza(_ lines: [String]) {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += lines.joined(separator: "\n") + "\n\n"
        }

        var added: [String] = []
        let required = ["coreutils", "dpkg", "apt", "libzstd1"]
        let missingRequired = required.filter { !hasPackage($0) }
        if !missingRequired.isEmpty {
            log("dpkg status: ВНИМАНИЕ, в bootstrap нет записей: \(missingRequired.joined(separator: ", "))")
        }
        if !hasPackage("firmware") {
            appendStanza([
                "Package: firmware",
                "Version: 16.0",
                "Architecture: iphoneos-arm64",
                "Maintainer: Procursus Team <support@procurs.us>",
                "Essential: yes",
                "Provides: firmware",
                "Description: Virtual firmware package for rootless Procursus dependencies",
                "Status: install ok installed",
            ])
            added.append("firmware 16.0")
        }
        if let control = sileoControl, !hasPackage(Self.packageIdentifier) {
            var lines: [String] = []
            for key in ["Package", "Version", "Architecture", "Maintainer", "Description", "Depends"] {
                if let value = control[key], !value.isEmpty {
                    lines.append("\(key): \(value)")
                }
            }
            if !lines.contains(where: { $0.hasPrefix("Package:") }) {
                lines.insert("Package: \(Self.packageIdentifier)", at: 0)
            }
            lines.append("Status: install ok installed")
            appendStanza(lines)
            added.append("\(Self.packageIdentifier) \(control["Version"] ?? Self.packageVersion)")
        }
        if added.isEmpty {
            log("dpkg status: зависимости и Sileo уже зарегистрированы")
            return
        }
        try text.write(to: statusURL, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o644)],
                              ofItemAtPath: statusURL.path)
        log("dpkg status: зарегистрированы зависимости — \(added.joined(separator: ", "))")
    }

    /// Проверяет уже установленный Sileo перед продолжением: регистрирует
    /// зависимости в dpkg и выставляет giveMeRoot root:wheel (4755).
    func ensureInstalledSileoMetadata(log: @escaping (String) -> Void,
                                      completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.performEnsureInstalledSileoMetadata(log: log)
            DispatchQueue.main.async { completion(result.0, result.1) }
        }
    }

    private func performEnsureInstalledSileoMetadata(log: (String) -> Void) -> (Bool, String) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: Self.installRoot, isDirectory: true)
        let appInfo = root.appendingPathComponent("Applications/Sileo.app/Info.plist")
        guard fm.fileExists(atPath: appInfo.path) else {
            return (false, "Sileo.app не найден в \(Self.installRoot)")
        }
        var rootWriteOpen = false
        var rootWriteError: NSString?
        if RPJKrwIsReady() {
            if RPKBeginRootFileWrite(&rootWriteError) {
                rootWriteOpen = true
            } else {
                let reason = rootWriteError.map { $0 as String } ?? "неизвестная ошибка"
                log("не удалось открыть доступ к \(Self.installRoot): \(reason)")
                return (false, "Доступ к \(Self.installRoot) недоступен: \(reason)")
            }
        }
        defer {
            if rootWriteOpen { RPKEndRootFileWrite() }
        }

        let giveMeRoot = root.appendingPathComponent("Applications/Sileo.app/giveMeRoot")
        guard fm.fileExists(atPath: giveMeRoot.path) else {
            return (false, "В Sileo.app нет giveMeRoot — переустановите Sileo")
        }
        let attrs = try? fm.attributesOfItem(atPath: giveMeRoot.path)
        let owner = (attrs?[.ownerAccountID] as? NSNumber)?.intValue ?? -1
        let group = (attrs?[.groupOwnerAccountID] as? NSNumber)?.intValue ?? -1
        let permissions = (attrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        if owner != 0 || group != 0 || (permissions & 0o4000) == 0 {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o4755)],
                                  ofItemAtPath: giveMeRoot.path)
            if Self.fsnodeOwnershipEnabled {
                var ownerError: NSString?
                if RPKSetFileOwner(giveMeRoot.path, 0, 0, &ownerError) {
                    log("giveMeRoot: владелец root:wheel, режим 4755")
                } else {
                    let reason = ownerError.map { $0 as String } ?? "неизвестная ошибка"
                    log("giveMeRoot: не удалось выставить root:wheel: \(reason)")
                    return (false, "Не удалось выставить giveMeRoot root:wheel: \(reason)")
                }
            } else {
                log("giveMeRoot: режим 4755 выставлен; смена владельца через fsnode отключена (iOS 27 SPTM)")
            }
        } else {
            log("giveMeRoot: уже root:wheel с setuid")
        }
        do {
            try registerDpkgEntries(root: root, sileoControl: packageControlFromCachedDeb(), log: log)
        } catch {
            let reason = Self.cleanError(error)
            log("dpkg status: \(reason)")
            return (false, "Не удалось зарегистрировать зависимости Sileo: \(reason)")
        }
        return (true, "зависимости Sileo и giveMeRoot в порядке")
    }

    // MARK: Удаление джейлбрейка

    struct RemovalOutcome {
        let success: Bool
        let filesDeleted: Int
        let directoriesDeleted: Int
        let removedRoots: [String]
        let errors: [String]
        let message: String
    }

    /// Удаляет Procursus bootstrap и Sileo из /var/jb и Documents/jbroot,
    /// не затрагивая остальные данные. Реальное число удалённых файлов и
    /// каталогов возвращается в результате, ошибки — текстом.
    func removeJailbreak(log: @escaping (String) -> Void,
                         completion: @escaping (RemovalOutcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = self.performRemoveJailbreak(log: log)
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    private func performRemoveJailbreak(log: (String) -> Void) -> RemovalOutcome {
        var filesDeleted = 0
        var directoriesDeleted = 0
        var removedRoots: [String] = []
        var errors: [String] = []

        func pathExists(_ path: String) -> Bool {
            var st = stat()
            return lstat(path, &st) == 0
        }

        func isDirectory(_ st: stat) -> Bool {
            return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
        }

        func hasJailbreakPayload(_ root: String) -> Bool {
            let markers = [
                "/Applications/Sileo.app",
                "/usr/bin/dpkg",
                "/usr/bin/apt-get",
                "/usr/bin/apt",
                "/Library/dpkg/status",
                "/var/lib/dpkg/status",
                "/usr",
                "/bin",
                "/sbin",
                "/etc",
                "/lib",
                "/Library",
            ]
            return markers.contains { pathExists(root + $0) }
        }

        // Доступ к /var/jb из sandbox открывается тем же механизмом, что и при
        // установке: расширение sandbox через уже поднятую сессию Terminus.
        var rootWriteOpen = false
        var rootWriteError: NSString?
        var rootWriteFailure: String?
        let kernelReady = RPJKrwIsReady()
        if kernelReady {
            if RPKBeginRootFileWrite(&rootWriteError) {
                rootWriteOpen = true
                let info = RPKRootFileWriteInfo()
                if !info.isEmpty {
                    log("доступ к \(Self.installRoot) открыт: \(info)")
                }
            } else {
                let reason: String
                if let rootError = rootWriteError {
                    reason = rootError as String
                } else {
                    reason = "неизвестная причина"
                }
                rootWriteFailure = reason
                log("не удалось открыть доступ к \(Self.installRoot): \(reason)")
            }
        } else {
            log("сессия Terminus не активна: \(Self.installRoot) может быть не виден из sandbox")
        }
        defer {
            if rootWriteOpen {
                RPKEndRootFileWrite()
            }
        }

        // Рекурсивно удаляет содержимое каталога (файлы, ссылки и подкаталоги),
        // считая удалённое; ошибки POSIX попадают в результат и журнал.
        func removeContents(of directory: String) {
            guard let dir = opendir(directory) else {
                let code = errno
                if code != ENOENT {
                    let reason = String(cString: strerror(code))
                    errors.append("\(directory): \(reason)")
                    log("не удалось прочитать \(directory): \(reason)")
                }
                return
            }
            var names: [String] = []
            while let entry = readdir(dir) {
                var dirent = entry.pointee
                let name = withUnsafeBytes(of: &dirent.d_name) { raw -> String in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    let end = bytes.firstIndex(of: 0) ?? bytes.count
                    return String(decoding: bytes[..<end], as: UTF8.self)
                }
                if name.isEmpty || name == "." || name == ".." { continue }
                names.append(name)
            }
            closedir(dir)

            for name in names {
                let path = directory + "/" + name
                var st = stat()
                if lstat(path, &st) != 0 {
                    let code = errno
                    if code != ENOENT {
                        let reason = String(cString: strerror(code))
                        errors.append("\(path): \(reason)")
                        log("не удалось прочитать \(path): \(reason)")
                    }
                    continue
                }
                if isDirectory(st) {
                    removeContents(of: path)
                    if rmdir(path) == 0 {
                        directoriesDeleted += 1
                    } else {
                        let code = errno
                        if code != ENOENT {
                            let reason = String(cString: strerror(code))
                            errors.append("\(path): \(reason)")
                            log("не удалось удалить каталог \(path): \(reason)")
                        }
                    }
                } else if unlink(path) == 0 {
                    filesDeleted += 1
                } else {
                    let code = errno
                    if code != ENOENT {
                        let reason = String(cString: strerror(code))
                        errors.append("\(path): \(reason)")
                        log("не удалось удалить файл \(path): \(reason)")
                    }
                }
            }
        }

        let roots = [Self.installRoot, Self.fallbackInstallRoot.path]
        for root in roots {
            var rootStat = stat()
            guard lstat(root, &rootStat) == 0, isDirectory(rootStat) else { continue }
            guard hasJailbreakPayload(root) else {
                log("в \(root) нет Procursus bootstrap или Sileo — пропуск")
                continue
            }
            let beforeFiles = filesDeleted
            let beforeDirs = directoriesDeleted
            removeContents(of: root)
            let removedFiles = filesDeleted - beforeFiles
            let removedDirs = directoriesDeleted - beforeDirs
            if removedFiles > 0 || removedDirs > 0 {
                removedRoots.append(root)
            }
            log("удаление из \(root): файлов \(removedFiles), каталогов \(removedDirs)")
        }

        if let failure = rootWriteFailure, !removedRoots.contains(Self.installRoot) {
            errors.append("доступ к \(Self.installRoot): \(failure)")
        }

        var lines: [String] = []
        if filesDeleted + directoriesDeleted > 0 {
            let rootsText = removedRoots.isEmpty ? "" : " (" + removedRoots.joined(separator: ", ") + ")"
            lines.append("Удалено: файлов \(filesDeleted), каталогов \(directoriesDeleted)\(rootsText).")
        } else if errors.isEmpty {
            lines.append("Удалять нечего: Procursus bootstrap и Sileo не найдены ни в \(Self.installRoot), ни в Documents/jbroot.")
        }
        if !kernelReady {
            lines.append("Сессия Terminus не активна: \(Self.installRoot) мог быть не виден из sandbox — для полного удаления запустите Terminus и повторите.")
        }
        if !errors.isEmpty {
            let shown = errors.prefix(5)
            let rest = errors.count > shown.count ? "; ещё \(errors.count - shown.count) — подробности в журнале" : ""
            lines.append("Ошибки удаления (" + String(errors.count) + "): " + shown.joined(separator: "; ") + rest)
        }
        let message = lines.joined(separator: "\n")
        let flatMessage = message.replacingOccurrences(of: "\n", with: " | ")
        log("итог удаления: \(flatMessage)")
        return RemovalOutcome(success: errors.isEmpty,
                              filesDeleted: filesDeleted,
                              directoriesDeleted: directoriesDeleted,
                              removedRoots: removedRoots,
                              errors: errors,
                              message: message)
    }
}



// MARK: - xz / zstd для data.tar
// xz: порт XZ for Java (LZMA2 + LZMA); проверен на официальном Sileo 2.5.1
// (data.tar.xz 2 908 644 байт → 7 557 120 байт, вывод совпадает с эталоном).
// zstd: компактный декодер кадра по RFC 8878 (порт fzstd, без словаря).

extension SileoInstaller {
    private final class ZstdFSE {
        let acc: Int
        let syms: [UInt8]
        let nbits: [UInt8]
        let next: [Int]
        init(acc: Int, syms: [UInt8], nbits: [UInt8], next: [Int]) {
            self.acc = acc
            self.syms = syms
            self.nbits = nbits
            self.next = next
        }
    }

    private final class ZstdHuff {
        let bits: Int
        let syms: [UInt8]
        let nbits: [UInt8]
        init(bits: Int, syms: [UInt8], nbits: [UInt8]) {
            self.bits = bits
            self.syms = syms
            self.nbits = nbits
        }
    }

    private final class ZstdState {
        var out: [UInt8] = []
        var huff: ZstdHuff?
        var fse: [ZstdFSE?] = [nil, nil, nil]
        var reps: [Int] = [1, 4, 8]
    }

    // MARK: xz

    static func unxz(_ input: [UInt8]) -> [UInt8]? {
        let n = input.count
        guard n >= 12 else { return nil }
        var p = 0
        let magic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
        for i in 0..<6 {
            if input[p] != magic[i] { return nil }
            p += 1
        }
        p += 1
        let f1 = Int(input[p])
        p += 1
        p += 4
        let checkSize: Int
        switch f1 & 0x0F {
        case 0: checkSize = 0
        case 1: checkSize = 4
        case 4: checkSize = 8
        case 10: checkSize = 32
        default: return nil
        }
        func rdVLI() -> Int? {
            var v = 0
            var sh = 0
            for _ in 0..<9 {
                guard p < n else { return nil }
                let b = Int(input[p])
                p += 1
                v += (b & 0x7F) << sh
                if (b & 0x80) == 0 { return v }
                sh += 7
            }
            return nil
        }

        var out: [UInt8] = []
        out.reserveCapacity(1 << 23)
        let NS = 12, NPS = 16, P0 = 1024
        var isMatch = [Int](repeating: P0, count: NS * NPS)
        var isRep = [Int](repeating: P0, count: NS)
        var isRepG0 = [Int](repeating: P0, count: NS)
        var isRepG1 = [Int](repeating: P0, count: NS)
        var isRepG2 = [Int](repeating: P0, count: NS)
        var isRep0Long = [Int](repeating: P0, count: NS * NPS)
        var posSlotArr = [Int](repeating: P0, count: 4 * 64)
        var specPos = [Int](repeating: P0, count: 128)
        var posAlign = [Int](repeating: P0, count: 16)
        var literal = [Int](repeating: P0, count: 0x300 << 4)
        var lenChoice = [Int](repeating: P0, count: 1)
        var lenChoice2 = [Int](repeating: P0, count: 1)
        var lenLow = [Int](repeating: P0, count: NPS * 8)
        var lenMid = [Int](repeating: P0, count: NPS * 8)
        var lenHigh = [Int](repeating: P0, count: 256)
        var repChoice = [Int](repeating: P0, count: 1)
        var repChoice2 = [Int](repeating: P0, count: 1)
        var repLow = [Int](repeating: P0, count: NPS * 8)
        var repMid = [Int](repeating: P0, count: NPS * 8)
        var repHigh = [Int](repeating: P0, count: 256)

        var lc = 3
        var lp = 0
        var pb = 2
        var state = 0
        var rep0 = 0
        var rep1 = 0
        var rep2 = 0
        var rep3 = 0
        var posBase = 0
        var rcRange: UInt32 = 0
        var rcCode: UInt32 = 0
        var rcPos = 0
        var rcEnd = 0

        func rcNext() -> UInt32 {
            if rcPos < rcEnd {
                let b = UInt32(input[rcPos])
                rcPos += 1
                return b
            }
            return 0
        }
        func decBit(_ arr: inout [Int], _ i: Int) -> Int {
            let prob = arr[i]
            let bound = (rcRange >> 11) * UInt32(prob)
            var bit = 0
            if rcCode < bound {
                rcRange = bound
                arr[i] = prob + ((2048 - prob) >> 5)
                bit = 0
            } else {
                rcRange = rcRange - bound
                rcCode = rcCode - bound
                arr[i] = prob - (prob >> 5)
                bit = 1
            }
            if rcRange < 0x1000000 {
                rcRange = rcRange << 8
                rcCode = (rcCode << 8) | rcNext()
            }
            return bit
        }
        func decTree(_ arr: inout [Int], _ off: Int, _ bits: Int) -> Int {
            var m = 1
            for _ in 0..<bits {
                m = (m << 1) | decBit(&arr, off + m)
            }
            return m - (1 << bits)
        }
        func decRevTree(_ arr: inout [Int], _ off: Int, _ bits: Int) -> Int {
            var m = 1
            var s = 0
            for i in 0..<bits {
                let b = decBit(&arr, off + m)
                m = (m << 1) | b
                s |= b << i
            }
            return s
        }
        func decDirect(_ bits: Int) -> Int {
            var r = 0
            for _ in 0..<bits {
                rcRange = rcRange >> 1
                var b = 0
                if rcCode >= rcRange {
                    rcCode = rcCode - rcRange
                    b = 1
                }
                r = (r << 1) | b
                if rcRange < 0x1000000 {
                    rcRange = rcRange << 8
                    rcCode = (rcCode << 8) | rcNext()
                }
            }
            return r
        }
        func decLen(_ choice: inout [Int], _ choice2: inout [Int], _ low: inout [Int],
                    _ mid: inout [Int], _ high: inout [Int], _ ps: Int) -> Int {
            if decBit(&choice, 0) == 0 { return decTree(&low, ps * 8, 3) }
            if decBit(&choice2, 0) == 0 { return 8 + decTree(&mid, ps * 8, 3) }
            return 16 + decTree(&high, 0, 8)
        }
        func resetProbs() {
            for i in 0..<isMatch.count { isMatch[i] = P0 }
            for i in 0..<isRep.count { isRep[i] = P0 }
            for i in 0..<isRepG0.count { isRepG0[i] = P0 }
            for i in 0..<isRepG1.count { isRepG1[i] = P0 }
            for i in 0..<isRepG2.count { isRepG2[i] = P0 }
            for i in 0..<isRep0Long.count { isRep0Long[i] = P0 }
            for i in 0..<posSlotArr.count { posSlotArr[i] = P0 }
            for i in 0..<specPos.count { specPos[i] = P0 }
            for i in 0..<posAlign.count { posAlign[i] = P0 }
            for i in 0..<literal.count { literal[i] = P0 }
            lenChoice[0] = P0
            lenChoice2[0] = P0
            repChoice[0] = P0
            repChoice2[0] = P0
            for i in 0..<lenLow.count { lenLow[i] = P0 }
            for i in 0..<lenMid.count { lenMid[i] = P0 }
            for i in 0..<lenHigh.count { lenHigh[i] = P0 }
            for i in 0..<repLow.count { repLow[i] = P0 }
            for i in 0..<repMid.count { repMid[i] = P0 }
            for i in 0..<repHigh.count { repHigh[i] = P0 }
            state = 0
            rep0 = 0
            rep1 = 0
            rep2 = 0
            rep3 = 0
        }

        func decodeChunk(_ compEnd: Int, _ unpackedSize: Int) -> Bool {
            rcPos = p + 5
            rcCode = (UInt32(input[p + 1]) << 24) | (UInt32(input[p + 2]) << 16)
                | (UInt32(input[p + 3]) << 8) | UInt32(input[p + 4])
            rcRange = 0xFFFFFFFF
            rcEnd = compEnd
            out.reserveCapacity(out.count + unpackedSize)
            let target = out.count + unpackedSize
            let posMask = (1 << pb) - 1
            let lpMask = (1 << lp) - 1
            while out.count < target {
                let posState = (out.count - posBase) & posMask
                if decBit(&isMatch, state * NPS + posState) == 0 {
                    let prevByte = out.isEmpty ? 0 : Int(out[out.count - 1])
                    let litCtx = (((out.count - posBase) & lpMask) << lc) + (prevByte >> (8 - lc))
                    let base = 0x300 * litCtx
                    var symbol = 1
                    if state < 7 {
                        while symbol < 0x100 {
                            let b = decBit(&literal, base + symbol)
                            symbol = (symbol << 1) | b
                        }
                    } else {
                        let mbIdx = out.count - rep0 - 1
                        guard mbIdx >= 0, mbIdx < out.count else { return false }
                        let matchByte = Int(out[mbIdx])
                        var matched = true
                        var i = 7
                        while i >= 0 {
                            let mbit = (matchByte >> i) & 1
                            let idx = matched ? (0x100 + (mbit << 8) + symbol) : symbol
                            let b = decBit(&literal, base + idx)
                            symbol = (symbol << 1) | b
                            if matched && b != mbit { matched = false }
                            i -= 1
                        }
                    }
                    out.append(UInt8(symbol & 0xFF))
                    if state < 4 {
                        state = 0
                    } else if state < 10 {
                        state -= 3
                    } else {
                        state -= 6
                    }
                } else {
                    var len = 0
                    if decBit(&isRep, state) == 1 {
                        if decBit(&isRepG0, state) == 0 {
                            if decBit(&isRep0Long, state * NPS + posState) == 0 {
                                state = state < 7 ? 9 : 11
                                let si = out.count - rep0 - 1
                                guard si >= 0, si < out.count else { return false }
                                out.append(out[si])
                                continue
                            }
                        } else {
                            var dist: Int
                            if decBit(&isRepG1, state) == 0 {
                                dist = rep1
                            } else {
                                if decBit(&isRepG2, state) == 0 {
                                    dist = rep2
                                } else {
                                    dist = rep3
                                    rep3 = rep2
                                }
                                rep2 = rep1
                            }
                            rep1 = rep0
                            rep0 = dist
                        }
                        len = decLen(&repChoice, &repChoice2, &repLow, &repMid, &repHigh, posState) + 2
                        state = state < 7 ? 8 : 11
                    } else {
                        rep3 = rep2
                        rep2 = rep1
                        rep1 = rep0
                        len = decLen(&lenChoice, &lenChoice2, &lenLow, &lenMid, &lenHigh, posState) + 2
                        state = state < 7 ? 7 : 10
                        let lps = min(len - 2, 3)
                        let ps = decTree(&posSlotArr, lps * 64, 6)
                        if ps < 4 {
                            rep0 = ps
                        } else {
                            let nd = (ps >> 1) - 1
                            var dist = (2 | (ps & 1)) << nd
                            if ps < 14 {
                                var m = 1
                                var s = 0
                                let off = dist - ps - 1
                                for i in 0..<nd {
                                    let b = decBit(&specPos, off + m)
                                    m = (m << 1) | b
                                    s |= b << i
                                }
                                dist += s
                            } else {
                                dist += decDirect(nd - 4) << 4
                                dist += decRevTree(&posAlign, 0, 4)
                            }
                            rep0 = dist
                        }
                    }
                    var src = out.count - rep0 - 1
                    guard src >= 0, src < out.count else { return false }
                    for _ in 0..<len {
                        out.append(out[src])
                        src += 1
                    }
                }
            }
            return true
        }

        while p < n {
            if input[p] == 0x00 { break }
            let blockStart = p
            guard p + 2 <= n else { return nil }
            let hdrSize = (Int(input[p]) + 1) * 4
            let flags = Int(input[p + 1])
            p += 2
            if flags & 0x40 != 0 { if rdVLI() == nil { return nil } }
            if flags & 0x80 != 0 { if rdVLI() == nil { return nil } }
            guard let filterId = rdVLI(), let propsSize = rdVLI() else { return nil }
            guard filterId == 0x21, propsSize == 1 else { return nil }
            p += 1
            p = blockStart + hdrSize
            while true {
                guard p < n else { return nil }
                let control = Int(input[p])
                p += 1
                if control == 0x00 { break }
                if control == 0x01 || control == 0x02 {
                    guard p + 2 <= n else { return nil }
                    let size = ((Int(input[p]) << 8) | Int(input[p + 1])) + 1
                    p += 2
                    if control == 0x01 { posBase = out.count }
                    guard p + size <= n else { return nil }
                    out.append(contentsOf: input[p..<(p + size)])
                    p += size
                    continue
                }
                if control < 0x80 { return nil }
                let rb = (control >> 5) & 3
                guard p + 4 <= n else { return nil }
                let unpackedSize = ((control & 0x1F) << 16) + (Int(input[p]) << 8) + Int(input[p + 1]) + 1
                let compSize = (Int(input[p + 2]) << 8) + Int(input[p + 3]) + 1
                p += 4
                if rb >= 2 {
                    guard p < n else { return nil }
                    let props = Int(input[p])
                    p += 1
                    lc = props % 9
                    let d = props / 9
                    lp = d % 5
                    pb = d / 5
                    if lc + lp > 4 || pb > 4 { return nil }
                }
                if rb >= 1 { resetProbs() }
                if rb == 3 { posBase = out.count }
                let compEnd = p + compSize
                guard compEnd <= n else { return nil }
                if !decodeChunk(compEnd, unpackedSize) { return nil }
                p = compEnd
            }
            while (p - blockStart) % 4 != 0 { p += 1 }
            p += checkSize
        }
        return out
    }

    // MARK: zstd

    private static let zstdLLBits: [UInt8] = {
        var bits: [UInt8] = []
        for v in [0, 0, 0, 0, 16843009, 50528770, 134678020, 202050057, 269422093] {
            for s in 0..<4 { bits.append(UInt8((v >> (s * 8)) & 0xFF)) }
        }
        return Array(bits[0..<36])
    }()

    private static let zstdLLBase: [Int] = {
        var bl = [Int](repeating: 0, count: 36)
        var s = 0
        for i in 0..<36 {
            bl[i] = s
            s += 1 << Int(SileoInstaller.zstdLLBits[i])
        }
        return bl
    }()

    private static let zstdMLBits: [UInt8] = {
        var bits: [UInt8] = []
        for v in [0, 0, 0, 0, 0, 0, 0, 0, 16843009, 50528770, 117769220, 185207048, 252579084, 16] {
            for s in 0..<4 { bits.append(UInt8((v >> (s * 8)) & 0xFF)) }
        }
        return Array(bits[0..<53])
    }()

    private static let zstdMLBase: [Int] = {
        var bl = [Int](repeating: 0, count: 53)
        var s = 3
        for i in 0..<53 {
            bl[i] = s
            s += 1 << Int(SileoInstaller.zstdMLBits[i])
        }
        return bl
    }()

    private static let zstdDefaultLL: ZstdFSE = zstdMakeTable(
        [81, 16, 99, 140, 49, 198, 24, 99, 12, 33, 196, 24, 99, 102, 102, 134, 70, 146, 4], 6)
    private static let zstdDefaultML: ZstdFSE = zstdMakeTable(
        [33, 20, 196, 24, 99, 140, 33, 132, 16, 66, 8, 33, 132, 16, 66, 8, 33, 68, 68,
         68, 68, 68, 68, 68, 68, 36, 9], 6)
    private static let zstdDefaultOF: ZstdFSE = zstdMakeTable(
        [32, 132, 16, 66, 102, 70, 68, 68, 68, 68, 36, 73, 2], 5)

    private static func zstdMakeTable(_ seed: [UInt8], _ maxAcc: Int) -> ZstdFSE {
        if let (_, t) = zstdReadFSE(seed, 0, maxAcc) { return t }
        return ZstdFSE(acc: 0, syms: [0], nbits: [0], next: [0])
    }

    private static func zstdMSB(_ v: Int) -> Int {
        var bits = 0
        while (1 << bits) <= v { bits += 1 }
        return bits - 1
    }

    private static func zstdReadFSE(_ dat: [UInt8], _ bt0: Int, _ maxAcc: Int) -> (Int, ZstdFSE)? {
        guard bt0 >= 0, bt0 < dat.count else { return nil }
        func b8(_ i: Int) -> Int { (i >= 0 && i < dat.count) ? Int(dat[i]) : 0 }
        var tpos = (bt0 << 3) + 4
        let al = Int(dat[bt0] & 15) + 5
        if al > maxAcc { return nil }
        let sz = 1 << al
        var probs = sz
        var sym = -1
        var ht = sz
        var freq = [Int](repeating: 0, count: 256)
        var syms = [UInt8](repeating: 0, count: sz)
        while sym < 255 && probs > 0 {
            let bits = zstdMSB(probs + 1)
            let cbt = tpos >> 3
            let msk = (1 << (bits + 1)) - 1
            let val0 = ((b8(cbt) | (b8(cbt + 1) << 8) | (b8(cbt + 2) << 16)) >> (tpos & 7)) & msk
            let msk1fb = (1 << bits) - 1
            let msv = msk - probs - 1
            var val = val0
            let sval = val & msk1fb
            if sval < msv {
                tpos += bits
                val = sval
            } else {
                tpos += bits + 1
                if val > msk1fb { val -= msv }
            }
            sym += 1
            val -= 1
            freq[sym] = val
            if val == -1 {
                probs += val
                ht -= 1
                syms[ht] = UInt8(sym)
            } else {
                probs -= val
            }
            if val == 0 {
                var re = 0
                repeat {
                    let rbt = tpos >> 3
                    re = ((b8(rbt) | (b8(rbt + 1) << 8)) >> (tpos & 7)) & 3
                    tpos += 2
                    sym += re
                } while re == 3
            }
        }
        if sym > 255 || probs != 0 { return nil }
        var sympos = 0
        let sstep = (sz >> 1) + (sz >> 3) + 3
        let smask = sz - 1
        var dstate = [Int](repeating: 0, count: 256)
        for s in 0...max(0, sym) {
            let sf = freq[s]
            // Как в FSE_buildDTable: счётчик состояний символа стартует
            // с его частоты (а для «менее 1» — с 1 = -(-1)).
            dstate[s] = sf < 1 ? -sf : sf
            if sf < 1 { continue }
            for _ in 0..<sf {
                syms[sympos] = UInt8(s)
                repeat {
                    sympos = (sympos + sstep) & smask
                } while sympos >= ht
            }
        }
        if sympos != 0 { return nil }
        var nbits = [UInt8](repeating: 0, count: sz)
        var next = [Int](repeating: 0, count: sz)
        for i in 0..<sz {
            let sIdx = Int(syms[i])
            let ns = dstate[sIdx]
            dstate[sIdx] = ns + 1
            let nb = al - zstdMSB(ns)
            nbits[i] = UInt8(nb)
            next[i] = (ns << nb) - sz
        }
        return (((tpos + 7) >> 3), ZstdFSE(acc: al, syms: syms, nbits: nbits, next: next))
    }

    private static func zstdReadHuff(_ dat: [UInt8], _ bt0: Int) -> (Int, ZstdHuff)? {
        func b8(_ i: Int) -> Int { (i >= 0 && i < dat.count) ? Int(dat[i]) : 0 }
        var bt = bt0
        var hw = [Int](repeating: 0, count: 256)
        var wc = -1
        let hb = b8(bt)
        if hb < 128 {
            guard let (ebt, fdt) = zstdReadFSE(dat, bt + 1, 6) else { return nil }
            bt += hb
            let epos = ebt << 3
            let lb = b8(bt)
            if lb == 0 { return nil }
            var st1 = 0
            var st2 = 0
            var btr1 = fdt.acc
            var btr2 = btr1
            var fpos = ((bt + 1) << 3) - 8 + zstdMSB(lb)
            while true {
                fpos -= btr1
                if fpos < epos { break }
                var cbt = fpos >> 3
                st1 += ((b8(cbt) | (b8(cbt + 1) << 8)) >> (fpos & 7)) & ((1 << btr1) - 1)
                wc += 1
                if wc > 255 || st1 < 0 || st1 >= fdt.syms.count { return nil }
                hw[wc] = Int(fdt.syms[st1])
                fpos -= btr2
                if fpos < epos { break }
                cbt = fpos >> 3
                st2 += ((b8(cbt) | (b8(cbt + 1) << 8)) >> (fpos & 7)) & ((1 << btr2) - 1)
                wc += 1
                if wc > 255 || st2 < 0 || st2 >= fdt.syms.count { return nil }
                hw[wc] = Int(fdt.syms[st2])
                btr1 = Int(fdt.nbits[st1])
                st1 = fdt.next[st1]
                btr2 = Int(fdt.nbits[st2])
                st2 = fdt.next[st2]
            }
            wc += 1
            if wc > 255 || wc < 0 { return nil }
        } else {
            wc = hb - 127
            var i = 0
            while i < wc {
                bt += 1
                let byte = b8(bt)
                hw[i] = byte >> 4
                hw[i + 1] = byte & 15
                i += 2
            }
            // Сдвиг на следующий байт после весов делает общий return (bt + 1)
            // в конце функции (в fzstd это ++bt прямо здесь).
        }
        var wes = 0
        for i in 0..<wc {
            let wt = hw[i]
            if wt > 11 { return nil }
            if wt > 0 { wes += 1 << (wt - 1) }
        }
        let mb = zstdMSB(wes) + 1
        let ts = 1 << mb
        let rem = ts - wes
        if (rem & (rem - 1)) != 0 { return nil }
        hw[wc] = zstdMSB(rem) + 1
        wc += 1
        var rc = [Int](repeating: 0, count: 16)
        for i in 0..<wc {
            let wt = hw[i]
            let v = wt > 0 ? (mb + 1 - wt) : 0
            hw[i] = v
            rc[v] += 1
        }
        var nb = [UInt8](repeating: 0, count: ts)
        var syms = [UInt8](repeating: 0, count: ts)
        var ri = [Int](repeating: 0, count: 16)
        ri[mb] = 0
        var i = mb
        while i > 0 {
            let pv = ri[i]
            ri[i - 1] = pv + rc[i] * (1 << (mb - i))
            var k = pv
            while k < ri[i - 1] {
                nb[k] = UInt8(i)
                k += 1
            }
            i -= 1
        }
        if ri[0] != ts { return nil }
        for s in 0..<wc {
            let bits = hw[s]
            if bits > 0 {
                let code = ri[bits]
                ri[bits] = code + (1 << (mb - bits))
                var k = code
                while k < ri[bits] {
                    syms[k] = UInt8(s)
                    k += 1
                }
            }
        }
        // В FSE-ветке последний байт весов лежит в bt, за ним — уже данные
        // потоков (в эталонном fzstd n успевает увеличиться на 1).
        return (bt + 1, ZstdHuff(bits: mb, syms: syms, nbits: nb))
    }

    private static func zstdHuffStream(_ dat: [UInt8], _ start: Int, _ end: Int,
                                       _ lit: inout [UInt8], _ litStart: Int, _ litEnd: Int,
                                       _ hu: ZstdHuff) -> Bool {
        if end <= start || end > dat.count { return false }
        let arr = Array(dat[start..<end])
        let len = arr.count
        let lb = Int(arr[len - 1])
        if lb == 0 { return false }
        let msk = (1 << hu.bits) - 1
        let eb = -hu.bits
        var st = 0
        var btr = hu.bits
        var pos = (len << 3) - 8 + zstdMSB(lb) - btr
        var i = litStart
        func a8(_ idx: Int) -> Int { (idx >= 0 && idx < len) ? Int(arr[idx]) : 0 }
        while pos > eb && i < litEnd {
            let cbt = pos >> 3
            let val = (a8(cbt) | (a8(cbt + 1) << 8) | (a8(cbt + 2) << 16)) >> (pos & 7)
            st = ((st << btr) | val) & msk
            if st < 0 || st >= hu.syms.count { return false }
            lit[i] = hu.syms[st]
            i += 1
            btr = Int(hu.nbits[st])
            pos -= btr
        }
        return pos == eb && i == litEnd
    }

    private static func zstdCompressedBlock(_ dat: [UInt8], _ start: Int, _ ebt: Int,
                                            _ st: ZstdState) -> Bool {
        func b8(_ i: Int) -> Int { (i >= 0 && i < dat.count) ? Int(dat[i]) : 0 }
        var bt = start
        let b3 = b8(bt)
        let lbt = b3 & 3
        let sf = (b3 >> 2) & 3
        var lss = b3 >> 4
        var lcs = 0
        let s4: Int
        if lbt < 2 {
            s4 = 0
            if (sf & 1) != 0 {
                lss |= b8(bt + 1) << 4
                if (sf & 2) != 0 {
                    lss |= b8(bt + 2) << 12
                    bt += 2
                } else {
                    bt += 1
                }
            } else {
                lss = b3 >> 3
            }
        } else {
            s4 = sf
            if sf < 2 {
                lss |= (b8(bt + 1) & 63) << 4
                lcs = (b8(bt + 1) >> 6) | (b8(bt + 2) << 2)
                bt += 2
            } else if sf == 2 {
                lss |= (b8(bt + 1) << 4) | ((b8(bt + 2) & 3) << 12)
                lcs = (b8(bt + 2) >> 2) | (b8(bt + 3) << 6)
                bt += 3
            } else {
                lss |= (b8(bt + 1) << 4) | ((b8(bt + 2) & 63) << 12)
                lcs = (b8(bt + 2) >> 6) | (b8(bt + 3) << 2) | (b8(bt + 4) << 10)
                bt += 4
            }
        }
        bt += 1
        if lss < 0 || lss > (1 << 22) { return false }
        var lit = [UInt8](repeating: 0, count: lss)
        if lbt == 0 {
            guard bt + lss <= dat.count else { return false }
            for i in 0..<lss { lit[i] = dat[bt + i] }
            bt += lss
        } else if lbt == 1 {
            guard bt < dat.count else { return false }
            let v = dat[bt]
            bt += 1
            for i in 0..<lss { lit[i] = v }
        } else {
            var hu = st.huff
            if lbt == 2 {
                guard let (nbt, tbl) = zstdReadHuff(dat, bt) else { return false }
                lcs += bt - nbt
                bt = nbt
                st.huff = tbl
                hu = tbl
            }
            guard let huf = hu else { return false }
            let litStart = bt
            let litDataEnd = bt + lcs
            guard lcs >= 0, litDataEnd <= dat.count else { return false }
            if s4 != 0 {
                guard lcs >= 6 else { return false }
                let sz1 = (lss + 3) >> 2
                let sz2 = sz1 << 1
                let sz3 = sz1 + sz2
                var p = litStart
                let s1 = b8(p) | (b8(p + 1) << 8)
                let s2 = b8(p + 2) | (b8(p + 3) << 8)
                let s3 = b8(p + 4) | (b8(p + 5) << 8)
                p += 6
                if !zstdHuffStream(dat, p, p + s1, &lit, 0, sz1, huf) { return false }
                p += s1
                if !zstdHuffStream(dat, p, p + s2, &lit, sz1, sz2, huf) { return false }
                p += s2
                if !zstdHuffStream(dat, p, p + s3, &lit, sz2, sz3, huf) { return false }
                p += s3
                if !zstdHuffStream(dat, p, litDataEnd, &lit, sz3, lss, huf) { return false }
            } else {
                if !zstdHuffStream(dat, litStart, litDataEnd, &lit, 0, lss, huf) { return false }
            }
            bt = litDataEnd
        }
        var ns = b8(bt)
        bt += 1
        if ns == 0 {
            st.out.append(contentsOf: lit)
            return true
        }
        if ns == 255 {
            ns = (b8(bt) | (b8(bt + 1) << 8)) + 0x7F00
            bt += 2
        } else if ns > 127 {
            ns = ((ns - 128) << 8) | b8(bt)
            bt += 1
        }
        let scm = b8(bt)
        bt += 1
        if scm & 3 != 0 { return false }
        var dts: [ZstdFSE] = [zstdDefaultML, zstdDefaultOF, zstdDefaultLL]
        var ti = 2
        while ti >= 0 {
            let md = (scm >> ((ti << 1) + 2)) & 3
            if md == 1 {
                let sym = b8(bt)
                bt += 1
                dts[ti] = ZstdFSE(acc: 0, syms: [UInt8(sym)], nbits: [0], next: [0])
            } else if md == 2 {
                guard let (nbt, tbl) = zstdReadFSE(dat, bt, 9 - (ti & 1)) else { return false }
                bt = nbt
                dts[ti] = tbl
            } else if md == 3 {
                guard let prev = st.fse[ti] else { return false }
                dts[ti] = prev
            }
            ti -= 1
        }
        st.fse = dts
        let mlt = dts[0]
        let oct = dts[1]
        let llt = dts[2]
        let lb = b8(ebt - 1)
        if lb == 0 { return false }
        var spos = (ebt << 3) - 8 + zstdMSB(lb) - llt.acc
        var cbt = spos >> 3
        var lst = ((b8(cbt) | (b8(cbt + 1) << 8)) >> (spos & 7)) & ((1 << llt.acc) - 1)
        spos -= oct.acc
        cbt = spos >> 3
        var ost = ((b8(cbt) | (b8(cbt + 1) << 8)) >> (spos & 7)) & ((1 << oct.acc) - 1)
        spos -= mlt.acc
        cbt = spos >> 3
        var mst = ((b8(cbt) | (b8(cbt + 1) << 8)) >> (spos & 7)) & ((1 << mlt.acc) - 1)
        var lpos = 0
        var remaining = ns
        while remaining > 0 {
            remaining -= 1
            if lst < 0 || lst >= llt.syms.count || mst < 0 || mst >= mlt.syms.count
                || ost < 0 || ost >= oct.syms.count { return false }
            let llc = Int(llt.syms[lst])
            let lbtr = Int(llt.nbits[lst])
            let mlc = Int(mlt.syms[mst])
            let mbtr = Int(mlt.nbits[mst])
            let ofc = Int(oct.syms[ost])
            let obtr = Int(oct.nbits[ost])
            if llc >= SileoInstaller.zstdLLBits.count || mlc >= SileoInstaller.zstdMLBits.count { return false }
            spos -= ofc
            cbt = spos >> 3
            let ofp = 1 << ofc
            let raw4 = UInt32(truncatingIfNeeded: b8(cbt))
                | (UInt32(truncatingIfNeeded: b8(cbt + 1)) << 8)
                | (UInt32(truncatingIfNeeded: b8(cbt + 2)) << 16)
                | (UInt32(truncatingIfNeeded: b8(cbt + 3)) << 24)
            var off = ofp + Int((raw4 >> UInt32(spos & 7)) & UInt32(truncatingIfNeeded: ofp - 1))
            spos -= Int(SileoInstaller.zstdMLBits[mlc])
            cbt = spos >> 3
            let mlExtra = (b8(cbt) | (b8(cbt + 1) << 8) | (b8(cbt + 2) << 16)) >> (spos & 7)
            let ml = SileoInstaller.zstdMLBase[mlc] + (mlExtra & ((1 << Int(SileoInstaller.zstdMLBits[mlc])) - 1))
            spos -= Int(SileoInstaller.zstdLLBits[llc])
            cbt = spos >> 3
            let llExtra = (b8(cbt) | (b8(cbt + 1) << 8) | (b8(cbt + 2) << 16)) >> (spos & 7)
            let ll = SileoInstaller.zstdLLBase[llc] + (llExtra & ((1 << Int(SileoInstaller.zstdLLBits[llc])) - 1))
            spos -= lbtr
            cbt = spos >> 3
            lst = llt.next[lst] + (((b8(cbt) | (b8(cbt + 1) << 8)) >> (spos & 7)) & ((1 << lbtr) - 1))
            spos -= mbtr
            cbt = spos >> 3
            mst = mlt.next[mst] + (((b8(cbt) | (b8(cbt + 1) << 8)) >> (spos & 7)) & ((1 << mbtr) - 1))
            spos -= obtr
            cbt = spos >> 3
            ost = oct.next[ost] + (((b8(cbt) | (b8(cbt + 1) << 8)) >> (spos & 7)) & ((1 << obtr) - 1))
            if off > 3 {
                st.reps[2] = st.reps[1]
                st.reps[1] = st.reps[0]
                off -= 3
                st.reps[0] = off
            } else {
                let idx = off - (ll != 0 ? 1 : 0)
                if idx != 0 {
                    if idx < 0 || idx > 3 { return false }
                    off = idx == 3 ? st.reps[0] - 1 : st.reps[idx]
                    if idx > 1 { st.reps[2] = st.reps[1] }
                    st.reps[1] = st.reps[0]
                    st.reps[0] = off
                } else {
                    off = st.reps[0]
                }
            }
            if ll > 0 {
                guard lpos + ll <= lit.count else { return false }
                for k in 0..<ll { st.out.append(lit[lpos + k]) }
                lpos += ll
            }
            let src = st.out.count - off
            guard src >= 0, off > 0 else { return false }
            var s = src
            for _ in 0..<ml {
                st.out.append(st.out[s])
                s += 1
            }
        }
        if lpos < lit.count {
            st.out.append(contentsOf: lit[lpos..<lit.count])
        }
        return true
    }

    static func unzstd(_ input: [UInt8]) -> [UInt8]? {
        let dat = input
        var pos = 0
        var result: [UInt8] = []
        while pos < dat.count {
            guard pos + 5 <= dat.count else { return nil }
            let n3 = Int(dat[pos]) | (Int(dat[pos + 1]) << 8) | (Int(dat[pos + 2]) << 16)
            if n3 == 0x2FB528 && dat[pos + 3] == 253 {
                let flg = Int(dat[pos + 4])
                if flg & 8 != 0 { return nil }
                let ss = (flg >> 5) & 1
                let cc = (flg >> 2) & 1
                let df = flg & 3
                let fcf = flg >> 6
                var bt = pos + (6 - ss)
                let db = df == 3 ? 4 : df
                bt += db
                let fsb = fcf != 0 ? (1 << fcf) : ss
                bt += fsb
                guard bt <= dat.count else { return nil }
                let st = ZstdState()
                st.out = result
                while true {
                    guard bt + 3 <= dat.count else { return nil }
                    let b0 = Int(dat[bt])
                    let lastBlock = (b0 & 1) == 1
                    let btype = (b0 >> 1) & 3
                    let sz = (b0 >> 3) | (Int(dat[bt + 1]) << 5) | (Int(dat[bt + 2]) << 13)
                    let pdata = bt + 3
                    let blockEnd = pdata + sz
                    if btype == 1 {
                        guard pdata < dat.count else { return nil }
                        st.out.append(contentsOf: [UInt8](repeating: dat[pdata], count: sz))
                        bt = pdata + 1
                    } else if btype == 0 {
                        guard blockEnd <= dat.count else { return nil }
                        st.out.append(contentsOf: dat[pdata..<blockEnd])
                        bt = blockEnd
                    } else if btype == 2 {
                        guard blockEnd <= dat.count else { return nil }
                        if !zstdCompressedBlock(dat, pdata, blockEnd, st) { return nil }
                        bt = blockEnd
                    } else {
                        return nil
                    }
                    if lastBlock { break }
                }
                if cc != 0 { bt += 4 }
                if bt > dat.count { return nil }
                result = st.out
                pos = bt
            } else if ((n3 >> 4) | (Int(dat[pos + 3]) << 20)) == 0x184D2A5 {
                guard pos + 8 <= dat.count else { return nil }
                let len = Int(dat[pos + 4]) | (Int(dat[pos + 5]) << 8) | (Int(dat[pos + 6]) << 16) | (Int(dat[pos + 7]) << 24)
                pos += 8 + len
            } else {
                return nil
            }
        }
        return result
    }
}



// MARK: - База dpkg (список установленных пакетов)

/// Запись установленного пакета из базы dpkg (/var/jb/Library/dpkg/status).
struct DebianPackageInfo {
    let package: String
    let version: String
    let architecture: String
    let maintainer: String
    let description: String
    let status: String
}

/// Чтение и разбор текстовой базы dpkg: stanzas «Key: Value» с продолжениями
/// строк (dpkg/status). Показывает только реальные записи; если базы нет или
/// она не читается, возвращает честное сообщение об ошибке.
enum DebianPackageStatusReader {
    struct ReadResult {
        let packages: [DebianPackageInfo]
        let databasePath: String?
        let error: String?
    }

    /// Ищет базу dpkg в /var/jb, затем в резервном Documents/jbroot.
    static func readInstalledPackages() -> ReadResult {
        let fm = FileManager.default
        var readErrors: [String] = []
        for root in [SileoInstaller.installRoot, SileoInstaller.fallbackInstallRoot.path] {
            let candidates = [root + "/Library/dpkg/status", root + "/var/lib/dpkg/status"]
            guard let path = candidates.first(where: { fm.fileExists(atPath: $0) }) else { continue }
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                guard let content = text else {
                    return ReadResult(packages: [], databasePath: path,
                                      error: "Файл базы dpkg не читается как текст: \(path)")
                }
                let packages = parse(content)
                return ReadResult(packages: packages, databasePath: path, error: nil)
            } catch {
                readErrors.append("\(path): \(error.localizedDescription)")
            }
        }
        if !readErrors.isEmpty {
            let reason = readErrors.joined(separator: "; ")
            return ReadResult(packages: [], databasePath: nil,
                              error: "Ошибка чтения базы dpkg: \(reason)")
        }
        let expected = SileoInstaller.installRoot + "/Library/dpkg/status"
        return ReadResult(packages: [], databasePath: nil,
                          error: "База dpkg ещё не создана: \(expected) не найден. Установите Procursus bootstrap и Sileo.")
    }

    /// Разбирает текст dpkg/status в список установленных пакетов.
    static func parse(_ text: String) -> [DebianPackageInfo] {
        var result: [DebianPackageInfo] = []
        var fields: [String: String] = [:]
        var lastKey: String?

        func finishStanza() {
            defer {
                fields = [:]
                lastKey = nil
            }
            guard let package = fields["Package"], !package.isEmpty else { return }
            let status = fields["Status"] ?? ""
            if !status.isEmpty, !status.contains("installed") { return }
            result.append(DebianPackageInfo(
                package: package,
                version: fields["Version"] ?? "—",
                architecture: fields["Architecture"] ?? "—",
                maintainer: fields["Maintainer"] ?? "—",
                description: fields["Description"] ?? "—",
                status: status.isEmpty ? "—" : status
            ))
        }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty {
                finishStanza()
                continue
            }
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                guard let key = lastKey else { continue }
                let continuation = String(line.drop { $0 == " " || $0 == "\t" })
                let existing = fields[key] ?? ""
                if key == "Description" {
                    fields[key] = existing.isEmpty ? continuation : existing + "\n" + continuation
                } else {
                    fields[key] = existing.isEmpty ? continuation : existing + " " + continuation
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
            fields[key] = value
            lastKey = key
        }
        finishStanza()

        result.sort { $0.package.lowercased() < $1.package.lowercased() }
        return result
    }
}
