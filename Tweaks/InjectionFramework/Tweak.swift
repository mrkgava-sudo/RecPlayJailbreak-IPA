// Tweak - модель расширения (единственное определение struct Tweak в проекте)

import Foundation
import Darwin

struct Tweak {
    let id: String
    let name: String
    let bundleIdentifier: String
    let dylibPath: String?
    /// CFBundleIdentifier целевого процесса; nil — все процессы, запускаемые launchd.
    var targetProcess: String?
    var isEnabled: Bool = false
    var configuration: [String: Any] = [:]

    init(id: String, name: String, bundleIdentifier: String, dylibPath: String? = nil,
         targetProcess: String? = nil) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.dylibPath = dylibPath
        self.targetProcess = targetProcess
    }

    /// Меняет только флаг модели. Реальное включение (копия dylib в bootstrap,
    /// cdhash в trust cache, DYLD_INSERT_LIBRARIES через launchd) выполняет
    /// TweakInjector по вызову JailbreakManager.installTweak.
    mutating func enable() {
        isEnabled = true
    }

    mutating func disable() {
        isEnabled = false
    }
}

// MARK: - Tweak Injector
// Реальное включение твиков: копия dylib в bootstrap (/var/jb/usr/lib/RecPlayTweaks),
// добавление cdhash в trust cache ядра через kernel R/W (KernelTrustCache),
// внедрение через DYLD_INSERT_LIBRARIES: глобально в launchd или на время запуска
// выбранного процесса (launchctl setenv → LSApplicationWorkspace → снятие).
// Статус всегда строится по фактическим проверкам файла, trust cache и launchd,
// а не по одному флагу в реестре.

enum TweakInjector {
    struct Record: Codable {
        let id: String
        let name: String
        let bundleIdentifier: String
        var targetProcess: String?
        var targetExecutable: String?
        var isEnabled: Bool
        let installedPath: String
        let cdhash: String
        let fileSize: Int64
        let addedAt: Date

        init(id: String, name: String, bundleIdentifier: String, targetProcess: String?,
             targetExecutable: String?, isEnabled: Bool, installedPath: String,
             cdhash: String, fileSize: Int64, addedAt: Date) {
            self.id = id
            self.name = name
            self.bundleIdentifier = bundleIdentifier
            self.targetProcess = targetProcess
            self.targetExecutable = targetExecutable
            self.isEnabled = isEnabled
            self.installedPath = installedPath
            self.cdhash = cdhash
            self.fileSize = fileSize
            self.addedAt = addedAt
        }
    }

    struct Status {
        let isFullyApplied: Bool
        let summary: String
        let details: [String]
    }

    struct AppEntry {
        let bundleIdentifier: String
        let name: String
        let executable: String
        let path: String
    }

    private struct CommandResult {
        let exitCode: Int32
        let output: String
        let error: String?

        init(exitCode: Int32, output: String, error: String?) {
            self.exitCode = exitCode
            self.output = output
            self.error = error
        }
    }

    static let directoryName = "RecPlayTweaks"
    static let libraryRelativePath = "usr/lib/RecPlayTweaks"
    static let environmentName = "DYLD_INSERT_LIBRARIES"

    private static let ioLock = NSLock()

    // MARK: - Пути и реестр

    private static var supportDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("TweakInjector", isDirectory: true)
    }

    private static var registryFileURL: URL {
        return supportDirectoryURL.appendingPathComponent("tweaks.json")
    }

    private static var stagedDirectoryURL: URL {
        return supportDirectoryURL.appendingPathComponent("dylibs", isDirectory: true)
    }

    static func encodeRecords(_ records: [Record]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(records)
    }

    static func decodeRecords(_ data: Data) -> [Record] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Record].self, from: data)) ?? []
    }

    private static func loadRecordsUnlocked() -> [Record] {
        guard let data = try? Data(contentsOf: registryFileURL) else { return [] }
        return decodeRecords(data)
    }

    private static func loadRecords() -> [Record] {
        ioLock.lock()
        defer { ioLock.unlock() }
        return loadRecordsUnlocked()
    }

    private static func saveRecordsUnlocked(_ records: [Record]) throws {
        try FileManager.default.createDirectory(at: supportDirectoryURL, withIntermediateDirectories: true)
        let data = try encodeRecords(records)
        try data.write(to: registryFileURL, options: .atomic)
    }

    /// Список сохранённых твиков (от старых к новым).
    static func records() -> [Record] {
        ioLock.lock()
        defer { ioLock.unlock() }
        return loadRecordsUnlocked()
    }

    // MARK: - Чистые помощники (проверяются тестами)

    static func sanitizeFileName(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        var out = ""
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append("_")
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let name = trimmed.isEmpty ? "tweak" : trimmed
        if name.hasSuffix(".dylib") { return name }
        return name + ".dylib"
    }

    static func environmentValue(paths: [String]) -> String {
        var unique: [String] = []
        for path in paths where !path.isEmpty && !path.contains(":") && !unique.contains(path) {
            unique.append(path)
        }
        return unique.joined(separator: ":")
    }

    static func parseEnvironmentValue(_ value: String?) -> [String] {
        guard let value = value else { return [] }
        return value.split(separator: ":").map(String.init).filter { !$0.isEmpty }
    }

    /// Пути dylib, которые должны быть внедрены: глобальные твики (без цели) плюс
    /// твики выбранного процесса. targetProcess == nil — только глобальные.
    static func paths(for records: [Record], targetProcess: String?) -> [String] {
        let normalizedTarget = targetProcess?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result: [String] = []
        for record in records where record.isEnabled {
            let recordTarget = record.targetProcess?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let recordTarget = recordTarget, !recordTarget.isEmpty {
                if let normalizedTarget = normalizedTarget, !normalizedTarget.isEmpty,
                   normalizedTarget == recordTarget.lowercased() {
                    result.append(record.installedPath)
                }
            } else {
                result.append(record.installedPath)
            }
        }
        return result
    }

    static func hexString(_ data: Data) -> String {
        return data.map { String(format: "%02x", $0) }.joined()
    }

    /// Ищет CFBundleExecutable приложения по CFBundleIdentifier в каталогах приложений.
    static func executableName(bundleIdentifier: String, searchRoots: [String]) -> String? {
        let fm = FileManager.default
        let wanted = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        for root in searchRoots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let infoPath = ((root as NSString).appendingPathComponent(entry) as NSString)
                    .appendingPathComponent("Info.plist")
                guard let info = NSDictionary(contentsOfFile: infoPath) else { continue }
                guard let bundleID = info["CFBundleIdentifier"] as? String,
                      bundleID.lowercased() == wanted else { continue }
                if let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty {
                    return executable
                }
            }
        }
        return nil
    }

    static func defaultAppSearchRoots() -> [String] {
        return [
            SileoInstaller.installRoot + "/Applications",
            SileoInstaller.fallbackInstallRoot.appendingPathComponent("Applications").path,
            "/Applications",
        ]
    }

    static func resolveExecutableName(bundleIdentifier: String?) -> String? {
        guard let bundleIdentifier = bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        return executableName(bundleIdentifier: bundleIdentifier, searchRoots: defaultAppSearchRoots())
    }

    /// Список приложений из каталогов для выбора целевого процесса твика.
    static func installedApps(searchRoots: [String] = defaultAppSearchRoots()) -> [AppEntry] {
        let fm = FileManager.default
        var result: [AppEntry] = []
        for root in searchRoots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let bundlePath = (root as NSString).appendingPathComponent(entry)
                let infoPath = (bundlePath as NSString).appendingPathComponent("Info.plist")
                guard let info = NSDictionary(contentsOfFile: infoPath),
                      let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
                      let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty else {
                    continue
                }
                let name = (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? (entry as NSString).deletingPathExtension
                if !result.contains(where: { $0.bundleIdentifier == bundleID }) {
                    result.append(AppEntry(bundleIdentifier: bundleID, name: name,
                                           executable: executable, path: bundlePath))
                }
            }
        }
        return result.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    // MARK: - Импорт dylib

    static func inspectDylib(at path: String) -> (info: BinaryCodeSignature.Info?, error: String?) {
        guard FileManager.default.fileExists(atPath: path) else {
            return (nil, "Файл dylib не найден: \(path)")
        }
        return BinaryCodeSignature.inspect(binaryAt: path)
    }

    /// Копирует выбранный в Files .dylib в контейнер приложения и проверяет его
    /// подпись Mach-O (arm64/arm64e + LC_CODE_SIGNATURE + CodeDirectory).
    static func stageImportedDylib(at url: URL) -> (path: String?, info: BinaryCodeSignature.Info?, error: String?) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: stagedDirectoryURL, withIntermediateDirectories: true)
        } catch {
            return (nil, nil, "Не удалось создать каталог для dylib: \(SileoInstaller.cleanError(error))")
        }
        let destination = stagedDirectoryURL.appendingPathComponent(sanitizeFileName(url.lastPathComponent))
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: url, to: destination)
        } catch {
            return (nil, nil, "Не удалось скопировать dylib: \(SileoInstaller.cleanError(error))")
        }
        let inspection = inspectDylib(at: destination.path)
        guard let info = inspection.info else {
            try? fm.removeItem(at: destination)
            return (nil, nil, inspection.error ?? "dylib не прошёл проверку подписи Mach-O")
        }
        return (destination.path, info, nil)
    }

    // MARK: - DOM/launchd окружение

    static func bootstrapRoot() -> String? {
        let fm = FileManager.default
        if fm.fileExists(atPath: SileoInstaller.installRoot) {
            return SileoInstaller.installRoot
        }
        let fallback = SileoInstaller.fallbackInstallRoot.path
        if fm.fileExists(atPath: fallback) {
            return fallback
        }
        return nil
    }

    private static func fileSize(at path: String) -> Int64 {
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func copyIntoBootstrap(sourcePath: String, root: String,
                                          fileName: String) -> (success: Bool, path: String, message: String) {
        let fm = FileManager.default
        let directory = (root as NSString).appendingPathComponent(libraryRelativePath)
        let destination = (directory as NSString).appendingPathComponent(fileName)
        do {
            try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination) {
                try fm.removeItem(atPath: destination)
            }
            try fm.copyItem(atPath: sourcePath, toPath: destination)
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: destination)
        } catch {
            return (false, destination, "Копирование dylib в \(destination) не удалось: \(SileoInstaller.cleanError(error))")
        }
        let sourceSize = ((try? fm.attributesOfItem(atPath: sourcePath))?[.size] as? NSNumber)?.int64Value
        let destinationSize = ((try? fm.attributesOfItem(atPath: destination))?[.size] as? NSNumber)?.int64Value
        guard let sourceSize = sourceSize, sourceSize == destinationSize else {
            return (false, destination, "Размер скопированного dylib не совпал с исходным (\(sourceSize ?? -1) → \(destinationSize ?? -1))")
        }
        return (true, destination, "OK")
    }

    private static func launchctlPath() -> String? {
        let candidates = [
            "/var/jb/usr/bin/launchctl",
            "/var/jb/bin/launchctl",
            "/bin/launchctl",
            "/usr/bin/launchctl",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func runProcess(_ executable: String, arguments: [String]) -> CommandResult {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else {
            return CommandResult(exitCode: -1, output: "", error: "pipe() не создан")
        }
        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, descriptors[0])
        posix_spawn_file_actions_addclose(&actions, descriptors[1])

        let argumentStrings = [executable] + arguments
        var argumentsPointers: [UnsafeMutablePointer<CChar>?] = argumentStrings.map { strdup($0) }
        argumentsPointers.append(nil)
        defer {
            for pointer in argumentsPointers {
                if let pointer = pointer { free(pointer) }
            }
        }

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, executable, &actions, nil, argumentsPointers, environ)
        posix_spawn_file_actions_destroy(&actions)
        close(descriptors[1])
        guard spawnStatus == 0 else {
            close(descriptors[0])
            return CommandResult(exitCode: -1, output: "", error: "posix_spawn \(executable): код \(spawnStatus)")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return read(descriptors[0], base, raw.count)
            }
            if readCount > 0 {
                data.append(contentsOf: buffer[0..<readCount])
            } else {
                break
            }
        }
        close(descriptors[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let exitCode: Int32
        if (status & 0x7f) == 0 {
            exitCode = (status >> 8) & 0xff
        } else {
            exitCode = -(status & 0x7f)
        }
        return CommandResult(exitCode: exitCode, output: String(decoding: data, as: UTF8.self), error: nil)
    }

    private static func launchctlGetenv(_ name: String) -> (value: String?, error: String?) {
        guard let path = launchctlPath() else {
            return (nil, "launchctl не найден (/var/jb/usr/bin, /var/jb/bin, /bin, /usr/bin)")
        }
        let result = runProcess(path, arguments: ["getenv", name])
        if let error = result.error { return (nil, error) }
        if result.exitCode != 0 {
            let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, "launchctl getenv завершился с кодом \(result.exitCode)" + (output.isEmpty ? "" : ": \(output)"))
        }
        let value = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value.isEmpty ? nil : value, nil)
    }

    private static func launchctlSetenv(_ name: String, value: String?) -> String? {
        guard let path = launchctlPath() else {
            return "launchctl не найден (/var/jb/usr/bin, /var/jb/bin, /bin, /usr/bin)"
        }
        var arguments: [String]
        if let value = value, !value.isEmpty {
            arguments = ["setenv", name, value]
        } else {
            arguments = ["unsetenv", name]
        }
        var result = runProcess(path, arguments: arguments)
        if result.error == nil && result.exitCode == 0 { return nil }
        // Обычный sandbox приложения может не пустить к launchd: пробуем под
        // временным ucred launchd через kernel R/W, затем возвращаем свой ucred.
        if RPJKrwIsReady() {
            let (session, _) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                result = runProcess(path, arguments: arguments)
                _ = KernelPrivilegeEscalation.release(session)
                if result.error == nil && result.exitCode == 0 { return nil }
            }
        }
        if let error = result.error { return error }
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return "launchctl \(arguments.joined(separator: " ")) завершился с кодом \(result.exitCode)"
            + (output.isEmpty ? "" : ": \(output)")
    }

    /// Обновляет глобальную переменную launchd DYLD_INSERT_LIBRARIES по реестру:
    /// в неё попадают только включённые твики без цели (все процессы).
    static func applyGlobalEnvironment(records: [Record]) -> (success: Bool, message: String) {
        let paths = self.paths(for: records, targetProcess: nil)
        let value = environmentValue(paths: paths)
        if let error = launchctlSetenv(environmentName, value: paths.isEmpty ? nil : value) {
            return (false, "DYLD_INSERT_LIBRARIES не обновлён: \(error)")
        }
        if paths.isEmpty {
            return (true, "DYLD_INSERT_LIBRARIES снят (глобальных включённых твиков нет)")
        }
        return (true, "DYLD_INSERT_LIBRARIES установлен: \(value)")
    }

    // MARK: - Активация твика

    static func activate(tweak: Tweak, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = activateSync(tweak: tweak)
            DispatchQueue.main.async { completion(result.success, result.message) }
        }
    }

    private static func activateSync(tweak: Tweak) -> (success: Bool, message: String) {
        func fail(_ message: String) -> (success: Bool, message: String) {
            DiagnosticsManager.shared.log("[Tweaks] \(message)")
            return (false, message)
        }
        guard let sourcePath = tweak.dylibPath, !sourcePath.isEmpty else {
            return fail("Твик «\(tweak.name)»: не выбран .dylib (dylibPath пуст). Импортируйте dylib в менеджере твиков.")
        }
        let inspection = inspectDylib(at: sourcePath)
        guard let signature = inspection.info else {
            return fail("Твик «\(tweak.name)»: dylib не подходит для trust cache: \(inspection.error ?? "неизвестная ошибка")")
        }
        guard let root = bootstrapRoot() else {
            return fail("Твик «\(tweak.name)»: Procursus bootstrap не установлен (/var/jb и Documents/jbroot отсутствуют). Сначала установите bootstrap/Sileo.")
        }

        let opened = PackageManager.beginRootAccess()
        var elevation: KernelPrivilegeEscalation.Session?
        defer {
            if let session = elevation {
                _ = KernelPrivilegeEscalation.release(session)
            }
            if opened {
                PackageManager.endRootAccess()
            }
        }
        let fm = FileManager.default
        if !fm.isWritableFile(atPath: root), RPJKrwIsReady(), elevation == nil {
            let (session, reason) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                elevation = session
            } else if let reason = reason {
                DiagnosticsManager.shared.log("[Tweaks] Повышение прав недоступно: \(reason)")
            }
        }
        guard fm.isWritableFile(atPath: root) else {
            return fail("Твик «\(tweak.name)»: каталог \(root) недоступен для записи. Запустите Terminus (Start) и повторите.")
        }

        let identifier = tweak.id.isEmpty ? tweak.bundleIdentifier : tweak.id
        let copy = copyIntoBootstrap(sourcePath: sourcePath, root: root,
                                     fileName: sanitizeFileName(identifier))
        guard copy.success else {
            return fail("Твик «\(tweak.name)»: \(copy.message)")
        }
        let installedPath = copy.path
        let cdhashHex = hexString(signature.cdhash20)
        DiagnosticsManager.shared.log("[Tweaks] «\(tweak.name)»: dylib скопирован в \(installedPath), cdhash \(cdhashHex) (\(signature.identifier))")

        guard RPJKrwIsReady() else {
            return fail("Твик «\(tweak.name)»: dylib скопирован в \(installedPath), но сессия Terminus не активна — cdhash не добавлен в trust cache. Запустите Start и включите твик снова.")
        }
        let report = KernelTrustCache.add(binaries: [(name: tweak.name, path: installedPath)])
        for line in report.details {
            DiagnosticsManager.shared.log("[Tweaks] \(line)")
        }
        guard report.success else {
            return fail("Твик «\(tweak.name)»: dylib скопирован в \(installedPath), но trust cache не обновлён: \(report.error ?? "неизвестная ошибка")")
        }

        let trimmedTarget = tweak.targetProcess?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (trimmedTarget?.isEmpty ?? true) ? nil : trimmedTarget
        let record = Record(id: identifier,
                            name: tweak.name,
                            bundleIdentifier: tweak.bundleIdentifier,
                            targetProcess: target,
                            targetExecutable: resolveExecutableName(bundleIdentifier: target),
                            isEnabled: true,
                            installedPath: installedPath,
                            cdhash: cdhashHex,
                            fileSize: fileSize(at: installedPath),
                            addedAt: Date())
        ioLock.lock()
        var records = loadRecordsUnlocked()
        records.removeAll { $0.id == record.id }
        records.append(record)
        do {
            try saveRecordsUnlocked(records)
        } catch {
            ioLock.unlock()
            return fail("Твик «\(tweak.name)»: dylib в bootstrap и trust cache обновлены, но реестр твиков не сохранён: \(SileoInstaller.cleanError(error))")
        }
        ioLock.unlock()

        if let target = target {
            let message = "Твик «\(tweak.name)» установлен: dylib в \(installedPath), cdhash в trust cache. Целевой процесс \(target): нажмите «Запустить с твиком» — DYLD_INSERT_LIBRARIES передаётся launchd только на время его запуска."
            DiagnosticsManager.shared.log("[Tweaks] \(message)")
            return (true, message)
        }
        let env = applyGlobalEnvironment(records: records)
        guard env.success else {
            DiagnosticsManager.shared.log("[Tweaks] \(env.message)")
            return (false, "Твик «\(tweak.name)»: dylib в \(installedPath) и cdhash в trust cache, но \(env.message). Пока launchd env не установлен, твик не применится.")
        }
        let message = "Твик «\(tweak.name)» включён: dylib в \(installedPath), cdhash в trust cache, \(env.message). Применится к процессам, запущенным launchd после этого (нужен респринг или перезапуск процесса)."
        DiagnosticsManager.shared.log("[Tweaks] \(message)")
        return (true, message)
    }

    // MARK: - Включение / выключение / повторное применение

    static func setEnabled(recordID: String, enabled: Bool,
                           completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = setEnabledSync(recordID: recordID, enabled: enabled)
            DispatchQueue.main.async { completion(result.success, result.message) }
        }
    }

    private static func setEnabledSync(recordID: String, enabled: Bool) -> (success: Bool, message: String) {
        ioLock.lock()
        let snapshotRecords = loadRecordsUnlocked()
        guard let index = snapshotRecords.firstIndex(where: { $0.id == recordID }) else {
            ioLock.unlock()
            return (false, "Твик не найден в реестре: \(recordID)")
        }
        var record = snapshotRecords[index]
        ioLock.unlock()

        if enabled {
            guard FileManager.default.fileExists(atPath: record.installedPath) else {
                let message = "Твик «\(record.name)»: dylib не найден в \(record.installedPath) — импортируйте его заново."
                DiagnosticsManager.shared.log("[Tweaks] \(message)")
                return (false, message)
            }
            guard RPJKrwIsReady() else {
                let message = "Твик «\(record.name)»: сессия Terminus не активна — нельзя добавить cdhash в trust cache. Запустите Terminus (Start) и включите твик снова."
                DiagnosticsManager.shared.log("[Tweaks] \(message)")
                return (false, message)
            }
            let report = KernelTrustCache.add(binaries: [(name: record.name, path: record.installedPath)])
            for line in report.details {
                DiagnosticsManager.shared.log("[Tweaks] \(line)")
            }
            guard report.success else {
                let message = "Твик «\(record.name)»: trust cache не обновлён: \(report.error ?? "неизвестная ошибка")"
                DiagnosticsManager.shared.log("[Tweaks] \(message)")
                return (false, message)
            }
            record.isEnabled = true
            if let executable = resolveExecutableName(bundleIdentifier: record.targetProcess) {
                record.targetExecutable = executable
            }
        } else {
            record.isEnabled = false
        }

        ioLock.lock()
        var records = loadRecordsUnlocked()
        if let index = records.firstIndex(where: { $0.id == recordID }) {
            records[index] = record
        }
        do {
            try saveRecordsUnlocked(records)
        } catch {
            ioLock.unlock()
            return (false, "Реестр твиков не сохранён: \(SileoInstaller.cleanError(error))")
        }
        ioLock.unlock()

        if let target = record.targetProcess, !target.isEmpty {
            let message = "Твик «\(record.name)» \(enabled ? "включён (cdhash в trust cache)" : "выключен"). Целевой процесс \(target): применится при запуске через «Запустить с твиком»."
            DiagnosticsManager.shared.log("[Tweaks] \(message)")
            return (true, message)
        }
        let env = applyGlobalEnvironment(records: records)
        guard env.success else {
            let message = "Твик «\(record.name)» \(enabled ? "включён" : "выключен") в реестре, но \(env.message)"
            DiagnosticsManager.shared.log("[Tweaks] \(message)")
            return (false, message)
        }
        let message = "Твик «\(record.name)» \(enabled ? "включён" : "выключен"). \(env.message)"
        DiagnosticsManager.shared.log("[Tweaks] \(message)")
        return (true, message)
    }

    // MARK: - Запуск выбранного процесса с внедрением

    static func launchWithInjection(recordID: String, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = launchWithInjectionSync(recordID: recordID)
            DispatchQueue.main.async { completion(result.success, result.message) }
        }
    }

    private static func launchWithInjectionSync(recordID: String) -> (success: Bool, message: String) {
        guard let record = loadRecords().first(where: { $0.id == recordID }) else {
            return (false, "Твик не найден в реестре: \(recordID)")
        }
        guard record.isEnabled else {
            return (false, "Твик «\(record.name)» выключен.")
        }
        guard let target = record.targetProcess, !target.isEmpty else {
            return (false, "Для твика «\(record.name)» не выбран целевой процесс: он глобальный и применится к процессам launchd после установки переменной/респринга.")
        }
        guard FileManager.default.fileExists(atPath: record.installedPath) else {
            return (false, "Твик «\(record.name)»: dylib не найден в \(record.installedPath)")
        }
        guard RPJKrwIsReady() else {
            return (false, "Сессия Terminus не активна — cdhash твика не подтверждён в trust cache. Запустите Start.")
        }
        let trust = KernelTrustCache.checkTrust(binaries: [(name: record.name, path: record.installedPath)])
        guard trust.success else {
            return (false, "Твик «\(record.name)»: cdhash не подтверждён в trust cache (\(trust.error ?? "неизвестная ошибка")). Нажмите «Применить».")
        }
        guard let executable = record.targetExecutable ?? resolveExecutableName(bundleIdentifier: target),
              !executable.isEmpty else {
            return (false, "Не найден CFBundleExecutable приложения с CFBundleIdentifier \(target) в /var/jb/Applications, Documents/jbroot/Applications или /Applications.")
        }
        if let pid = ProcessInspector.runningProcess(named: executable) {
            return (false, "Процесс \(executable) уже запущен (pid \(pid)) — DYLD_INSERT_LIBRARIES применяется только при запуске. Закройте приложение и повторите.")
        }
        let records = loadRecords()
        let paths = self.paths(for: records, targetProcess: target)
        let value = environmentValue(paths: paths)
        guard !value.isEmpty else {
            return (false, "Нет включённых dylib для процесса \(target) (проверьте, что твик включён).")
        }
        let previous = launchctlGetenv(environmentName)
        if let previousError = previous.error {
            return (false, "Не удалось прочитать текущий DYLD_INSERT_LIBRARIES: \(previousError)")
        }
        if let error = launchctlSetenv(environmentName, value: value) {
            return (false, "Не удалось установить DYLD_INSERT_LIBRARIES для запуска: \(error)")
        }
        defer {
            // Возвращаем launchd прежнюю переменную, чтобы другие процессы не получили твик.
            if let restoreError = launchctlSetenv(environmentName, value: previous.value) {
                DiagnosticsManager.shared.log("[Tweaks] Не удалось вернуть DYLD_INSERT_LIBRARIES: \(restoreError)")
            }
        }
        if let openError = RespringHelper.openApp(bundleIdentifier: target) {
            return (false, "DYLD_INSERT_LIBRARIES передавался launchd, но LaunchServices не открыл \(target): \(openError)")
        }
        var runningPID: pid_t?
        for _ in 0..<25 {
            if let found = ProcessInspector.runningProcess(named: executable) {
                runningPID = found
                break
            }
            usleep(200_000)
        }
        guard let pid = runningPID else {
            return (false, "Запрос запуска \(target) отправлен с DYLD_INSERT_LIBRARIES=\(value), но процесс \(executable) не появился за 5 с.")
        }
        let message = "Процесс \(executable) запущен (pid \(pid)) с DYLD_INSERT_LIBRARIES=\(value); переменная launchd возвращена в исходное состояние. Факт загрузки dylib внутри процесса не проверяется — проверьте эффект твика в приложении."
        DiagnosticsManager.shared.log("[Tweaks] \(message)")
        return (true, message)
    }

    // MARK: - Честный статус применения

    static func statuses(for records: [Record]) -> [String: Status] {
        let fm = FileManager.default
        let kernelReady = RPJKrwIsReady()
        let enabledExisting = records.filter { $0.isEnabled && fm.fileExists(atPath: $0.installedPath) }
        var trustedIDs = Set<String>()
        var trustErrors: [String: String] = [:]
        if kernelReady && !enabledExisting.isEmpty {
            let report = KernelTrustCache.checkTrust(binaries: enabledExisting.map {
                (name: $0.id, path: $0.installedPath)
            })
            trustedIDs = Set(report.alreadyPresent)
            if let error = report.error {
                for record in enabledExisting where !trustedIDs.contains(record.id) {
                    trustErrors[record.id] = error
                }
            }
        }
        let envRead = launchctlGetenv(environmentName)
        let envPaths = Set(parseEnvironmentValue(envRead.value))
        var result: [String: Status] = [:]
        for record in records {
            let exists = fm.fileExists(atPath: record.installedPath)
            var details: [String] = []
            let trustConfirmed: Bool?
            if !exists {
                trustConfirmed = false
                details.append("dylib не найден: \(record.installedPath)")
            } else if !record.isEnabled {
                trustConfirmed = nil
                details.append("выключен — cdhash не проверяется")
            } else if !kernelReady {
                trustConfirmed = nil
                details.append("trust cache не проверен: сессия Terminus не активна (после ребута cdhash нужно добавить заново)")
            } else if trustedIDs.contains(record.id) {
                trustConfirmed = true
                details.append("trust cache: cdhash \(record.cdhash) подтверждён")
            } else {
                trustConfirmed = false
                details.append("trust cache: cdhash не найден" + (trustErrors[record.id].map { ": \($0)" } ?? ""))
            }
            let environmentDetail: String
            if let target = record.targetProcess, !target.isEmpty {
                environmentDetail = "внедрение: DYLD_INSERT_LIBRARIES передаётся только на время запуска \(target) («Запустить с твиком»)"
            } else if record.isEnabled {
                if let error = envRead.error {
                    environmentDetail = "DYLD_INSERT_LIBRARIES не прочитан: \(error)"
                } else if envPaths.contains(record.installedPath) {
                    environmentDetail = "внедрение: DYLD_INSERT_LIBRARIES установлен в launchd"
                } else {
                    environmentDetail = "внедрение: DYLD_INSERT_LIBRARIES не содержит этот dylib"
                }
            } else {
                environmentDetail = "внедрение: не задано (твик выключен)"
            }
            details.append(environmentDetail)
            if let executable = record.targetExecutable, !executable.isEmpty {
                if let pid = ProcessInspector.runningProcess(named: executable) {
                    details.append("процесс \(executable) запущен (pid \(pid))")
                } else {
                    details.append("процесс \(executable) не запущен")
                }
            } else if let target = record.targetProcess, !target.isEmpty {
                details.append("приложение \(target) не найдено в каталогах приложений (CFBundleExecutable неизвестен)")
            } else {
                details.append("цель: все процессы launchd")
            }
            details.append("файл: \(record.installedPath)")

            var reasons: [String] = []
            if !exists { reasons.append("dylib отсутствует в bootstrap") }
            if !record.isEnabled { reasons.append("выключен") }
            if record.isEnabled && trustConfirmed != true { reasons.append("trust cache не подтверждён") }
            if record.isEnabled, (record.targetProcess ?? "").isEmpty, !envPaths.contains(record.installedPath) {
                reasons.append("DYLD_INSERT_LIBRARIES не установлен")
            }
            let fullyApplied = record.isEnabled && reasons.isEmpty
            let summary: String
            if fullyApplied {
                if let target = record.targetProcess, !target.isEmpty {
                    summary = "Настроен на \(target): dylib в bootstrap, cdhash в trust cache. Применится при запуске процесса через «Запустить с твиком»."
                } else {
                    summary = "Применён: dylib в bootstrap, cdhash в trust cache, DYLD_INSERT_LIBRARIES установлен. Нужен запуск процесса после включения (респринг/перезапуск)."
                }
            } else if !record.isEnabled {
                summary = "Выключен."
            } else {
                summary = "Не применён полностью: " + reasons.joined(separator: "; ")
            }
            result[record.id] = Status(isFullyApplied: fullyApplied, summary: summary, details: details)
        }
        return result
    }

    // MARK: - Состояние после респринга / запуска Terminus

    static func bootSummary() -> String {
        let records = loadRecords()
        guard !records.isEmpty else { return "твики не установлены" }
        let enabled = records.filter { $0.isEnabled }.count
        let missing = records.filter { $0.isEnabled && !FileManager.default.fileExists(atPath: $0.installedPath) }.count
        return "в реестре \(records.count), включено \(enabled), отсутствуют файлы у \(missing)"
    }

    /// После ребута/респринга trust cache ядра и переменная launchd теряются.
    /// Вызывается после успешного Start Terminus: заново добавляет cdhash
    /// включённых твиков в trust cache и восстанавливает DYLD_INSERT_LIBRARIES.
    static func reapplyEnabled(completion: ((String) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let records = loadRecords()
            let enabled = records.filter { $0.isEnabled }
            guard !enabled.isEmpty else {
                DispatchQueue.main.async { completion?("включённых твиков нет") }
                return
            }
            guard RPJKrwIsReady() else {
                let message = "сессия Terminus не активна — trust cache не восстановлен (\(enabled.count) вкл.)"
                DiagnosticsManager.shared.log("[Tweaks] \(message)")
                DispatchQueue.main.async { completion?(message) }
                return
            }
            let existing = enabled.filter { FileManager.default.fileExists(atPath: $0.installedPath) }
            var trustMessage: String
            if existing.isEmpty {
                trustMessage = "dylib включённых твиков отсутствуют в bootstrap"
            } else {
                let report = KernelTrustCache.add(binaries: existing.map {
                    (name: $0.id, path: $0.installedPath)
                })
                for line in report.details {
                    DiagnosticsManager.shared.log("[Tweaks] \(line)")
                }
                if report.success {
                    trustMessage = "trust cache восстановлен для \(existing.count) твика(ов)"
                } else {
                    trustMessage = "trust cache не восстановлен: \(report.error ?? "неизвестная ошибка")"
                }
            }
            let env = applyGlobalEnvironment(records: records)
            let message = "\(trustMessage); \(env.message)"
            DiagnosticsManager.shared.log("[Tweaks] После запуска Terminus: \(message)")
            DispatchQueue.main.async { completion?(message) }
        }
    }
}
