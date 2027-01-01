import Foundation
import Compression
import Darwin
import CryptoKit

// MARK: - Kernel activity gate

/// Флаг «сейчас идёт krw_init или krw_deinit». Terminus держит общий
/// NSRecursiveLock на всё время инициализации (включая скачивание kernelcache
/// и KASLR-раскрытие — десятки секунд), и любой вызов krw_is_ready() с главного
/// потока (таймер статуса в MainController) блокирует UI до конца init.
/// Системный watchdog убивает зависшее приложение, а смерть процесса с уже
/// запущенным эксплойтом Terminus роняет ядро (ребут). Пока флаг установлен,
/// главный поток не трогает krw_is_ready().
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

// MARK: - Kernel activity gate end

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

            // Создаём /var/jb минимальным вмешательством в ядро: временный ucred
            // launchd (uid 0 + sandbox launchd). Обход sandbox через RPK* оставлен
            // резервным: на устройстве он приводил к панике ядра при нажатии
            // «Установить Sileo».
            var elevation: KernelPrivilegeEscalation.Session?
            if RPJKrwIsReady() {
                let (session, reason) = KernelPrivilegeEscalation.acquire()
                if let session = session {
                    elevation = session
                    DiagnosticsManager.shared.log("[Bootstrap] Временный uid 0 через ucred \(session.donorName) (pid \(session.donorPID)).")
                } else {
                    DiagnosticsManager.shared.log("[Bootstrap] Повышение прав недоступно: \(reason ?? "неизвестная причина")")
                }
            }
            var rootWriteOpen = false
            var rootWriteError: NSString?
            if elevation == nil && RPJKrwIsReady() {
                DiagnosticsManager.shared.log("[Bootstrap] ucred недоступен — пробую RPKBeginRootFileWrite.")
            }
            if elevation == nil && RPJKrwIsReady(), RPKBeginRootFileWrite(&rootWriteError) {
                rootWriteOpen = true
                let info = RPKRootFileWriteInfo()
                if !info.isEmpty {
                    DiagnosticsManager.shared.log("[Bootstrap] Доступ к \(self.jbRoot) открыт: \(info)")
                }
            } else if elevation == nil, let reason = rootWriteError {
                DiagnosticsManager.shared.log("[Bootstrap] Прямая запись в \(self.jbRoot) недоступна: \(reason)")
            }
            defer {
                if rootWriteOpen { RPKEndRootFileWrite() }
                if let session = elevation {
                    let restored = KernelPrivilegeEscalation.release(session)
                    DiagnosticsManager.shared.log(restored
                        ? "[Bootstrap] Исходный ucred возвращён процессу."
                        : "[Bootstrap] ВНИМАНИЕ: не удалось вернуть исходный ucred.")
                }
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
    case respring

    var title: String {
        switch self {
        case .kernel:
            return "Сессия Terminus (Kernel R/W)"
        case .bootstrap:
            return "Procursus bootstrap (dpkg, apt, coreutils)"
        case .download:
            return "Загрузка Sileo 2.5.1 (.deb)"
        case .unpack:
            return "Распаковка пакета (ar → tar/xz/gzip)"
        case .install:
            return "Установка Sileo (/var/jb или контейнер)"
        case .respring:
            return "Респринг SpringBoard"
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
    static let sileoPackageURL = URL(string: "https://github.com/Sileo/Sileo/releases/download/2.5.1/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb")!
    static let installRoot = "/var/jb"
    /// Смена владельца файлов через APFS fsnode (kernel R/W). Отключено после
    /// паники ядра `zone bound checks` на iOS 27 во время установки Sileo:
    /// файлы остаются владельца mobile, права из tar (755 и т.п.) сохраняются.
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
    /// Свободное место: архив 21 МБ + tar на диске 103 МБ + staging ~100 МБ +
    /// копия в /var/jb ~100 МБ с запасом.
    static let bootstrapRequiredFreeBytes: Int64 = 512 * 1024 * 1024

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

    func downloadPackage(progress: @escaping (Double) -> Void,
                         completion: @escaping (URL?, String?) -> Void) {
        let delegate = SileoDownloadDelegate()
        delegate.onProgress = { value in
            DispatchQueue.main.async { progress(value) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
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
        request.timeoutInterval = 120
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
    /// держится в памяти целиком, а читается потом через mmap.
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
            do {
                let data = try Data(contentsOf: debURL)
                guard let members = Self.arMembers(of: data) else {
                    DispatchQueue.main.async { completion(nil, "Не удалось разобрать ar-контейнер .deb") }
                    return
                }
                log("deb: \(data.count) байт; члены ar: \(members.map { $0.name }.joined(separator: ", "))")
                if let controlError = Self.verifyControl(members: members, log: log) {
                    DispatchQueue.main.async { completion(nil, controlError) }
                    return
                }
                guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
                    DispatchQueue.main.async { completion(nil, "В .deb нет члена data.tar") }
                    return
                }
                let tarData: Data
                if dataMember.name.hasSuffix(".gz") {
                    guard let inflated = Self.gunzip(dataMember.payload) else {
                        DispatchQueue.main.async { completion(nil, "gzip data.tar не распаковался") }
                        return
                    }
                    tarData = inflated
                } else if dataMember.name.hasSuffix(".xz") {
                    let bytes = [UInt8](dataMember.payload)
                    guard let inflated = Self.unxz(dataMember.payload), !inflated.isEmpty else {
                        DispatchQueue.main.async { completion(nil, "xz-поток data.tar.xz не декодировался (LZMA2)") }
                        return
                    }
                    log("xz: \(bytes.count) → \(inflated.count) байт (LZMA2)")
                    tarData = inflated
                } else if dataMember.name.hasSuffix(".zst") {
                    let bytes = [UInt8](dataMember.payload)
                    guard let raw = Self.unzstd(bytes), !raw.isEmpty else {
                        DispatchQueue.main.async { completion(nil, "zstd-поток data.tar.zst не декодировался") }
                        return
                    }
                    log("zstd: \(bytes.count) → \(raw.count) байт")
                    tarData = Data(raw)
                } else if dataMember.name.hasSuffix(".tar") {
                    tarData = dataMember.payload
                } else {
                    let suffix = dataMember.name.replacingOccurrences(of: "data.tar", with: "")
                    DispatchQueue.main.async {
                        completion(nil, "Сжатие data.tar\(suffix) пока не поддерживается (поддерживаются xz, gzip, zstd и несжатый tar)")
                    }
                    return
                }
                log("\(dataMember.name): \(dataMember.payload.count) байт → tar \(tarData.count) байт")
                let staging = self.workDirectory.appendingPathComponent("staging", isDirectory: true)
                try? FileManager.default.removeItem(at: staging)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let files = try Self.extractTar(tarData, into: staging, log: log)
                log("staging готов: \(files) файлов")
                DispatchQueue.main.async { completion(staging, nil) }
            } catch {
                DispatchQueue.main.async { completion(nil, error.localizedDescription) }
            }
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
    /// Каждая запись обрабатывается в собственном autoreleasepool: на фоновой
    /// GCD-очереди без него десятки тысяч autoreleased объектов Foundation
    /// (URL/Data/NSString из FileManager) копятся до конца цикла. На Procursus
    /// bootstrap (~10 тыс. файлов) память росла до jetsam-убийства приложения,
    /// а смерть процесса с активной сессией Terminus без krw_deinit приводит
    /// к панике ядра и перезагрузке устройства.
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

        /// Обрабатывает одну запись tar и возвращает смещение следующей (-1 — конец архива).
        func processEntry(at entryOffset: Int) throws -> Int {
            let headerData = data.subdata(in: entryOffset..<(entryOffset + 512))
            let h = [UInt8](headerData)
            if h.allSatisfy({ $0 == 0 }) { return -1 }

            let rawName = tarString(h, 0, 100)
            let mode = tarOctal(h, 100, 8) ?? 0o644
            let size = tarOctal(h, 124, 12) ?? 0
            let type = h[156]
            let linkName = tarString(h, 157, 100)
            let prefix = tarString(h, 345, 155)

            let payloadStart = entryOffset + 512
            guard payloadStart + size <= total else {
                throw NSError(domain: "SileoInstaller", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Обрезанный tar: запись выходит за пределы архива"])
            }
            let payload = data.subdata(in: payloadStart..<(payloadStart + size))
            let nextOffset = payloadStart + ((size + 511) / 512) * 512

            // GNU longname (L = 76) и PAX-заголовки (x = 120, g = 103)
            if type == 76 {
                if let s = String(data: payload, encoding: .utf8) {
                    longName = s.replacingOccurrences(of: "\0", with: "")
                }
                return nextOffset
            }
            if type == 120 || type == 103 {
                if let s = String(data: payload, encoding: .utf8) {
                    for line in s.split(separator: "\n") {
                        if let range = line.range(of: " path=") {
                            paxPath = String(line[range.upperBound...])
                        }
                    }
                }
                return nextOffset
            }

            var entryName = prefix.isEmpty ? rawName : prefix + "/" + rawName
            if let name = longName { entryName = name; longName = nil }
            if let name = paxPath { entryName = name; paxPath = nil }
            guard let relPath = normalizeTarPath(entryName) else { return nextOffset }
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
            return nextOffset
        }

        while offset + 512 <= total {
            if let progress = progress {
                let fraction = min(1.0, Double(offset) / Double(max(total, 1)))
                if fraction - lastReported >= 0.02 {
                    lastReported = fraction
                    progress(fraction)
                }
            }
            let nextOffset = try autoreleasepool {
                try processEntry(at: offset)
            }
            if nextOffset < 0 { break }
            offset = nextOffset
        }
        log("tar: файлов \(files), каталогов \(dirs)")
        return files
    }

    /// Потоковая распаковка tar из файла: читает архив блоками по 64 КиБ и пишет
    /// файлы сразу на диск. Не держит 100+ МБ tar в памяти (mmap держал весь объём
    /// в footprint приложения): при активной сессии Terminus jetsam-убийство
    /// приложения без krw_deinit роняет ядро и устройство перезагружается.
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

    /// Текущий phys_footprint процесса в МБ (для журнала — видно, близко ли jetsam).
    static func memoryFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size /
                                           MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.phys_footprint / (1024 * 1024))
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
    /// После перезагрузки sandbox приложения не видит /var/jb, пока Terminus не
    /// выдаст токены через RPKBeginRootFileWrite, поэтому при активной сессии
    /// ядра доступ открывается перед проверкой.
    func isBootstrapInstalled() -> Bool {
        _ = Self.ensureRootVisible()
        let fm = FileManager.default
        return fm.fileExists(atPath: "\(Self.installRoot)/usr/bin/dpkg")
            && fm.fileExists(atPath: "\(Self.installRoot)/usr/bin/apt-get")
    }

    /// Проверяет видимость /var/jb. После перезагрузки sandbox приложения не
    /// видит /var/jb, пока Terminus не выдаст токены через RPKBeginRootFileWrite,
    /// поэтому при активной сессии ядра доступ открывается перед проверкой.
    @discardableResult
    static func ensureRootVisible() -> Bool {
        if FileManager.default.fileExists(atPath: "\(installRoot)/usr/bin/dpkg") {
            return true
        }
        guard RPJKrwIsReady() else { return false }
        var error: NSString?
        let opened = RPKBeginRootFileWrite(&error)
        if !opened, let error = error {
            DiagnosticsManager.shared.log("[Bootstrap] RPKBeginRootFileWrite: \(error)")
        }
        return opened || FileManager.default.fileExists(atPath: "\(installRoot)/usr/bin/dpkg")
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
    func downloadBootstrap(progress: @escaping (Double) -> Void,
                           completion: @escaping (URL?, String?) -> Void) {
        let delegate = SileoDownloadDelegate()
        delegate.onProgress = { value in
            DispatchQueue.main.async { progress(value) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        downloadSession = session
        downloadDelegate = delegate
        delegate.onFinish = { [weak self] data, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.downloadSession = nil
                self.downloadDelegate = nil
                if let error = error {
                    completion(nil, "Сеть (bootstrap): \(error.localizedDescription)")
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
        request.timeoutInterval = 120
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
                                         log: (String) -> Void,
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
            log("bootstrap: krw_init статус \(status), готов=\(RPJKrwIsReady())")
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
        // Распакованный tar Procursus — около 103 МБ. Держим его в файле и читаем
        // через mmap: пик памяти при распаковке снижается с сотен мегабайт до
        // единиц, и приложение с активной сессией Terminus (открытый сокет
        // carrier) не рискует быть убитым jetsam — при этом ядро паниковало.
        let tarURL = workDirectory.appendingPathComponent("bootstrap-\(Self.bootstrapVersion).tar")
        try? fm.removeItem(at: tarURL)
        guard Self.decompressTarToFile(name: archiveURL.lastPathComponent,
                                       payload: archive,
                                       destination: tarURL,
                                       log: log) else {
            return fail("Procursus bootstrap не распаковался (zstd → tar)")
        }
        let staging = workDirectory.appendingPathComponent("bootstrap-staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let tarAttrs = try? fm.attributesOfItem(atPath: tarURL.path)
            let tarBytes = (tarAttrs?[.size] as? NSNumber)?.intValue ?? 0
            log("bootstrap: tar \(tarBytes) байт, память до распаковки \(Self.memoryFootprintMB()) МБ")
            var lastLoggedPercent = -1
            let files = try Self.extractTarFile(at: tarURL, into: staging, log: log) { fraction in
                progress(0.05 + 0.70 * fraction)
                let percent = Int(fraction * 100)
                if percent != lastLoggedPercent {
                    lastLoggedPercent = percent
                    log("bootstrap: tar \(percent)%, память \(Self.memoryFootprintMB()) МБ")
                }
            }
            log("bootstrap tar: файлов \(files), память \(Self.memoryFootprintMB()) МБ")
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
        restartKernelAfterExtraction()
        progress(0.78)

        // 4. Раскладка bootstrap: сначала минимальное вмешательство в ядро —
        // временный ucred launchd (uid 0 + sandbox launchd); обход sandbox через
        // RPK* оставлен резервным (на устройстве он приводил к панике ядра).
        var elevation: KernelPrivilegeEscalation.Session?
        defer {
            if let session = elevation {
                let restored = KernelPrivilegeEscalation.release(session)
                log(restored ? "bootstrap: исходный ucred возвращён"
                             : "bootstrap: ВНИМАНИЕ: ucred не возвращён: \(RPJKrwLastError())")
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
        acquireElevation()
        var rootWriteOpen = false
        var rootWriteError: NSString?
        if elevation == nil && RPJKrwIsReady() {
            log("bootstrap: ucred недоступен — пробую RPKBeginRootFileWrite")
        }
        if elevation == nil && RPJKrwIsReady(), RPKBeginRootFileWrite(&rootWriteError) {
            rootWriteOpen = true
            let info = RPKRootFileWriteInfo()
            if !info.isEmpty {
                log("bootstrap: доступ к /var/jb открыт: \(info)")
            }
        } else if elevation == nil, let reason = rootWriteError {
            log("bootstrap: прямая запись в /var/jb недоступна: \(reason)")
        }
        defer {
            if rootWriteOpen {
                RPKEndRootFileWrite()
            }
        }

        func copyTree(into targetRoot: URL) throws -> Int {
            guard let enumerator = fm.enumerator(at: staging, includingPropertiesForKeys: nil) else {
                throw NSError(domain: "SileoInstaller", code: 13,
                              userInfo: [NSLocalizedDescriptionKey: "staging bootstrap пуст"])
            }
            var totalEntries = 0
            if let counter = fm.enumerator(at: staging, includingPropertiesForKeys: nil) {
                autoreleasepool {
                    while counter.nextObject() != nil { totalEntries += 1 }
                }
            }
            let prefix = staging.standardizedFileURL.path + "/"
            var copied = 0
            var seen = 0
            var lastBucket = -2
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
                        let bucket = Int(share * 10)
                        if bucket != lastBucket {
                            lastBucket = bucket
                            log("bootstrap: копирование в \(targetRoot.path) \(Int(share * 100))%, память \(Self.memoryFootprintMB()) МБ")
                        }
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
                        try? fm.removeItem(at: staging)
                        try? fm.removeItem(at: archiveURL)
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

        let fallback = Self.fallbackInstallRoot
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
            try? fm.removeItem(at: archiveURL)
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
        var copiedFiles: [(url: URL, relative: String)] = []
        while let src = enumerator.nextObject() as? URL {
            // Свой autoreleasepool на запись: даже ~1,5 тыс. файлов Sileo на
            // фоновой очереди не должны копить autoreleased объекты Foundation.
            try autoreleasepool {
                let srcPath = src.standardizedFileURL.path
                guard srcPath.hasPrefix(prefix) else { return }
                let rel = String(srcPath.dropFirst(prefix.count))
                let dst = targetRoot.appendingPathComponent(rel)
                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: srcPath, isDirectory: &isDir)
                if exists && isDir.boolValue {
                    try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                    return
                }
                if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: srcPath) {
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: dst)
                    try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: linkTarget)
                    return
                }
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
                copied += 1
                copiedFiles.append((dst, rel))
                if copied % 50 == 0 {
                    log("скопировано файлов Sileo: \(copied)…")
                }
            }
        }
        if setRootOwnership {
            // Владельца меняем только у скопированных файлов Sileo, не обходя
            // тысячи файлов уже установленного Procursus bootstrap.
            if Self.fsnodeOwnershipEnabled {
                var owned = 0
                var skipped = 0
                for (destination, relative) in copiedFiles {
                    autoreleasepool {
                        var ownerError: NSString?
                        if RPKSetFileOwner(destination.path, 0, 0, &ownerError) {
                            owned += 1
                        } else {
                            skipped += 1
                            if skipped <= 3 {
                                let ownerText = ownerError.map { $0 as String } ?? "?"
                                log("Владелец \(relative) не изменён: \(ownerText)")
                            }
                        }
                    }
                }
                log("Владелец root:wheel установлен для \(owned) файлов" + (skipped > 0 ? ", пропущено \(skipped)" : ""))
            } else {
                log("Владелец файлов оставлен mobile: смена через APFS fsnode отключена")
            }
        }
        log("скопировано файлов в \(targetRoot.path): \(copied)")
        return copied
    }

    private func performInstall(stagingDir: URL, log: (String) -> Void) -> InstallOutcome {
        let fm = FileManager.default
        let systemRoot = URL(fileURLWithPath: Self.installRoot, isDirectory: true)

        // Штатный путь: минимальное вмешательство в ядро — временный ucred
        // launchd (uid 0 + sandbox launchd). Обход sandbox через RPK* (временное
        // расширение своего tmp-каталога + токены для /private/var, APFS fsnode)
        // оставлен резервным: на устройстве он приводил к панике ядра сразу
        // после нажатия «Установить Sileo». Права возвращаются в defer.
        var elevation: KernelPrivilegeEscalation.Session?
        defer {
            if let session = elevation {
                let restored = KernelPrivilegeEscalation.release(session)
                log(restored ? "Исходный ucred возвращён процессу."
                             : "ВНИМАНИЕ: не удалось вернуть исходный ucred: \(RPJKrwLastError())")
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
        acquireElevation()
        var rootWriteOpen = false
        var rootWriteError: NSString?
        if elevation == nil && RPJKrwIsReady() {
            log("ucred недоступен — пробую RPKBeginRootFileWrite")
        }
        if elevation == nil && RPJKrwIsReady(), RPKBeginRootFileWrite(&rootWriteError) {
            rootWriteOpen = true
            let info = RPKRootFileWriteInfo()
            if !info.isEmpty {
                log("Доступ к /var/jb открыт: \(info)")
            }
        } else if elevation == nil, let reason = rootWriteError {
            log("Прямая запись в /var/jb недоступна: \(reason)")
        }
        defer {
            if rootWriteOpen {
                RPKEndRootFileWrite()
            }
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
                                                 setRootOwnership: rootWriteOpen && attempt == 0,
                                                 log: log)
                    let appInfo = systemRoot.appendingPathComponent("Applications/Sileo.app/Info.plist")
                    if fm.fileExists(atPath: appInfo.path) {
                        return InstallOutcome(success: true, installRoot: systemRoot.path,
                                              usedFallback: false, message: nil)
                    }
                    fallbackReason = "Файлы скопированы (\(copied)), но Applications/Sileo.app не найден в \(systemRoot.path)"
                    break
                } catch {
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
        let fallback = Self.fallbackInstallRoot
        log("Используется резервный каталог в контейнере приложения: \(fallback.path)")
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
                // Frame_Content_Size из заголовка кадра: резервируем буфер вывода
                // один раз, чтобы массив не перевыделялся на ~200 МБ при росте.
                let fcsOffset = pos + (6 - ss) + db
                if fsb > 0, fcsOffset + fsb <= dat.count {
                    var contentSize = 0
                    for index in 0..<min(fsb, 8) {
                        contentSize |= Int(dat[fcsOffset + index]) << (8 * index)
                    }
                    if fsb == 2 { contentSize += 256 }
                    if contentSize > 0, contentSize <= 512 * 1024 * 1024 {
                        result.reserveCapacity(contentSize)
                    }
                }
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
                        st.out.append(contentsOf: repeatElement(dat[pdata], count: sz))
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
