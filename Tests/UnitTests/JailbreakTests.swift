import XCTest
@testable import RecPlayJailbreak

// MARK: - Mock Kernel Bridge
// Эмулирует адресное пространство ядра в памяти. Никаких вызовов реального ядра,
// поэтому тесты безопасно выполняются на iOS Simulator.

final class MockKernelBridge: KernelBridge {
    let statusOK: Int32 = 0
    let mockBase: UInt64 = 0xfffffff00700c000
    let mockSlide: UInt64 = 0x0000000123400000

    private let lock = NSLock()
    private var ready = false
    private var memory: [UInt64: UInt8] = [:]
    private var recordedError = ""

    var failInit = false
    var failDeinit = false
    var failVerifyMachO = false

    private(set) var initCalls = 0
    private(set) var deinitCalls = 0

    init() {
        let machOHeader: [UInt8] = [
            0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
        ]
        for (index, byte) in machOHeader.enumerated() {
            memory[mockBase + UInt64(index)] = byte
        }
    }

    func initializeKrw(logger: @escaping (String) -> Void) -> Int32 {
        lock.lock()
        initCalls += 1
        let shouldFail = failInit
        lock.unlock()

        logger("mock: krw_init started")
        if shouldFail {
            lock.lock()
            recordedError = "mock ANE PlanarMap setup failed"
            ready = false
            lock.unlock()
            logger("mock: krw_init failed")
            return -4
        }

        lock.lock()
        ready = true
        recordedError = ""
        lock.unlock()
        logger("mock: socket carrier established")
        return statusOK
    }

    func deinitializeKrw() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        deinitCalls += 1
        if failDeinit {
            recordedError = "mock quiesce timeout"
            return -4
        }
        ready = false
        return statusOK
    }

    func read(address: UInt64, buffer: UnsafeMutableRawPointer, size: Int) -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard ready else { return -1 }
        guard size > 0 else { return statusOK }

        let out = buffer.assumingMemoryBound(to: UInt8.self)
        for i in 0..<size {
            out[i] = memory[address + UInt64(i)] ?? 0
        }
        return statusOK
    }

    func write(address: UInt64, buffer: UnsafeRawPointer, size: Int) -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard ready else { return -1 }
        guard size > 0 else { return statusOK }

        let input = buffer.assumingMemoryBound(to: UInt8.self)
        for i in 0..<size {
            memory[address + UInt64(i)] = input[i]
        }
        return statusOK
    }

    func isReady() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ready
    }

    func kernelSlide() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return ready ? mockSlide : 0
    }

    func kernelBase() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return ready ? mockBase : 0
    }

    func verifyKernelMachO() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if failVerifyMachO || !ready { return false }
        return memory[mockBase] == 0xcf
            && memory[mockBase + 1] == 0xfa
            && memory[mockBase + 2] == 0xed
            && memory[mockBase + 3] == 0xfe
    }

    func lastError() -> String {
        lock.lock()
        defer { lock.unlock() }
        return recordedError
    }
}

// MARK: - Tests

final class JailbreakTests: XCTestCase {

    private let supportedProfile = DeviceProfile(
        machine: "iPad16,1",
        iOSVersion: "27.2.1",
        buildNumber: "24B156"
    )

    // 1. Совместимость версий и пар устройство/сборка
    func testCompatibilityMatrix() {
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.2.1", build: "24B156", machine: "iPad16,1"),
            .supported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.2.1", build: "24B156", machine: "iPhone12,1"),
            .supported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.0.1", build: "24A446", machine: "iPhone12,8"),
            .supported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.1", build: "24A94425", machine: "iPhone19,4"),
            .supported
        )
        // Без указания модели известный валидированный билд тоже .supported
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.2.1", build: "24B156"),
            .supported
        )
        // Внутри диапазона, но пара не в списке hardware-validated
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.2", build: "24B999", machine: "iPhone99,1"),
            .requiresVerification
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.2.1", build: "24B156", machine: "iPhone17,2"),
            .requiresVerification
        )
        // iOS 27.3 и билд исправления 24C5037i не поддерживаются
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.3", build: "24C5037i", machine: "iPhone12,1"),
            .unsupported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "27.2.1", build: "24C5037i", machine: "iPhone12,1"),
            .unsupported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "26.9", build: "23B85", machine: "iPhone12,1"),
            .unsupported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "28.0", build: "25A100", machine: "iPhone12,1"),
            .unsupported
        )
        XCTAssertEqual(
            CompatibilityStatus.check(iOSVersion: "abc", build: "24B156", machine: "iPhone12,1"),
            .unsupported
        )
        XCTAssertTrue(supportedProfile.isSupported)
        XCTAssertEqual(supportedProfile.model, "iPad16,1")
    }

    // 2. Неподдерживаемая iOS не должна даже вызывать krw_init
    func testUnsupportedOSNeverInitializesKrw() {
        let mock = MockKernelBridge()
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: {
                DeviceProfile(machine: "iPhone12,1", iOSVersion: "27.3", buildNumber: "24C5037i")
            },
            queueLabel: "test.krw.unsupported"
        )
        let exp = expectation(description: "unsupported rejected")
        backend.verifyKernelAccess { success in
            XCTAssertFalse(success)
            XCTAssertEqual(mock.initCalls, 0)
            XCTAssertFalse(backend.isKernelReady)
            XCTAssertNotNil(backend.lastErrorMessage)
            XCTAssertTrue(backend.lastErrorMessage?.contains("27.3") ?? false)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
    }

    // 3. Полный цикл жизни: init -> Mach-O read -> write -> readback -> deinit
    func testFullKernelLifecycle() {
        let mock = MockKernelBridge()
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: { self.supportedProfile },
            queueLabel: "test.krw.lifecycle"
        )

        let initExp = expectation(description: "init ok")
        backend.verifyKernelAccess { success in
            XCTAssertTrue(success)
            XCTAssertTrue(backend.isKernelReady)
            XCTAssertEqual(mock.initCalls, 1)
            XCTAssertEqual(backend.kernelBaseValue, mock.mockBase)
            XCTAssertEqual(backend.kernelSlideValue, mock.mockSlide)
            XCTAssertNil(backend.lastErrorMessage)
            initExp.fulfill()
        }
        wait(for: [initExp], timeout: 5.0)

        // Повторный init при активной сессии — идемпотентен в смысле готовности
        let secondInitExp = expectation(description: "repeated verify")
        backend.verifyKernelAccess { success in
            XCTAssertTrue(success)
            XCTAssertEqual(mock.initCalls, 1)
            secondInitExp.fulfill()
        }
        wait(for: [secondInitExp], timeout: 5.0)

        let readExp = expectation(description: "read header")
        backend.readKernelMemory(mock.mockBase, size: 16) { data in
            XCTAssertEqual(data?.count, 16)
            let bytes = data.map { [UInt8]($0) } ?? []
            XCTAssertEqual(Array(bytes.prefix(4)), [0xcf, 0xfa, 0xed, 0xfe])
            readExp.fulfill()
        }
        wait(for: [readExp], timeout: 5.0)

        let writeExp = expectation(description: "write bytes")
        let payload = Data([0xde, 0xad, 0xbe, 0xef, 0x42])
        let targetAddr = mock.mockBase + 0x400
        backend.writeKernelMemory(targetAddr, data: payload) { ok in
            XCTAssertTrue(ok)
            writeExp.fulfill()
        }
        wait(for: [writeExp], timeout: 5.0)

        let readBackExp = expectation(description: "read back written bytes")
        backend.readKernelMemory(targetAddr, size: payload.count) { data in
            XCTAssertEqual(data, payload)
            readBackExp.fulfill()
        }
        wait(for: [readBackExp], timeout: 5.0)

        // Невалидные параметры отклоняются до обращения к мосту
        let invalidExp1 = expectation(description: "zero address rejected")
        backend.readKernelMemory(0, size: 16) { data in
            XCTAssertNil(data)
            invalidExp1.fulfill()
        }
        wait(for: [invalidExp1], timeout: 5.0)

        let invalidExp2 = expectation(description: "empty write rejected")
        backend.writeKernelMemory(targetAddr, data: Data()) { ok in
            XCTAssertFalse(ok)
            invalidExp2.fulfill()
        }
        wait(for: [invalidExp2], timeout: 5.0)

        let stopExp = expectation(description: "deinit ok")
        backend.shutdownKernelAccess { ok in
            XCTAssertTrue(ok)
            XCTAssertFalse(backend.isKernelReady)
            XCTAssertEqual(mock.deinitCalls, 1)
            XCTAssertEqual(backend.kernelBaseValue, 0)
            stopExp.fulfill()
        }
        wait(for: [stopExp], timeout: 5.0)
    }

    // 4. Ошибка инициализации очищает частичную сессию и сохраняет текст ошибки
    func testInitFailureRunsCleanupAndReportsError() {
        let mock = MockKernelBridge()
        mock.failInit = true
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: { self.supportedProfile },
            queueLabel: "test.krw.failinit"
        )
        let exp = expectation(description: "init failure")
        backend.verifyKernelAccess { success in
            XCTAssertFalse(success)
            XCTAssertEqual(mock.initCalls, 1)
            XCTAssertEqual(mock.deinitCalls, 1, "После неудачного krw_init должна выполняться очистка krw_deinit")
            XCTAssertFalse(backend.isKernelReady)
            XCTAssertTrue(backend.lastErrorMessage?.contains("mock ANE PlanarMap setup failed") ?? false)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
    }

    // 5. Провал Mach-O self-test закрывает сессию и не оставляет krw открытым
    func testMachOVerifyFailureClosesSession() {
        let mock = MockKernelBridge()
        mock.failVerifyMachO = true
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: { self.supportedProfile },
            queueLabel: "test.krw.failmacho"
        )
        let exp = expectation(description: "macho verify failure")
        backend.verifyKernelAccess { success in
            XCTAssertFalse(success)
            XCTAssertFalse(backend.isKernelReady)
            XCTAssertEqual(mock.deinitCalls, 1)
            XCTAssertNotNil(backend.lastErrorMessage)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
    }

    // 6. Провал krw_deinit сообщается честно (false), а не имитируется как успех
    func testDeinitFailureReportedHonestly() {
        let mock = MockKernelBridge()
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: { self.supportedProfile },
            queueLabel: "test.krw.faildeinit"
        )
        let initExp = expectation(description: "init before failed deinit")
        backend.verifyKernelAccess { _ in initExp.fulfill() }
        wait(for: [initExp], timeout: 5.0)

        mock.failDeinit = true
        let exp = expectation(description: "failed deinit")
        backend.shutdownKernelAccess { ok in
            XCTAssertFalse(ok)
            XCTAssertNotNil(backend.lastErrorMessage)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
    }

    // 7. JailbreakManager: checkStatus пассивен, жизненный цикл работает, твики не фейкуются
    func testJailbreakManagerLifecycleAndHonesty() {
        let mock = MockKernelBridge()
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: { self.supportedProfile },
            queueLabel: "test.manager.lifecycle"
        )
        let manager = JailbreakManager(backend: backend)

        let passiveExp = expectation(description: "passive initial check")
        manager.checkStatus { active in
            XCTAssertFalse(active)
            XCTAssertEqual(mock.initCalls, 0, "checkStatus не должен сам запускать krw_init")
            passiveExp.fulfill()
        }
        wait(for: [passiveExp], timeout: 5.0)

        let startExp = expectation(description: "startKernelAccess")
        manager.startKernelAccess { success in
            XCTAssertTrue(success)
            XCTAssertFalse(manager.isBusy)
            startExp.fulfill()
        }
        wait(for: [startExp], timeout: 5.0)

        let proofExp = expectation(description: "kernel header proof")
        manager.readKernelHeaderProof { ok, summary in
            XCTAssertTrue(ok)
            XCTAssertTrue(summary.contains("MH_MAGIC_64: OK"))
            XCTAssertTrue(summary.contains("cf fa ed fe"))
            proofExp.fulfill()
        }
        wait(for: [proofExp], timeout: 5.0)

        let passiveAfterExp = expectation(description: "passive check after start")
        manager.checkStatus { active in
            XCTAssertTrue(active)
            XCTAssertEqual(mock.initCalls, 1)
            passiveAfterExp.fulfill()
        }
        wait(for: [passiveAfterExp], timeout: 5.0)

        let tweakExp = expectation(description: "tweak not faked")
        let tweak = Tweak(id: "demo", name: "Demo Tweak", bundleIdentifier: "com.recplay.demo")
        manager.installTweak(tweak) { success in
            XCTAssertFalse(success, "Внедрение твика без injector не должно возвращать успех")
            XCTAssertNotNil(manager.lastTweakErrorMessage)
            tweakExp.fulfill()
        }
        wait(for: [tweakExp], timeout: 5.0)

        let stopExp = expectation(description: "stopKernelAccess")
        manager.stopKernelAccess { ok in
            XCTAssertTrue(ok)
            XCTAssertFalse(manager.isKernelAccessActive)
            stopExp.fulfill()
        }
        wait(for: [stopExp], timeout: 5.0)
    }

    // 8. UI-компоненты конфигурируются корректными данными и не вызывают эксплойт
    func testViewsConfigureCorrectly() {
        let view = JailbreakStatusView(frame: CGRect(x: 0, y: 0, width: 340, height: 220))
        view.configure(isJailbroken: true, iOSVersion: "27.2.1", buildNumber: "24B156")
        let activeTitle = view.statusText
        XCTAssertTrue(activeTitle.contains("активен"))
        XCTAssertTrue(view.detailsText.contains("24B156"))
        XCTAssertFalse(view.detailsText.isEmpty)

        view.configure(isJailbroken: false, iOSVersion: "27.2.1", buildNumber: "24B156")
        XCTAssertNotEqual(view.statusText, activeTitle)
        XCTAssertTrue(view.detailsText.contains("27.2.1"))
        XCTAssertTrue(view.detailsText.contains("24B156"))

        view.configureLoading()
        XCTAssertFalse(view.statusText.isEmpty)
        XCTAssertFalse(view.detailsText.isEmpty)

        let card = DeviceInfoCard(frame: CGRect(x: 0, y: 0, width: 340, height: 120))
        card.configure(profile: supportedProfile)
        XCTAssertTrue(card.summaryText.contains("iPad16,1"))
        XCTAssertTrue(card.summaryText.contains("24B156"))
        XCTAssertTrue(card.summaryText.contains(supportedProfile.compatibility.localizedTitle))

        let mock = MockKernelBridge()
        let backend = TerminusBackendImpl(
            bridge: mock,
            profileProvider: { self.supportedProfile },
            queueLabel: "test.ui.passive"
        )
        let manager = JailbreakManager(backend: backend)
        let controller = MainController(jailbreakManager: manager)
        controller.loadViewIfNeeded()
        controller.refreshPassiveStatus()
        XCTAssertNotNil(controller.view)
        XCTAssertEqual(mock.initCalls, 0, "Открытие экрана не должно автоматически запускать krw_init")
    }

    // 9. BootstrapManager не выдаёт фейковый успех установки /var/jb
    func testBootstrapManagerIsHonest() {
        let bmWithoutKernel = BootstrapManager(kernelReadyProvider: { false })
        let exp1 = expectation(description: "no kernel -> false")
        bmWithoutKernel.installBootstrap { success in
            XCTAssertFalse(success)
            XCTAssertNotNil(bmWithoutKernel.lastErrorMessage)
            exp1.fulfill()
        }
        wait(for: [exp1], timeout: 5.0)

        let bmWithKernel = BootstrapManager(kernelReadyProvider: { true })
        let exp2 = expectation(description: "kernel without bootstrap payload -> false")
        bmWithKernel.installBootstrap { success in
            // Terminus не поставляет rootless-бутстрап /var/jb — успех имитировать нельзя.
            if !FileManager.default.fileExists(atPath: "/var/jb") {
                XCTAssertFalse(success)
            }
            XCTAssertNotNil(bmWithKernel.lastErrorMessage)
            exp2.fulfill()
        }
        wait(for: [exp2], timeout: 5.0)
    }

    // 10. TrustManager: структурная проверка LC_CODE_SIGNATURE / CSMAGIC_EMBEDDED_SIGNATURE
    func testTrustManagerEmbeddedSignatureParsing() {
        // Собираем минимальный валидный Mach-O 64 + LC_CODE_SIGNATURE + CS_SuperBlob header
        func makeMachO(withSignature: Bool, corruptMagic: Bool = false,
                       oversizeBlob: Bool = false) -> Data {
            var bytes = [UInt8](repeating: 0, count: 64)
            // MH_MAGIC_64 little-endian
            bytes[0] = 0xcf; bytes[1] = 0xfa; bytes[2] = 0xed; bytes[3] = 0xfe
            // ncmds = 1 (offset 16)
            bytes[16] = 1
            // sizeofcmds = 16 (offset 20)
            bytes[20] = 16
            if withSignature {
                // LC_CODE_SIGNATURE = 0x1d
                bytes[32] = 0x1d
                // cmdsize = 16
                bytes[36] = 16
                // dataoff = 48
                bytes[40] = 48
                // datasize = 16 (или слишком большое значение для проверки границ)
                bytes[44] = oversizeBlob ? 0x00 : 16
                bytes[47] = oversizeBlob ? 0x01 : 0x00 // datasize = 0x01000000
                if !oversizeBlob {
                    if corruptMagic {
                        bytes[48] = 0x00; bytes[49] = 0x00; bytes[50] = 0x00; bytes[51] = 0x00
                    } else {
                        bytes[48] = 0xfa; bytes[49] = 0xde; bytes[50] = 0x0c; bytes[51] = 0xc0
                    }
                }
            }
            return Data(bytes)
        }

        let valid = makeMachO(withSignature: true)
        XCTAssertTrue(TrustManager.hasValidEmbeddedSignature(valid))
        XCTAssertFalse(TrustManager.hasValidEmbeddedSignature(makeMachO(withSignature: false)))
        XCTAssertFalse(TrustManager.hasValidEmbeddedSignature(makeMachO(withSignature: true, corruptMagic: true)))
        XCTAssertFalse(TrustManager.hasValidEmbeddedSignature(makeMachO(withSignature: true, oversizeBlob: true)))
        XCTAssertFalse(TrustManager.hasValidEmbeddedSignature(Data()))
        XCTAssertFalse(TrustManager.hasValidEmbeddedSignature(Data([0x00, 0x01, 0x02, 0x03])))
        XCTAssertFalse(TrustManager.hasValidEmbeddedSignature(valid.prefix(40))) // обрезанный файл

        let tm = TrustManager(unshared: true)
        XCTAssertFalse(tm.isComponentTrusted("com.test.component"))
        XCTAssertTrue(tm.verifySignature(valid, identity: "com.test.component"))
        tm.addTrustedComponent("com.test.component")
        XCTAssertTrue(tm.isComponentTrusted("com.test.component"))
        tm.removeTrustedComponent("com.test.component")
        XCTAssertFalse(tm.isComponentTrusted("com.test.component"))
    }

    // 11. PackageManager: топологическая сортировка, циклы и отсутствующие зависимости
    func testPackageDependencyResolution() throws {
        func pkg(_ id: String, deps: [String]) -> Package {
            return Package(id: id, name: id.uppercased(), version: "1.0", source: "local",
                           isInstalled: false, dependencies: deps)
        }

        let graph: [String: Package] = [
            "a": pkg("a", deps: ["b", "c"]),
            "b": pkg("b", deps: ["d"]),
            "c": pkg("c", deps: ["d"]),
            "d": pkg("d", deps: []),
        ]
        guard let order = PackageManager.resolveInstallOrder(for: "a", available: graph) else {
            return XCTFail("Ожидался валидный порядок установки")
        }
        XCTAssertEqual(order.count, 4)
        XCTAssertEqual(Set(order), Set(["a", "b", "c", "d"]))
        XCTAssertLessThan(
            try XCTUnwrap(order.firstIndex(of: "d")),
            try XCTUnwrap(order.firstIndex(of: "b"))
        )
        XCTAssertLessThan(
            try XCTUnwrap(order.firstIndex(of: "b")),
            try XCTUnwrap(order.firstIndex(of: "a"))
        )

        // Цикл a <-> b должен вернуть nil
        let cyclic: [String: Package] = [
            "a": pkg("a", deps: ["b"]),
            "b": pkg("b", deps: ["a"]),
        ]
        XCTAssertNil(PackageManager.resolveInstallOrder(for: "a", available: cyclic))

        // Несуществующая зависимость
        let missing: [String: Package] = [
            "a": pkg("a", deps: ["ghost"]),
        ]
        XCTAssertNil(PackageManager.resolveInstallOrder(for: "a", available: missing))
        XCTAssertNil(PackageManager.resolveInstallOrder(for: "absent", available: graph))
    }

    // 13. Разбор ar-контейнера .deb (формат dpkg-deb)
    private func makeArArchive(_ members: [(String, Data)]) -> Data {
        var out = Data("!<arch>\n".utf8)
        for (name, payload) in members {
            let nameField = name + "/"
            var header = nameField.padding(toLength: 16, withPad: " ", startingAt: 0)
            header += "0".padding(toLength: 12, withPad: " ", startingAt: 0)
            header += "0".padding(toLength: 6, withPad: " ", startingAt: 0)
            header += "0".padding(toLength: 6, withPad: " ", startingAt: 0)
            header += "100644".padding(toLength: 8, withPad: " ", startingAt: 0)
            header += String(payload.count).padding(toLength: 10, withPad: " ", startingAt: 0)
            header += "`\n"
            out.append(Data(header.utf8))
            out.append(payload)
            if payload.count % 2 == 1 { out.append(0x0A) }
        }
        return out
    }

    func testSileoArContainerParsing() {
        let binary = Data("2.0\n".utf8)
        let dataTar = Data([0x1f, 0x8b, 0x08, 0x00, 0x01, 0x02, 0x03])
        let archive = makeArArchive([
            ("debian-binary", binary),
            ("control.tar.gz", Data("control".utf8)),
            ("data.tar.xz", dataTar),
        ])
        let members = SileoInstaller.arMembers(of: archive)
        XCTAssertEqual(members?.map { $0.name }, ["debian-binary", "control.tar.gz", "data.tar.xz"])
        XCTAssertEqual(members?.first(where: { $0.name == "debian-binary" })?.payload, binary)
        XCTAssertEqual(members?.first(where: { $0.name == "data.tar.xz" })?.payload, dataTar)
        XCTAssertNil(SileoInstaller.arMembers(of: Data("not an ar archive".utf8)))
        XCTAssertNil(SileoInstaller.arMembers(of: Data()))
        XCTAssertNil(SileoInstaller.unxz(Data("not xz".utf8)))
    }

    // 14. Распаковка tar: rootless-пути var/jb/... раскладываются от корня /var/jb
    private func makeTarEntry(name: String, type: UInt8, payload: Data = Data(),
                              mode: Int = 0o644, linkName: String = "") -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ string: String, at offset: Int, max length: Int) {
            let bytes = Array(string.utf8.prefix(length))
            for (index, byte) in bytes.enumerated() {
                header[offset + index] = byte
            }
        }
        func putOctal(_ value: Int, at offset: Int, length: Int) {
            let text = String(value, radix: 8)
            let padded = String(repeating: "0", count: max(0, length - 1 - text.count)) + text
            put(padded, at: offset, max: length)
        }
        put(name, at: 0, max: 100)
        putOctal(mode, at: 100, length: 8)
        putOctal(0, at: 108, length: 8)
        putOctal(0, at: 116, length: 8)
        putOctal(payload.count, at: 124, length: 12)
        putOctal(0, at: 136, length: 12)
        for index in 148..<156 { header[index] = 32 }
        header[156] = type
        put(linkName, at: 157, max: 100)
        put("ustar", at: 257, max: 6)
        put("00", at: 263, max: 2)
        let checksum = header.reduce(0) { $0 + Int($1) }
        putOctal(checksum, at: 148, length: 7)
        header[155] = 32
        var entry = Data(header)
        entry.append(payload)
        let padding = (512 - payload.count % 512) % 512
        if padding > 0 { entry.append(Data(repeating: 0, count: padding)) }
        return entry
    }

    func testSileoInstallerTarExtractionNormalizesRootlessPaths() throws {
        var tar = Data()
        tar.append(makeTarEntry(name: "./var/jb/", type: 0x35, mode: 0o755))
        tar.append(makeTarEntry(name: "./var/jb/Applications/", type: 0x35, mode: 0o755))
        tar.append(makeTarEntry(name: "./var/jb/Applications/Sileo.app/", type: 0x35, mode: 0o755))
        tar.append(makeTarEntry(name: "./var/jb/Applications/Sileo.app/Info.plist", type: 0x30,
                                payload: Data("<plist/>".utf8), mode: 0o644))
        tar.append(makeTarEntry(name: "./var/jb/Applications/Sileo.app/link", type: 0x32,
                                mode: 0o777, linkName: "Info.plist"))
        tar.append(Data(repeating: 0, count: 1024))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sileo-tar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var lines: [String] = []
        let files = try SileoInstaller.extractTar(tar, into: dir, log: { lines.append($0) })
        XCTAssertGreaterThanOrEqual(files, 2)
        let info = dir.appendingPathComponent("Applications/Sileo.app/Info.plist")
        XCTAssertEqual(try Data(contentsOf: info), Data("<plist/>".utf8))
        let linkPath = dir.appendingPathComponent("Applications/Sileo.app/link").path
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linkPath), "Info.plist")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("var/jb").path))
        XCTAssertTrue(lines.contains { $0.contains("tar:") })
    }

    // 15. Реальный официальный .deb Sileo 2.5.1: ar -> data.tar.xz -> tar -> staging
    func testSileoInstallerUnpacksOfficialPackage() throws {
        let exp = expectation(description: "download official Sileo .deb")
        var downloaded: Data?
        var failure: String?
        var request = URLRequest(url: SileoInstaller.sileoPackageURL)
        request.timeoutInterval = 120
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                failure = error.localizedDescription
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                failure = "HTTP \(http.statusCode)"
            } else if let data = data {
                downloaded = data
            } else {
                failure = "пустой ответ сервера"
            }
            exp.fulfill()
        }.resume()
        wait(for: [exp], timeout: 150)

        let deb = try XCTUnwrap(downloaded, failure ?? "нет данных .deb")
        let members = try XCTUnwrap(SileoInstaller.arMembers(of: deb), "ar-контейнер .deb не разобран")
        XCTAssertTrue(members.contains { $0.name == "debian-binary" })
        let dataMember = try XCTUnwrap(members.first { $0.name.hasPrefix("data.tar") }, "в .deb нет data.tar")
        let tarData: Data
        if dataMember.name.hasSuffix(".xz") {
            tarData = try XCTUnwrap(SileoInstaller.unxz(dataMember.payload), "xz data.tar не распаковался")
        } else if dataMember.name.hasSuffix(".gz") {
            tarData = try XCTUnwrap(SileoInstaller.gunzip(dataMember.payload), "gzip data.tar не распаковался")
        } else {
            tarData = dataMember.payload
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sileo-deb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try SileoInstaller.extractTar(tarData, into: dir, log: { _ in })
        XCTAssertGreaterThan(files, 10)
        let infoURL = dir.appendingPathComponent("Applications/Sileo.app/Info.plist")
        XCTAssertTrue(FileManager.default.fileExists(atPath: infoURL.path))
        let plistData = try Data(contentsOf: infoURL)
        let plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        XCTAssertEqual(plist?["CFBundleIdentifier"] as? String, "org.coolstar.SileoStore")
    }

    // 12. Bundled research-профили Terminus декодируются (ресурсы включены в bundle)
    func testBundledResearchProfilesDecode() {
        let profiles = ResearchDeviceProfile.loadBundled()
        XCTAssertFalse(profiles.isEmpty, "В ресурсах приложения должны лежать device_profiles/*.json")
        XCTAssertTrue(profiles.allSatisfy { !$0.machine.isEmpty && !$0.build.isEmpty && !$0.status.isEmpty })
    }

    // 16. Установка Sileo: при недоступности /var/jb файлы попадают в контейнер (Documents/jbroot)
    func testSileoInstallerFallsBackToContainerWhenVarJBUnavailable() throws {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sileo-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: staging.appendingPathComponent("Applications/Sileo.app", isDirectory: true),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: staging) }
        let infoData = Data("<plist><dict/></plist>".utf8)
        try infoData.write(to: staging.appendingPathComponent("Applications/Sileo.app/Info.plist"))

        let installer = SileoInstaller()
        let exp = expectation(description: "install to /var/jb or fallback container")
        var outcome: SileoInstaller.InstallOutcome?
        installer.installToJB(stagingDir: staging, log: { _ in }) { result in
            outcome = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 15.0)

        let result = try XCTUnwrap(outcome)
        XCTAssertTrue(result.success, result.message ?? "установка не удалась")
        if result.installRoot == SileoInstaller.installRoot {
            XCTAssertFalse(result.usedFallback)
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: "/var/jb/Applications/Sileo.app/Info.plist"))
        } else {
            XCTAssertTrue(result.usedFallback)
            XCTAssertEqual(result.installRoot, SileoInstaller.fallbackInstallRoot.path)
            XCTAssertEqual(
                try Data(contentsOf: SileoInstaller.fallbackInstallRoot
                    .appendingPathComponent("Applications/Sileo.app/Info.plist")),
                infoData
            )
            try? FileManager.default.removeItem(at: SileoInstaller.fallbackInstallRoot)
        }
    }

    // 17. Sileo: контроль целостности .deb — SHA-256, control.tar и метаданные пакета
    func testSileoInstallerControlVerificationAndSHA256() {
        XCTAssertEqual(SileoInstaller.sha256Hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SileoInstaller.packageSHA256.count, 64)

        let fields = SileoInstaller.parseControl(
            "Package: org.coolstar.sileo\nVersion: 2.5.1\nArchitecture: iphoneos-arm64\nDepends: firmware (>= 11.0)\n")
        XCTAssertEqual(fields["Package"], "org.coolstar.sileo")
        XCTAssertEqual(fields["Version"], "2.5.1")
        XCTAssertEqual(fields["Architecture"], "iphoneos-arm64")
        XCTAssertEqual(fields["Depends"], "firmware (>= 11.0)")

        let controlText = "Package: org.coolstar.sileo\nVersion: 2.5.1\nArchitecture: iphoneos-arm64\n"

        func controlMembers(_ text: String, name: String = "control.tar") -> [(name: String, payload: Data)] {
            var tar = Data()
            tar.append(makeTarEntry(name: "./control", type: 0x30,
                                    payload: Data(text.utf8), mode: 0o644))
            tar.append(Data(repeating: 0, count: 1024))
            return [(name: name, payload: tar)]
        }

        var logs: [String] = []
        XCTAssertNil(SileoInstaller.verifyControl(members: controlMembers(controlText),
                                                  log: { logs.append($0) }))
        XCTAssertTrue(logs.contains { $0.contains("Package=org.coolstar.sileo") })

        let wrongPackage = SileoInstaller.verifyControl(
            members: controlMembers("Package: com.example.other\nVersion: 1.0\nArchitecture: iphoneos-arm64\n"),
            log: { _ in })
        XCTAssertNotNil(wrongPackage)
        let wrongArch = SileoInstaller.verifyControl(
            members: controlMembers("Package: org.coolstar.sileo\nVersion: 2.5.1\nArchitecture: iphoneos-arm\n"),
            log: { _ in })
        XCTAssertNotNil(wrongArch)
        XCTAssertNotNil(SileoInstaller.verifyControl(members: [], log: { _ in }))

        let entry = SileoInstaller.tarEntry(named: "control", in: controlMembers(controlText)[0].payload)
        XCTAssertEqual(entry, Data(controlText.utf8))
    }

    // 18. Детерминированный вектор .xz (LZMA2): unxz разжимает настоящий xz-контейнер
    func testSileoInstallerUnxzRealVector() throws {
        // good-1-check-crc32.xz из tukaani-project/xz (tests/files): содержимое "Hello\nWorld!\n"
        let vector = "/Td6WFoAAAFpIt42AgAhAQgAAADYDyMTAQAFSGVsbG8KAgAGV29ybGQhCgBDo6IVAAEkDTAo36+QQpkNAQAAAAABWVo="
        let data = try XCTUnwrap(Data(base64Encoded: vector))
        let decoded = try XCTUnwrap(SileoInstaller.unxz(data), "unxz не разжал валидный .xz (CRC32)")
        XCTAssertEqual(decoded, Data("Hello\nWorld!\n".utf8))
        XCTAssertNil(SileoInstaller.unxz(Data(vector.utf8.prefix(24))))
        XCTAssertNil(SileoInstaller.unxz(Data()))
    }

    // 19. Procursus bootstrap 1900: константы официального архива и развёртывание tar с dpkg
    func testProcursusBootstrapMetadataAndTarLayout() throws {
        XCTAssertEqual(SileoInstaller.bootstrapVersion, "1900")
        XCTAssertEqual(SileoInstaller.bootstrapURL.lastPathComponent, "bootstrap-iphoneos-arm64.tar.zst")
        XCTAssertEqual(SileoInstaller.bootstrapSHA256.count, 64)
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")
        XCTAssertTrue(SileoInstaller.bootstrapSHA256.unicodeScalars.allSatisfy { hexDigits.contains($0) })
        XCTAssertGreaterThan(SileoInstaller.bootstrapRequiredFreeBytes, 100 * 1024 * 1024)

        var tar = Data()
        tar.append(makeTarEntry(name: "./var/jb/", type: 0x35, mode: 0o755))
        tar.append(makeTarEntry(name: "./var/jb/usr/", type: 0x35, mode: 0o755))
        tar.append(makeTarEntry(name: "./var/jb/usr/bin/", type: 0x35, mode: 0o755))
        tar.append(makeTarEntry(name: "./var/jb/usr/bin/dpkg", type: 0x30,
                                payload: Data("#!/bin/sh\n".utf8), mode: 0o755))
        tar.append(Data(repeating: 0, count: 1024))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("procursus-tar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let files = try SileoInstaller.extractTar(tar, into: dir, log: { _ in })
        XCTAssertEqual(files, 1)
        let dpkg = dir.appendingPathComponent("usr/bin/dpkg")
        XCTAssertEqual(try Data(contentsOf: dpkg), Data("#!/bin/sh\n".utf8))
        XCTAssertEqual(SileoInstaller.decompressTarMember(name: "bootstrap.tar", payload: tar), tar)
        XCTAssertNil(SileoInstaller.decompressTarMember(name: "bootstrap.tar.bz2", payload: tar))
    }

    // 20. zstd: литеральный блок с весами Хаффмана, упакованными напрямую (header >= 128).
    // Именно такая таблица встречается в официальном Procursus bootstrap 1900; до
    // исправления сдвига после весов unzstd терял один байт и распаковка падала.
    func testSileoInstallerUnzstdDirectHuffmanWeights() throws {
        let vector = "KLUv/WBAAE0GAJKLJSJAa9sGcPbQ2J5oLz1/PRyxTiYyt5nk+9ZIDOYcmjeGYc4EuQZnGmTtQDWnt5PEwjmLgQ5wJJTPoeJMg+wNQjehM8icyk2IeDa8gqMEZ11/qpvPBWNZvCZbfIf7+KkmAIegc7e1bD71huISgT80JQ35ilr98IYm33QowiJ/KMPZLX2WbVNBmnFu3la6ToGgK5ib2EIHhRIgECyl8AFdiOE+hIrlF/AwjrgVt9li5LozhMaO/Ir1Ar/gPoA41fspxJZ3kDLwBA=="
        let data = try XCTUnwrap(Data(base64Encoded: vector))
        let decoded = try XCTUnwrap(SileoInstaller.unzstd([UInt8](data)), "unzstd не разжал zstd-кадр с прямыми весами Хаффмана")
        let expected = #"\jailbreak 791procursus 6u9kernel kernel jailbreak kernel jumps procursus fox 9rIover dog quick sandbox ,dpkg cterminus 79p&bootstrap sileo arm64e eroot root ios 3o5jailbreak Cthe ~[recplay 7dog brown lazy 1apt kernel edog qdpkg 7bvsandbox )bootstrap u2455bootstrap ]!duru5zcquick over root ios Gjailbreak nover lazy Fre"#
        XCTAssertEqual(decoded, Array(expected.utf8))
        XCTAssertNil(SileoInstaller.unzstd([UInt8](data.prefix(12))))
        XCTAssertNil(SileoInstaller.unzstd([0x28, 0xB5, 0x2F, 0xFD]))
    }

    // 21. Менеджер пакетов: разбор control .deb, Depends, resolveInstallOrder и распаковка
    func testPackageManagerControlDependenciesAndUnpack() throws {
        // Depends: версии в скобках отбрасываются, альтернативы сохраняются
        let clauses = PackageManager.dependencyClauses(from: "firmware (>= 11.0), coreutils (>= 8.30-1) | busybox, dpkg")
        XCTAssertEqual(clauses, [["firmware"], ["coreutils", "busybox"], ["dpkg"]])
        XCTAssertTrue(PackageManager.dependencyClauses(from: "").isEmpty)

        // dpkg status: учитываются только установленные пакеты bootstrap
        let statusText = "Package: dpkg\nVersion: 1.22\nStatus: install ok installed\n\nPackage: apt\nVersion: 2.7\nStatus: deinstall ok config-files\n"
        let dpkgStatus = PackageManager.parseDpkgStatus(statusText)
        XCTAssertEqual(dpkgStatus["dpkg"]?.version, "1.22")
        XCTAssertEqual(dpkgStatus["dpkg"]?.isInstalled, true)
        XCTAssertNil(dpkgStatus["apt"])

        // Тестовый .deb: control.tar + data.tar с двумя файлами
        let controlText = "Package: com.example.demo\nName: Demo\nVersion: 1.2.3\nArchitecture: iphoneos-arm64\nDepends: firmware (>= 11.0), coreutils | busybox, dpkg\n"
        var controlTar = Data()
        controlTar.append(makeTarEntry(name: "./control", type: 0x30,
                                       payload: Data(controlText.utf8), mode: 0o644))
        controlTar.append(Data(repeating: 0, count: 1024))

        let dataText = Data("hello from demo deb\n".utf8)
        let toolText = Data("#!/bin/sh\necho demo\n".utf8)
        var dataTar = Data()
        dataTar.append(makeTarEntry(name: "./var/jb/usr/share/demo/hello.txt", type: 0x30,
                                    payload: dataText, mode: 0o644))
        dataTar.append(makeTarEntry(name: "./var/jb/usr/bin/demo-tool", type: 0x30,
                                    payload: toolText, mode: 0o755))
        dataTar.append(Data(repeating: 0, count: 1024))

        let deb = makeArArchive([
            ("debian-binary", Data("2.0\n".utf8)),
            ("control.tar", controlTar),
            ("data.tar", dataTar),
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("package-manager-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let debURL = dir.appendingPathComponent("demo.deb")
        try deb.write(to: debURL)

        let (info, parseError) = PackageManager.debInfo(from: debURL)
        XCTAssertNil(parseError)
        let unwrapped = try XCTUnwrap(info)
        XCTAssertEqual(unwrapped.id, "com.example.demo")
        XCTAssertEqual(unwrapped.name, "Demo")
        XCTAssertEqual(unwrapped.version, "1.2.3")
        XCTAssertEqual(unwrapped.architecture, "iphoneos-arm64")
        XCTAssertEqual(unwrapped.dependsClauses, [["firmware"], ["coreutils", "busybox"], ["dpkg"]])

        // Установленная альтернатива (busybox) выбирается вместо coreutils,
        // отсутствующая firmware честно попадает в missing.
        let installed: [String: Package] = [
            "dpkg": Package(id: "dpkg", name: "dpkg", version: "1.22", source: "dpkg", isInstalled: true),
            "busybox": Package(id: "busybox", name: "busybox", version: "1.36", source: "dpkg", isInstalled: true),
        ]
        let blocked = PackageManager.resolveDependencies(for: unwrapped, installed: installed)
        XCTAssertNotNil(blocked.error)
        XCTAssertTrue(blocked.missing.contains("firmware"))
        XCTAssertFalse(blocked.missing.contains("coreutils"))
        XCTAssertFalse(blocked.missing.contains("busybox"))

        var complete = installed
        complete["firmware"] = Package(id: "firmware", name: "firmware", version: "1.0",
                                       source: "dpkg", isInstalled: true)
        let resolved = PackageManager.resolveDependencies(for: unwrapped, installed: complete)
        XCTAssertNil(resolved.error)
        let order = try XCTUnwrap(resolved.order)
        XCTAssertEqual(order.last, "com.example.demo")
        XCTAssertTrue(order.contains("firmware"))
        XCTAssertTrue(order.contains("busybox"))
        XCTAssertFalse(order.contains("coreutils"))
        if let rootIndex = order.firstIndex(of: "com.example.demo") {
            XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: "firmware")), rootIndex)
            XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: "dpkg")), rootIndex)
        }

        // Распаковка data.tar движком SileoInstaller в staging
        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        let files = try PackageManager.unpackData(from: debURL, into: staging, log: { _ in })
        XCTAssertEqual(files, 2)
        let hello = staging.appendingPathComponent("usr/share/demo/hello.txt")
        XCTAssertEqual(try Data(contentsOf: hello), dataText)
        let tool = staging.appendingPathComponent("usr/bin/demo-tool")
        XCTAssertEqual(try Data(contentsOf: tool), toolText)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: tool.path))

        // Битый .deb без control.tar честно возвращает ошибку разбора
        let brokenURL = dir.appendingPathComponent("broken.deb")
        try makeArArchive([("debian-binary", Data("2.0\n".utf8))]).write(to: brokenURL)
        let broken = PackageManager.debInfo(from: brokenURL)
        XCTAssertNil(broken.info)
        XCTAssertNotNil(broken.error)
    }

    // 22. TrustManager: проверка подписи Mach-O главного исполняемого файла .app-бандла
    func testTrustManagerBundleExecutableVerification() throws {
        func machO(withSignature: Bool) -> Data {
            var bytes = [UInt8](repeating: 0, count: 64)
            bytes[0] = 0xcf; bytes[1] = 0xfa; bytes[2] = 0xed; bytes[3] = 0xfe
            bytes[16] = 1
            bytes[20] = 16
            if withSignature {
                bytes[32] = 0x1d
                bytes[36] = 16
                bytes[40] = 48
                bytes[44] = 16
                bytes[48] = 0xfa; bytes[49] = 0xde; bytes[50] = 0x0c; bytes[51] = 0xc0
            }
            return Data(bytes)
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("trust-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundleURL = dir.appendingPathComponent("Sileo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "org.coolstar.SileoStore",
                                   "CFBundleExecutable": "Sileo"]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: bundleURL.appendingPathComponent("Info.plist"))
        try machO(withSignature: true).write(to: bundleURL.appendingPathComponent("Sileo"))

        let valid = TrustManager.verifyBundleExecutable(atBundlePath: bundleURL.path)
        XCTAssertTrue(valid.ok, valid.message)
        XCTAssertTrue(valid.message.contains("LC_CODE_SIGNATURE"))
        XCTAssertTrue(SileoLauncher.verifySignature(atBundlePath: bundleURL.path).ok)

        try machO(withSignature: false).write(to: bundleURL.appendingPathComponent("Sileo"))
        let unsigned = TrustManager.verifyBundleExecutable(atBundlePath: bundleURL.path)
        XCTAssertFalse(unsigned.ok)
        XCTAssertTrue(unsigned.message.contains("не содержит корректной встроенной подписи"))

        let missing = TrustManager.verifyBundleExecutable(atBundlePath: dir.appendingPathComponent("Absent.app").path)
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.message.contains("CFBundleExecutable"))
    }

    // 23. TweakInjector: DYLD_INSERT_LIBRARIES, фильтр целей, имена, подпись Mach-O и реестр
    func testTweakInjectorHelpersAndSignatureParsing() throws {
        // Имя файла dylib: только безопасные символы и расширение .dylib
        XCTAssertEqual(TweakInjector.sanitizeFileName("com.demo/tweak 1"), "com.demo_tweak_1.dylib")
        XCTAssertEqual(TweakInjector.sanitizeFileName("libdemo.dylib"), "libdemo.dylib")
        XCTAssertEqual(TweakInjector.sanitizeFileName("..."), "tweak.dylib")

        // DYLD_INSERT_LIBRARIES: без дублей и пустых путей, обратный разбор
        let value = TweakInjector.environmentValue(paths: ["/var/jb/a.dylib", "", "/var/jb/b.dylib", "/var/jb/a.dylib"])
        XCTAssertEqual(value, "/var/jb/a.dylib:/var/jb/b.dylib")
        XCTAssertEqual(TweakInjector.parseEnvironmentValue(value), ["/var/jb/a.dylib", "/var/jb/b.dylib"])
        XCTAssertTrue(TweakInjector.parseEnvironmentValue(nil).isEmpty)

        let formatter = ISO8601DateFormatter()
        let date = formatter.date(from: "2027-01-01T00:00:00Z") ?? Date()
        func record(_ id: String, target: String?, enabled: Bool) -> TweakInjector.Record {
            return TweakInjector.Record(id: id, name: id, bundleIdentifier: "com.recplay.\(id)",
                                        targetProcess: target, targetExecutable: nil, isEnabled: enabled,
                                        installedPath: "/var/jb/usr/lib/RecPlayTweaks/\(id).dylib",
                                        cdhash: "00", fileSize: 1, addedAt: date)
        }
        let records = [
            record("global-on", target: nil, enabled: true),
            record("global-off", target: nil, enabled: false),
            record("sileo-on", target: "org.coolstar.SileoStore", enabled: true),
            record("other-on", target: "com.example.other", enabled: true),
        ]
        // Глобальная переменная launchd получает только включённые глобальные твики
        XCTAssertEqual(TweakInjector.paths(for: records, targetProcess: nil),
                       ["/var/jb/usr/lib/RecPlayTweaks/global-on.dylib"])
        // Запуск выбранного процесса: его твики + глобальные включённые
        XCTAssertEqual(TweakInjector.paths(for: records, targetProcess: "org.coolstar.SileoStore"),
                       ["/var/jb/usr/lib/RecPlayTweaks/global-on.dylib",
                        "/var/jb/usr/lib/RecPlayTweaks/sileo-on.dylib"])
        XCTAssertEqual(TweakInjector.paths(for: records, targetProcess: "ORG.COOLSTAR.SILEOSTORE").count, 2)

        // Реестр твиков: JSON roundtrip сохраняет цель, cdhash и включение
        let encoded = try TweakInjector.encodeRecords(records)
        let decoded = TweakInjector.decodeRecords(encoded)
        XCTAssertEqual(decoded.map { $0.id }, records.map { $0.id })
        XCTAssertEqual(decoded.first { $0.id == "sileo-on" }?.targetProcess, "org.coolstar.SileoStore")
        XCTAssertEqual(decoded.first { $0.id == "global-off" }?.isEnabled, false)
        XCTAssertTrue(TweakInjector.decodeRecords(Data("broken".utf8)).isEmpty)

        // CFBundleExecutable приложения по CFBundleIdentifier (для запуска выбранного процесса)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tweak-apps-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let appDir = dir.appendingPathComponent("Sileo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.coolstar.SileoStore",
                                    "CFBundleExecutable": "Sileo",
                                    "CFBundleDisplayName": "Sileo"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))
        XCTAssertEqual(TweakInjector.executableName(bundleIdentifier: "org.coolstar.SileoStore", searchRoots: [dir.path]), "Sileo")
        XCTAssertNil(TweakInjector.executableName(bundleIdentifier: "com.absent.app", searchRoots: [dir.path]))
        let apps = TweakInjector.installedApps(searchRoots: [dir.path])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps.first?.bundleIdentifier, "org.coolstar.SileoStore")
        XCTAssertEqual(apps.first?.executable, "Sileo")

        // Подпись Mach-O: LC_CODE_SIGNATURE → SuperBlob → CodeDirectory и cdhash
        func signedMachO(identifier: String) -> Data {
            let identifierBytes = Array(identifier.utf8) + [0]
            let cdLength = 44 + identifierBytes.count
            let sigLength = 20 + cdLength // SuperBlob (12) + запись индекса (8) + CodeDirectory
            var bytes = [UInt8](repeating: 0, count: 48 + sigLength)
            // Заголовок Mach-O 64 (arm64e): magic, cputype, ncmds=1, sizeofcmds=16
            bytes[0] = 0xcf; bytes[1] = 0xfa; bytes[2] = 0xed; bytes[3] = 0xfe
            bytes[4] = 0x0c; bytes[5] = 0x00; bytes[6] = 0x00; bytes[7] = 0x01
            bytes[16] = 1; bytes[20] = 16
            // LC_CODE_SIGNATURE: cmd=0x1d, cmdsize=16, dataoff=48, datasize=sigLength
            bytes[32] = 0x1d; bytes[36] = 16
            let datasize = UInt32(sigLength)
            bytes[40] = 48
            bytes[44] = UInt8(datasize & 0xff); bytes[45] = UInt8((datasize >> 8) & 0xff)
            bytes[46] = UInt8((datasize >> 16) & 0xff); bytes[47] = UInt8((datasize >> 24) & 0xff)
            // SuperBlob: CSMAGIC_EMBEDDED_SIGNATURE (big-endian), length, count=1
            let sigStart = 48
            let blobLength = UInt32(12 + 8 + cdLength)
            bytes[sigStart] = 0xfa; bytes[sigStart + 1] = 0xde
            bytes[sigStart + 2] = 0x0c; bytes[sigStart + 3] = 0xc0
            bytes[sigStart + 4] = UInt8((blobLength >> 24) & 0xff)
            bytes[sigStart + 5] = UInt8((blobLength >> 16) & 0xff)
            bytes[sigStart + 6] = UInt8((blobLength >> 8) & 0xff)
            bytes[sigStart + 7] = UInt8(blobLength & 0xff)
            bytes[sigStart + 11] = 1
            // Индекс: slot type 0, offset 20 (от начала SuperBlob)
            bytes[sigStart + 19] = 20
            // CodeDirectory: magic FADE0C02, length, identOffset=44, hashSize=32, hashType=2 (SHA-256)
            let cdStart = sigStart + 20
            let cdLen = UInt32(cdLength)
            bytes[cdStart] = 0xfa; bytes[cdStart + 1] = 0xde
            bytes[cdStart + 2] = 0x0c; bytes[cdStart + 3] = 0x02
            bytes[cdStart + 4] = UInt8((cdLen >> 24) & 0xff)
            bytes[cdStart + 5] = UInt8((cdLen >> 16) & 0xff)
            bytes[cdStart + 6] = UInt8((cdLen >> 8) & 0xff)
            bytes[cdStart + 7] = UInt8(cdLen & 0xff)
            bytes[cdStart + 23] = 44
            bytes[cdStart + 36] = 32
            bytes[cdStart + 37] = 2
            for (index, byte) in identifierBytes.enumerated() {
                bytes[cdStart + 44 + index] = byte
            }
            return Data(bytes)
        }
        let tweakDir = dir.appendingPathComponent("Tweak.dylib")
        let unsignedData = Data([0xcf, 0xfa, 0xed, 0xfe]) + Data(repeating: 0, count: 60)
        try unsignedData.write(to: tweakDir)
        let unsignedInspection = TweakInjector.inspectDylib(at: tweakDir.path)
        XCTAssertNil(unsignedInspection.info)
        XCTAssertNotNil(unsignedInspection.error)

        try signedMachO(identifier: "com.recplay.demo").write(to: tweakDir)
        let inspection = TweakInjector.inspectDylib(at: tweakDir.path)
        let info = try XCTUnwrap(inspection.info, inspection.error ?? "cdhash не вычислен")
        XCTAssertEqual(info.identifier, "com.recplay.demo")
        XCTAssertEqual(info.hashType, 2)
        XCTAssertEqual(info.cdhash20.count, 20)
        XCTAssertEqual(info.cdhash32.count, 32)
        XCTAssertTrue(info.cdhash32.starts(with: info.cdhash20))
        XCTAssertTrue(TweakInjector.inspectDylib(at: dir.appendingPathComponent("missing.dylib").path).error?.contains("не найден") ?? false)
    }
}
