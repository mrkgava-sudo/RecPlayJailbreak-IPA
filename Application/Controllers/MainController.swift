import UIKit
import ObjectiveC
import Darwin
import UniformTypeIdentifiers

// MARK: - Main View Controller
// Простой экран в духе Dopamine: карточка устройства, крупные стеклянные кнопки
// (нативный Liquid Glass: UIGlassEffect и UIButton.Configuration.glass/prominentGlass),
// карточка лога и блок авторов.

final class MainController: UIViewController {
    private let jailbreakManager: JailbreakManager

    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let statusView = JailbreakStatusView()
    private let deviceInfoCard = DeviceInfoCard()
    private let warningCard = GlassCardView()
    private let logCard = GlassCardView()
    private let creditsCard = GlassCardView()

    private lazy var startButton: UIButton = makeGlassButton(
        title: "Start Terminus",
        subtitle: "Kernel R/W · krw_init",
        symbol: "bolt.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(startTapped(_:))
    )
    private lazy var stopButton: UIButton = makeGlassButton(
        title: "Stop",
        subtitle: "восстановить ядро (krw_deinit)",
        symbol: "stop.fill",
        tint: .systemRed,
        prominent: true,
        action: #selector(stopTapped(_:))
    )
    private lazy var sileoButton: UIButton = makeGlassButton(
        title: "Установить Sileo",
        symbol: "arrow.down.circle.fill",
        tint: .systemTeal,
        action: #selector(sileoInstallerTapped(_:))
    )
    private lazy var packagesButton: UIButton = makeGlassButton(
        title: "Менеджер пакетов",
        symbol: "shippingbox.fill",
        tint: .systemOrange,
        action: #selector(packageManagerTapped(_:))
    )
    private lazy var tweaksButton: UIButton = makeGlassButton(
        title: "Твики",
        symbol: "puzzlepiece.extension.fill",
        tint: .systemPink,
        action: #selector(tweakManagerTapped(_:))
    )
    private lazy var openSileoButton: UIButton = makeGlassButton(
        title: "Открыть Sileo",
        symbol: "play.circle.fill",
        tint: .systemPurple,
        action: #selector(openSileoTapped(_:))
    )
    private lazy var verifyButton: UIButton = makeGlassButton(
        title: "Проверить ядро",
        symbol: "checkmark.seal",
        tint: .systemBlue,
        action: #selector(verifyTapped(_:))
    )
    private lazy var bootstrapButton: UIButton = makeGlassButton(
        title: "Проверить /var/jb",
        symbol: "shippingbox",
        tint: .systemIndigo,
        action: #selector(bootstrapTapped(_:))
    )
    private lazy var shareLogsButton: UIButton = makeGlassButton(
        title: "Поделиться",
        symbol: "square.and.arrow.up",
        tint: .secondaryLabel,
        action: #selector(shareLogsTapped(_:))
    )
    private lazy var clearLogsButton: UIButton = makeGlassButton(
        title: "Очистить",
        symbol: "trash",
        tint: .secondaryLabel,
        action: #selector(clearLogsTapped(_:))
    )

    private let warningLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "ВАЖНО:\n" +
            "• Поддерживается только iOS 27.0–27.2.1 (уязвимость исправлена в iOS 27.3 beta 1, 24C5037i).\n" +
            "• Первый холодный запуск требует Wi‑Fi: Terminus скачивает точный kernelcache и строит модели ANE. Обычное время — от десятков секунд до нескольких минут (не сворачивайте экран и не закрывайте приложение).\n" +
            "• ОБЯЗАТЕЛЬНО нажимайте Stop перед выходом из приложения: закрытие сокета carrier до krw_deinit() может вызвать панику ядра.\n" +
            "• Это kernel read/write (как Terminus upstream), а не полный rootless-джейлбрейк с /var/jb и твиками."
        return label
    }()

    private let logTextView: UITextView = {
        let tv = UITextView()
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.isEditable = false
        tv.isSelectable = true
        tv.alwaysBounceVertical = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private let creditsTextView: UITextView = {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.linkTextAttributes = [.foregroundColor: UIColor.systemBlue]
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private var statusTimer: Timer?

    init(jailbreakManager: JailbreakManager) {
        self.jailbreakManager = jailbreakManager
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.jailbreakManager = JailbreakManager()
        super.init(coder: coder)
    }

    deinit {
        statusTimer?.invalidate()
        DiagnosticsManager.shared.onLog = nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "RecPlay Jailbreak"
        navigationItem.largeTitleDisplayMode = .always
        navigationController?.navigationBar.prefersLargeTitles = true
        view.backgroundColor = .systemBackground

        addBackgroundGlow()
        setupLayout()

        creditsTextView.attributedText = makeCreditsText()
        logTextView.text = DiagnosticsManager.shared.getLogs().joined(separator: "\n")
        DiagnosticsManager.shared.onLog = { [weak self] entry in
            DispatchQueue.main.async {
                self?.appendLogLine(entry)
            }
        }

        refreshPassiveStatus()
        logSileoEnvironment()
        DiagnosticsManager.shared.log("[Boot] Твики: \(TweakInjector.bootSummary()).")
        updateButtons(busy: jailbreakManager.isBusy)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshPassiveStatus()
        startStatusTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        statusTimer?.invalidate()
        statusTimer = nil
    }

    // MARK: - Styling

    private func addBackgroundGlow() {
        let glowGreen = UIView()
        glowGreen.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.16)
        glowGreen.layer.cornerRadius = 150
        glowGreen.isUserInteractionEnabled = false
        glowGreen.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowGreen)

        let glowIndigo = UIView()
        glowIndigo.backgroundColor = UIColor.systemIndigo.withAlphaComponent(0.14)
        glowIndigo.layer.cornerRadius = 170
        glowIndigo.isUserInteractionEnabled = false
        glowIndigo.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowIndigo)

        NSLayoutConstraint.activate([
            glowGreen.widthAnchor.constraint(equalToConstant: 300),
            glowGreen.heightAnchor.constraint(equalToConstant: 300),
            glowGreen.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: -110),
            glowGreen.topAnchor.constraint(equalTo: view.topAnchor, constant: -120),

            glowIndigo.widthAnchor.constraint(equalToConstant: 340),
            glowIndigo.heightAnchor.constraint(equalToConstant: 340),
            glowIndigo.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: 130),
            glowIndigo.topAnchor.constraint(equalTo: view.topAnchor, constant: 260),
        ])
    }

    private func makeGlassButton(title: String, subtitle: String? = nil, symbol: String,
                                 tint: UIColor, prominent: Bool = false,
                                 action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.subtitle = subtitle
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: prominent ? 17 : 15, weight: .semibold)
            return outgoing
        }
        if subtitle != nil {
            config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 11, weight: .medium)
                return outgoing
            }
        }

        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: prominent ? 58 : 50).isActive = true
        return button
    }

    private func makeCreditsText() -> NSAttributedString {
        let result = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3

        let nameStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph,
        ]
        let roleStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: UIColor.secondaryLabel,
            .paragraphStyle: paragraph,
        ]
        let channelLinkStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.systemBlue,
            .link: URL(string: "https://t.me/recplaylive_official") as Any,
            .paragraphStyle: paragraph,
        ]
        let authorLinkStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.systemBlue,
            .link: URL(string: "https://t.me/recplay_official") as Any,
            .paragraphStyle: paragraph,
        ]

        result.append(NSAttributedString(string: "RecPlay Studio (Pavel Hursky)", attributes: nameStyle))
        result.append(NSAttributedString(string: " — главный разработчик\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "RustA12+", attributes: nameStyle))
        result.append(NSAttributedString(string: " — создатель Terminus\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "Signet", attributes: nameStyle))
        result.append(NSAttributedString(string: " — компилятор джейлбрейка\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "Telegram-канал: ", attributes: roleStyle))
        result.append(NSAttributedString(string: "t.me/recplaylive_official", attributes: channelLinkStyle))
        result.append(NSAttributedString(string: "\nСоздатель: ", attributes: roleStyle))
        result.append(NSAttributedString(string: "@recplay_official", attributes: authorLinkStyle))
        return result
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let diagnosticsRow = UIStackView(arrangedSubviews: [verifyButton, bootstrapButton])
        diagnosticsRow.axis = .horizontal
        diagnosticsRow.spacing = 10
        diagnosticsRow.distribution = .fillEqually

        let logsRow = UIStackView(arrangedSubviews: [shareLogsButton, clearLogsButton])
        logsRow.axis = .horizontal
        logsRow.spacing = 10
        logsRow.distribution = .fillEqually

        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        warningCard.contentView.addSubview(warningLabel)
        NSLayoutConstraint.activate([
            warningLabel.topAnchor.constraint(equalTo: warningCard.contentView.topAnchor, constant: 16),
            warningLabel.leadingAnchor.constraint(equalTo: warningCard.contentView.leadingAnchor, constant: 18),
            warningLabel.trailingAnchor.constraint(equalTo: warningCard.contentView.trailingAnchor, constant: -18),
            warningLabel.bottomAnchor.constraint(equalTo: warningCard.contentView.bottomAnchor, constant: -16),
        ])

        logCard.contentView.addSubview(logTextView)
        NSLayoutConstraint.activate([
            logTextView.topAnchor.constraint(equalTo: logCard.contentView.topAnchor, constant: 12),
            logTextView.leadingAnchor.constraint(equalTo: logCard.contentView.leadingAnchor, constant: 14),
            logTextView.trailingAnchor.constraint(equalTo: logCard.contentView.trailingAnchor, constant: -14),
            logTextView.bottomAnchor.constraint(equalTo: logCard.contentView.bottomAnchor, constant: -12),
            logTextView.heightAnchor.constraint(equalToConstant: 220),
        ])

        let creditsTitle = UILabel()
        creditsTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        creditsTitle.textColor = .secondaryLabel
        creditsTitle.text = "АВТОРЫ"

        let creditsStack = UIStackView(arrangedSubviews: [creditsTitle, creditsTextView])
        creditsStack.axis = .vertical
        creditsStack.spacing = 6
        creditsStack.translatesAutoresizingMaskIntoConstraints = false
        creditsCard.contentView.addSubview(creditsStack)
        NSLayoutConstraint.activate([
            creditsStack.topAnchor.constraint(equalTo: creditsCard.contentView.topAnchor, constant: 14),
            creditsStack.leadingAnchor.constraint(equalTo: creditsCard.contentView.leadingAnchor, constant: 18),
            creditsStack.trailingAnchor.constraint(equalTo: creditsCard.contentView.trailingAnchor, constant: -18),
            creditsStack.bottomAnchor.constraint(equalTo: creditsCard.contentView.bottomAnchor, constant: -14),
        ])

        stackView.addArrangedSubview(deviceInfoCard)
        stackView.addArrangedSubview(statusView)
        stackView.addArrangedSubview(startButton)
        stackView.addArrangedSubview(stopButton)
        stackView.addArrangedSubview(sileoButton)
        stackView.addArrangedSubview(openSileoButton)
        stackView.addArrangedSubview(packagesButton)
        stackView.addArrangedSubview(tweaksButton)
        stackView.addArrangedSubview(diagnosticsRow)
        stackView.addArrangedSubview(logsRow)
        stackView.addArrangedSubview(warningCard)
        stackView.addArrangedSubview(logCard)
        stackView.addArrangedSubview(creditsCard)
    }

    // MARK: - Status

    private func startStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refreshPassiveStatus()
        }
    }

    /// Только пассивное чтение krw_is_ready() — никогда не вызывает krw_init.
    func refreshPassiveStatus() {
        let profile = jailbreakManager.backend.getDeviceProfile()
        deviceInfoCard.configure(profile: profile)

        guard !jailbreakManager.isBusy, !KernelActivityGate.shared.isActive else { return }
        let ready = jailbreakManager.backend.isKernelReady
        statusView.configure(
            isJailbroken: ready,
            iOSVersion: profile.iOSVersion,
            buildNumber: profile.buildNumber,
            compatibilityText: profile.compatibility.localizedTitle
        )
    }

    /// Состояние Sileo при каждом запуске приложения (в том числе после ребута):
    /// файлы в /var/jb сохраняются на диске, а регистрация в LaunchServices и
    /// сессия Terminus после перезагрузки требуют восстановления.
    private func logSileoEnvironment() {
        let fm = FileManager.default
        let jbApp = "/var/jb/Applications/Sileo.app/Info.plist"
        let jbDpkg = "/var/jb/usr/bin/dpkg"
        let fallbackApp = SileoInstaller.fallbackInstallRoot
            .appendingPathComponent("Applications/Sileo.app/Info.plist").path
        DiagnosticsManager.shared.log(
            "[Boot] Sileo.app в /var/jb: \(fm.fileExists(atPath: jbApp) ? "да" : "нет"), " +
            "dpkg в /var/jb: \(fm.fileExists(atPath: jbDpkg) ? "да" : "нет"), " +
            "Sileo.app в Documents/jbroot: \(fm.fileExists(atPath: fallbackApp) ? "да" : "нет")."
        )
    }

    /// После ребута kernel R/W не активен, а регистрация приложений из /var/jb
    /// в LaunchServices может не сохраниться. При старте Terminus повторно
    /// регистрируем Sileo.app, добавляем его cdhash в trust cache и предлагаем
    /// респринг, чтобы иконка вернулась. Работа с ядром — на фоновой очереди.
    private func restoreSileoRegistrationAfterBoot(completion: @escaping (String, Bool) -> Void) {
        let fm = FileManager.default
        let bundlePath = "/var/jb/Applications/Sileo.app"
        guard fm.fileExists(atPath: bundlePath + "/Info.plist") else {
            let fallbackPath = SileoInstaller.fallbackInstallRoot
                .appendingPathComponent("Applications/Sileo.app/Info.plist").path
            if fm.fileExists(atPath: fallbackPath) {
                let text = "Sileo сейчас в Documents/jbroot. При активном Terminus нажмите «Установить Sileo», чтобы разложить его в /var/jb."
                DiagnosticsManager.shared.log("[Boot] " + text)
                completion(text, false)
                return
            }
            completion("", false)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            if let error = RespringHelper.registerApp(atBundlePath: bundlePath) {
                let text = "Sileo.app есть в /var/jb, но регистрация в LaunchServices не удалась: \(error)"
                DiagnosticsManager.shared.log("[Boot] " + text)
                DispatchQueue.main.async { completion(text, false) }
                return
            }
            let trust = SileoLauncher.registerTrustCache(atBundlePath: bundlePath)
            DiagnosticsManager.shared.log("[Boot] Sileo.app зарегистрирован в LaunchServices; \(trust.message).")
            let text = trust.ok
                ? "Sileo.app в /var/jb зарегистрирован в LaunchServices, \(trust.message). Нажмите «Респринг SpringBoard», чтобы иконка появилась, затем «Открыть Sileo»."
                : "Sileo.app в /var/jb зарегистрирован в LaunchServices, но \(trust.message). Запуск может не сработать."
            DispatchQueue.main.async { completion(text, true) }
        }
    }

    private func updateButtons(busy: Bool) {
        startButton.isEnabled = !busy
        verifyButton.isEnabled = !busy
        bootstrapButton.isEnabled = !busy
        // Stop всегда активен: krw_deinit может потребоваться сразу после сбоя/сворачивания.
        stopButton.isEnabled = true
    }

    private func appendLogLine(_ line: String) {
        if logTextView.text.isEmpty {
            logTextView.text = line
        } else {
            logTextView.text.append("\n\(line)")
        }
        let bottom = NSRange(location: max(0, logTextView.text.count - 1), length: 1)
        logTextView.scrollRangeToVisible(bottom)
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - Actions

    @objc private func startTapped(_ sender: UIButton) {
        guard !jailbreakManager.isBusy else { return }
        statusView.configureLoading()
        updateButtons(busy: true)

        jailbreakManager.startKernelAccess { [weak self] success in
            guard let self = self else { return }
            self.updateButtons(busy: false)
            self.refreshPassiveStatus()
            if success {
                let base = self.jailbreakManager.backend.kernelBaseValue
                let slide = self.jailbreakManager.backend.kernelSlideValue
                self.restoreSileoRegistrationAfterBoot { sileoMessage, canRespring in
                    var message = String(format: "Mach-O заголовок ядра прочитан через примитив.\nbase = 0x%llx\nslide = 0x%llx", base, slide)
                    if !sileoMessage.isEmpty {
                        message += "\n\n" + sileoMessage
                    }
                    let tweaksSummary = TweakInjector.bootSummary()
                    if tweaksSummary != "твики не установлены" {
                        message += "\n\nТвики: \(tweaksSummary). Запущено восстановление trust cache и DYLD_INSERT_LIBRARIES — итог в логе."
                        TweakInjector.reapplyEnabled()
                    }
                    let alert = UIAlertController(title: "Terminus Kernel R/W активен",
                                                  message: message,
                                                  preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    if canRespring {
                        alert.addAction(UIAlertAction(title: "Респринг SpringBoard", style: .default) { _ in
                            if let error = RespringHelper.respring() {
                                DiagnosticsManager.shared.log("[Boot] Респринг не выполнен: \(error)")
                            } else {
                                DiagnosticsManager.shared.log("[Boot] Запрос респринга SpringBoard отправлен.")
                            }
                        })
                    }
                    self.present(alert, animated: true)
                }
            } else {
                let reason = self.jailbreakManager.lastErrorMessage ?? "Неизвестная ошибка инициализации."
                self.showAlert(title: "Terminus не запустился", message: reason)
            }
        }
    }

    @objc private func stopTapped(_ sender: UIButton) {
        jailbreakManager.stopKernelAccess { [weak self] success in
            guard let self = self else { return }
            self.updateButtons(busy: self.jailbreakManager.isBusy)
            self.refreshPassiveStatus()
            if !success {
                let reason = self.jailbreakManager.lastErrorMessage ?? "Ошибка krw_deinit."
                self.showAlert(title: "Очистка ядра не завершена", message: reason)
            }
        }
    }

    @objc private func sileoInstallerTapped(_ sender: UIButton) {
        let controller = SileoInstallerViewController(jailbreakManager: jailbreakManager)
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
    }

    @objc private func packageManagerTapped(_ sender: UIButton) {
        let controller = PackageManagerViewController()
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
    }

    @objc private func tweakManagerTapped(_ sender: UIButton) {
        let controller = TweakManagerViewController()
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
    }

    @objc private func openSileoTapped(_ sender: UIButton) {
        SileoLauncher.openSileo { [weak self] ok, message in
            DiagnosticsManager.shared.log("[Sileo] \(message)")
            self?.showAlert(title: ok ? "Sileo" : "Не удалось открыть Sileo", message: message)
        }
    }

    @objc private func verifyTapped(_ sender: UIButton) {
        jailbreakManager.readKernelHeaderProof { [weak self] ok, summary in
            guard let self = self else { return }
            DiagnosticsManager.shared.log("[Verify] \(summary.replacingOccurrences(of: "\n", with: " | "))")
            self.showAlert(
                title: ok ? "Чтение ядра подтверждено" : "Чтение ядра не выполнено",
                message: summary
            )
        }
    }

    @objc private func bootstrapTapped(_ sender: UIButton) {
        guard !jailbreakManager.isBusy else { return }
        jailbreakManager.installBootstrap { [weak self] installed in
            guard let self = self else { return }
            if installed {
                let detail = self.jailbreakManager.lastBootstrapMessage ?? "Окружение /var/jb доступно."
                self.showAlert(title: "Bootstrap", message: detail)
            } else {
                let reason = self.jailbreakManager.lastBootstrapMessage ??
                    "Bootstrap не установлен. Terminus даёт kernel R/W без rootless-окружения."
                self.showAlert(title: "Bootstrap", message: reason)
            }
        }
    }

    @objc private func shareLogsTapped(_ sender: UIButton) {
        _ = DiagnosticsManager.shared.writeLogsToDocuments()
        let logs = DiagnosticsManager.shared.formattedLogs()
        let items: [Any] = [logs.isEmpty ? "Лог пуст" : logs]
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // Обязательно для iPad (iPad16,1 — одна из целевых моделей Terminus).
        activity.popoverPresentationController?.sourceView = sender
        activity.popoverPresentationController?.sourceRect = sender.bounds
        present(activity, animated: true)
    }

    @objc private func clearLogsTapped(_ sender: UIButton) {
        DiagnosticsManager.shared.clearLogs()
        logTextView.text = ""
    }
}



// MARK: - Sileo Installer View Controller
// Стеклянный экран установщика Sileo в духе Dopamine: шаги с честными статусами.

final class SileoInstallerViewController: UIViewController {
    private enum StepState {
        case idle
        case running
        case done
        case failed
    }

    private let jailbreakManager: JailbreakManager
    private let installer = SileoInstaller()

    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let infoCard = GlassCardView()
    private let stepsCard = GlassCardView()

    private var statusLabels: [Int: UILabel] = [:]
    private var iconViews: [Int: UIImageView] = [:]
    private var isInstalling = false

    private let resultLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = "Установка в /var/jb: Procursus bootstrap + Sileo 2.5.1 (org.coolstar.sileo)."
        return label
    }()

    private lazy var installButton: UIButton = makeInstallerButton(
        title: "Установить Sileo",
        symbol: "arrow.down.circle.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(installTapped)
    )

    init(jailbreakManager: JailbreakManager) {
        self.jailbreakManager = jailbreakManager
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.jailbreakManager = JailbreakManager()
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Установщик Sileo"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(closeTapped))

        setupLayout()
        refreshKernelStep()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !isInstalling {
            refreshKernelStep()
        }
    }

    private func makeInstallerButton(title: String, symbol: String, tint: UIColor,
                                     prominent: Bool, action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
            return outgoing
        }
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        return button
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let infoTitle = UILabel()
        infoTitle.font = .systemFont(ofSize: 20, weight: .bold)
        infoTitle.textColor = .label
        infoTitle.text = "Sileo \(SileoInstaller.packageVersion)"

        let infoSubtitle = UILabel()
        infoSubtitle.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        infoSubtitle.textColor = .secondaryLabel
        infoSubtitle.numberOfLines = 0
        infoSubtitle.text = "\(SileoInstaller.packageIdentifier) · iphoneos-arm64\nProcursus bootstrap с apt.procurs.us + официальный .deb с GitHub, установка в \(SileoInstaller.installRoot) или в Documents/jbroot"

        let infoNote = UILabel()
        infoNote.font = .systemFont(ofSize: 12, weight: .regular)
        infoNote.textColor = .secondaryLabel
        infoNote.numberOfLines = 0
        infoNote.text = "Установщик скачивает rootless Procursus bootstrap (dpkg, apt, coreutils; проверка SHA-256 и свободного места) и официальный .deb Sileo 2.5.1, распаковывает и раскладывает их в /var/jb. Если sandbox не даёт писать в /var, файлы сохраняются в Documents/jbroot (папка приложения видна в Files). После установки cdhash Sileo добавляется в AMFI trust cache ядра и Sileo.app регистрируется в LaunchServices — затем можно нажать «Открыть Sileo»."

        let infoStack = UIStackView(arrangedSubviews: [infoTitle, infoSubtitle, infoNote])
        infoStack.axis = .vertical
        infoStack.spacing = 6
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoCard.contentView.addSubview(infoStack)
        NSLayoutConstraint.activate([
            infoStack.topAnchor.constraint(equalTo: infoCard.contentView.topAnchor, constant: 16),
            infoStack.leadingAnchor.constraint(equalTo: infoCard.contentView.leadingAnchor, constant: 18),
            infoStack.trailingAnchor.constraint(equalTo: infoCard.contentView.trailingAnchor, constant: -18),
            infoStack.bottomAnchor.constraint(equalTo: infoCard.contentView.bottomAnchor, constant: -16),
        ])

        let rows = SileoInstallStage.allCases.map { makeStepRow($0) }
        let stepsStack = UIStackView(arrangedSubviews: rows)
        stepsStack.axis = .vertical
        stepsStack.spacing = 14
        stepsStack.translatesAutoresizingMaskIntoConstraints = false
        stepsCard.contentView.addSubview(stepsStack)
        NSLayoutConstraint.activate([
            stepsStack.topAnchor.constraint(equalTo: stepsCard.contentView.topAnchor, constant: 16),
            stepsStack.leadingAnchor.constraint(equalTo: stepsCard.contentView.leadingAnchor, constant: 18),
            stepsStack.trailingAnchor.constraint(equalTo: stepsCard.contentView.trailingAnchor, constant: -18),
            stepsStack.bottomAnchor.constraint(equalTo: stepsCard.contentView.bottomAnchor, constant: -16),
        ])

        stackView.addArrangedSubview(infoCard)
        stackView.addArrangedSubview(stepsCard)
        stackView.addArrangedSubview(installButton)
        stackView.addArrangedSubview(resultLabel)
    }

    private func makeStepRow(_ stage: SileoInstallStage) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: "circle"))
        icon.tintColor = .tertiaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true

        let title = UILabel()
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .label
        title.numberOfLines = 0
        title.text = stage.title

        let status = UILabel()
        status.font = .systemFont(ofSize: 12, weight: .regular)
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.text = "ожидание"

        let texts = UIStackView(arrangedSubviews: [title, status])
        texts.axis = .vertical
        texts.spacing = 2

        let row = UIStackView(arrangedSubviews: [icon, texts])
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .top

        statusLabels[stage.rawValue] = status
        iconViews[stage.rawValue] = icon
        return row
    }

    private func setStep(_ stage: SileoInstallStage, state: StepState, detail: String? = nil) {
        guard let status = statusLabels[stage.rawValue], let icon = iconViews[stage.rawValue] else { return }
        switch state {
        case .idle:
            icon.image = UIImage(systemName: "circle")
            icon.tintColor = .tertiaryLabel
            status.textColor = .secondaryLabel
            status.text = detail ?? "ожидание"
        case .running:
            icon.image = UIImage(systemName: "circle.dotted")
            icon.tintColor = .systemBlue
            status.textColor = .systemBlue
            status.text = detail ?? "выполняется…"
        case .done:
            icon.image = UIImage(systemName: "checkmark.circle.fill")
            icon.tintColor = .systemGreen
            status.textColor = .secondaryLabel
            status.text = detail ?? "готово"
        case .failed:
            icon.image = UIImage(systemName: "xmark.octagon.fill")
            icon.tintColor = .systemRed
            status.textColor = .systemRed
            status.text = detail ?? "ошибка"
        }
    }

    private func refreshKernelStep() {
        if jailbreakManager.backend.isKernelReady {
            setStep(.kernel, state: .done, detail: "Kernel R/W активен")
        } else if jailbreakManager.isBusy {
            setStep(.kernel, state: .running, detail: "Terminus запускается…")
        } else {
            setStep(.kernel, state: .idle, detail: "не запущена — установщик предложит запустить Terminus для записи в /var/jb")
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func installTapped() {
        guard !isInstalling else { return }
        // Terminus намеренно НЕ запускаем до распаковки bootstrap: после krw_init
        // активный/остановленный эксплойт роняет ядро при массовой записи файлов
        // (паника на ~72% распаковки tar). Установщик сам поднимет Terminus после
        // распаковки, прямо перед записью в /var/jb.
        if jailbreakManager.isBusy {
            let alert = UIAlertController(
                title: "Terminus уже запускается",
                message: "Дождитесь завершения запуска Terminus и нажмите «Установить Sileo» ещё раз.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        beginInstall()
    }

    /// Запускает сессию Terminus из установщика (krw_init) и затем продолжает установку.
    private func startKernelForInstall() {
        guard !isInstalling else { return }
        isInstalling = true
        installButton.isEnabled = false
        for stage in SileoInstallStage.allCases {
            setStep(stage, state: .idle)
        }
        resultLabel.textColor = .secondaryLabel
        resultLabel.text = "Запуск Terminus (Kernel R/W)…"
        setStep(.kernel, state: .running, detail: "krw_init: ANE / KASLR / socket carrier… холодный старт до нескольких минут")
        DiagnosticsManager.shared.log("[Installer] Запуск Terminus из установщика Sileo (krw_init)…")
        jailbreakManager.startKernelAccess { [weak self] success in
            guard let self = self else { return }
            guard success else {
                let reason = self.jailbreakManager.lastErrorMessage ?? "Неизвестная ошибка krw_init."
                self.setStep(.kernel, state: .failed, detail: reason)
                DiagnosticsManager.shared.log("[Installer] Terminus не запустился: \(reason)")
                self.finish(success: false, note: "Terminus не запустился — установка в /var/jb невозможна. Причина: \(reason)")
                return
            }
            self.setStep(.kernel, state: .done, detail: "Kernel R/W активен")
            self.isInstalling = false
            self.beginInstall()
        }
    }

    private func beginInstall() {
        guard !isInstalling else { return }
        isInstalling = true
        installButton.isEnabled = false
        for stage in SileoInstallStage.allCases {
            setStep(stage, state: .idle)
        }
        resultLabel.textColor = .secondaryLabel
        resultLabel.text = "Установка Sileo \(SileoInstaller.packageVersion)…"

        // Скачивание и распаковка не требуют сессии ядра; Terminus запускается
        // автоматически после распаковки bootstrap, прямо перед записью в /var/jb
        // (до krw_init тяжёлая запись файлов не роняет ядро).
        if jailbreakManager.backend.isKernelReady {
            setStep(.kernel, state: .done, detail: "Kernel R/W активен")
            DiagnosticsManager.shared.log("[Installer] Terminus уже активен — распаковка пойдёт без него, после неё krw_init возьмёт KASLR из кэша.")
            startBootstrap()
            return
        }
        // Прогрев KASLR-кэша на свежем процессе: freed-page leak Terminus
        // (3.5 ГБ давления на память) выполняется один раз до тяжёлой
        // распаковки и сохраняет krw-slide-cache.plist. Повторный krw_init
        // после распаковки берёт готовый slide и leak не запускает.
        setStep(.kernel, state: .running, detail: "подготовка KASLR-кэша Terminus…")
        DiagnosticsManager.shared.log("[Installer] Прогрев KASLR-кэша Terminus (krw_init) до распаковки bootstrap.")
        warmUpKernelCache { [weak self] in
            guard let self = self else { return }
            if self.jailbreakManager.backend.isKernelReady {
                self.setStep(.kernel, state: .done, detail: "Kernel R/W активен")
            } else {
                self.setStep(.kernel, state: .idle, detail: "KASLR в кэше; Terminus запустится после распаковки bootstrap")
            }
            self.startBootstrap()
        }
    }

    /// Одноразовый krw_init до распаковки bootstrap: находит KASLR slide и
    /// сохраняет кэш Terminus. Успешная сессия остаётся активной до конца
    /// установки: цикл krw_deinit → krw_init перед записью Sileo ловил
    /// панику ядра в copy_validate_kernel_addr (zone bound checks).
    private func warmUpKernelCache(completion: @escaping () -> Void) {
        KernelActivityGate.shared.begin()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                KernelActivityGate.shared.end()
                DispatchQueue.main.async { completion() }
            }
            let startedAt = Date()
            let heartbeatQueue = DispatchQueue(label: "com.recplay.krw.warmup.heartbeat")
            let heartbeat = DispatchSource.makeTimerSource(queue: heartbeatQueue)
            heartbeat.schedule(deadline: .now() + 5, repeating: 5)
            heartbeat.setEventHandler {
                let elapsed = Int(Date().timeIntervalSince(startedAt))
                DiagnosticsManager.shared.log("[KRW] прогрев krw_init идёт \(elapsed) с, память \(SileoInstaller.memoryFootprintMB()) МБ")
            }
            heartbeat.resume()
            let status = RPJKrwInit { line in
                DiagnosticsManager.shared.log("[KRW] \(line)")
            }
            heartbeat.cancel()
            let ready = RPJKrwIsReady()
            DiagnosticsManager.shared.log("[Installer] Прогрев Terminus: krw_init статус \(status), готов=\(ready)")
            guard ready else { return }
            // Terminus не останавливаем: krw_deinit и повторный krw_init
            // перед записью Sileo приводили к панике zone bound checks в
            // copy_validate_kernel_addr. Сессия живёт до конца установки.
            DiagnosticsManager.shared.log("[Installer] Terminus оставлен активным до конца установки (без krw_deinit).")
        }
    }

    private func startBootstrap() {
        if installer.isBootstrapInstalled() {
            setStep(.bootstrap, state: .done, detail: "уже установлен: \(SileoInstaller.installRoot)/usr/bin/dpkg")
            DiagnosticsManager.shared.log("[Installer] Procursus bootstrap уже установлен в \(SileoInstaller.installRoot).")
            if jailbreakManager.backend.isKernelReady || RPJKrwIsReady() {
                setStep(.kernel, state: .done, detail: "Kernel R/W активен")
                DiagnosticsManager.shared.log("[Installer] Terminus остаётся активным на время загрузки и распаковки Sileo.")
            }
            startSileoDownload()
            return
        }
        setStep(.bootstrap, state: .running, detail: "проверка и загрузка Procursus bootstrap…")
        DiagnosticsManager.shared.log("[Installer] Загрузка Procursus bootstrap \(SileoInstaller.bootstrapVersion) с apt.procurs.us…")
        installer.downloadBootstrap(progress: { [weak self] value in
            self?.setStep(.bootstrap, state: .running, detail: String(format: "загрузка bootstrap: %.0f%%", value * 100))
        }, completion: { [weak self] archiveURL, error in
            guard let self = self else { return }
            guard let url = archiveURL else {
                self.setStep(.bootstrap, state: .failed, detail: error ?? "ошибка загрузки bootstrap")
                DiagnosticsManager.shared.log("[Installer] Procursus bootstrap не скачан: \(error ?? "?")")
                self.finish(success: false)
                return
            }
            self.setStep(.bootstrap, state: .running, detail: "распаковка bootstrap в \(SileoInstaller.installRoot)…")
            self.installer.installBootstrap(archiveURL: url, log: { line in
                DiagnosticsManager.shared.log("[Installer] \(line)")
            }, progress: { [weak self] value in
                self?.setStep(.bootstrap, state: .running, detail: String(format: "распаковка bootstrap: %.0f%%", value * 100))
            }, startKernelAfterExtraction: true, completion: { [weak self] outcome in
                guard let self = self else { return }
                if self.jailbreakManager.backend.isKernelReady {
                    self.setStep(.kernel, state: .done, detail: "Kernel R/W активен")
                }
                if outcome.success {
                    let destination = outcome.usedFallback
                        ? "Documents/jbroot (контейнер приложения)"
                        : SileoInstaller.installRoot
                    self.setStep(.bootstrap, state: .done, detail: "Procursus bootstrap в \(destination)")
                    DiagnosticsManager.shared.log("[Installer] Procursus bootstrap установлен в \(outcome.installRoot).")
                    if self.jailbreakManager.backend.isKernelReady || RPJKrwIsReady() {
                        DiagnosticsManager.shared.log("[Installer] Terminus остаётся активным на время загрузки и распаковки Sileo.")
                    }
                    self.startSileoDownload()
                } else {
                    let reason = outcome.message ?? "ошибка установки bootstrap"
                    self.setStep(.bootstrap, state: .failed, detail: reason)
                    DiagnosticsManager.shared.log("[Installer] Procursus bootstrap не установлен: \(reason)")
                    self.finish(success: false)
                }
            })
        })
    }

    /// Поднимает Terminus из кэша KASLR перед записью Sileo в /var/jb (trust
    /// cache и RPK-права требуют активной сессии).
    private func ensureKernelForSileoInstall(_ completion: @escaping () -> Void) {
        if jailbreakManager.backend.isKernelReady || RPJKrwIsReady() {
            setStep(.kernel, state: .done, detail: "Kernel R/W активен")
            completion()
            return
        }
        setStep(.kernel, state: .running, detail: "запуск Terminus из KASLR-кэша…")
        DiagnosticsManager.shared.log("[Installer] Запуск Terminus (krw_init) перед установкой Sileo в /var/jb…")
        DispatchQueue.global(qos: .userInitiated).async {
            KernelActivityGate.shared.begin()
            let status = RPJKrwInit { line in
                DiagnosticsManager.shared.log("[KRW] \(line)")
            }
            let ready = RPJKrwIsReady()
            KernelActivityGate.shared.end()
            DiagnosticsManager.shared.log("[Installer] Terminus перед установкой Sileo: krw_init статус \(status), готов=\(ready)")
            DispatchQueue.main.async {
                if ready {
                    self.setStep(.kernel, state: .done, detail: "Kernel R/W активен")
                } else {
                    self.setStep(.kernel, state: .failed, detail: "Terminus не запустился (статус \(status))")
                }
                completion()
            }
        }
    }

    private func startSileoDownload() {
        setStep(.download, state: .running, detail: "0%")
        DiagnosticsManager.shared.log("[Installer] Загрузка \(SileoInstaller.packageIdentifier) \(SileoInstaller.packageVersion) с GitHub…")

        installer.downloadPackage(progress: { [weak self] value in
            self?.setStep(.download, state: .running, detail: String(format: "%.0f%%", value * 100))
        }, completion: { [weak self] url, error in
            guard let self = self else { return }
            guard let debURL = url else {
                self.setStep(.download, state: .failed, detail: error ?? "ошибка загрузки")
                DiagnosticsManager.shared.log("[Installer] Загрузка не удалась: \(error ?? "?")")
                self.finish(success: false)
                return
            }
            let size = (try? debURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            self.setStep(.download, state: .done, detail: "файл сохранён")
            DiagnosticsManager.shared.log("[Installer] Sileo .deb скачан: \(debURL.lastPathComponent), \(size) байт")
            self.startUnpack(debURL)
        })
    }

    private func startUnpack(_ debURL: URL) {
        setStep(.unpack, state: .running, detail: "разбор ar и tar…")
        DiagnosticsManager.shared.log("[Installer] Разбор .deb (ar → tar → staging)…")
        installer.unpackPackage(at: debURL, log: { line in
            DiagnosticsManager.shared.log("[Installer] \(line)")
        }, completion: { [weak self] staging, error in
            guard let self = self else { return }
            guard let stagingDir = staging else {
                self.setStep(.unpack, state: .failed, detail: error ?? "ошибка распаковки")
                DiagnosticsManager.shared.log("[Installer] Распаковка не удалась: \(error ?? "?")")
                self.finish(success: false)
                return
            }
            self.setStep(.unpack, state: .done, detail: "data.tar распакован (xz/gzip/tar)")
            DiagnosticsManager.shared.log("[Installer] Sileo .deb распакован в staging: \(stagingDir.path)")
            self.ensureKernelForSileoInstall { [weak self] in
                self?.startInstall(stagingDir)
            }
        })
    }

    private func startInstall(_ stagingDir: URL) {
        setStep(.install, state: .running, detail: "копирование в \(SileoInstaller.installRoot)…")
        DiagnosticsManager.shared.log("[Installer] Запись Sileo в \(SileoInstaller.installRoot)…")
        installer.installToJB(stagingDir: stagingDir, log: { line in
            DiagnosticsManager.shared.log("[Installer] \(line)")
        }, completion: { [weak self] outcome in
            guard let self = self else { return }
            if outcome.success {
                let destination = outcome.usedFallback
                    ? "Documents/jbroot (контейнер приложения)"
                    : SileoInstaller.installRoot
                self.setStep(.install, state: .done, detail: "Sileo.app в \(destination)")
                DiagnosticsManager.shared.log("[Installer] Sileo \(SileoInstaller.packageVersion) распакован в \(outcome.installRoot).")
                if outcome.usedFallback {
                    let reason = outcome.message ?? "каталог /var/jb недоступен из sandbox"
                    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanReason = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
                    self.setStep(.respring, state: .done, detail: "не требуется: Sileo в контейнере приложения")
                    self.finish(success: true, note: "Sileo распакован в Documents/jbroot. Причина: \(cleanReason). Для установки в /var/jb нажмите «Установить Sileo» ещё раз при активной сессии Terminus; после установки в /var/jb установщик сам добавит cdhash Sileo в trust cache.")
                } else {
                    let bundlePath = "\(SileoInstaller.installRoot)/Applications/Sileo.app"
                    var warning: String?
                    let signature = SileoLauncher.verifySignature(atBundlePath: bundlePath)
                    DiagnosticsManager.shared.log("[Installer] Подпись Mach-O Sileo.app: \(signature.message)")
                    if !signature.ok {
                        warning = "Sileo установлен в /var/jb, но подпись Mach-O не подтверждена: \(signature.message)"
                    }
                    // Trust cache ищется и правится через kernel R/W: чтение таблицы
                    // символов ядра идёт медленно, поэтому только на фоновой очереди.
                    self.setStep(.install, state: .running, detail: "cdhash Sileo в trust cache ядра…")
                    DispatchQueue.global(qos: .userInitiated).async {
                        let trust = SileoLauncher.registerTrustCache(atBundlePath: bundlePath)
                        DispatchQueue.main.async {
                            DiagnosticsManager.shared.log("[Installer] Trust cache Sileo: \(trust.message)")
                            var finalWarning = warning
                            if !trust.ok {
                                let trustWarning = "Sileo установлен в /var/jb, но \(trust.message)"
                                finalWarning = finalWarning.map { "\($0); \(trustWarning)" } ?? trustWarning
                            }
                            self.setStep(.install, state: .done, detail: "Sileo.app в /var/jb")
                            if let registerError = RespringHelper.registerApp(atBundlePath: bundlePath) {
                                DiagnosticsManager.shared.log("[Installer] uicache: \(registerError)")
                                let regWarning = "Sileo установлен в /var/jb, но регистрация в LaunchServices не удалась: \(registerError)"
                                finalWarning = finalWarning.map { "\($0); \(regWarning)" } ?? regWarning
                            } else {
                                DiagnosticsManager.shared.log("[Installer] uicache: Sileo.app зарегистрирован в LaunchServices.")
                            }
                            self.startRespring(warning: finalWarning)
                        }
                    }
                }
            } else {
                let reason = outcome.message ?? "ошибка установки"
                self.setStep(.install, state: .failed, detail: reason)
                DiagnosticsManager.shared.log("[Installer] Установка не удалась: \(reason)")
                self.finish(success: false)
            }
        })
    }

    private func startRespring(warning: String? = nil) {
        setStep(.respring, state: .running, detail: "перезапуск SpringBoard…")
        if let error = RespringHelper.respring() {
            setStep(.respring, state: .failed, detail: error)
            DiagnosticsManager.shared.log("[Installer] Респринг не выполнен: \(error)")
            finish(success: false, note: "Sileo установлен, но респринг не удался — причина в шаге выше.")
        } else {
            setStep(.respring, state: .done, detail: "запрос респринга отправлен")
            DiagnosticsManager.shared.log("[Installer] Запрос респринга SpringBoard отправлен (SBSRelaunchAction / FBSSystemService).")
            finish(success: true, note: warning)
        }
    }

    private func finish(success: Bool, note: String? = nil) {
        isInstalling = false
        installButton.isEnabled = true
        if let note = note {
            resultLabel.textColor = .systemOrange
            resultLabel.text = note
            return
        }
        resultLabel.textColor = success ? .systemGreen : .systemOrange
        resultLabel.text = success
            ? "Готово: Sileo установлен в \(SileoInstaller.installRoot), отправлен респринг."
            : "Установка не завершена — причина в шагах выше и в логе."
    }
}

// MARK: - Respring Helper
// Респринг SpringBoard через приватные классы SBSRelaunchAction и FBSSystemService.
// Фреймворки SpringBoardServices/FrontBoardServices подгружаются динамически
// (dlopen), без линковки приватных фреймворков; если классы или селекторы
// недоступны, возвращается честный текст ошибки.

enum RespringHelper {
    private static func loadPrivateFramework(_ name: String) -> String? {
        let path = "/System/Library/PrivateFrameworks/\(name).framework/\(name)"
        if dlopen(path, RTLD_NOW | RTLD_GLOBAL) != nil {
            return nil
        }
        if let error = dlerror() {
            return String(cString: error)
        }
        return "dlopen не загрузил \(name)"
    }

    /// Возвращает nil, если запрос респринга отправлен, иначе — причину ошибки.
    static func respring() -> String? {
        // Классы приватных фреймворков не загружены в процесс приложения, пока
        // фреймворк не подключён или не открыт через dlopen.
        var springBoardServicesError: String?
        if NSClassFromString("SBSRelaunchAction") == nil {
            springBoardServicesError = loadPrivateFramework("SpringBoardServices")
        }
        guard let relaunchClass = NSClassFromString("SBSRelaunchAction") else {
            let detail = springBoardServicesError.map { " (\($0))" } ?? ""
            return "SBSRelaunchAction недоступен на этом устройстве\(detail)"
        }

        var frontBoardServicesError: String?
        if NSClassFromString("FBSSystemService") == nil {
            frontBoardServicesError = loadPrivateFramework("FrontBoardServices")
        }
        guard let serviceClass = NSClassFromString("FBSSystemService") else {
            let detail = frontBoardServicesError.map { " (\($0))" } ?? ""
            return "FBSSystemService недоступен на этом устройстве\(detail)"
        }
        let actionSelector = NSSelectorFromString("actionWithReason:options:targetURL:")
        guard let actionMethod = class_getClassMethod(relaunchClass, actionSelector) else {
            return "Нет селектора actionWithReason:options:targetURL:"
        }
        typealias ActionFn = @convention(c) (AnyObject, Selector, NSString, NSDictionary, NSURL?) -> Unmanaged<AnyObject>?
        let actionFn = unsafeBitCast(method_getImplementation(actionMethod), to: ActionFn.self)
        let options: NSDictionary = ["Transition": NSNumber(value: 4)]
        guard let actionBox = actionFn(relaunchClass, actionSelector, "restartRenderServer", options, nil) else {
            return "SBSRelaunchAction вернул nil"
        }
        let action = actionBox.takeUnretainedValue()

        let sharedSelector = NSSelectorFromString("sharedService")
        guard let sharedMethod = class_getClassMethod(serviceClass, sharedSelector) else {
            return "Нет селектора sharedService"
        }
        typealias SharedFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let sharedFn = unsafeBitCast(method_getImplementation(sharedMethod), to: SharedFn.self)
        guard let serviceBox = sharedFn(serviceClass, sharedSelector) else {
            return "FBSSystemService.sharedService вернул nil"
        }
        let service = serviceBox.takeUnretainedValue()

        let sendSelector = NSSelectorFromString("sendActions:withResult:")
        guard let sendMethod = class_getInstanceMethod(object_getClass(service), sendSelector) else {
            return "Нет селектора sendActions:withResult:"
        }
        typealias SendFn = @convention(c) (AnyObject, Selector, NSSet, AnyObject?) -> Void
        let sendFn = unsafeBitCast(method_getImplementation(sendMethod), to: SendFn.self)
        // FBSSystemService принимает именно NSSet действий; withResult: nil допустим.
        sendFn(service, sendSelector, NSSet(object: action), nil)
        return nil
    }

    /// Регистрирует установленный .app в LaunchServices (аналог uicache), чтобы
    /// иконка появилась на домашнем экране. Возвращает nil при успехе, иначе причину.
    /// Если из обычного sandbox регистрация не удалась, повторяет её под временным
    /// sandbox-escape через kernel R/W (когда сессия Terminus активна).
    static func registerApp(atBundlePath bundlePath: String) -> String? {
        var lastError = registerAppOnce(atBundlePath: bundlePath)
        if lastError == nil { return nil }
        guard RPJKrwIsReady() else { return lastError }
        // Сначала минимальное вмешательство: временный ucred launchd; обход
        // sandbox через RPK* — резервный (на устройстве он паниковал ядро).
        let (session, _) = KernelPrivilegeEscalation.acquire()
        if let session = session {
            let retry = registerAppOnce(atBundlePath: bundlePath)
            KernelPrivilegeEscalation.release(session)
            if retry == nil { return nil }
            lastError = "\(lastError ?? "?") → ucred launchd: \(retry ?? "?")"
        }
        var escapeError: NSString?
        if RPKBeginRootFileWrite(&escapeError) {
            let retry = registerAppOnce(atBundlePath: bundlePath)
            RPKEndRootFileWrite()
            if retry == nil { return nil }
            lastError = "\(lastError ?? "?") → sandbox-escape: \(retry ?? "?")"
        }
        return lastError
    }

    private static func loadWorkspaceClass() -> (AnyClass?, String?) {
        if let existing = NSClassFromString("LSApplicationWorkspace") {
            return (existing, nil)
        }
        var loadErrors: [String] = []
        let paths = [
            "/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
        ]
        for path in paths where NSClassFromString("LSApplicationWorkspace") == nil {
            if dlopen(path, RTLD_NOW | RTLD_GLOBAL) == nil, let error = dlerror() {
                loadErrors.append("\(path): \(String(cString: error))")
            }
        }
        if let loaded = NSClassFromString("LSApplicationWorkspace") {
            return (loaded, nil)
        }
        let detail = loadErrors.isEmpty ? "" : " (\(loadErrors.joined(separator: "; ")))"
        return (nil, "MobileCoreServices не загружен\(detail)")
    }

    /// Запрашивает открытие приложения по CFBundleIdentifier через LSApplicationWorkspace.
    /// Возвращает nil, если запрос отправлен, иначе точную причину ошибки.
    static func openApp(bundleIdentifier: String) -> String? {
        guard !bundleIdentifier.isEmpty else { return "Пустой CFBundleIdentifier" }
        let (maybeClass, loadError) = loadWorkspaceClass()
        guard let workspaceClass = maybeClass else {
            return loadError ?? "LSApplicationWorkspace недоступен"
        }
        let sharedSelector = NSSelectorFromString("defaultWorkspace")
        guard let sharedMethod = class_getClassMethod(workspaceClass, sharedSelector) else {
            return "Нет селектора defaultWorkspace"
        }
        typealias SharedFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let sharedFn = unsafeBitCast(method_getImplementation(sharedMethod), to: SharedFn.self)
        guard let workspaceBox = sharedFn(workspaceClass, sharedSelector) else {
            return "LSApplicationWorkspace.defaultWorkspace вернул nil"
        }
        let workspace = workspaceBox.takeUnretainedValue()
        let openSelector = NSSelectorFromString("openApplicationWithBundleID:")
        guard let openMethod = class_getInstanceMethod(workspaceClass, openSelector) else {
            return "Нет селектора openApplicationWithBundleID:"
        }
        typealias OpenFn = @convention(c) (AnyObject, Selector, NSString) -> Bool
        let openFn = unsafeBitCast(method_getImplementation(openMethod), to: OpenFn.self)
        if openFn(workspace, openSelector, bundleIdentifier as NSString) {
            return nil
        }
        return "openApplicationWithBundleID: вернул NO (LaunchServices не смог запустить \(bundleIdentifier))"
    }

    private static func registerAppOnce(atBundlePath bundlePath: String) -> String? {
        let (maybeClass, loadError) = loadWorkspaceClass()
        guard let workspaceClass = maybeClass else {
            return loadError ?? "LSApplicationWorkspace недоступен"
        }
        guard let bundle = Bundle(path: bundlePath) else {
            return "Бандл не читается: \(bundlePath)"
        }
        let sharedSelector = NSSelectorFromString("defaultWorkspace")
        guard let sharedMethod = class_getClassMethod(workspaceClass, sharedSelector) else {
            return "Нет селектора defaultWorkspace"
        }
        typealias SharedFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let sharedFn = unsafeBitCast(method_getImplementation(sharedMethod), to: SharedFn.self)
        guard let workspaceBox = sharedFn(workspaceClass, sharedSelector) else {
            return "LSApplicationWorkspace.defaultWorkspace вернул nil"
        }
        let workspace = workspaceBox.takeUnretainedValue()
        let registerSelector = NSSelectorFromString("registerApplicationBundle:")
        guard let registerMethod = class_getInstanceMethod(workspaceClass, registerSelector) else {
            return "Нет селектора registerApplicationBundle:"
        }
        typealias RegisterFn = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        let registerFn = unsafeBitCast(method_getImplementation(registerMethod), to: RegisterFn.self)
        guard registerFn(workspace, registerSelector, bundle) else {
            return "registerApplicationBundle: вернул NO"
        }
        // Сброс кэша иконок LaunchServices, если селектор присутствует в этой версии iOS.
        let invalidateSelector = NSSelectorFromString("invalidateIconCache")
        if let invalidateMethod = class_getInstanceMethod(workspaceClass, invalidateSelector) {
            typealias VoidFn = @convention(c) (AnyObject, Selector) -> Void
            let invalidateFn = unsafeBitCast(method_getImplementation(invalidateMethod), to: VoidFn.self)
            invalidateFn(workspace, invalidateSelector)
        }
        return nil
    }
}



// MARK: - Package Manager View Controller
// Экран менеджера .deb-пакетов: импорт из Files, разбор control, зависимости
// через PackageManager.resolveInstallOrder, распаковка движком SileoInstaller
// в корень bootstrap, список установленных пакетов и удаление с честными ошибками.

final class PackageManagerViewController: UIViewController, UIDocumentPickerDelegate {
    private let manager = PackageManager.shared

    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let infoCard = GlassCardView()
    private let selectedCard = GlassCardView()
    private let installedCard = GlassCardView()

    private let bootstrapLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "Проверка Procursus bootstrap…"
        return label
    }()

    private let selectedTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.textColor = .label
        label.numberOfLines = 0
        label.text = "Пакет не выбран"
        return label
    }()

    private let selectedDetailsLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "Нажмите «Импортировать .deb из Files» и выберите файл пакета."
        return label
    }()

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = ""
        return label
    }()

    private let installedStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        return stack
    }()

    private lazy var importButton: UIButton = makeManagerButton(
        title: "Импортировать .deb из Files",
        symbol: "doc.badge.plus",
        tint: .systemBlue,
        prominent: true,
        action: #selector(importTapped)
    )

    private lazy var installButton: UIButton = makeManagerButton(
        title: "Установить пакет",
        symbol: "arrow.down.circle.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(installTapped)
    )

    private var selectedURL: URL?
    private var selectedInfo: PackageManager.DebInfo?
    private var isWorking = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Пакеты"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(closeTapped))
        setupLayout()
        installButton.isEnabled = false
        refreshBootstrapStatus()
        refreshInstalled()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshBootstrapStatus()
        refreshInstalled()
    }

    private func makeManagerButton(title: String, symbol: String, tint: UIColor,
                                   prominent: Bool, action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
            return outgoing
        }
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return button
    }

    private func installCardContent(_ view: UIView, into card: GlassCardView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 16),
            view.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 18),
            view.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -18),
            view.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -16),
        ])
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let infoTitle = UILabel()
        infoTitle.font = .systemFont(ofSize: 20, weight: .bold)
        infoTitle.textColor = .label
        infoTitle.text = "Менеджер .deb"

        let infoText = UILabel()
        infoText.font = .systemFont(ofSize: 12, weight: .regular)
        infoText.textColor = .secondaryLabel
        infoText.numberOfLines = 0
        infoText.text = "Импорт .deb из Files, разбор control (Package, Version, Architecture, Depends), разрешение зависимостей и распаковка движком SileoInstaller в корень Procursus bootstrap (/var/jb или Documents/jbroot). Успех показывается только после реальной записи файлов."

        let infoStack = UIStackView(arrangedSubviews: [infoTitle, infoText, bootstrapLabel])
        infoStack.axis = .vertical
        infoStack.spacing = 6
        installCardContent(infoStack, into: infoCard)

        let selectedHeader = UILabel()
        selectedHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        selectedHeader.textColor = .secondaryLabel
        selectedHeader.text = "ВЫБРАННЫЙ ПАКЕТ"

        let selectedStack = UIStackView(arrangedSubviews: [selectedHeader, selectedTitleLabel, selectedDetailsLabel])
        selectedStack.axis = .vertical
        selectedStack.spacing = 6
        installCardContent(selectedStack, into: selectedCard)

        let installedHeader = UILabel()
        installedHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        installedHeader.textColor = .secondaryLabel
        installedHeader.text = "УСТАНОВЛЕННЫЕ ПАКЕТЫ"

        let installedContent = UIStackView(arrangedSubviews: [installedHeader, installedStack])
        installedContent.axis = .vertical
        installedContent.spacing = 10
        installCardContent(installedContent, into: installedCard)

        stackView.addArrangedSubview(infoCard)
        stackView.addArrangedSubview(importButton)
        stackView.addArrangedSubview(selectedCard)
        stackView.addArrangedSubview(installButton)
        stackView.addArrangedSubview(statusLabel)
        stackView.addArrangedSubview(installedCard)
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func importTapped() {
        guard !isWorking else { return }
        let debType = UTType(filenameExtension: "deb") ?? .data
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [debType], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        guard let localURL = stageImportedFile(at: url) else {
            statusLabel.textColor = .systemOrange
            statusLabel.text = "Не удалось скопировать выбранный файл .deb"
            return
        }
        selectedURL = localURL
        selectedInfo = nil
        installButton.isEnabled = false
        selectedTitleLabel.text = url.lastPathComponent
        selectedDetailsLabel.text = "Чтение control…"
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (info, error) = PackageManager.debInfo(from: localURL)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let info = info {
                    self.selectedInfo = info
                    self.selectedTitleLabel.text = "\(info.id) \(info.version)"
                    self.selectedDetailsLabel.text = "Package: \(info.id)\nVersion: \(info.version)\nArchitecture: \(info.architecture)\nDepends: \(info.depends.isEmpty ? "нет" : info.depends)"
                    self.installButton.isEnabled = true
                    self.statusLabel.textColor = .secondaryLabel
                    self.statusLabel.text = "Проверьте метаданные и нажмите «Установить пакет»."
                    DiagnosticsManager.shared.log("[PackageManager] control: \(info.id) \(info.version) \(info.architecture)")
                } else {
                    self.selectedInfo = nil
                    self.selectedDetailsLabel.text = "control не разобран"
                    self.installButton.isEnabled = false
                    self.statusLabel.textColor = .systemRed
                    self.statusLabel.text = error ?? "Не удалось разобрать .deb"
                    DiagnosticsManager.shared.log("[PackageManager] Ошибка разбора \(url.lastPathComponent): \(error ?? "?")")
                }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        // Пользователь закрыл выбор файла — оставляем текущий выбор как есть.
    }

    private func stageImportedFile(at url: URL) -> URL? {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let directory = base.appendingPathComponent("PackageManager", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let safeName = url.lastPathComponent.replacingOccurrences(of: "/", with: "_")
        let destination = directory.appendingPathComponent("imported-\(safeName)")
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: url, to: destination)
            return destination
        } catch {
            DiagnosticsManager.shared.log("[PackageManager] Копирование \(url.lastPathComponent) не удалось: \(SileoInstaller.cleanError(error))")
            return nil
        }
    }

    @objc private func installTapped() {
        guard !isWorking, let url = selectedURL, selectedInfo != nil else { return }
        isWorking = true
        importButton.isEnabled = false
        installButton.isEnabled = false
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "Установка \(url.lastPathComponent)…"
        manager.installDeb(at: url, log: { [weak self] line in
            DispatchQueue.main.async {
                DiagnosticsManager.shared.log("[PackageManager] \(line)")
                self?.statusLabel.textColor = .secondaryLabel
                self?.statusLabel.text = line
            }
        }, completion: { [weak self] ok, message in
            guard let self = self else { return }
            self.isWorking = false
            self.importButton.isEnabled = true
            self.installButton.isEnabled = self.selectedInfo != nil
            self.statusLabel.textColor = ok ? .systemGreen : .systemOrange
            self.statusLabel.text = message
            DiagnosticsManager.shared.log("[PackageManager] \(ok ? "OK" : "Ошибка"): \(message)")
            self.refreshInstalled()
        })
    }

    private func confirmRemove(_ record: PackageManager.InstalledRecord) {
        let alert = UIAlertController(title: "Удалить пакет?",
                                      message: "Файлы \(record.id) (\(record.files.count)) будут удалены из \(record.rootPath).",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
            self?.remove(record)
        })
        present(alert, animated: true)
    }

    private func remove(_ record: PackageManager.InstalledRecord) {
        guard !isWorking else { return }
        isWorking = true
        importButton.isEnabled = false
        installButton.isEnabled = false
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "Удаление \(record.id)…"
        manager.removeInstalled(record, log: { [weak self] line in
            DispatchQueue.main.async {
                DiagnosticsManager.shared.log("[PackageManager] \(line)")
                self?.statusLabel.text = line
            }
        }, completion: { [weak self] ok, message in
            guard let self = self else { return }
            self.isWorking = false
            self.importButton.isEnabled = true
            self.installButton.isEnabled = self.selectedInfo != nil
            self.statusLabel.textColor = ok ? .systemGreen : .systemOrange
            self.statusLabel.text = message
            DiagnosticsManager.shared.log("[PackageManager] \(ok ? "OK" : "Ошибка"): \(message)")
            self.refreshInstalled()
        })
    }

    // MARK: - Status

    private func refreshBootstrapStatus() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = PackageManager.shared.bootstrapSummary()
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let root = summary.root {
                    self.bootstrapLabel.textColor = .systemGreen
                    self.bootstrapLabel.text = "Bootstrap: \(root) (dpkg найден)"
                } else {
                    self.bootstrapLabel.textColor = .systemOrange
                    self.bootstrapLabel.text = "Procursus bootstrap не найден — сначала установите Sileo/bootstrap."
                }
            }
        }
    }

    private func refreshInstalled() {
        let records = manager.installedRecords()
        for view in installedStack.arrangedSubviews {
            installedStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !records.isEmpty else {
            let empty = UILabel()
            empty.font = .systemFont(ofSize: 13, weight: .regular)
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            empty.text = "Пока ничего не установлено через менеджер. Импортируйте .deb из Files."
            installedStack.addArrangedSubview(empty)
            return
        }
        for record in records {
            installedStack.addArrangedSubview(makeInstalledRow(record))
        }
    }

    private func makeInstalledRow(_ record: PackageManager.InstalledRecord) -> UIView {
        let title = UILabel()
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .label
        title.numberOfLines = 0
        title.text = "\(record.id) \(record.version)"

        let details = UILabel()
        details.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        details.textColor = .secondaryLabel
        details.numberOfLines = 0
        details.text = "\(record.architecture) · \(record.files.count) файлов · \(record.rootPath)"

        let texts = UIStackView(arrangedSubviews: [title, details])
        texts.axis = .vertical
        texts.spacing = 2

        let removeButton = UIButton(type: .system)
        removeButton.setTitle("Удалить", for: .normal)
        removeButton.setTitleColor(.systemRed, for: .normal)
        removeButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        removeButton.addAction(UIAction { [weak self] _ in
            self?.confirmRemove(record)
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [texts, removeButton])
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .center
        return row
    }
}


// MARK: - Sileo Launcher
// Проверка подписи Mach-O через TrustManager, регистрация в LaunchServices
// (аналог uicache) и запуск Sileo кнопкой «Открыть Sileo» с честными причинами.

enum SileoLauncher {
    static let bundlePath = "/var/jb/Applications/Sileo.app"
    static var fallbackBundlePath: String {
        return SileoInstaller.fallbackInstallRoot
            .appendingPathComponent("Applications/Sileo.app").path
    }

    /// Проверяет подпись Mach-O главного исполняемого файла Sileo.app через TrustManager.
    static func verifySignature(atBundlePath bundlePath: String = SileoLauncher.bundlePath) -> (ok: Bool, message: String) {
        return TrustManager.verifyBundleExecutable(atBundlePath: bundlePath)
    }

    /// Путь главного исполняемого файла Sileo.app (CFBundleExecutable из Info.plist).
    static func executablePath(atBundlePath bundlePath: String = SileoLauncher.bundlePath) -> String? {
        let fm = FileManager.default
        if let info = NSDictionary(contentsOfFile: bundlePath + "/Info.plist"),
           let executable = info["CFBundleExecutable"] as? String,
           !executable.isEmpty {
            let path = bundlePath + "/" + executable
            if fm.fileExists(atPath: path) { return path }
        }
        let fallback = bundlePath + "/Sileo"
        return fm.fileExists(atPath: fallback) ? fallback : nil
    }

    /// Пути несистемных dylib из LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB /
    /// LC_REEXPORT_DYLIB / LC_LOAD_UPWARD_DYLIB главного исполняемого файла.
    static func dependentDylibPaths(atBinary path: String) -> [String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
              data.count >= 32 else { return [] }
        func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
            return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
        }
        let head = [UInt8](data.prefix(32))
        guard u32(head, 0) == 0xFEEDFACF else { return [] }
        let ncmds = Int(u32(head, 16))
        let sizeofcmds = Int(u32(head, 20))
        guard ncmds > 0, ncmds < 8192, sizeofcmds > 0,
              32 + sizeofcmds <= data.count, sizeofcmds <= 1024 * 1024 else { return [] }
        let cmds = [UInt8](data.subdata(in: 32..<(32 + sizeofcmds)))
        var result: [String] = []
        var offset = 0
        for _ in 0..<ncmds {
            guard offset + 8 <= cmds.count else { break }
            let cmd = u32(cmds, offset)
            let cmdsize = Int(u32(cmds, offset + 4))
            guard cmdsize >= 8, offset + cmdsize <= cmds.count else { break }
            let isDylib = cmd == 0x0C || cmd == 0x80000018 || cmd == 0x8000001F || cmd == 0x80000023
            if isDylib, cmdsize >= 24 {
                let nameOffset = Int(u32(cmds, offset + 8))
                if nameOffset >= 24, nameOffset < cmdsize {
                    let start = offset + nameOffset
                    let end = offset + cmdsize
                    var bytes: [UInt8] = []
                    var cursor = start
                    while cursor < end, cmds[cursor] != 0 {
                        bytes.append(cmds[cursor])
                        cursor += 1
                    }
                    if let name = String(bytes: bytes, encoding: .utf8), !name.isEmpty {
                        result.append(name)
                    }
                }
            }
            offset += cmdsize
        }
        return result
    }

    /// Добавляет cdhash исполняемого файла Sileo.app (и его несистемных
    /// зависимостей из /var/jb/usr/lib) в AMFI trust cache ядра через kernel R/W
    /// Terminus. Без записи в trust cache AMFI не пропустит запуск из /var/jb.
    /// Возвращает честный результат и причину; уже добавленный cdhash не пишется.
    static func registerTrustCache(atBundlePath bundlePath: String = SileoLauncher.bundlePath) -> (ok: Bool, message: String) {
        guard RPJKrwIsReady() else {
            let message = "сессия Terminus не активна — trust cache не обновлён"
            DiagnosticsManager.shared.log("[TrustCache] \(message)")
            return (false, message)
        }
        guard let executable = executablePath(atBundlePath: bundlePath) else {
            let message = "не найден исполняемый файл Sileo.app в \(bundlePath)"
            DiagnosticsManager.shared.log("[TrustCache] \(message)")
            return (false, message)
        }
        KernelActivityGate.shared.begin()
        defer { KernelActivityGate.shared.end() }
        let mainReport = KernelTrustCache.add(binaries: [(name: "Sileo", path: executable)])
        for line in mainReport.details {
            DiagnosticsManager.shared.log("[TrustCache] \(line)")
        }
        guard mainReport.success else {
            let message = "trust cache не обновлён: \(mainReport.error ?? "неизвестная ошибка")"
            DiagnosticsManager.shared.log("[TrustCache] \(message)")
            return (false, message)
        }
        var message = mainReport.added.isEmpty
            ? "cdhash Sileo уже был в trust cache ядра"
            : "cdhash Sileo добавлен в trust cache ядра"
        // Зависимости Sileo из /var/jb/usr/lib тоже проверяются AMFI: без их
        // cdhash в trust cache dyld/AMFI остановят запуск. Каждую добавляем
        // отдельно, чтобы сбой одной не отменял уже добавленный Sileo.
        let fm = FileManager.default
        var depFailures: [String] = []
        var depAdded = 0
        for dep in dependentDylibPaths(atBinary: executable) {
            guard dep.hasPrefix("/var/jb/") else { continue }
            let mapped = SileoInstaller.installRoot + "/" + String(dep.dropFirst("/var/jb/".count))
            guard fm.fileExists(atPath: mapped) else { continue }
            let inspected = BinaryCodeSignature.inspect(binaryAt: mapped)
            guard inspected.info != nil else {
                depFailures.append("\(dep): \(inspected.error ?? "нет подписи")")
                continue
            }
            let report = KernelTrustCache.add(binaries: [(name: dep, path: mapped)])
            for line in report.details {
                DiagnosticsManager.shared.log("[TrustCache] dep \(line)")
            }
            if report.success {
                if !report.added.isEmpty { depAdded += 1 }
            } else {
                depFailures.append("\(dep): \(report.error ?? "ошибка")")
            }
        }
        if depAdded > 0 {
            message += ", зависимостей добавлено: \(depAdded)"
        }
        if !depFailures.isEmpty {
            message += "; не добавлены зависимости: \(depFailures.joined(separator: "; "))"
            DiagnosticsManager.shared.log("[TrustCache] \(message)")
            return (false, message)
        }
        DiagnosticsManager.shared.log("[TrustCache] \(message)")
        return (true, message)
    }

    /// Регистрирует Sileo в LaunchServices и запрашивает его запуск. На стоковом
    /// устройстве без AMFI trust cache или без регистрации возвращает точную причину.
    /// Работа с trust cache идёт на фоновой очереди, LaunchServices — на главной.
    static func openSileo(completion: @escaping (Bool, String) -> Void) {
        let fm = FileManager.default
        let infoPath = bundlePath + "/Info.plist"
        guard fm.fileExists(atPath: infoPath) else {
            if fm.fileExists(atPath: fallbackBundlePath + "/Info.plist") {
                completion(false, "Sileo.app есть только в Documents/jbroot (контейнер приложения). Установите его в /var/jb кнопкой «Установить Sileo» при активной сессии Terminus — из контейнера приложения LaunchServices его не запустит.")
                return
            }
            completion(false, "Sileo.app не найден в /var/jb/Applications. Сначала установите Sileo кнопкой «Установить Sileo».")
            return
        }
        let signature = verifySignature(atBundlePath: bundlePath)
        DiagnosticsManager.shared.log("[Sileo] Подпись Mach-O: \(signature.message)")
        guard signature.ok else {
            completion(false, "Sileo.app найден в /var/jb, но \(signature.message). Запуск без корректной подписи и AMFI trust cache невозможен.")
            return
        }
        let info = NSDictionary(contentsOfFile: infoPath)
        let bundleID = (info?["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "org.coolstar.SileoStore"
        DispatchQueue.global(qos: .userInitiated).async {
            var trustWarning: String?
            if RPJKrwIsReady() {
                let trust = registerTrustCache(atBundlePath: bundlePath)
                if !trust.ok { trustWarning = trust.message }
            } else {
                trustWarning = "сессия Terminus не активна — trust cache не обновлён; если cdhash Sileo ещё не добавлялся в этом запуске, нажмите Start Terminus и повторите"
                DiagnosticsManager.shared.log("[Sileo] \(trustWarning ?? "")")
            }
            DispatchQueue.main.async {
                if let registerError = RespringHelper.registerApp(atBundlePath: bundlePath) {
                    completion(false, "Подпись Mach-O в порядке, но регистрация в LaunchServices не удалась: \(registerError). Запуск может не сработать — запустите Terminus (Start) и повторите.")
                    return
                }
                DiagnosticsManager.shared.log("[Sileo] Sileo.app (\(bundleID)) зарегистрирован в LaunchServices.")
                if let openError = RespringHelper.openApp(bundleIdentifier: bundleID) {
                    let extra = trustWarning.map { " \($0)." } ?? ""
                    completion(false, "Sileo зарегистрирован, но LaunchServices не смог его открыть: \(openError).\(extra)")
                    return
                }
                let extra = trustWarning.map { " Внимание: \($0)." } ?? ""
                completion(true, "Запрос запуска Sileo (\(bundleID)) отправлен.\(extra)")
            }
        }
    }
}



// MARK: - Tweak Manager View Controller
// Список твиков с включением, импортом .dylib, выбором целевого процесса и
// честным статусом после респринга: файл в bootstrap, cdhash в trust cache
// (проверяется через kernel R/W), DYLD_INSERT_LIBRARIES в launchd и процесс.

final class TweakManagerViewController: UIViewController, UIDocumentPickerDelegate, UITextFieldDelegate {
    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let infoCard = GlassCardView()
    private let importCard = GlassCardView()
    private let tweaksCard = GlassCardView()

    private let bootstrapLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "Проверка bootstrap…"
        return label
    }()

    private let kernelLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "Проверка сессии Terminus…"
        return label
    }()

    private let selectedTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.textColor = .label
        label.numberOfLines = 0
        label.text = "dylib не выбран"
        return label
    }()

    private let selectedDetailsLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "Импортируйте подписанный .dylib (arm64/arm64e, LC_CODE_SIGNATURE)."
        return label
    }()

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = ""
        return label
    }()

    private let installedStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        return stack
    }()

    private let targetField: UITextField = {
        let field = UITextField()
        field.borderStyle = .roundedRect
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.placeholder = "CFBundleIdentifier (пусто = все процессы)"
        return field
    }()

    private lazy var importButton: UIButton = makeActionButton(
        title: "Импортировать .dylib из Files",
        symbol: "doc.badge.plus",
        tint: .systemBlue,
        prominent: true,
        action: #selector(importTapped)
    )

    private lazy var pickAppButton: UIButton = makeActionButton(
        title: "Выбрать приложение",
        symbol: "app.badge",
        tint: .systemIndigo,
        prominent: false,
        action: #selector(pickAppTapped)
    )

    private lazy var installButton: UIButton = makeActionButton(
        title: "Установить и включить",
        symbol: "arrow.down.circle.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(installTapped)
    )

    private lazy var refreshButton: UIButton = makeActionButton(
        title: "Обновить статусы",
        symbol: "arrow.clockwise",
        tint: .systemTeal,
        prominent: false,
        action: #selector(refreshTapped)
    )

    private var stagedPath: String?
    private var stagedInfo: BinaryCodeSignature.Info?
    private var stagedName: String = ""
    private var isWorking = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Твики"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(closeTapped))
        targetField.delegate = self
        setupLayout()
        updateBusyState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshAll()
    }

    // MARK: - Layout

    private func makeActionButton(title: String, symbol: String, tint: UIColor,
                                  prominent: Bool, action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 8
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            return outgoing
        }
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        return button
    }

    private func embed(_ content: UIView, in card: GlassCardView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 16),
            content.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -18),
            content.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -16),
        ])
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabel
        label.text = text
        return label
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let infoTitle = UILabel()
        infoTitle.font = .systemFont(ofSize: 20, weight: .bold)
        infoTitle.textColor = .label
        infoTitle.text = "Внедрение твиков"

        let infoText = UILabel()
        infoText.font = .systemFont(ofSize: 12, weight: .regular)
        infoText.textColor = .secondaryLabel
        infoText.numberOfLines = 0
        infoText.text = "dylib копируется в /var/jb/usr/lib/RecPlayTweaks, его cdhash добавляется в trust cache ядра через kernel R/W Terminus. Внедрение — через DYLD_INSERT_LIBRARIES launchd: глобально для всех процессов или только на время запуска выбранного приложения (launchctl setenv → LSApplicationWorkspace → снятие переменной). После ребута/респринга trust cache и переменная launchd теряются: запустите Terminus (Start) — включённые твики применяются заново. Факт загрузки dylib внутри чужого процесса не проверяется, статус показывает реальные проверки файла, trust cache, launchd и процесса."
        let infoStack = UIStackView(arrangedSubviews: [infoTitle, infoText, bootstrapLabel, kernelLabel])
        infoStack.axis = .vertical
        infoStack.spacing = 6
        embed(infoStack, in: infoCard)

        let importStack = UIStackView(arrangedSubviews: [
            makeSectionHeader("НОВЫЙ ТВИК"),
            selectedTitleLabel,
            selectedDetailsLabel,
            targetField,
            pickAppButton,
            installButton,
        ])
        importStack.axis = .vertical
        importStack.spacing = 8
        embed(importStack, in: importCard)

        let tweaksStack = UIStackView(arrangedSubviews: [makeSectionHeader("УСТАНОВЛЕННЫЕ ТВИКИ"), installedStack])
        tweaksStack.axis = .vertical
        tweaksStack.spacing = 10
        embed(tweaksStack, in: tweaksCard)

        stackView.addArrangedSubview(infoCard)
        stackView.addArrangedSubview(importButton)
        stackView.addArrangedSubview(importCard)
        stackView.addArrangedSubview(statusLabel)
        stackView.addArrangedSubview(tweaksCard)
        stackView.addArrangedSubview(refreshButton)
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func refreshTapped() {
        refreshAll()
    }

    @objc private func importTapped() {
        guard !isWorking else { return }
        let dylibType = UTType(filenameExtension: "dylib") ?? .data
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [dylibType], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        selectedTitleLabel.text = url.lastPathComponent
        selectedDetailsLabel.text = "Проверка подписи Mach-O…"
        installButton.isEnabled = false
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = TweakInjector.stageImportedDylib(at: url)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let path = result.path, let info = result.info else {
                    self.stagedPath = nil
                    self.stagedInfo = nil
                    self.selectedDetailsLabel.text = "dylib не принят"
                    self.statusLabel.textColor = .systemRed
                    self.statusLabel.text = result.error ?? "Не удалось импортировать dylib"
                    DiagnosticsManager.shared.log("[Tweaks] Импорт \(url.lastPathComponent): \(result.error ?? "ошибка")")
                    return
                }
                self.stagedPath = path
                self.stagedInfo = info
                self.stagedName = url.lastPathComponent
                let identifier = info.identifier.isEmpty
                    ? (url.lastPathComponent as NSString).deletingPathExtension
                    : info.identifier
                self.selectedTitleLabel.text = "\(url.lastPathComponent) — \(identifier)"
                self.selectedDetailsLabel.text = "staged: \(path)\nidentifier: \(info.identifier)\nhashType: \(info.hashType)\ncdhash: \(TweakInjector.hexString(info.cdhash20))"
                self.installButton.isEnabled = !self.isWorking
                self.statusLabel.textColor = .secondaryLabel
                self.statusLabel.text = "Проверьте cdhash, выберите целевой процесс и нажмите «Установить и включить»."
                DiagnosticsManager.shared.log("[Tweaks] Импортирован \(url.lastPathComponent): identifier=\(info.identifier) cdhash=\(TweakInjector.hexString(info.cdhash20))")
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        // Пользователь закрыл выбор файла — оставляем текущий выбор как есть.
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc private func pickAppTapped() {
        let apps = TweakInjector.installedApps()
        let alert = UIAlertController(title: "Целевой процесс",
                                      message: "Твик внедряется в выбранное приложение при его запуске через DYLD_INSERT_LIBRARIES. Пусто — все процессы launchd.",
                                      preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "Все процессы (пусто)", style: .default) { [weak self] _ in
            self?.targetField.text = ""
        })
        for app in apps.prefix(30) {
            alert.addAction(UIAlertAction(title: "\(app.name) — \(app.bundleIdentifier)", style: .default) { [weak self] _ in
                self?.targetField.text = app.bundleIdentifier
            })
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = pickAppButton
            popover.sourceRect = pickAppButton.bounds
        }
        present(alert, animated: true)
    }

    @objc private func installTapped() {
        guard !isWorking, let stagedPath = stagedPath, let info = stagedInfo else { return }
        isWorking = true
        updateBusyState()
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "Копирование dylib в bootstrap, добавление cdhash в trust cache, настройка DYLD_INSERT_LIBRARIES…"
        let identifier = info.identifier.isEmpty
            ? (stagedName as NSString).deletingPathExtension
            : info.identifier
        let target = (targetField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tweak = Tweak(id: identifier, name: stagedName, bundleIdentifier: identifier,
                          dylibPath: stagedPath, targetProcess: target.isEmpty ? nil : target)
        TweakInjector.activate(tweak: tweak) { [weak self] success, message in
            guard let self = self else { return }
            self.isWorking = false
            self.updateBusyState()
            self.statusLabel.textColor = success ? .systemGreen : .systemOrange
            self.statusLabel.text = message
            self.refreshAll()
        }
    }

    private func toggle(recordID: String, enabled: Bool) {
        guard !isWorking else { return }
        isWorking = true
        updateBusyState()
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = enabled ? "Включение: trust cache и DYLD_INSERT_LIBRARIES…" : "Выключение твика…"
        TweakInjector.setEnabled(recordID: recordID, enabled: enabled) { [weak self] success, message in
            guard let self = self else { return }
            self.isWorking = false
            self.updateBusyState()
            self.statusLabel.textColor = success ? .systemGreen : .systemOrange
            self.statusLabel.text = message
            self.refreshAll()
        }
    }

    private func apply(recordID: String) {
        guard !isWorking else { return }
        isWorking = true
        updateBusyState()
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "Повторное применение: проверка файла, trust cache и DYLD_INSERT_LIBRARIES…"
        TweakInjector.setEnabled(recordID: recordID, enabled: true) { [weak self] success, message in
            guard let self = self else { return }
            self.isWorking = false
            self.updateBusyState()
            self.statusLabel.textColor = success ? .systemGreen : .systemOrange
            self.statusLabel.text = message
            self.refreshAll()
        }
    }

    private func launch(recordID: String) {
        guard !isWorking else { return }
        isWorking = true
        updateBusyState()
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "Запуск выбранного процесса с DYLD_INSERT_LIBRARIES…"
        TweakInjector.launchWithInjection(recordID: recordID) { [weak self] success, message in
            guard let self = self else { return }
            self.isWorking = false
            self.updateBusyState()
            self.statusLabel.textColor = success ? .systemGreen : .systemOrange
            self.statusLabel.text = message
            DiagnosticsManager.shared.log("[Tweaks] \(success ? "OK" : "Ошибка"): \(message)")
            self.refreshAll()
        }
    }

    private func updateBusyState() {
        importButton.isEnabled = !isWorking
        installButton.isEnabled = !isWorking && stagedInfo != nil
        refreshButton.isEnabled = !isWorking
        pickAppButton.isEnabled = !isWorking
    }

    // MARK: - Status

    private func refreshAll() {
        bootstrapLabel.text = "Проверка bootstrap…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let records = TweakInjector.records()
            let statuses = TweakInjector.statuses(for: records)
            let root = TweakInjector.bootstrapRoot()
            let kernelReady = RPJKrwIsReady()
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let root = root {
                    self.bootstrapLabel.textColor = .systemGreen
                    self.bootstrapLabel.text = "Bootstrap: \(root) · dylib: \(TweakInjector.libraryRelativePath)"
                } else {
                    self.bootstrapLabel.textColor = .systemOrange
                    self.bootstrapLabel.text = "Procursus bootstrap не найден (/var/jb и Documents/jbroot) — сначала установите bootstrap/Sileo."
                }
                self.kernelLabel.textColor = kernelReady ? .systemGreen : .systemOrange
                self.kernelLabel.text = kernelReady
                    ? "Сессия Terminus активна: cdhash можно добавлять в trust cache."
                    : "Сессия Terminus не активна: trust cache не обновляется (запустите Start Terminus)."
                self.rebuildList(records: records, statuses: statuses)
            }
        }
    }

    private func rebuildList(records: [TweakInjector.Record], statuses: [String: TweakInjector.Status]) {
        for view in installedStack.arrangedSubviews {
            installedStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !records.isEmpty else {
            let empty = UILabel()
            empty.font = .systemFont(ofSize: 13, weight: .regular)
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            empty.text = "Твики ещё не установлены. Импортируйте подписанный arm64/arm64e .dylib из Files."
            installedStack.addArrangedSubview(empty)
            return
        }
        for record in records {
            installedStack.addArrangedSubview(makeTweakRow(record, status: statuses[record.id]))
        }
    }

    private func makeTweakRow(_ record: TweakInjector.Record, status: TweakInjector.Status?) -> UIView {
        let title = UILabel()
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .label
        title.numberOfLines = 0
        title.text = record.name

        let toggle = UISwitch()
        toggle.isOn = record.isEnabled
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            self?.toggle(recordID: record.id, enabled: toggle?.isOn ?? false)
        }, for: .valueChanged)

        let header = UIStackView(arrangedSubviews: [title, toggle])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 10

        let subtitle = UILabel()
        subtitle.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        subtitle.text = "id: \(record.id)\nцель: \(record.targetProcess ?? "все процессы") · cdhash: \(record.cdhash.prefix(16))…"

        let rowStatus = UILabel()
        rowStatus.font = .systemFont(ofSize: 11, weight: .regular)
        rowStatus.numberOfLines = 0
        if let status = status {
            rowStatus.textColor = status.isFullyApplied ? .systemGreen : .systemOrange
            rowStatus.text = status.summary + "\n" + status.details.joined(separator: "\n")
        } else {
            rowStatus.textColor = .secondaryLabel
            rowStatus.text = "Статус ещё не проверен."
        }

        let applyButton = makeRowButton(title: "Применить", symbol: "arrow.clockwise", tint: .systemBlue)
        applyButton.addAction(UIAction { [weak self] _ in
            self?.apply(recordID: record.id)
        }, for: .touchUpInside)

        let buttons = UIStackView(arrangedSubviews: [applyButton])
        buttons.axis = .horizontal
        buttons.spacing = 8
        buttons.distribution = .fillEqually
        if let target = record.targetProcess, !target.isEmpty {
            let launchButton = makeRowButton(title: "Запустить с твиком", symbol: "play.fill", tint: .systemPurple)
            launchButton.addAction(UIAction { [weak self] _ in
                self?.launch(recordID: record.id)
            }, for: .touchUpInside)
            buttons.addArrangedSubview(launchButton)
        }

        let content = UIStackView(arrangedSubviews: [header, subtitle, rowStatus, buttons])
        content.axis = .vertical
        content.spacing = 8
        return content
    }

    private func makeRowButton(title: String, symbol: String, tint: UIColor) -> UIButton {
        var config: UIButton.Configuration = .glass()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            return outgoing
        }
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        return button
    }
}