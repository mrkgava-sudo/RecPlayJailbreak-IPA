import Foundation

// Файл намеренно называется PackageModel.swift, а не Package.swift:
// имя Package.swift зарезервировано для манифестов SwiftPM и путает инструменты.

struct Package {
    let id: String
    let name: String
    let version: String
    let source: String
    var isInstalled: Bool = false
    var dependencies: [String] = []
}

// MARK: - Package Manager

final class PackageManager {
    static let shared = PackageManager()

    private let lock = NSLock()
    private var packages: [String: Package] = [:]

    private init() {}

    convenience init(unshared: Bool) {
        self.init()
    }

    func register(_ package: Package) {
        lock.lock()
        packages[package.id] = package
        lock.unlock()
    }

    func allPackages() -> [Package] {
        lock.lock()
        defer { lock.unlock() }
        return packages.values.sorted { $0.id < $1.id }
    }

    /// Топологическая сортировка зависимостей с обнаружением циклов.
    /// Возвращает nil, если зависимость отсутствует или есть цикл.
    static func resolveInstallOrder(for rootID: String,
                                    available: [String: Package]) -> [String]? {
        var state: [String: Int] = [:] // 1 = в стеке, 2 = завершён
        var order: [String] = []

        func visit(_ id: String) -> Bool {
            if state[id] == 2 { return true }
            if state[id] == 1 { return false } // цикл зависимостей
            guard let pkg = available[id] else { return false } // нет пакета

            state[id] = 1
            for dep in pkg.dependencies {
                if !visit(dep) { return false }
            }
            state[id] = 2
            order.append(id)
            return true
        }

        guard visit(rootID) else { return nil }
        return order
    }

    func resolveInstallOrder(for id: String) -> [String]? {
        lock.lock()
        let snapshot = packages
        lock.unlock()
        return Self.resolveInstallOrder(for: id, available: snapshot)
    }

    /// Реальная установка возможна только при наличии dpkg в работающем бутстрапе.
    /// Без него метод возвращает false и пишет причину в журнал, а не имитирует успех.
    func install(_ package: Package, completion: @escaping (Bool) -> Void) {
        guard let order = resolveInstallOrder(for: package.id) else {
            DiagnosticsManager.shared.log("[Packages] Не удалось разрешить зависимости пакета \(package.id).")
            DispatchQueue.main.async { completion(false) }
            return
        }

        let dpkgJB = "/var/jb/usr/bin/dpkg"
        let dpkgRoot = "/usr/bin/dpkg"
        let fm = FileManager.default
        let hasDpkg = fm.isExecutableFile(atPath: dpkgJB) || fm.isExecutableFile(atPath: dpkgRoot)

        guard hasDpkg, RPJKrwIsReady(), !order.isEmpty else {
            DiagnosticsManager.shared.log(
                "[Packages] Установка \(package.id) невозможна: нет активного rootless-бутстрапа (dpkg) и/или сессии ядра. Пакеты не имитируются."
            )
            DispatchQueue.main.async { completion(false) }
            return
        }

        // Исполнитель установки через dpkg/launchd намеренно не активирован без
        // привилегий root и sandbox escape — честно сообщаем об отсутствии бэкенда.
        DiagnosticsManager.shared.log(
            "[Packages] dpkg найден, но исполнитель установки без root/launchd не подключён. \(package.id) не установлен."
        )
        DispatchQueue.main.async { completion(false) }
    }

    func remove(_ package: Package, completion: @escaping (Bool) -> Void) {
        DiagnosticsManager.shared.log("[Packages] Удаление \(package.id) требует dpkg в активном bootstrap.")
        DispatchQueue.main.async { completion(false) }
    }

    // MARK: - Менеджер импортированных .deb

    /// Разобранные поля control импортированного .deb.
    struct DebInfo {
        let id: String
        let name: String
        let version: String
        let architecture: String
        let depends: String
        let dependsClauses: [[String]]
    }

    /// Запись об установленном через менеджер пакете — для списка и удаления.
    struct InstalledRecord: Codable {
        let id: String
        let name: String
        let version: String
        let architecture: String
        let depends: String
        let rootPath: String
        let files: [String]
        let installedAt: Date
    }

    private struct RegistryFile: Codable {
        var records: [InstalledRecord]
    }

    private static var registryDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("PackageManager", isDirectory: true)
    }

    private static var registryFileURL: URL {
        return registryDirectoryURL.appendingPathComponent("installed.json")
    }

    private static let rootAccessLock = NSLock()
    private static var rootAccessDepth = 0

    // MARK: Разбор control

    /// Разбирает Depends на группы альтернатив: "a (>= 1), b | c" → [["a"], ["b", "c"]].
    /// Версии в скобках отбрасываются, порядок и дубликаты внутри группы нормализуются.
    static func dependencyClauses(from raw: String) -> [[String]] {
        var clauses: [[String]] = []
        for part in raw.split(separator: ",") {
            var alternatives: [String] = []
            for alt in part.split(separator: "|") {
                var name = String(alt)
                if let paren = name.firstIndex(of: "(") {
                    name = String(name[..<paren])
                }
                name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && !alternatives.contains(name) {
                    alternatives.append(name)
                }
            }
            if !alternatives.isEmpty {
                clauses.append(alternatives)
            }
        }
        return clauses
    }

    /// Читает control из .deb (ar → control.tar.* → tar → поле control).
    static func readControlFields(from debURL: URL) -> (fields: [String: String]?, error: String?) {
        let data: Data
        do {
            data = try Data(contentsOf: debURL)
        } catch {
            return (nil, "Не удалось прочитать файл .deb: \(SileoInstaller.cleanError(error))")
        }
        guard let members = SileoInstaller.arMembers(of: data) else {
            return (nil, "Файл не похож на .deb (не разобран ar-контейнер)")
        }
        guard let controlMember = members.first(where: { $0.name.hasPrefix("control.tar") }) else {
            return (nil, "В .deb нет члена control.tar")
        }
        guard let controlTar = SileoInstaller.decompressTarMember(name: controlMember.name,
                                                                   payload: controlMember.payload),
              let controlData = SileoInstaller.tarEntry(named: "control", in: controlTar),
              let text = String(data: controlData, encoding: .utf8) else {
            return (nil, "Не удалось прочитать control из \(controlMember.name)")
        }
        return (SileoInstaller.parseControl(text), nil)
    }

    /// Метаданные пакета из .deb: Package, Version, Architecture, Depends.
    static func debInfo(from debURL: URL) -> (info: DebInfo?, error: String?) {
        let (fields, error) = readControlFields(from: debURL)
        if let error = error { return (nil, error) }
        guard let fields = fields, let id = fields["Package"], !id.isEmpty else {
            return (nil, "В control нет обязательного поля Package")
        }
        let version = fields["Version"].flatMap { $0.isEmpty ? nil : $0 } ?? "?"
        let architecture = fields["Architecture"].flatMap { $0.isEmpty ? nil : $0 } ?? "?"
        let depends = fields["Depends"] ?? ""
        let info = DebInfo(id: id,
                           name: fields["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? id,
                           version: version,
                           architecture: architecture,
                           depends: depends,
                           dependsClauses: dependencyClauses(from: depends))
        return (info, nil)
    }

    // MARK: Зависимости

    /// Выбирает по одному имени из каждой группы Depends: уже установленная
    /// альтернатива важнее первой (например, "coreutils | busybox").
    static func selectDependencies(clauses: [[String]],
                                   installed: [String: Package],
                                   rootID: String) -> (dependencies: [String], missing: [String]) {
        var dependencies: [String] = []
        var missing: [String] = []
        for clause in clauses {
            guard !clause.isEmpty else { continue }
            let chosen = clause.first(where: { $0 == rootID || installed[$0]?.isInstalled == true })
                ?? clause.first(where: { installed[$0] != nil })
                ?? clause[0]
            if !dependencies.contains(chosen) {
                dependencies.append(chosen)
            }
            if chosen != rootID && installed[chosen]?.isInstalled != true && !missing.contains(chosen) {
                missing.append(chosen)
            }
        }
        return (dependencies, missing)
    }

    /// Разрешает зависимости через PackageManager.resolveInstallOrder и проверяет,
    /// что все зависимости уже установлены; иначе честно перечисляет отсутствующие.
    static func resolveDependencies(for info: DebInfo,
                                    installed: [String: Package]) -> (order: [String]?, missing: [String], error: String?) {
        let selected = selectDependencies(clauses: info.dependsClauses,
                                          installed: installed,
                                          rootID: info.id)
        var graph = installed
        for id in selected.missing where graph[id] == nil {
            graph[id] = Package(id: id, name: id, version: "?", source: "missing",
                                isInstalled: false, dependencies: [])
        }
        let root = Package(id: info.id,
                           name: info.name,
                           version: info.version,
                           source: "deb",
                           isInstalled: false,
                           dependencies: selected.dependencies.filter { $0 != info.id })
        graph[info.id] = root
        guard let order = PackageManager.resolveInstallOrder(for: info.id, available: graph) else {
            return (nil, selected.missing, "Не удалось разрешить зависимости (цикл или отсутствующий пакет)")
        }
        let notInstalled = order.filter { $0 != info.id && graph[$0]?.isInstalled != true }
        if !notInstalled.isEmpty {
            return (order, notInstalled,
                    "Не установлены зависимости: \(notInstalled.joined(separator: ", ")). Установите их .deb-файлы по очереди.")
        }
        if !selected.missing.isEmpty {
            return (order, selected.missing,
                    "Не установлены зависимости: \(selected.missing.joined(separator: ", "))")
        }
        return (order, [], nil)
    }

    /// Разбирает /var/lib/dpkg/status: возвращает установленные пакеты bootstrap.
    static func parseDpkgStatus(_ text: String) -> [String: Package] {
        var result: [String: Package] = [:]
        for paragraph in text.components(separatedBy: "\n\n") {
            var fields: [String: String] = [:]
            var currentKey: String?
            for rawLine in paragraph.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = String(rawLine)
                if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    if let key = currentKey {
                        fields[key] = (fields[key] ?? "") + " " + line.trimmingCharacters(in: .whitespaces)
                    }
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                fields[key] = value
                currentKey = key
            }
            guard let id = fields["Package"], !id.isEmpty else { continue }
            let status = fields["Status"] ?? ""
            guard status.contains("installed") else { continue }
            result[id] = Package(id: id,
                                 name: fields["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? id,
                                 version: fields["Version"].flatMap { $0.isEmpty ? nil : $0 } ?? "?",
                                 source: "dpkg",
                                 isInstalled: true,
                                 dependencies: [])
        }
        return result
    }

    static func installedFromDpkgStatus(root: URL) -> [String: Package] {
        let statusURL = root.appendingPathComponent("var/lib/dpkg/status")
        guard let text = try? String(contentsOf: statusURL, encoding: .utf8) else { return [:] }
        return parseDpkgStatus(text)
    }

    // MARK: Реестр установленных через менеджер

    private static func loadRegistry() -> [InstalledRecord] {
        guard let data = try? Data(contentsOf: registryFileURL),
              let file = try? JSONDecoder().decode(RegistryFile.self, from: data) else {
            return []
        }
        return file.records
    }

    private static func saveRegistry(_ records: [InstalledRecord]) throws {
        try FileManager.default.createDirectory(at: registryDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(RegistryFile(records: records))
        try data.write(to: registryFileURL, options: .atomic)
    }

    /// Список пакетов, установленных через менеджер (свежие сверху).
    func installedRecords() -> [InstalledRecord] {
        lock.lock()
        defer { lock.unlock() }
        return Self.loadRegistry().sorted { $0.installedAt > $1.installedAt }
    }

    // MARK: Доступ к корню bootstrap

    static func beginRootAccess() -> Bool {
        rootAccessLock.lock()
        defer { rootAccessLock.unlock() }
        if rootAccessDepth > 0 {
            rootAccessDepth += 1
            return true
        }
        guard RPJKrwIsReady() else { return false }
        var error: NSString?
        if RPKBeginRootFileWrite(&error) {
            rootAccessDepth = 1
            return true
        }
        return false
    }

    static func endRootAccess() {
        rootAccessLock.lock()
        defer { rootAccessLock.unlock() }
        guard rootAccessDepth > 0 else { return }
        rootAccessDepth -= 1
        if rootAccessDepth == 0 {
            RPKEndRootFileWrite()
        }
    }

    /// Активный корень bootstrap: /var/jb, если там есть dpkg, иначе резервный
    /// Documents/jbroot. nil — Procursus bootstrap ещё не установлен.
    static func locateBootstrapRoot() -> URL? {
        let fm = FileManager.default
        let system = URL(fileURLWithPath: SileoInstaller.installRoot, isDirectory: true)
        if fm.fileExists(atPath: system.appendingPathComponent("usr/bin/dpkg").path) {
            return system
        }
        let fallback = SileoInstaller.fallbackInstallRoot
        if fm.fileExists(atPath: fallback.appendingPathComponent("usr/bin/dpkg").path) {
            return fallback
        }
        return nil
    }

    /// Состояние bootstrap для экрана менеджера пакетов.
    func bootstrapSummary() -> (root: String?, dpkgInstalled: Bool) {
        let opened = Self.beginRootAccess()
        defer { if opened { Self.endRootAccess() } }
        if let root = Self.locateBootstrapRoot() {
            return (root.path, true)
        }
        return (nil, false)
    }

    // MARK: Распаковка и установка .deb

    private static func workStagingURL() -> URL {
        return registryDirectoryURL.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
    }

    /// Распаковывает data.tar(.xz/.zst/.gz) из .deb в staging движком SileoInstaller.
    @discardableResult
    static func unpackData(from debURL: URL, into staging: URL, log: (String) -> Void) throws -> Int {
        let data = try Data(contentsOf: debURL)
        guard let members = SileoInstaller.arMembers(of: data) else {
            throw NSError(domain: "PackageManager", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось разобрать ar-контейнер .deb"])
        }
        guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
            throw NSError(domain: "PackageManager", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "В .deb нет члена data.tar"])
        }
        guard let tarData = SileoInstaller.decompressTarMember(name: dataMember.name,
                                                                payload: dataMember.payload),
              !tarData.isEmpty else {
            let suffix = dataMember.name.replacingOccurrences(of: "data.tar", with: "")
            throw NSError(domain: "PackageManager", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "data.tar\(suffix) не распаковался"])
        }
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        log("\(dataMember.name): \(dataMember.payload.count) байт → tar \(tarData.count) байт")
        return try SileoInstaller.extractTar(tarData, into: staging, log: log)
    }

    /// Копирует staging в корень bootstrap, сохраняя каталоги, симлинки и права,
    /// и проверяет, что каждый файл реально записан.
    private static func copyStagingToRoot(_ staging: URL, root: URL,
                                          log: (String) -> Void) -> (success: Bool, files: [String], message: String) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: staging, includingPropertiesForKeys: nil) else {
            return (false, [], "staging-каталог пуст")
        }
        let prefix = staging.standardizedFileURL.path + "/"
        var written: [String] = []
        var verified = 0
        do {
            while true {
                var nextURL: URL?
                autoreleasepool {
                    nextURL = enumerator.nextObject() as? URL
                }
                guard let src = nextURL else { break }
                try autoreleasepool {
                    let srcPath = src.standardizedFileURL.path
                    guard srcPath.hasPrefix(prefix) else { return }
                    let rel = String(srcPath.dropFirst(prefix.count))
                    let dst = root.appendingPathComponent(rel)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: srcPath, isDirectory: &isDir) && isDir.boolValue {
                        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                        return
                    }
                    if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: srcPath) {
                        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? fm.removeItem(at: dst)
                        try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: linkTarget)
                        written.append(rel)
                        if let check = try? fm.destinationOfSymbolicLink(atPath: dst.path), check == linkTarget {
                            verified += 1
                        }
                        return
                    }
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                    try fm.copyItem(at: src, to: dst)
                    written.append(rel)
                    let srcSize = ((try? fm.attributesOfItem(atPath: srcPath))?[.size] as? NSNumber)?.int64Value
                    let dstSize = ((try? fm.attributesOfItem(atPath: dst.path))?[.size] as? NSNumber)?.int64Value
                    if fm.fileExists(atPath: dst.path) && srcSize == dstSize {
                        verified += 1
                    }
                }
            }
        } catch {
            return (false, written, "Запись в \(root.path): \(SileoInstaller.cleanError(error))")
        }
        guard !written.isEmpty else {
            return (false, [], "В data.tar нет файлов для установки")
        }
        guard verified == written.count else {
            return (false, written, "Записано только \(verified) из \(written.count) файлов в \(root.path)")
        }
        log("скопировано и проверено файлов в \(root.path): \(verified)")
        return (true, written, "OK")
    }

    /// Устанавливает импортированный .deb: метаданные control, зависимости через
    /// resolveInstallOrder, распаковка движком SileoInstaller в корень bootstrap
    /// и проверка реально записанных файлов перед отчётом об успехе.
    func installDeb(at debURL: URL,
                    log: @escaping (String) -> Void,
                    completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.performInstallDeb(at: debURL, log: log)
            DispatchQueue.main.async { completion(result.success, result.message) }
        }
    }

    private func performInstallDeb(at debURL: URL, log: (String) -> Void) -> (success: Bool, message: String) {
        func fail(_ message: String) -> (success: Bool, message: String) {
            return (false, message)
        }
        let (maybeInfo, parseError) = Self.debInfo(from: debURL)
        if let parseError = parseError { return fail(parseError) }
        guard let info = maybeInfo else { return fail("Не удалось разобрать control пакета") }
        log("control: Package=\(info.id) Version=\(info.version) Architecture=\(info.architecture)")
        if !info.depends.isEmpty {
            log("Depends: \(info.depends)")
        }

        let opened = Self.beginRootAccess()
        defer { if opened { Self.endRootAccess() } }
        var elevation: KernelPrivilegeEscalation.Session?
        defer {
            if let session = elevation {
                _ = KernelPrivilegeEscalation.release(session)
            }
        }
        guard let root = Self.locateBootstrapRoot() else {
            return fail("Procursus bootstrap не установлен (нет usr/bin/dpkg в /var/jb или Documents/jbroot). Сначала установите bootstrap/Sileo.")
        }
        log("Корень bootstrap: \(root.path)")

        var installed = Self.installedFromDpkgStatus(root: root)
        for record in Self.loadRegistry() where record.rootPath == root.path {
            installed[record.id] = Package(id: record.id, name: record.name, version: record.version,
                                           source: "deb", isInstalled: true, dependencies: [])
        }
        let resolution = Self.resolveDependencies(for: info, installed: installed)
        if let error = resolution.error { return fail(error) }
        guard let order = resolution.order else { return fail("Не удалось разрешить зависимости") }
        log("Порядок установки: \(order.joined(separator: " → "))")

        let fm = FileManager.default
        if !fm.isWritableFile(atPath: root.path), RPJKrwIsReady(), elevation == nil {
            let (session, reason) = KernelPrivilegeEscalation.acquire()
            if let session = session {
                elevation = session
                log("Повышение прав через ucred launchd: \(session.donorName)")
            } else if let reason = reason {
                log("Повышение прав недоступно: \(reason)")
            }
        }
        guard fm.isWritableFile(atPath: root.path) else {
            return fail("Каталог \(root.path) недоступен для записи. Запустите Terminus (Start) и повторите установку.")
        }

        let staging = Self.workStagingURL()
        let unpacked: Int
        do {
            unpacked = try Self.unpackData(from: debURL, into: staging, log: log)
        } catch {
            try? fm.removeItem(at: staging)
            return fail("Распаковка: \(SileoInstaller.cleanError(error))")
        }
        guard unpacked > 0 else {
            try? fm.removeItem(at: staging)
            return fail("В data.tar нет файлов — устанавливать нечего")
        }
        let copyResult = Self.copyStagingToRoot(staging, root: root, log: log)
        try? fm.removeItem(at: staging)
        if !copyResult.success { return fail(copyResult.message) }

        let record = InstalledRecord(id: info.id,
                                     name: info.name,
                                     version: info.version,
                                     architecture: info.architecture,
                                     depends: info.depends,
                                     rootPath: root.path,
                                     files: copyResult.files,
                                     installedAt: Date())
        lock.lock()
        var registry = Self.loadRegistry()
        registry.removeAll { $0.id == record.id && $0.rootPath == record.rootPath }
        registry.append(record)
        do {
            try Self.saveRegistry(registry)
        } catch {
            lock.unlock()
            return fail("Файлы записаны (\(copyResult.files.count)), но реестр не сохранён: \(SileoInstaller.cleanError(error))")
        }
        lock.unlock()
        let message = "Установлен \(info.id) \(info.version) → \(root.path) (\(copyResult.files.count) файлов записано и проверено)"
        log(message)
        return (true, message)
    }

    /// Удаляет пакет, установленный через менеджер: удаляет записанные файлы из
    /// корня bootstrap и запись реестра; ошибки удаления сообщаются честно.
    func removeInstalled(_ record: InstalledRecord,
                         log: @escaping (String) -> Void,
                         completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.performRemove(record, log: log)
            DispatchQueue.main.async { completion(result.success, result.message) }
        }
    }

    private func performRemove(_ record: InstalledRecord, log: (String) -> Void) -> (success: Bool, message: String) {
        let fm = FileManager.default
        let opened = Self.beginRootAccess()
        defer { if opened { Self.endRootAccess() } }
        var elevation: KernelPrivilegeEscalation.Session?
        defer {
            if let session = elevation {
                _ = KernelPrivilegeEscalation.release(session)
            }
        }
        let root = URL(fileURLWithPath: record.rootPath, isDirectory: true)
        guard fm.fileExists(atPath: root.path) else {
            return (false, "Корень bootstrap \(record.rootPath) недоступен — файлы пакета \(record.id) не удалены")
        }
        if !fm.isWritableFile(atPath: root.path), RPJKrwIsReady(), elevation == nil {
            let (session, _) = KernelPrivilegeEscalation.acquire()
            if let session = session { elevation = session }
        }
        guard fm.isWritableFile(atPath: root.path) else {
            return (false, "Каталог \(root.path) недоступен для записи — запустите Terminus (Start) и повторите удаление")
        }
        var removed = 0
        var failures: [String] = []
        for rel in record.files {
            let path = root.appendingPathComponent(rel).path
            let exists = fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil
            if !exists {
                removed += 1
                continue
            }
            do {
                try fm.removeItem(atPath: path)
                removed += 1
            } catch {
                failures.append("\(rel): \(SileoInstaller.cleanError(error))")
            }
        }
        if !failures.isEmpty {
            log("удаление \(record.id): ошибок \(failures.count) из \(record.files.count)")
            let tail = failures.count > 3 ? "; и ещё \(failures.count - 3)" : ""
            return (false, "Не удалось удалить файлы \(record.id): \(failures.prefix(3).joined(separator: "; "))\(tail)")
        }
        lock.lock()
        var registry = Self.loadRegistry()
        registry.removeAll { $0.id == record.id && $0.rootPath == record.rootPath && $0.installedAt == record.installedAt }
        do {
            try Self.saveRegistry(registry)
        } catch {
            lock.unlock()
            return (false, "Файлы пакета удалены (\(removed)), но реестр не сохранён: \(SileoInstaller.cleanError(error))")
        }
        lock.unlock()
        let message = "Удалён \(record.id): удалено файлов \(removed)"
        log(message)
        return (true, message)
    }
}
