import Foundation

// MARK: - Jailbreak Manager
// Оркестрирует реальный движок Terminus (kernel read/write).
// Не содержит искусственных задержек asyncAfter и не имитирует инъекцию твиков.

final class JailbreakManager {
    let backend: TerminusBackendImpl
    private let bootstrapManager: BootstrapManager
    private let trustManager: TrustManager

    /// Изменяется только на главном потоке.
    private(set) var isBusy: Bool = false

    var onLog: ((String) -> Void)? {
        get { backend.onLog }
        set { backend.onLog = newValue }
    }

    var isKernelAccessActive: Bool { backend.isKernelReady }
    var lastErrorMessage: String? { backend.lastErrorMessage }

    private(set) var lastTweakErrorMessage: String?
    private(set) var lastBootstrapMessage: String?

    init(backend: TerminusBackendImpl = TerminusBackendImpl(),
         bootstrapManager: BootstrapManager? = nil,
         trustManager: TrustManager = .shared) {
        self.backend = backend
        self.bootstrapManager = bootstrapManager ?? BootstrapManager(kernelReadyProvider: { backend.isKernelReady })
        self.trustManager = trustManager
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async { block() }
        }
    }

    /// ПАССИВНАЯ проверка: читает krw_is_ready() и версию iOS, никогда не вызывает krw_init.
    func checkStatus(completion: @escaping (Bool) -> Void) {
        let ready = backend.isKernelReady
        onMain { completion(ready) }
    }

    /// Активный запуск сессии Terminus (krw_init + self-test чтения Mach-O ядра).
    func startKernelAccess(completion: @escaping (Bool) -> Void) {
        onMain {
            guard !self.isBusy else {
                DiagnosticsManager.shared.log("JailbreakManager: операция уже выполняется, дождитесь завершения.")
                completion(false)
                return
            }
            self.isBusy = true
            DiagnosticsManager.shared.log("JailbreakManager: запуск Terminus (krw_init)...")
            self.backend.verifyKernelAccess { [weak self] success in
                guard let self = self else {
                    completion(success)
                    return
                }
                self.onMain {
                    self.isBusy = false
                    completion(success)
                }
            }
        }
    }

    /// Остановка сессии (krw_deinit). Намеренно НЕ блокируется флагом isBusy:
    /// если krw_init ещё идёт, krw_deinit встаёт в ту же serial-очередь следом
    /// и гарантированно восстановит очередь сокета ядра после завершения init.
    func stopKernelAccess(completion: @escaping (Bool) -> Void) {
        backend.shutdownKernelAccess { [weak self] success in
            guard let self = self else {
                completion(success)
                return
            }
            self.onMain {
                if success { self.isBusy = false }
                completion(success)
            }
        }
    }

    /// Читает 64 байта по заголовку Mach-O ядра — наглядное доказательство kernel read.
    func readKernelHeaderProof(completion: @escaping (Bool, String) -> Void) {
        guard backend.isKernelReady else {
            onMain { completion(false, "Сессия ядра не активна — сначала нажмите Start.") }
            return
        }
        let base = backend.kernelBaseValue
        backend.readKernelMemory(base, size: 64) { data in
            guard let data = data, data.count == 64 else {
                let reason = "Чтение заголовка ядра не удалось: \(self.lastErrorMessage ?? "нет данных")"
                self.onMain { completion(false, reason) }
                return
            }
            let bytes = [UInt8](data)
            let isMachO = bytes[0] == 0xcf && bytes[1] == 0xfa && bytes[2] == 0xed && bytes[3] == 0xfe
            let hexPrefix = bytes.prefix(32)
                .map { String(format: "%02x", $0) }
                .joined(separator: " ")
            let summary = String(format: "kernelBase=0x%llx\nпервые 32 байта: %@\nMH_MAGIC_64: %@", base, hexPrefix, isMachO ? "OK" : "MISMATCH")
            DispatchQueue.main.async { completion(isMachO, summary) }
        }
    }

    func installBootstrap(completion: @escaping (Bool) -> Void) {
        onMain {
            guard !self.isBusy else {
                completion(false)
                return
            }
            self.isBusy = true
            self.bootstrapManager.installBootstrap { [weak self] success in
                guard let self = self else {
                    completion(success)
                    return
                }
                self.onMain {
                    self.isBusy = false
                    self.lastBootstrapMessage = self.bootstrapManager.lastErrorMessage
                    completion(success)
                }
            }
        }
    }

    /// Реальная активация твика через TweakInjector: dylib копируется в bootstrap
    /// (/var/jb/usr/lib/RecPlayTweaks), cdhash добавляется в trust cache ядра
    /// через kernel R/W, затем настраивается внедрение DYLD_INSERT_LIBRARIES
    /// (глобально в launchd или на время запуска выбранного процесса).
    /// Без dylib, подписи Mach-O, bootstrap или сессии Terminus честно возвращает
    /// false и точную причину в lastTweakErrorMessage.
    func installTweak(_ tweak: Tweak, completion: @escaping (Bool) -> Void) {
        TweakInjector.activate(tweak: tweak) { [weak self] success, message in
            guard let self = self else {
                completion(success)
                return
            }
            self.lastTweakErrorMessage = success ? nil : message
            self.onMain { completion(success) }
        }
    }

    func trustComponent(identity: String, signature: Data) -> Bool {
        guard trustManager.verifySignature(signature, identity: identity) else { return false }
        trustManager.addTrustedComponent(identity)
        return true
    }
}
