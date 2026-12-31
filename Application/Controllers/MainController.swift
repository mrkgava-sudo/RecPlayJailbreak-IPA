import UIKit
import ObjectiveC
import Darwin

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
    private lazy var jailbreakButton: UIButton = makeGlassButton(
        title: "Jailbreak",
        subtitle: "Terminus · bootstrap · Sileo · trust cache",
        symbol: "lock.open.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(jailbreakTapped(_:))
    )
    private lazy var statusButton: UIButton = makeGlassButton(
        title: "Состояние",
        symbol: "speedometer",
        tint: .systemPurple,
        action: #selector(statusTapped(_:))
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
        stackView.addArrangedSubview(jailbreakButton)
        stackView.addArrangedSubview(startButton)
        stackView.addArrangedSubview(stopButton)
        stackView.addArrangedSubview(statusButton)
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

        guard !jailbreakManager.isBusy else { return }
        let ready = jailbreakManager.backend.isKernelReady
        statusView.configure(
            isJailbroken: ready,
            iOSVersion: profile.iOSVersion,
            buildNumber: profile.buildNumber,
            compatibilityText: profile.compatibility.localizedTitle
        )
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
                self.showAlert(
                    title: "Terminus Kernel R/W активен",
                    message: String(format: "Mach-O заголовок ядра прочитан через примитив.\nbase = 0x%llx\nslide = 0x%llx", base, slide)
                )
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

    @objc private func jailbreakTapped(_ sender: UIButton) {
        let controller = SileoInstallerViewController(jailbreakManager: jailbreakManager, autoStart: true)
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
    }

    @objc private func statusTapped(_ sender: UIButton) {
        let controller = StatusDashboardViewController(jailbreakManager: jailbreakManager)
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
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
    private let autoStart: Bool
    private var didAutoStart = false
    private var kernelWaitTimer: Timer?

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
        title: "Jailbreak",
        symbol: "arrow.down.circle.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(installTapped)
    )
    private lazy var packagesButton: UIButton = makeInstallerButton(
        title: "Пакеты",
        symbol: "shippingbox",
        tint: .systemTeal,
        prominent: false,
        action: #selector(packagesTapped)
    )
    private lazy var shareLogButton: UIButton = makeInstallerButton(
        title: "Поделиться логом",
        symbol: "square.and.arrow.up",
        tint: .secondaryLabel,
        prominent: false,
        action: #selector(shareInstallerLogTapped(_:))
    )

    init(jailbreakManager: JailbreakManager, autoStart: Bool = false) {
        self.jailbreakManager = jailbreakManager
        self.autoStart = autoStart
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.jailbreakManager = JailbreakManager()
        self.autoStart = false
        super.init(coder: coder)
    }

    deinit {
        kernelWaitTimer?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Jailbreak"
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
            refreshTrustAndProcessStatus()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoStart && !didAutoStart {
            didAutoStart = true
            automatedJailbreakStart()
        }
    }

    /// Полная автоматизация кнопки Jailbreak: при необходимости сам запускает
    /// Terminus (krw_init), затем сразу идёт bootstrap → Sileo → trust cache.
    private func automatedJailbreakStart() {
        guard !isInstalling else { return }
        if jailbreakManager.backend.isKernelReady {
            beginInstall()
            return
        }
        if jailbreakManager.isBusy {
            setStep(.kernel, state: .running, detail: "Terminus уже запускается — ждём завершения…")
            DiagnosticsManager.shared.log("[Installer] Terminus уже запускается: ждём krw_init и продолжаем автоматически.")
            waitForKernelThenInstall()
            return
        }
        startKernelForInstall()
    }

    private func waitForKernelThenInstall() {
        kernelWaitTimer?.invalidate()
        kernelWaitTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard !self.jailbreakManager.isBusy else { return }
            self.kernelWaitTimer?.invalidate()
            self.kernelWaitTimer = nil
            if self.jailbreakManager.backend.isKernelReady {
                self.setStep(.kernel, state: .done, detail: "Kernel R/W активен")
                self.beginInstall()
            } else {
                let reason = self.jailbreakManager.lastErrorMessage ?? "Неизвестная ошибка krw_init."
                self.setStep(.kernel, state: .failed, detail: reason)
                DiagnosticsManager.shared.log("[Installer] Terminus не запустился: \(reason)")
                self.finish(success: false, note: "Terminus не запустился — установка в /var/jb невозможна. Причина: \(reason)")
            }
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
        infoNote.text = "Установщик скачивает rootless Procursus bootstrap (dpkg, apt, coreutils; проверка SHA-256 и свободного места) и официальный .deb Sileo 2.5.1, распаковывает и раскладывает их в /var/jb. Если sandbox не даёт писать в /var, файлы сохраняются в Documents/jbroot (папка приложения видна в Files). После установки установщик добавляет cdhash Sileo и dpkg в trust cache ядра через kernel R/W, отправляет респринг и открывает Sileo; статус доверия и pid процесса видны в шагах ниже."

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
        stackView.addArrangedSubview(packagesButton)
        stackView.addArrangedSubview(shareLogButton)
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

    @objc private func packagesTapped() {
        navigationController?.pushViewController(SileoPackagesViewController(), animated: true)
    }

    /// Экспорт полного журнала установки Sileo (шаги, cdhash, trust cache,
    /// респринг, запуск, ошибки) в Documents/RecPlayLogs/install-<дата-время>.txt
    /// и системный лист «Поделиться».
    @objc private func shareInstallerLogTapped(_ sender: UIButton) {
        let lines = DiagnosticsManager.shared.getLogs().filter { line in
            return line.contains("[Installer]") || line.contains("[TrustCache]")
        }
        guard !lines.isEmpty else {
            let alert = UIAlertController(
                title: "Журнал установки пуст",
                message: "Запустите установку Sileo — шаги, cdhash, trust cache, респринг и запуск появятся в журнале и в файле Documents/RecPlayLogs.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            resultLabel.textColor = .systemOrange
            resultLabel.text = "Не удалось получить каталог Documents для файла журнала."
            return
        }
        let logsDir = docs.appendingPathComponent("RecPlayLogs", isDirectory: true)
        let fileURL = logsDir.appendingPathComponent("install-\(Self.installLogTimestamp()).txt")
        do {
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let header = "RecPlayJailbreak — журнал установки Sileo (\(Self.installLogDateText()))"
            let body = header + "\n" + lines.joined(separator: "\n") + "\n"
            try body.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            resultLabel.textColor = .systemOrange
            resultLabel.text = "Не удалось сохранить журнал: \(error.localizedDescription)"
            return
        }
        DiagnosticsManager.shared.log("[Installer] Журнал установки сохранён: \(fileURL.path)")
        let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        // Обязательно для iPad (iPad16,1 — одна из целевых моделей Terminus).
        activity.popoverPresentationController?.sourceView = sender
        activity.popoverPresentationController?.sourceRect = sender.bounds
        present(activity, animated: true)
    }

    private static func installLogTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        return formatter.string(from: Date())
    }

    private static func installLogDateText() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "dd.MM.yyyy HH:mm:ss"
        return formatter.string(from: Date())
    }

    @objc private func installTapped() {
        guard !isInstalling else { return }
        // После перезагрузки устройства сессия Terminus ещё не запущена: без неё
        // sandbox не пускает в /var/jb и Sileo уходит в Documents/jbroot.
        // Поэтому предлагаем сразу запустить Terminus и ставить в /var/jb.
        if jailbreakManager.backend.isKernelReady {
            beginInstall()
            return
        }
        if jailbreakManager.isBusy {
            let alert = UIAlertController(
                title: "Terminus уже запускается",
                message: "Дождитесь завершения запуска Terminus и повторите установку Sileo — иначе файлы попадут только в Documents/jbroot.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        let alert = UIAlertController(
            title: "Terminus не запущен",
            message: "Для установки Sileo в /var/jb нужна сессия Terminus (Kernel R/W): без неё файлы будут распакованы только в Documents/jbroot. Запустить Terminus сейчас? Холодный старт может занять несколько минут.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Запустить Terminus", style: .default) { [weak self] _ in
            self?.startKernelForInstall()
        })
        alert.addAction(UIAlertAction(title: "Только в контейнер", style: .cancel) { [weak self] _ in
            self?.beginInstall()
        })
        present(alert, animated: true)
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

        // Скачивание и распаковка не требуют сессии ядра; сессия нужна только
        // для записи в /var/jb (sandbox-escape через kernel R/W).
        if jailbreakManager.backend.isKernelReady {
            setStep(.kernel, state: .done, detail: "Kernel R/W активен")
        } else {
            setStep(.kernel, state: .idle, detail: "не активна — распаковка в Documents/jbroot")
            DiagnosticsManager.shared.log("[Installer] Сессия Terminus не активна: Sileo будет распакован в контейнер приложения без записи в /var/jb.")
        }
        startBootstrap()
    }

    private func startBootstrap() {
        if installer.isBootstrapInstalled() {
            setStep(.bootstrap, state: .done, detail: "уже установлен: \(SileoInstaller.installRoot)/usr/bin/dpkg")
            DiagnosticsManager.shared.log("[Installer] Procursus bootstrap уже установлен в \(SileoInstaller.installRoot).")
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
            }, completion: { [weak self] outcome in
                guard let self = self else { return }
                if outcome.success {
                    let destination = outcome.usedFallback
                        ? "Documents/jbroot (контейнер приложения)"
                        : SileoInstaller.installRoot
                    self.setStep(.bootstrap, state: .done, detail: "Procursus bootstrap в \(destination)")
                    DiagnosticsManager.shared.log("[Installer] Procursus bootstrap установлен в \(outcome.installRoot).")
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
            self.setStep(.download, state: .done, detail: "файл сохранён")
            self.startUnpack(debURL)
        })
    }

    private func startUnpack(_ debURL: URL) {
        setStep(.unpack, state: .running, detail: "разбор ar и tar…")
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
            self.startInstall(stagingDir)
        })
    }

    private func startInstall(_ stagingDir: URL) {
        setStep(.install, state: .running, detail: "копирование в \(SileoInstaller.installRoot)…")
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
                    self.setStep(.trustCache, state: .idle, detail: "не применяется: Sileo в Documents/jbroot")
                    self.setStep(.respring, state: .done, detail: "не требуется: Sileo в контейнере приложения")
                    self.setStep(.launch, state: .idle, detail: "запуск Sileo возможен только из /var/jb")
                    self.finish(success: true, note: "Sileo распакован в Documents/jbroot. Причина: \(cleanReason). Для установки в /var/jb и trust cache нажмите «Установить Sileo» ещё раз и выберите «Запустить Terminus».")
                } else {
                    let bundlePath = "\(SileoInstaller.installRoot)/Applications/Sileo.app"
                    if let registerError = RespringHelper.registerApp(atBundlePath: bundlePath) {
                        DiagnosticsManager.shared.log("[Installer] uicache: \(registerError)")
                    } else {
                        DiagnosticsManager.shared.log("[Installer] uicache: Sileo.app зарегистрирован в LaunchServices.")
                    }
                    self.startTrustCache()
                }
            } else {
                let reason = outcome.message ?? "ошибка установки"
                self.setStep(.install, state: .failed, detail: reason)
                DiagnosticsManager.shared.log("[Installer] Установка не удалась: \(reason)")
                self.finish(success: false)
            }
        })
    }

    private func startTrustCache() {
        setStep(.trustCache, state: .running, detail: "вычисление cdhash Sileo и dpkg…")
        let sileoBinary = "\(SileoInstaller.installRoot)/Applications/Sileo.app/Sileo"
        let dpkgBinary = "\(SileoInstaller.installRoot)/usr/bin/dpkg"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = KernelTrustCache.add(binaries: [
                (name: "Sileo", path: sileoBinary),
                (name: "dpkg", path: dpkgBinary),
            ])
            for line in report.details {
                DiagnosticsManager.shared.log("[TrustCache] \(line)")
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                if report.success {
                    var parts: [String] = []
                    if !report.added.isEmpty {
                        let names = report.added.joined(separator: ", ")
                        parts.append("добавлены: \(names)")
                    }
                    if !report.alreadyPresent.isEmpty {
                        let names = report.alreadyPresent.joined(separator: ", ")
                        parts.append("уже были: \(names)")
                    }
                    let summary = parts.joined(separator: "; ")
                    self.setStep(.trustCache, state: .done, detail: summary)
                    DiagnosticsManager.shared.log("[Installer] Trust cache обновлён: \(summary).")
                    self.promptRespringAfterSuccess()
                } else {
                    let reason = report.error ?? "trust cache не обновлён"
                    self.setStep(.trustCache, state: .failed, detail: reason)
                    DiagnosticsManager.shared.log("[Installer] Trust cache не обновлён: \(reason)")
                    self.startRespring()
                }
            }
        }
    }

    /// После успешной установки и джейлбрейка спрашивает, делать ли респринг;
    /// кнопки выбора показываются внизу системного уведомления.
    private func promptRespringAfterSuccess() {
        let alert = UIAlertController(
            title: "Готово",
            message: "Джейлбрейк выполнен: Procursus bootstrap и Sileo установлены, trust cache обновлён. Сделать респринг SpringBoard?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Сделать респринг", style: .default) { [weak self] _ in
            self?.startRespring()
        })
        alert.addAction(UIAlertAction(title: "Позже", style: .cancel) { [weak self] _ in
            guard let self = self else { return }
            self.setStep(.respring, state: .idle, detail: "отложено — можно сделать позже")
            self.setStep(.launch, state: .idle, detail: "запуск Sileo после респринга")
            DiagnosticsManager.shared.log("[Installer] Респринг отложен пользователем.")
            self.finish(success: true, note: "Готово: джейлбрейк и Sileo установлены. Респринг отложен — нажмите Jailbreak ещё раз или перезапустите SpringBoard позже.")
        })
        present(alert, animated: true)
    }

    private func startRespring() {
        setStep(.respring, state: .running, detail: "перезапуск SpringBoard…")
        if let error = RespringHelper.respring() {
            setStep(.respring, state: .failed, detail: error)
            setStep(.launch, state: .failed, detail: "не выполнен: респринг не удался")
            DiagnosticsManager.shared.log("[Installer] Респринг не выполнен: \(error)")
            finish(success: false, note: "Sileo установлен, но респринг не удался — причина в шаге выше.")
        } else {
            setStep(.respring, state: .done, detail: "запрос респринга отправлен")
            DiagnosticsManager.shared.log("[Installer] Запрос респринга SpringBoard отправлен (SBSRelaunchAction / FBSSystemService).")
            startLaunch()
        }
    }

    private func startLaunch() {
        setStep(.launch, state: .running, detail: "ожидание SpringBoard после респринга…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self else { return }
            self.setStep(.launch, state: .running, detail: "открытие Sileo…")
            let bundleID = SileoInstaller.packageIdentifier
            if let error = RespringHelper.openApp(bundleIdentifier: bundleID) {
                self.setStep(.launch, state: .failed, detail: error)
                DiagnosticsManager.shared.log("[Installer] Sileo не открылся: \(error)")
                self.finish(success: false, note: "Sileo установлен, но открыть его не удалось: \(error)")
                return
            }
            DiagnosticsManager.shared.log("[Installer] Sileo: запрос запуска отправлен (LSApplicationWorkspace).")
            self.pollSileoProcess(attemptsLeft: 12)
        }
    }

    private func pollSileoProcess(attemptsLeft: Int) {
        if let pid = ProcessInspector.runningProcess(named: "Sileo") {
            setStep(.launch, state: .done, detail: "Sileo запущен (pid \(pid))")
            DiagnosticsManager.shared.log("[Installer] Процесс Sileo запущен, pid \(pid).")
            finish(success: true)
            return
        }
        if attemptsLeft <= 0 {
            setStep(.launch, state: .failed, detail: "процесс Sileo не появился — см. trust cache и лог")
            DiagnosticsManager.shared.log("[Installer] Процесс Sileo не обнаружен после запроса запуска.")
            finish(success: false, note: "Sileo установлен, но процесс не запустился — проверьте статус trust cache и лог.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.pollSileoProcess(attemptsLeft: attemptsLeft - 1)
        }
    }

    /// Обновляет на экране статус доверия (по trust cache ядра) и состояние
    /// процесса Sileo при каждом появлении экрана установщика.
    private func refreshTrustAndProcessStatus() {
        if let pid = ProcessInspector.runningProcess(named: "Sileo") {
            setStep(.launch, state: .done, detail: "Sileo запущен (pid \(pid))")
        } else if let label = statusLabels[SileoInstallStage.launch.rawValue],
                  label.text?.hasPrefix("Sileo запущен") == true {
            setStep(.launch, state: .idle, detail: "процесс Sileo не запущен")
        }
        guard jailbreakManager.backend.isKernelReady else { return }
        let sileoBinary = "\(SileoInstaller.installRoot)/Applications/Sileo.app/Sileo"
        let dpkgBinary = "\(SileoInstaller.installRoot)/usr/bin/dpkg"
        let fm = FileManager.default
        guard fm.fileExists(atPath: sileoBinary), fm.fileExists(atPath: dpkgBinary) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let report = KernelTrustCache.checkTrust(binaries: [
                (name: "Sileo", path: sileoBinary),
                (name: "dpkg", path: dpkgBinary),
            ])
            DispatchQueue.main.async {
                guard let self = self, !self.isInstalling else { return }
                if report.success {
                    let names = report.alreadyPresent.joined(separator: ", ")
                    self.setStep(.trustCache, state: .done, detail: "доверены: \(names)")
                } else if report.alreadyPresent.isEmpty {
                    let reason = report.error ?? "trust cache не подтверждён"
                    self.setStep(.trustCache, state: .failed, detail: reason)
                } else {
                    let names = report.alreadyPresent.joined(separator: ", ")
                    self.setStep(.trustCache, state: .failed, detail: "доверены не все: \(names)")
                }
            }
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
            ? "Готово: Sileo установлен в \(SileoInstaller.installRoot), trust cache обновлён, Sileo запущен."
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
    static func registerApp(atBundlePath bundlePath: String) -> String? {
        if NSClassFromString("LSApplicationWorkspace") == nil {
            if let error = loadPrivateFramework("MobileCoreServices") {
                if dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
                          RTLD_NOW | RTLD_GLOBAL) == nil {
                    return "MobileCoreServices не загружен (\(error))"
                }
            }
        }
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") else {
            return "LSApplicationWorkspace недоступен"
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
        return registerFn(workspace, registerSelector, bundle) ? nil : "registerApplicationBundle: вернул NO"
    }

    /// Открывает установленное приложение по bundle id через LSApplicationWorkspace.
    /// Возвращает nil, если запрос запуска принят, иначе причину ошибки.
    static func openApp(bundleIdentifier: String) -> String? {
        if NSClassFromString("LSApplicationWorkspace") == nil {
            if dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
                      RTLD_NOW | RTLD_GLOBAL) == nil {
                return "MobileCoreServices не загружен"
            }
        }
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") else {
            return "LSApplicationWorkspace недоступен"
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
        return openFn(workspace, openSelector, bundleIdentifier as NSString)
            ? nil : "openApplicationWithBundleID: вернул NO"
    }
}



// MARK: - Segmented Indicator
// Сегментный индикатор общего состояния для стеклянной карточки дашборда.

final class SegmentedIndicatorView: UIView {
    private let stack = UIStackView()
    private var segments: [UIView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        stack.axis = .horizontal
        stack.spacing = 4
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 12),
        ])
        isAccessibilityElement = true
        accessibilityLabel = "Индикатор состояния"
    }

    func configure(total: Int, filled: Int, color: UIColor) {
        let count = max(1, total)
        if segments.count != count {
            segments.forEach { $0.removeFromSuperview() }
            segments.removeAll()
            for _ in 0..<count {
                let segment = UIView()
                segment.backgroundColor = .tertiarySystemFill
                segment.layer.cornerRadius = 4
                segment.layer.cornerCurve = .continuous
                segment.clipsToBounds = true
                stack.addArrangedSubview(segment)
                segments.append(segment)
            }
        }
        let clamped = max(0, min(count, filled))
        for (index, segment) in segments.enumerated() {
            segment.backgroundColor = index < clamped ? color : UIColor.tertiarySystemFill
        }
        accessibilityValue = "\(clamped) из \(count)"
    }
}

// MARK: - Status Dashboard View Controller
// Стеклянный экран «Состояние»: сегментный индикатор, честные статусы
// компонентов джейлбрейка (ядро, bootstrap, Sileo, trust cache, процесс,
// свободное место), кнопки «Обновить» и «Скопировать отчёт».

final class StatusDashboardViewController: UIViewController {
    private enum Health {
        case good
        case warning
        case bad
        case unknown

        var color: UIColor {
            switch self {
            case .good: return .systemGreen
            case .warning: return .systemOrange
            case .bad: return .systemRed
            case .unknown: return .secondaryLabel
            }
        }

        var valueColor: UIColor {
            switch self {
            case .good: return .secondaryLabel
            case .warning: return .systemOrange
            case .bad: return .systemRed
            case .unknown: return .secondaryLabel
            }
        }
    }

    private struct ComponentRow {
        let value: String
        let health: Health
    }

    private struct Snapshot {
        let kernelReady: Bool
        let overallTitle: String
        let overallHealth: Health
        let healthyParts: Int
        let totalParts: Int
        let sessionText: String
        let kernelText: String
        let slideText: String
        let rows: [ComponentRow]
        let reportText: String
    }

    private let jailbreakManager: JailbreakManager
    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let headerCard = GlassCardView()
    private let indicator = SegmentedIndicatorView()
    private let overallLabel = UILabel()
    private let sessionLabel = UILabel()
    private let kernelLabel = UILabel()
    private let slideLabel = UILabel()
    private let footerLabel = UILabel()
    private var rowIcons: [UIImageView] = []
    private var rowValues: [UILabel] = []

    private lazy var refreshButton: UIButton = makeDashboardButton(
        title: "Обновить",
        symbol: "arrow.clockwise",
        tint: .systemBlue,
        prominent: true,
        action: #selector(refreshTapped(_:))
    )
    private lazy var copyButton: UIButton = makeDashboardButton(
        title: "Скопировать отчёт",
        symbol: "doc.on.doc",
        tint: .secondaryLabel,
        prominent: false,
        action: #selector(copyTapped(_:))
    )

    private var latestReport: String?
    private var isRefreshing = false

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
        title = "Состояние"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(closeTapped))
        setupLayout()
        refreshAll()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshAll()
    }

    // MARK: - Layout

    private func makeDashboardButton(title: String, symbol: String, tint: UIColor,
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
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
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

        // Верхняя карточка: сегментный индикатор и общий статус.
        let headerTitle = UILabel()
        headerTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        headerTitle.textColor = .secondaryLabel
        headerTitle.text = "ОБЩИЙ СТАТУС"

        overallLabel.font = .systemFont(ofSize: 22, weight: .bold)
        overallLabel.textColor = .label
        overallLabel.numberOfLines = 0
        overallLabel.text = "Проверка…"

        for label in [sessionLabel, kernelLabel, slideLabel] {
            label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            label.text = "…"
        }

        let linesStack = UIStackView(arrangedSubviews: [sessionLabel, kernelLabel, slideLabel])
        linesStack.axis = .vertical
        linesStack.spacing = 4

        let headerStack = UIStackView(arrangedSubviews: [headerTitle, overallLabel, indicator, linesStack])
        headerStack.axis = .vertical
        headerStack.spacing = 10
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerCard.contentView.addSubview(headerStack)
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: headerCard.contentView.topAnchor, constant: 16),
            headerStack.leadingAnchor.constraint(equalTo: headerCard.contentView.leadingAnchor, constant: 18),
            headerStack.trailingAnchor.constraint(equalTo: headerCard.contentView.trailingAnchor, constant: -18),
            headerStack.bottomAnchor.constraint(equalTo: headerCard.contentView.bottomAnchor, constant: -16),
        ])

        // Карточки-строки компонентов.
        let rowSpecs: [(title: String, symbol: String)] = [
            ("Procursus bootstrap", "shippingbox"),
            ("Sileo", "arrow.down.circle"),
            ("Trust cache", "checkmark.shield"),
            ("Процесс Sileo", "play.circle"),
            ("Свободное место (/var)", "internaldrive"),
        ]

        footerLabel.font = .systemFont(ofSize: 12, weight: .regular)
        footerLabel.textColor = .secondaryLabel
        footerLabel.numberOfLines = 0
        footerLabel.textAlignment = .center
        footerLabel.text = "Проверка не выполнялась."

        stackView.addArrangedSubview(headerCard)
        for spec in rowSpecs {
            stackView.addArrangedSubview(makeRowCard(title: spec.title, symbol: spec.symbol))
        }
        stackView.addArrangedSubview(refreshButton)
        stackView.addArrangedSubview(copyButton)
        stackView.addArrangedSubview(footerLabel)
    }

    private func makeRowCard(title: String, symbol: String) -> GlassCardView {
        let card = GlassCardView()

        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 26).isActive = true
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = UILabel()
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.text = title
        titleLabel.numberOfLines = 0

        let valueLabel = UILabel()
        valueLabel.font = .systemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .secondaryLabel
        valueLabel.numberOfLines = 0
        valueLabel.text = "ожидание"

        let texts = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        texts.axis = .vertical
        texts.spacing = 2

        let row = UIStackView(arrangedSubviews: [icon, texts])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 12),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -12),
        ])
        rowIcons.append(icon)
        rowValues.append(valueLabel)
        return card
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func refreshTapped(_ sender: UIButton) {
        refreshAll()
    }

    @objc private func copyTapped(_ sender: UIButton) {
        guard let report = latestReport else {
            footerLabel.text = "Отчёт ещё не готов — нажмите «Обновить»."
            footerLabel.textColor = .systemOrange
            return
        }
        UIPasteboard.general.string = report
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        footerLabel.text = "Отчёт скопирован в буфер."
        footerLabel.textColor = .systemGreen
    }

    // MARK: - Refresh

    private func refreshAll() {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshButton.isEnabled = false
        overallLabel.text = "Проверка…"
        overallLabel.textColor = .secondaryLabel
        footerLabel.text = "Обновление…"
        footerLabel.textColor = .secondaryLabel

        let manager = jailbreakManager
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let snapshot = Self.collectSnapshot(manager: manager)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRefreshing = false
                self.refreshButton.isEnabled = true
                self.apply(snapshot)
            }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        indicator.configure(total: snapshot.totalParts, filled: snapshot.healthyParts,
                             color: snapshot.overallHealth.color)
        overallLabel.text = snapshot.overallTitle
        overallLabel.textColor = snapshot.overallHealth == .good ? .systemGreen
            : (snapshot.overallHealth == .warning ? .systemOrange : .systemRed)
        sessionLabel.text = snapshot.sessionText
        sessionLabel.textColor = snapshot.kernelReady ? .systemGreen : .systemOrange
        kernelLabel.text = snapshot.kernelText
        kernelLabel.textColor = snapshot.kernelReady ? .systemGreen : .secondaryLabel
        slideLabel.text = snapshot.slideText
        slideLabel.textColor = .secondaryLabel

        for (index, row) in snapshot.rows.enumerated() where index < rowValues.count {
            rowValues[index].text = row.value
            rowValues[index].textColor = row.health.valueColor
            if index < rowIcons.count {
                rowIcons[index].tintColor = row.health.color
            }
        }
        latestReport = snapshot.reportText
        let stamp = Self.timestamp()
        footerLabel.text = "Обновлено: \(stamp). Данные считаны с ядра, файлов и trust cache."
        footerLabel.textColor = .secondaryLabel
    }

    // MARK: - Snapshot

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    private static func collectSnapshot(manager: JailbreakManager) -> Snapshot {
        let fm = FileManager.default
        let backend = manager.backend
        let kernelReady = backend.isKernelReady
        let base = kernelReady ? backend.kernelBaseValue : 0
        let slide = kernelReady ? backend.kernelSlideValue : 0

        let systemRoot = SileoInstaller.installRoot
        let fallbackRoot = SileoInstaller.fallbackInstallRoot.path
        func exists(_ path: String) -> Bool { return fm.fileExists(atPath: path) }

        // Sileo: путь установки (/var/jb или резервный каталог в контейнере).
        var sileoRoot: String?
        for root in [systemRoot, fallbackRoot] where exists(root + "/Applications/Sileo.app/Info.plist") {
            sileoRoot = root
            break
        }
        let sileoInstalled = sileoRoot != nil

        // Procursus bootstrap: dpkg и apt-get.
        var bootstrapRoot: String?
        var dpkgExists = false
        var aptExists = false
        for root in [systemRoot, fallbackRoot] {
            let d = exists(root + "/usr/bin/dpkg")
            let a = exists(root + "/usr/bin/apt-get")
            if d || a {
                bootstrapRoot = root
                dpkgExists = d
                aptExists = a
                break
            }
        }
        let bootstrapReady = dpkgExists && aptExists

        // Trust cache: проверяется только при активной сессии ядра.
        var trustValue = "нет сессии Terminus"
        var trustHealth: Health = .unknown
        if kernelReady {
            let sileoBinary = (sileoRoot ?? systemRoot) + "/Applications/Sileo.app/Sileo"
            let dpkgBinary = (bootstrapRoot ?? systemRoot) + "/usr/bin/dpkg"
            if exists(sileoBinary), exists(dpkgBinary) {
                let report = KernelTrustCache.checkTrust(binaries: [
                    (name: "Sileo", path: sileoBinary),
                    (name: "dpkg", path: dpkgBinary),
                ])
                if report.success {
                    let names = report.alreadyPresent.joined(separator: ", ")
                    trustValue = "доверены: \(names)"
                    trustHealth = .good
                } else if report.alreadyPresent.isEmpty {
                    trustValue = report.error ?? "cdhash не найдены в trust cache"
                    trustHealth = .bad
                } else {
                    let names = report.alreadyPresent.joined(separator: ", ")
                    trustValue = "доверены не все: \(names)"
                    trustHealth = .warning
                }
            } else {
                trustValue = "бинарники Sileo или dpkg не найдены"
                trustHealth = .warning
            }
        }

        // Процесс Sileo.
        var processValue = "не запущен"
        var processRunning = false
        if let pid = ProcessInspector.runningProcess(named: "Sileo") {
            processValue = "запущен (pid \(pid))"
            processRunning = true
        }

        // Свободное место на томе /var.
        var freeValue = "не удалось определить"
        var storageHealth: Health = .unknown
        if let free = SileoInstaller.availableBytes(forPath: systemRoot) {
            let text = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            let required = SileoInstaller.bootstrapRequiredFreeBytes
            let requiredMB = required / (1024 * 1024)
            if free >= required * 2 {
                freeValue = "\(text) свободно"
                storageHealth = .good
            } else if free >= required {
                freeValue = "\(text) свободно (запас меньше \(requiredMB * 2) МБ)"
                storageHealth = .warning
            } else {
                freeValue = "\(text) — меньше \(requiredMB) МБ"
                storageHealth = .bad
            }
        }

        let bootstrapValue: String
        let bootstrapHealth: Health
        let bootstrapPath = bootstrapRoot ?? systemRoot
        if bootstrapReady {
            bootstrapValue = "версия \(SileoInstaller.bootstrapVersion): dpkg и apt-get на месте (\(bootstrapPath))"
            bootstrapHealth = .good
        } else if dpkgExists || aptExists {
            let missing = dpkgExists ? "apt-get" : "dpkg"
            bootstrapValue = "неполный: нет \(missing) в \(bootstrapPath)"
            bootstrapHealth = .warning
        } else {
            bootstrapValue = "не установлен"
            bootstrapHealth = .bad
        }

        let sileoValue: String
        let sileoHealth: Health
        if let root = sileoRoot {
            sileoValue = "версия \(SileoInstaller.packageVersion): \(root)/Applications/Sileo.app"
            sileoHealth = .good
        } else {
            sileoValue = "не установлен"
            sileoHealth = .bad
        }
        let processHealth: Health = processRunning ? .good : .warning

        let rows: [ComponentRow] = [
            ComponentRow(value: bootstrapValue, health: bootstrapHealth),
            ComponentRow(value: sileoValue, health: sileoHealth),
            ComponentRow(value: trustValue, health: trustHealth),
            ComponentRow(value: processValue, health: processHealth),
            ComponentRow(value: freeValue, health: storageHealth),
        ]

        let components: [Bool] = [
            kernelReady,
            bootstrapReady,
            sileoInstalled,
            trustHealth == .good,
            processRunning,
            storageHealth == .good || storageHealth == .warning,
        ]
        let healthyParts = components.filter { $0 }.count
        let totalParts = components.count

        let overallTitle: String
        let overallHealth: Health
        if !kernelReady {
            overallTitle = "Terminus не запущен"
            overallHealth = .bad
        } else if bootstrapReady && sileoInstalled && trustHealth == .good {
            overallTitle = processRunning ? "Джейлбрейк активен · Sileo запущен" : "Джейлбрейк активен"
            overallHealth = processRunning ? .good : .warning
        } else {
            overallTitle = "Джейлбрейк активен частично"
            overallHealth = .warning
        }

        let sessionWord = kernelReady ? "активна" : "не активна"
        let krwWord = kernelReady ? "подтверждён" : "нет"
        let sessionText = "Сессия Terminus: \(sessionWord)"
        let kernelText = kernelReady ? "Kernel R/W: \(krwWord) (krw_is_ready)" : "Kernel R/W: \(krwWord)"
        let slideText = kernelReady ? String(format: "KASLR slide: 0x%llx", slide) : "KASLR slide: —"

        var reportLines: [String] = []
        reportLines.append("RecPlayJailbreak — отчёт о состоянии (\(timestamp()))")
        reportLines.append(sessionText)
        reportLines.append(kernelText)
        if kernelReady {
            reportLines.append(String(format: "kernelBase: 0x%llx, KASLR slide: 0x%llx", base, slide))
        }
        reportLines.append("Procursus bootstrap: \(bootstrapValue)")
        reportLines.append("Sileo: \(sileoValue)")
        reportLines.append("Trust cache: \(trustValue)")
        reportLines.append("Процесс Sileo: \(processValue)")
        reportLines.append("Свободное место: \(freeValue)")
        reportLines.append("Общий статус: \(overallTitle) (пройдено \(healthyParts) из \(totalParts))")

        return Snapshot(kernelReady: kernelReady,
                        overallTitle: overallTitle,
                        overallHealth: overallHealth,
                        healthyParts: healthyParts,
                        totalParts: totalParts,
                        sessionText: sessionText,
                        kernelText: kernelText,
                        slideText: slideText,
                        rows: rows,
                        reportText: reportLines.joined(separator: "\n"))
    }
}



// MARK: - Packages View Controller
// Экран «Пакеты» установщика Sileo: список установленных пакетов из базы dpkg
// (/var/jb/var/lib/dpkg/status или Documents/jbroot/var/lib/dpkg/status),
// поиск по имени и описанию, карточка пакета по нажатию.

final class SileoPackagesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating {
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let sourceLabel = UILabel()
    private let emptyLabel = UILabel()
    private let searchController = UISearchController(searchResultsController: nil)

    private var allPackages: [DebianPackageInfo] = []
    private var filteredPackages: [DebianPackageInfo] = []
    private var currentQuery = ""
    private var databasePath: String?
    private var loadError: String?
    private var isLoading = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Пакеты"
        view.backgroundColor = .systemGroupedBackground

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Поиск по имени и описанию"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        sourceLabel.font = .systemFont(ofSize: 12, weight: .medium)
        sourceLabel.textColor = .secondaryLabel
        sourceLabel.numberOfLines = 0
        sourceLabel.textAlignment = .center
        sourceLabel.text = "Чтение базы dpkg…"
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 14, weight: .medium)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.isHidden = true

        view.addSubview(sourceLabel)
        view.addSubview(tableView)
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            sourceLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            sourceLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            sourceLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            tableView.topAnchor.constraint(equalTo: sourceLabel.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor, constant: -40),
            emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])

        loadPackages()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !isLoading {
            loadPackages()
        }
    }

    // MARK: - Загрузка базы dpkg

    private func loadPackages() {
        guard !isLoading else { return }
        isLoading = true
        sourceLabel.text = "Чтение базы dpkg…"
        sourceLabel.textColor = .secondaryLabel
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = DebianPackageStatusReader.readInstalledPackages()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isLoading = false
                self.allPackages = result.packages
                self.databasePath = result.databasePath
                self.loadError = result.error
                self.applyFilter()
            }
        }
    }

    private func applyFilter() {
        let query = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            filteredPackages = allPackages
        } else {
            filteredPackages = allPackages.filter { item in
                item.package.lowercased().contains(query) ||
                    item.description.lowercased().contains(query)
            }
        }
        if let path = databasePath {
            sourceLabel.text = "Установлено пакетов: \(allPackages.count) · база: \(path)"
            sourceLabel.textColor = .secondaryLabel
        } else if loadError != nil {
            sourceLabel.text = "База dpkg недоступна"
            sourceLabel.textColor = .secondaryLabel
        } else {
            sourceLabel.text = ""
        }
        if filteredPackages.isEmpty {
            let message: String
            if allPackages.isEmpty, let error = loadError {
                message = error
            } else if allPackages.isEmpty {
                message = "В базе dpkg пока нет установленных пакетов."
            } else {
                message = "Ничего не найдено по запросу «\(currentQuery)»."
            }
            emptyLabel.text = message
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
        tableView.reloadData()
    }

    // MARK: - UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
        currentQuery = searchController.searchBar.text ?? ""
        applyFilter()
    }

    // MARK: - UITableViewDataSource / Delegate

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return filteredPackages.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PackageCell")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "PackageCell")
        let item = filteredPackages[indexPath.row]
        cell.textLabel?.text = "\(item.package) \(item.version)"
        cell.textLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        cell.textLabel?.numberOfLines = 0
        let summary = item.description.split(separator: "\n").first.map { String($0) } ?? item.description
        cell.detailTextLabel?.text = summary
        cell.detailTextLabel?.numberOfLines = 2
        cell.detailTextLabel?.textColor = .secondaryLabel
        let icon = UIImage(systemName: "shippingbox",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        cell.imageView?.image = icon
        cell.imageView?.tintColor = .systemTeal
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = filteredPackages[indexPath.row]
        navigationController?.pushViewController(SileoPackageDetailViewController(packageInfo: item), animated: true)
    }
}

// MARK: - Package Detail View Controller
// Карточка установленного пакета: Package, Version, Architecture, Maintainer,
// Description, Status — значения из базы dpkg, без выдуманных полей.

final class SileoPackageDetailViewController: UIViewController {
    private let packageInfo: DebianPackageInfo

    init(packageInfo: DebianPackageInfo) {
        self.packageInfo = packageInfo
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.packageInfo = DebianPackageInfo(package: "", version: "", architecture: "",
                                             maintainer: "", description: "", status: "")
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = packageInfo.package
        view.backgroundColor = .systemBackground

        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let card = GlassCardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(card)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            card.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            card.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            card.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let caption = UILabel()
        caption.font = .systemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .secondaryLabel
        caption.text = "ПАКЕТ"

        let fields: [(String, String)] = [
            ("Package", packageInfo.package),
            ("Version", packageInfo.version),
            ("Architecture", packageInfo.architecture),
            ("Maintainer", packageInfo.maintainer),
            ("Description", packageInfo.description),
            ("Status", packageInfo.status),
        ]

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(caption)

        for (name, value) in fields {
            let nameLabel = UILabel()
            nameLabel.font = .systemFont(ofSize: 11, weight: .semibold)
            nameLabel.textColor = .secondaryLabel
            nameLabel.text = name.uppercased()

            let valueLabel = UILabel()
            if name == "Description" {
                valueLabel.font = .systemFont(ofSize: 13, weight: .regular)
            } else {
                valueLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            }
            valueLabel.textColor = .label
            valueLabel.numberOfLines = 0
            valueLabel.text = value

            let fieldStack = UIStackView(arrangedSubviews: [nameLabel, valueLabel])
            fieldStack.axis = .vertical
            fieldStack.spacing = 3
            stack.addArrangedSubview(fieldStack)
        }

        card.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -16),
        ])
    }
}
