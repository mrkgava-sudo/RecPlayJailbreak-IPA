import Foundation

// MARK: - Kernel Bridge Abstraction

/// Абстракция над низкоуровневым C API, чтобы терминиус-бэкенд можно было
/// тестировать через mock на Simulator без обращения к ядру реального устройства.
protocol KernelBridge {
    var statusOK: Int32 { get }
    func initializeKrw(logger: @escaping (String) -> Void) -> Int32
    func deinitializeKrw() -> Int32
    func read(address: UInt64, buffer: UnsafeMutableRawPointer, size: Int) -> Int32
    func write(address: UInt64, buffer: UnsafeRawPointer, size: Int) -> Int32
    func isReady() -> Bool
    func kernelSlide() -> UInt64
    func kernelBase() -> UInt64
    func verifyKernelMachO() -> Bool
    func lastError() -> String
}

/// Настоящая реализация моста: вызывает krw_bridge.m -> Terminus krw_api.m.
struct LiveKernelBridge: KernelBridge {
    var statusOK: Int32 { RPJKrwStatusOKValue() }

    func initializeKrw(logger: @escaping (String) -> Void) -> Int32 {
        return RPJKrwInit(logger)
    }

    func deinitializeKrw() -> Int32 {
        return RPJKrwDeinit()
    }

    func read(address: UInt64, buffer: UnsafeMutableRawPointer, size: Int) -> Int32 {
        return RPJKrwKread(address, buffer, size)
    }

    func write(address: UInt64, buffer: UnsafeRawPointer, size: Int) -> Int32 {
        return RPJKrwKwrite(address, buffer, size)
    }

    func isReady() -> Bool { RPJKrwIsReady() }
    func kernelSlide() -> UInt64 { RPJKrwKernelSlide() }
    func kernelBase() -> UInt64 { RPJKrwKernelBase() }
    func verifyKernelMachO() -> Bool { RPJKrwVerifyKernelMachO() }
    func lastError() -> String { RPJKrwLastError() }
}

// MARK: - Terminus Backend Protocol

protocol TerminusBackend: AnyObject {
    var isKernelReady: Bool { get }
    var krwInitialized: Bool { get }
    var kernelSlideValue: UInt64 { get }
    var kernelBaseValue: UInt64 { get }
    var lastErrorMessage: String? { get }

    /// Активно запускает krw_init (может занимать минуты на холодном старте).
    func verifyKernelAccess(completion: @escaping (Bool) -> Void)
    /// Вызывает krw_deinit — восстанавливает очередь сокета и освобождает ядро.
    func shutdownKernelAccess(completion: @escaping (Bool) -> Void)

    func readKernelMemory(_ address: UInt64, size: Int, completion: @escaping (Data?) -> Void)
    func writeKernelMemory(_ address: UInt64, data: Data, completion: @escaping (Bool) -> Void)
    func getDeviceProfile() -> DeviceProfile
}

// MARK: - Реальная реализация Terminus Backend

final class TerminusBackendImpl: TerminusBackend {
    static let maxTransferSize = 16 * 1024 * 1024

    private let bridge: KernelBridge
    private let queue: DispatchQueue
    private let profileProvider: () -> DeviceProfile

    private let stateLock = NSLock()
    private var _lastErrorMessage: String?
    private var _onLog: ((String) -> Void)?

    /// Коллбек логов Terminus. Вызывается всегда на главной очереди.
    var onLog: ((String) -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _onLog
        }
        set {
            stateLock.lock()
            _onLog = newValue
            stateLock.unlock()
        }
    }

    var lastErrorMessage: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _lastErrorMessage
    }

    private func setLastError(_ value: String?) {
        stateLock.lock()
        _lastErrorMessage = value
        stateLock.unlock()
    }

    /// Источник истины — сам движок Terminus (krw_is_ready под блокировкой).
    var isKernelReady: Bool { bridge.isReady() }
    var krwInitialized: Bool { isKernelReady }

    var kernelSlideValue: UInt64 {
        return isKernelReady ? bridge.kernelSlide() : 0
    }

    var kernelBaseValue: UInt64 {
        return isKernelReady ? bridge.kernelBase() : 0
    }

    init(bridge: KernelBridge = LiveKernelBridge(),
         profileProvider: @escaping () -> DeviceProfile = { DeviceProfile.current() },
         queueLabel: String = "com.recplay.jailbreak.krw") {
        self.bridge = bridge
        self.profileProvider = profileProvider
        self.queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
    }

    private func emitLog(_ line: String) {
        guard !line.isEmpty else { return }
        DiagnosticsManager.shared.log(line)
        let handler = onLog
        DispatchQueue.main.async {
            handler?(line)
        }
    }

    func verifyKernelAccess(completion: @escaping (Bool) -> Void) {
        let profile = profileProvider()
        let diagnostics = DiagnosticsManager.shared
        let sessionID = diagnostics.beginDiagnosticSession(profile: profile, operation: "krw_init")

        guard profile.compatibility != .unsupported else {
            let message = "iOS \(profile.iOSVersion) (\(profile.buildNumber)) не поддерживается. " +
                "Эксплойт работает на iOS 27.0–27.2.1 и исправлен в iOS 27.3 beta 1 (24C5037i)."
            setLastError(message)
            diagnostics.log("[Diagnostics] krw_init_result=blocked_unsupported")
            diagnostics.log("[RecPlay] \(message)")
            diagnostics.endDiagnosticSession(id: sessionID, outcome: "blocked_unsupported")
            DispatchQueue.main.async { completion(false) }
            return
        }

        if profile.compatibility == .requiresVerification {
            emitLog("[Diagnostics] hardware_pair_validation=requires_verification pair=\(profile.machine)/\(profile.buildNumber)")
            emitLog("Пара \(profile.machine)/\(profile.buildNumber) не в списке железно проверенных upstream; " +
                    "Terminus выведет layout из точного kernelcache и остановится до загрузки моделей, если layout не поддержан.")
        }

        queue.async { [weak self] in
            guard let self = self else {
                diagnostics.endDiagnosticSession(id: sessionID, outcome: "backend_deallocated")
                DispatchQueue.main.async { completion(false) }
                return
            }

            let readyBeforeInit = self.bridge.isReady()
            if !readyBeforeInit {
                let status = self.bridge.initializeKrw { [weak self] line in
                    self?.emitLog(line)
                }
                let readyAfterInit = self.bridge.isReady()
                self.emitLog("[Diagnostics] krw_init_result status=\(status) status_ok=\(status == self.bridge.statusOK) ready=\(readyAfterInit)")

                if status != self.bridge.statusOK || !readyAfterInit {
                    let engineError = self.bridge.lastError()
                    var message = engineError.isEmpty
                        ? "Terminus krw_init завершился с ошибкой (код \(status))"
                        : engineError

                    // Завершаем частичную настройку, чтобы не оставлять ядро в промежуточном состоянии.
                    let cleanupStatus = self.bridge.deinitializeKrw()
                    let cleanupReady = self.bridge.isReady()
                    let cleanupMessage = self.bridge.lastError()
                    let cleanupSucceeded = cleanupStatus == self.bridge.statusOK && !cleanupReady
                    self.emitLog("[Diagnostics] krw_cleanup_result status=\(cleanupStatus) status_ok=\(cleanupStatus == self.bridge.statusOK) ready=\(cleanupReady) detail=\(cleanupMessage.isEmpty ? "none" : cleanupMessage)")
                    if !cleanupSucceeded {
                        message += "; очистка частичной сессии не завершена (код \(cleanupStatus)): \(cleanupMessage). " +
                            "Рекомендуется перезагрузить устройство перед повторной попыткой."
                    }

                    self.setLastError(message)
                    self.emitLog("KRW init FAILED: \(message)")
                    diagnostics.endDiagnosticSession(id: sessionID, outcome: cleanupSucceeded ? "krw_init_failed_cleanup_ok" : "krw_init_failed_cleanup_failed")
                    DispatchQueue.main.async { completion(false) }
                    return
                }
            } else {
                self.emitLog("[Diagnostics] krw_init_result skipped=already_ready ready=true")
            }

            // Доказательство живого чтения, как в self-test upstream Terminus.
            guard self.bridge.verifyKernelMachO() else {
                var message = "KRW активен, но чтение Mach-O заголовка ядра (MH_MAGIC_64) не удалось."
                let detail = self.bridge.lastError()
                if !detail.isEmpty { message += " \(detail)" }
                self.setLastError(message)
                self.emitLog("KRW self-test FAILED: \(message)")
                let cleanupStatus = self.bridge.deinitializeKrw()
                let cleanupReady = self.bridge.isReady()
                let cleanupMessage = self.bridge.lastError()
                self.emitLog("[Diagnostics] self_test_cleanup_result status=\(cleanupStatus) status_ok=\(cleanupStatus == self.bridge.statusOK) ready=\(cleanupReady) detail=\(cleanupMessage.isEmpty ? "none" : cleanupMessage)")
                diagnostics.endDiagnosticSession(id: sessionID, outcome: "self_test_failed")
                DispatchQueue.main.async { completion(false) }
                return
            }

            self.setLastError(nil)
            let base = self.bridge.kernelBase()
            let slide = self.bridge.kernelSlide()
            self.emitLog(String(format: "KRW SELFTEST PASS: base=0x%llx slide=0x%llx (Mach-O MH_MAGIC_64 прочитан через ядро)", base, slide))
            // SPTM (iOS 27, arm64e: iPhone и iPad): в самом конце инициализации —
            // извлечение прошивки SPTM из памяти ядра и сводка по таблицам
            // страниц. Модуль только читает ядро, поэтому его сбой не влияет
            // на результат сессии.
            SPTMBypass.runAfterKernelReady { [weak self] line in
                self?.emitLog(line)
            }
            diagnostics.endDiagnosticSession(id: sessionID, outcome: String(format: "success kernel_base=0x%llx kaslr_slide=0x%llx", base, slide))
            DispatchQueue.main.async { completion(true) }
        }
    }

    func shutdownKernelAccess(completion: @escaping (Bool) -> Void) {
        shutdownKernelAccess(completionQueue: .main, completion: completion)
    }

    /// Вариант с выбором очереди коллбека нужен для applicationWillTerminate,
    /// где главный поток ждёт DispatchGroup и не может крутить main queue.
    func shutdownKernelAccess(completionQueue: DispatchQueue = .main,
                              completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else {
                completionQueue.async { completion(true) }
                return
            }

            let status = self.bridge.deinitializeKrw()
            let ok = (status == self.bridge.statusOK && !self.bridge.isReady())

            if ok {
                self.emitLog("KRW stopped: очередь ядра восстановлена, ресурсы освобождены (krw_deinit).")
            } else {
                let detail = self.bridge.lastError()
                let message = "krw_deinit не смог полностью восстановить состояние ядра (код \(status)): \(detail). " +
                    "Не закрывайте приложение принудительно и попробуйте Stop ещё раз; при сбое перезагрузите устройство."
                self.setLastError(message)
                self.emitLog("KRW STOP FAILED: \(message)")
            }

            completionQueue.async { completion(ok) }
        }
    }

    func readKernelMemory(_ address: UInt64, size: Int,
                          completion: @escaping (Data?) -> Void) {
        guard isKernelReady else {
            setLastError("Чтение недоступно: сначала запустите Terminus (krw_init).")
            DispatchQueue.main.async { completion(nil) }
            return
        }
        guard address != 0, size > 0, size <= Self.maxTransferSize else {
            setLastError("Некорректные параметры чтения: адрес=0x\(String(address, radix: 16)), размер=\(size) (допустимо 1...\(Self.maxTransferSize)).")
            DispatchQueue.main.async { completion(nil) }
            return
        }

        queue.async { [weak self] in
            guard let self = self, self.bridge.isReady() else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            var buffer = [UInt8](repeating: 0, count: size)
            let status: Int32 = buffer.withUnsafeMutableBufferPointer { ptr in
                guard let baseAddress = ptr.baseAddress else { return Int32(-2) }
                return self.bridge.read(
                    address: address,
                    buffer: UnsafeMutableRawPointer(baseAddress),
                    size: ptr.count
                )
            }

            if status == self.bridge.statusOK {
                let data = Data(buffer)
                DispatchQueue.main.async { completion(data) }
            } else {
                let detail = self.bridge.lastError()
                self.setLastError("kreadbuf(0x\(String(address, radix: 16)), \(size)) failed: \(detail)")
                self.emitLog("kreadbuf FAILED: \(self.lastErrorMessage ?? detail)")
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }

    func writeKernelMemory(_ address: UInt64, data: Data,
                           completion: @escaping (Bool) -> Void) {
        // ВНИМАНИЕ: запись по произвольному адресу ядра способна паникнуть ядро.
        // Никаких "tweakOffset" или выдуманных смещений — только явно переданный вызывающим адрес.
        guard isKernelReady else {
            setLastError("Запись недоступна: сначала запустите Terminus (krw_init).")
            DispatchQueue.main.async { completion(false) }
            return
        }
        guard address != 0, !data.isEmpty, data.count <= Self.maxTransferSize else {
            setLastError("Некорректные параметры записи: адрес=0x\(String(address, radix: 16)), размер=\(data.count).")
            DispatchQueue.main.async { completion(false) }
            return
        }

        queue.async { [weak self] in
            guard let self = self, self.bridge.isReady() else {
                DispatchQueue.main.async { completion(false) }
                return
            }

            // Read-only защита (SPTM): запись в отображённую только для чтения
            // страницу ядра даёт Data Abort и панику — такую запись отменяем.
            if let readOnly = KernelTrustCache.readOnlySegmentDescription(address: address, length: data.count) {
                let message = "Адрес 0x\(String(address, radix: 16)) лежит в read-only сегменте \(readOnly) — запись отменена."
                self.setLastError(message)
                self.emitLog("kwritebuf SKIPPED (read-only): \(message)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            let bytes = [UInt8](data)
            let status: Int32 = bytes.withUnsafeBufferPointer { ptr in
                guard let baseAddress = ptr.baseAddress else { return Int32(-2) }
                return self.bridge.write(
                    address: address,
                    buffer: UnsafeRawPointer(baseAddress),
                    size: ptr.count
                )
            }

            if status == self.bridge.statusOK {
                DispatchQueue.main.async { completion(true) }
            } else {
                let detail = self.bridge.lastError()
                self.setLastError("kwritebuf(0x\(String(address, radix: 16)), \(bytes.count)) failed: \(detail)")
                self.emitLog("kwritebuf FAILED: \(self.lastErrorMessage ?? detail)")
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    func getDeviceProfile() -> DeviceProfile {
        return profileProvider()
    }
}
