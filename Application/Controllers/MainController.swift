import UIKit
import ObjectiveC
import Darwin
import UniformTypeIdentifiers

// MARK: - Main View Controller
// Экран-панель RecPlay: спокойный системный фон, крупная карточка состояния
// ядра, плитки управления, сетка инструментов и журнал в отдельной секции.

final class MainController: UIViewController {
    private let jailbreakManager: JailbreakManager

    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let statusView = JailbreakStatusView()
    private let deviceInfoCard = DeviceInfoCard()
    private let warningCard = GlassCardView()
    private let logCard = GlassCardView()
    private let creditsCard = GlassCardView()

    private lazy var startButton: UIButton = makeFeatureButton(
        title: "Start",
        subtitle: "krw_init · запуск Terminus",
        symbol: "bolt.fill",
        tint: .white,
        style: .filled(RPTheme.accent),
        height: 104,
        action: #selector(startTapped(_:))
    )
    private lazy var stopButton: UIButton = makeFeatureButton(
        title: "Stop",
        subtitle: "krw_deinit · восстановить ядро",
        symbol: "stop.fill",
        tint: RPTheme.danger,
        style: .card,
        height: 104,
        action: #selector(stopTapped(_:))
    )
    private lazy var sileoButton: UIButton = makeFeatureButton(
        title: "Установить Sileo",
        subtitle: "Bootstrap + Sileo 2.5.1",
        symbol: "arrow.down.circle.fill",
        tint: RPTheme.teal,
        action: #selector(sileoInstallerTapped(_:))
    )
    private lazy var openSileoButton: UIButton = makeFeatureButton(
        title: "Открыть Sileo",
        subtitle: "Запуск после установки",
        symbol: "play.circle.fill",
        tint: RPTheme.purple,
        action: #selector(openSileoTapped(_:))
    )
    private lazy var packagesButton: UIButton = makeFeatureButton(
        title: "Пакеты",
        subtitle: ".deb · зависимости",
        symbol: "shippingbox.fill",
        tint: RPTheme.warning,
        action: #selector(packageManagerTapped(_:))
    )
    private lazy var tweaksButton: UIButton = makeFeatureButton(
        title: "Твики",
        subtitle: "dylib · внедрение",
        symbol: "puzzlepiece.extension.fill",
        tint: RPTheme.purple,
        action: #selector(tweakManagerTapped(_:))
    )
    private lazy var verifyButton: UIButton = makeGlassButton(
        title: "Проверить ядро",
        symbol: "checkmark.seal",
        tint: RPTheme.accent,
        action: #selector(verifyTapped(_:))
    )
    private lazy var bootstrapButton: UIButton = makeGlassButton(
        title: "Проверить /var/jb",
        symbol: "shippingbox",
        tint: .label,
        action: #selector(bootstrapTapped(_:))
    )
    private lazy var shareLogsButton: UIButton = makeCompactButton(
        title: "Поделиться",
        symbol: "square.and.arrow.up",
        tint: .label,
        action: #selector(shareLogsTapped(_:))
    )
    private lazy var clearLogsButton: UIButton = makeCompactButton(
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
        label.text = "• Поддерживается iOS 27.0–27.2.1 (исправлено в 27.3 beta 1, 24C5037i).\n" +
            "• Первый холодный запуск требует Wi‑Fi: Terminus скачивает kernelcache и строит модели ANE — от десятков секунд до нескольких минут.\n" +
            "• Перед выходом из приложения нажимайте Stop: закрытие сокета carrier без krw_deinit может вызвать панику ядра.\n" +
            "• Это kernel read/write (Terminus), а не полный rootless-джейлбрейк."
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
        title = ""
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = RPTheme.background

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
        navigationController?.setNavigationBarHidden(true, animated: animated)
        refreshPassiveStatus()
        startStatusTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        statusTimer?.invalidate()
        statusTimer = nil
    }

    // MARK: - Styling

    private func makeFeatureButton(title: String,
                                   subtitle: String? = nil,
                                   symbol: String,
                                   tint: UIColor,
                                   style: RPFeatureButton.Style = .card,
                                   height: CGFloat = 96,
                                   action: Selector) -> UIButton {
        let button = RPFeatureButton(title: title, subtitle: subtitle, symbol: symbol,
                                     tint: tint, style: style, height: height)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func makeCompactButton(title: String, symbol: String, tint: UIColor,
                                   action: Selector) -> UIButton {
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
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func makeGlassButton(title: String, subtitle: String? = nil, symbol: String,
                                 tint: UIColor, prominent: Bool = false,
                                 action: Selector) -> UIButton {
        return RPUI.makeButton(title: title, subtitle: subtitle, symbol: symbol, tint: tint,
                               prominent: prominent, target: self, action: action)
    }

    private func makePageHeader() -> UIView {
        let eyebrow = UILabel()
        eyebrow.font = .systemFont(ofSize: 11, weight: .semibold)
        eyebrow.textColor = RPTheme.accent
        eyebrow.text = "RECPLAY STUDIO"

        let title = UILabel()
        title.font = .systemFont(ofSize: 32, weight: .bold)
        title.textColor = .label
        title.text = "Jailbreak Console"

        let subtitle = UILabel()
        subtitle.font = .systemFont(ofSize: 13, weight: .regular)
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        subtitle.text = "Terminus kernel R/W для iOS 27 · Sileo, пакеты и твики"

        let stack = UIStackView(arrangedSubviews: [eyebrow, title, subtitle])
        stack.axis = .vertical
        stack.spacing = 3
        stack.setCustomSpacing(2, after: eyebrow)
        return stack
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
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: RPTheme.pageInset),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -RPTheme.pageInset),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -RPTheme.pageInset * 2),
        ])

        // Start / Stop — две крупные плитки управления.
        let controlsRow = UIStackView(arrangedSubviews: [startButton, stopButton])
        controlsRow.axis = .horizontal
        controlsRow.spacing = 12
        controlsRow.distribution = .fillEqually

        // Инструменты — сетка 2×2.
        func makeToolsRow(_ left: UIButton, _ right: UIButton) -> UIStackView {
            let row = UIStackView(arrangedSubviews: [left, right])
            row.axis = .horizontal
            row.spacing = 12
            row.distribution = .fillEqually
            return row
        }

        let diagnosticsRow = UIStackView(arrangedSubviews: [verifyButton, bootstrapButton])
        diagnosticsRow.axis = .horizontal
        diagnosticsRow.spacing = 10
        diagnosticsRow.distribution = .fillEqually

        // Карточка «Важно».
        let warningIcon = RPIconBadge(symbol: "exclamationmark.triangle.fill", tint: RPTheme.warning, side: 28, pointSize: 13)
        let warningTitle = UILabel()
        warningTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        warningTitle.textColor = .label
        warningTitle.text = "Важно"
        let warningHeader = UIStackView(arrangedSubviews: [warningIcon, warningTitle])
        warningHeader.axis = .horizontal
        warningHeader.spacing = 10
        warningHeader.alignment = .center
        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        let warningStack = UIStackView(arrangedSubviews: [warningHeader, warningLabel])
        warningStack.axis = .vertical
        warningStack.spacing = 10
        warningStack.translatesAutoresizingMaskIntoConstraints = false
        warningCard.contentView.addSubview(warningStack)
        NSLayoutConstraint.activate([
            warningStack.topAnchor.constraint(equalTo: warningCard.contentView.topAnchor, constant: 16),
            warningStack.leadingAnchor.constraint(equalTo: warningCard.contentView.leadingAnchor, constant: 16),
            warningStack.trailingAnchor.constraint(equalTo: warningCard.contentView.trailingAnchor, constant: -16),
            warningStack.bottomAnchor.constraint(equalTo: warningCard.contentView.bottomAnchor, constant: -16),
        ])

        // Журнал: заголовок с действиями и консоль на внутренней поверхности.
        let logTitle = UILabel()
        logTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        logTitle.textColor = .label
        logTitle.text = "Журнал событий"
        let logHeader = UIStackView(arrangedSubviews: [logTitle, shareLogsButton, clearLogsButton])
        logHeader.axis = .horizontal
        logHeader.spacing = 8
        logHeader.alignment = .center
        logTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let logContainer = UIView()
        logContainer.backgroundColor = RPTheme.elevated
        logContainer.layer.cornerRadius = RPTheme.innerRadius
        logContainer.layer.cornerCurve = .continuous
        logContainer.layer.borderWidth = 1
        logContainer.layer.borderColor = RPTheme.stroke.cgColor
        logContainer.translatesAutoresizingMaskIntoConstraints = false
        logTextView.translatesAutoresizingMaskIntoConstraints = false
        logTextView.textColor = .label
        logContainer.addSubview(logTextView)
        NSLayoutConstraint.activate([
            logTextView.topAnchor.constraint(equalTo: logContainer.topAnchor, constant: 10),
            logTextView.leadingAnchor.constraint(equalTo: logContainer.leadingAnchor, constant: 10),
            logTextView.trailingAnchor.constraint(equalTo: logContainer.trailingAnchor, constant: -10),
            logTextView.bottomAnchor.constraint(equalTo: logContainer.bottomAnchor, constant: -10),
            logTextView.heightAnchor.constraint(equalToConstant: 200),
        ])

        let logStack = UIStackView(arrangedSubviews: [logHeader, logContainer])
        logStack.axis = .vertical
        logStack.spacing = 12
        logStack.translatesAutoresizingMaskIntoConstraints = false
        logCard.contentView.addSubview(logStack)
        NSLayoutConstraint.activate([
            logStack.topAnchor.constraint(equalTo: logCard.contentView.topAnchor, constant: 14),
            logStack.leadingAnchor.constraint(equalTo: logCard.contentView.leadingAnchor, constant: 14),
            logStack.trailingAnchor.constraint(equalTo: logCard.contentView.trailingAnchor, constant: -14),
            logStack.bottomAnchor.constraint(equalTo: logCard.contentView.bottomAnchor, constant: -14),
        ])

        let creditsTitle = RPUI.sectionHeader("Авторы")
        let creditsStack = RPUI.cardBodyStack([creditsTitle, creditsTextView], spacing: 8)
        creditsCard.contentView.addSubview(creditsStack)
        NSLayoutConstraint.activate([
            creditsStack.topAnchor.constraint(equalTo: creditsCard.contentView.topAnchor, constant: 14),
            creditsStack.leadingAnchor.constraint(equalTo: creditsCard.contentView.leadingAnchor, constant: 16),
            creditsStack.trailingAnchor.constraint(equalTo: creditsCard.contentView.trailingAnchor, constant: -16),
            creditsStack.bottomAnchor.constraint(equalTo: creditsCard.contentView.bottomAnchor, constant: -14),
        ])

        stackView.addArrangedSubview(makePageHeader())
        stackView.addArrangedSubview(deviceInfoCard)
        stackView.addArrangedSubview(statusView)
        stackView.addArrangedSubview(controlsRow)
        stackView.setCustomSpacing(24, after: controlsRow)
        stackView.addArrangedSubview(RPUI.sectionHeader("Инструменты"))
        stackView.addArrangedSubview(makeToolsRow(sileoButton, openSileoButton))
        stackView.addArrangedSubview(makeToolsRow(packagesButton, tweaksButton))
        stackView.setCustomSpacing(24, after: stackView.arrangedSubviews.last!)
        stackView.addArrangedSubview(RPUI.sectionHeader("Диагностика"))
        stackView.addArrangedSubview(diagnosticsRow)
        stackView.addArrangedSubview(warningCard)
        stackView.setCustomSpacing(24, after: warningCard)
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
            for line in SileoLauncher.prepareBundleForLaunch(atBundlePath: bundlePath) {
                DiagnosticsManager.shared.log("[Boot] \(line)")
            }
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
                        alert.addAction(UIAlertAction(title: "Респринг SpringBoard", style: .default) { [weak self] _ in
                            self?.jailbreakManager.stopKernelAccess { success in
                                guard success else {
                                    DiagnosticsManager.shared.log("[Boot] Респринг отменён: Terminus не остановлен.")
                                    return
                                }
                                if let error = RespringHelper.respring() {
                                    DiagnosticsManager.shared.log("[Boot] Респринг не выполнен: \(error)")
                                } else {
                                    DiagnosticsManager.shared.log("[Boot] Запрос респринга SpringBoard отправлен.")
                                }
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
    private var spinners: [Int: UIActivityIndicatorView] = [:]
    private var isInstalling = false

    private let resultLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = "Procursus bootstrap + Sileo 2.5.1 · установка в /var/jb"
        return label
    }()

    private lazy var installButton: UIButton = makeInstallerButton(
        title: "Установить Sileo",
        symbol: "arrow.down.circle.fill",
        tint: RPTheme.accent,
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
        view.backgroundColor = RPTheme.background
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
        return RPUI.makeButton(title: title, symbol: symbol, tint: tint,
                               prominent: prominent, target: self, action: action)
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: RPTheme.pageInset),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -RPTheme.pageInset),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -RPTheme.pageInset * 2),
        ])

        // Шапка пакета.
        let badge = RPIconBadge(symbol: "shippingbox.fill", tint: RPTheme.accent, side: 52, pointSize: 22)
        let infoTitle = UILabel()
        infoTitle.font = .systemFont(ofSize: 22, weight: .bold)
        infoTitle.textColor = .label
        infoTitle.text = "Sileo \(SileoInstaller.packageVersion)"

        let infoSubtitle = UILabel()
        infoSubtitle.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        infoSubtitle.textColor = .secondaryLabel
        infoSubtitle.numberOfLines = 0
        infoSubtitle.text = "\(SileoInstaller.packageIdentifier) · iphoneos-arm64"

        let titleStack = UIStackView(arrangedSubviews: [infoTitle, infoSubtitle])
        titleStack.axis = .vertical
        titleStack.spacing = 3
        let headerRow = UIStackView(arrangedSubviews: [badge, titleStack])
        headerRow.axis = .horizontal
        headerRow.spacing = 14
        headerRow.alignment = .center

        let infoNote = UILabel()
        infoNote.font = .systemFont(ofSize: 12, weight: .regular)
        infoNote.textColor = .secondaryLabel
        infoNote.numberOfLines = 0
        infoNote.text = "Rootless Procursus bootstrap с apt.procurs.us и официальный .deb Sileo 2.5.1. Установка в \(SileoInstaller.installRoot), при недоступности sandbox — в Documents/jbroot. После копирования cdhash добавляется в AMFI trust cache, приложение регистрируется в LaunchServices и выполняется респринг."

        let infoStack = RPUI.cardBodyStack([headerRow, infoNote], spacing: 12)
        infoCard.contentView.addSubview(infoStack)
        NSLayoutConstraint.activate([
            infoStack.topAnchor.constraint(equalTo: infoCard.contentView.topAnchor, constant: 16),
            infoStack.leadingAnchor.constraint(equalTo: infoCard.contentView.leadingAnchor, constant: 16),
            infoStack.trailingAnchor.constraint(equalTo: infoCard.contentView.trailingAnchor, constant: -16),
            infoStack.bottomAnchor.constraint(equalTo: infoCard.contentView.bottomAnchor, constant: -16),
        ])

        // Таймлайн этапов.
        let stepsHeader = RPUI.sectionHeader("Этапы установки", subtitle: "Шаги выполняются последовательно")
        stepsHeader.translatesAutoresizingMaskIntoConstraints = false
        let rows = SileoInstallStage.allCases.map { makeStepRow($0) }
        let stepsStack = UIStackView(arrangedSubviews: rows)
        stepsStack.axis = .vertical
        stepsStack.spacing = 16
        stepsStack.translatesAutoresizingMaskIntoConstraints = false
        let stepsContent = UIStackView(arrangedSubviews: [stepsHeader, stepsStack])
        stepsContent.axis = .vertical
        stepsContent.spacing = 14
        stepsContent.translatesAutoresizingMaskIntoConstraints = false
        stepsCard.contentView.addSubview(stepsContent)
        NSLayoutConstraint.activate([
            stepsContent.topAnchor.constraint(equalTo: stepsCard.contentView.topAnchor, constant: 16),
            stepsContent.leadingAnchor.constraint(equalTo: stepsCard.contentView.leadingAnchor, constant: 16),
            stepsContent.trailingAnchor.constraint(equalTo: stepsCard.contentView.trailingAnchor, constant: -16),
            stepsContent.bottomAnchor.constraint(equalTo: stepsCard.contentView.bottomAnchor, constant: -16),
        ])

        stackView.addArrangedSubview(infoCard)
        stackView.addArrangedSubview(stepsCard)
        stackView.addArrangedSubview(installButton)
        stackView.addArrangedSubview(resultLabel)
    }

    private func makeStepRow(_ stage: SileoInstallStage) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: "circle"))
        icon.tintColor = .tertiaryLabel
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = RPTheme.accent
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false

        let badge = UIView()
        badge.backgroundColor = RPTheme.subtleFill
        badge.layer.cornerRadius = 11
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        badge.addSubview(spinner)

        let title = UILabel()
        title.font = .systemFont(ofSize: 15, weight: .semibold)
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

        let row = UIStackView(arrangedSubviews: [badge, texts])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .top

        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 32),
            badge.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        statusLabels[stage.rawValue] = status
        iconViews[stage.rawValue] = icon
        spinners[stage.rawValue] = spinner
        return row
    }

    private func setStep(_ stage: SileoInstallStage, state: StepState, detail: String? = nil) {
        guard let status = statusLabels[stage.rawValue], let icon = iconViews[stage.rawValue] else { return }
        let spinner = spinners[stage.rawValue]
        switch state {
        case .idle:
            spinner?.stopAnimating()
            icon.isHidden = false
            icon.image = UIImage(systemName: "circle")
            icon.tintColor = .tertiaryLabel
            status.textColor = .secondaryLabel
            status.text = detail ?? "ожидание"
        case .running:
            icon.isHidden = true
            spinner?.startAnimating()
            status.textColor = RPTheme.accent
            status.text = detail ?? "выполняется…"
        case .done:
            spinner?.stopAnimating()
            icon.isHidden = false
            icon.image = UIImage(systemName: "checkmark.circle.fill")
            icon.tintColor = RPTheme.success
            status.textColor = .secondaryLabel
            status.text = detail ?? "готово"
        case .failed:
            spinner?.stopAnimating()
            icon.isHidden = false
            icon.image = UIImage(systemName: "xmark.octagon.fill")
            icon.tintColor = RPTheme.danger
            status.textColor = RPTheme.danger
            status.text = detail ?? "ошибка"
        }
        UIView.transition(with: status, duration: 0.2,
                          options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: nil)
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
                    for line in SileoLauncher.prepareBundleForLaunch(atBundlePath: bundlePath) {
                        DiagnosticsManager.shared.log("[Installer] \(line)")
                    }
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
        // Перед респрингом обязательно восстанавливаем очередь сокета-носителя:
        // SpringBoard/FrontBoard может завершить приложение во время респринга,
        // а закрытие carrier-сокета без krw_deinit паникует в sbflush.
        setStep(.respring, state: .running, detail: "остановка Terminus перед респрингом…")
        jailbreakManager.stopKernelAccess { [weak self] success in
            guard let self = self else { return }
            guard success else {
                let reason = self.jailbreakManager.lastErrorMessage ?? "ошибка krw_deinit"
                self.setStep(.respring, state: .failed, detail: reason)
                DiagnosticsManager.shared.log("[Installer] Респринг отменён: Terminus не остановлен (\(reason)).")
                self.finish(success: false, note: "Sileo установлен, но Terminus не остановлен перед респрингом: \(reason). Нажмите Stop и затем «Респринг SpringBoard».")
                return
            }
            self.setStep(.respring, state: .running, detail: "перезапуск SpringBoard…")
            if let error = RespringHelper.respring() {
                self.setStep(.respring, state: .failed, detail: error)
                DiagnosticsManager.shared.log("[Installer] Респринг не выполнен: \(error)")
                self.finish(success: false, note: "Sileo установлен, но респринг не удался — причина в шаге выше.")
            } else {
                self.setStep(.respring, state: .done, detail: "запрос респринга отправлен")
                DiagnosticsManager.shared.log("[Installer] Запрос респринга SpringBoard отправлен (SBSRelaunchAction / FBSSystemService).")
                self.finish(success: true, note: warning)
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

    /// Путь контейнера данных приложения через MobileContainerManager (как в uicache).
    /// Без контейнера LaunchServices/SpringBoard может отказаться запускать бандл.
    private static func ensureAppContainerPath(bundleIdentifier: String) -> String? {
        let framework = "/System/Library/PrivateFrameworks/MobileContainerManager.framework/MobileContainerManager"
        if NSClassFromString("MCMAppDataContainer") == nil {
            _ = dlopen(framework, RTLD_NOW)
        }
        guard let containerClass = NSClassFromString("MCMAppDataContainer") else { return nil }
        let selector = NSSelectorFromString("containerWithIdentifier:createIfNecessary:existed:error:")
        guard let method = class_getClassMethod(containerClass, selector) else { return nil }
        typealias ContainerFn = @convention(c) (AnyObject, Selector, NSString, Bool,
            UnsafeMutablePointer<ObjCBool>?, UnsafeMutablePointer<NSError?>?) -> Unmanaged<AnyObject>?
        let fn = unsafeBitCast(method_getImplementation(method), to: ContainerFn.self)
        guard let containerBox = fn(containerClass, selector, bundleIdentifier as NSString, true, nil, nil) else {
            return nil
        }
        let container = containerBox.takeUnretainedValue()
        let urlSelector = NSSelectorFromString("url")
        guard let urlMethod = class_getInstanceMethod(object_getClass(container), urlSelector) else { return nil }
        typealias UrlFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let urlFn = unsafeBitCast(method_getImplementation(urlMethod), to: UrlFn.self)
        guard let urlBox = urlFn(container, urlSelector),
              let url = urlBox.takeUnretainedValue() as? NSURL else { return nil }
        return url.path
    }

    private static func registerSelectorsList(_ workspaceClass: AnyClass) -> String {
        var names: [String] = []
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(workspaceClass, &count) else { return "" }
        defer { free(methods) }
        for index in 0..<Int(count) {
            let name = NSStringFromSelector(method_getName(methods[index]))
            if name.lowercased().contains("register") || name.lowercased().contains("install") {
                names.append(name)
            }
        }
        return names.sorted().prefix(24).joined(separator: ", ")
    }

    private static func registerAppOnce(atBundlePath bundlePath: String) -> String? {
        let (maybeClass, loadError) = loadWorkspaceClass()
        guard let workspaceClass = maybeClass else {
            return loadError ?? "LSApplicationWorkspace недоступен"
        }
        guard let bundle = Bundle(path: bundlePath) else {
            return "Бандл не читается: \(bundlePath)"
        }
        guard let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty else {
            return "В Info.plist нет CFBundleIdentifier"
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

        // Словарь регистрации в формате uicache (iOS 11+).
        let info = (NSDictionary(contentsOfFile: bundlePath + "/Info.plist") as? [String: Any]) ?? [:]
        let containerPath = ensureAppContainerPath(bundleIdentifier: bundleID)
        var dictionary: [String: Any] = [
            "ApplicationType": "System",
            "BundleNameIsLocalized": NSNumber(value: true),
            "CFBundleIdentifier": bundleID,
            "CompatibilityState": NSNumber(value: 0),
            "IsDeletable": NSNumber(value: false),
            "Path": bundlePath,
            "_LSBundlePlugins": [String: Any](),
        ]
        if let containerPath = containerPath { dictionary["Container"] = containerPath }
        if let version = info["CFBundleShortVersionString"] as? String {
            dictionary["CFBundleShortVersionString"] = version
        }
        if let build = info["CFBundleVersion"] as? String {
            dictionary["CFBundleVersion"] = build
        }

        var reasons: [String] = []
        var registered = false

        // 0. iOS 27: registerApplicationDictionary: deprecated; новый путь —
        // registerContainerizedApplicationWithInfoDictionaries:operationUUID:requestContext:saveObserver:registrationError:.
        let modernSelector = NSSelectorFromString("registerContainerizedApplicationWithInfoDictionaries:operationUUID:requestContext:saveObserver:registrationError:")
        if let method = class_getInstanceMethod(workspaceClass, modernSelector) {
            typealias ModernFn = @convention(c) (AnyObject, Selector, NSArray, NSUUID,
                AnyObject?, AnyObject?, UnsafeMutablePointer<NSError?>?) -> Unmanaged<AnyObject>?
            let fn = unsafeBitCast(method_getImplementation(method), to: ModernFn.self)
            var registrationError: NSError?
            let result: AnyObject? = withUnsafeMutablePointer(to: &registrationError) { pointer in
                fn(workspace, modernSelector, [dictionary] as NSArray, UUID() as NSUUID,
                   nil, nil, pointer)?.takeUnretainedValue()
            }
            if result != nil {
                registered = true
            } else {
                let detail = registrationError?.localizedDescription ?? "nil"
                reasons.append("registerContainerizedApplication... вернул nil (\(detail))")
            }
        } else {
            reasons.append("нет registerContainerizedApplicationWithInfoDictionaries:...")
        }

        // 1. registerApplicationDictionary: (основной путь uicache до iOS 27).
        let dictionarySelector = NSSelectorFromString("registerApplicationDictionary:")
        if !registered, let method = class_getInstanceMethod(workspaceClass, dictionarySelector) {
            typealias DictFn = @convention(c) (AnyObject, Selector, NSDictionary) -> Bool
            let fn = unsafeBitCast(method_getImplementation(method), to: DictFn.self)
            if fn(workspace, dictionarySelector, dictionary as NSDictionary) {
                registered = true
            } else {
                reasons.append("registerApplicationDictionary: вернул NO")
            }
        } else if !registered {
            reasons.append("нет registerApplicationDictionary:")
        }

        // 2. registerBundleWithInfo:options:type:progress: (новый путь iOS 17+).
        if !registered {
            let bundleInfoSelector = NSSelectorFromString("registerBundleWithInfo:options:type:progress:")
            if let method = class_getInstanceMethod(workspaceClass, bundleInfoSelector) {
                typealias InfoFn = @convention(c) (AnyObject, Selector, NSDictionary, NSDictionary, UInt64, AnyObject?) -> Bool
                let fn = unsafeBitCast(method_getImplementation(method), to: InfoFn.self)
                if fn(workspace, bundleInfoSelector, dictionary as NSDictionary, [:], 0, nil) {
                    registered = true
                } else {
                    reasons.append("registerBundleWithInfo:options:type:progress: вернул NO")
                }
            } else {
                reasons.append("нет registerBundleWithInfo:options:type:progress:")
            }
        }

        // 3. registerApplication: с NSURL на бандл.
        if !registered {
            let urlSelector = NSSelectorFromString("registerApplication:")
            if let method = class_getInstanceMethod(workspaceClass, urlSelector) {
                typealias UrlFn = @convention(c) (AnyObject, Selector, NSURL) -> Bool
                let fn = unsafeBitCast(method_getImplementation(method), to: UrlFn.self)
                let bundleURL = NSURL(fileURLWithPath: bundlePath, isDirectory: true)
                if fn(workspace, urlSelector, bundleURL) {
                    registered = true
                } else {
                    reasons.append("registerApplication: вернул NO")
                }
            } else {
                reasons.append("нет registerApplication:")
            }
        }

        // 4. Старый registerApplicationBundle: (на случай других версий iOS).
        if !registered {
            let registerSelector = NSSelectorFromString("registerApplicationBundle:")
            if let registerMethod = class_getInstanceMethod(workspaceClass, registerSelector) {
                typealias RegisterFn = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
                let registerFn = unsafeBitCast(method_getImplementation(registerMethod), to: RegisterFn.self)
                if registerFn(workspace, registerSelector, bundle) {
                    registered = true
                } else {
                    reasons.append("registerApplicationBundle: вернул NO")
                }
            } else {
                reasons.append("нет registerApplicationBundle:")
            }
        }

        guard registered else {
            let available = registerSelectorsList(workspaceClass)
            return reasons.joined(separator: "; ") + (available.isEmpty ? "" : " [есть: \(available)]")
        }

        // Сброс кэша иконок LaunchServices, если селектор присутствует в этой версии iOS.
        let invalidateSelector = NSSelectorFromString("invalidateIconCache:")
        if let invalidateMethod = class_getInstanceMethod(workspaceClass, invalidateSelector) {
            typealias InvalFn = @convention(c) (AnyObject, Selector, NSString) -> Bool
            let invalidateFn = unsafeBitCast(method_getImplementation(invalidateMethod), to: InvalFn.self)
            _ = invalidateFn(workspace, invalidateSelector, bundleID as NSString)
        } else {
            let oldInvalidateSelector = NSSelectorFromString("invalidateIconCache")
            if let invalidateMethod = class_getInstanceMethod(workspaceClass, oldInvalidateSelector) {
                typealias VoidFn = @convention(c) (AnyObject, Selector) -> Void
                let invalidateFn = unsafeBitCast(method_getImplementation(invalidateMethod), to: VoidFn.self)
                invalidateFn(workspace, oldInvalidateSelector)
            }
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
        view.backgroundColor = RPTheme.background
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
        return RPUI.makeButton(title: title, symbol: symbol, tint: tint,
                               prominent: prominent, target: self, action: action)
    }

    private func installCardContent(_ view: UIView, into card: GlassCardView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 16),
            view.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
            view.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -16),
        ])
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: RPTheme.pageInset),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -RPTheme.pageInset),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -RPTheme.pageInset * 2),
        ])

        let badge = RPIconBadge(symbol: "shippingbox.fill", tint: RPTheme.accent, side: 48, pointSize: 20)
        let infoTitle = UILabel()
        infoTitle.font = .systemFont(ofSize: 22, weight: .bold)
        infoTitle.textColor = .label
        infoTitle.text = "Менеджер пакетов"

        let titleStack = UIStackView(arrangedSubviews: [infoTitle])
        titleStack.axis = .vertical
        let headerRow = UIStackView(arrangedSubviews: [badge, titleStack])
        headerRow.axis = .horizontal
        headerRow.spacing = 12
        headerRow.alignment = .center

        let infoText = UILabel()
        infoText.font = .systemFont(ofSize: 12, weight: .regular)
        infoText.textColor = .secondaryLabel
        infoText.numberOfLines = 0
        infoText.text = "Импорт .deb из Files, проверка control и зависимостей, распаковка в корень Procursus bootstrap. Успех показывается только после реальной записи файлов."

        let infoStack = RPUI.cardBodyStack([headerRow, infoText, bootstrapLabel], spacing: 10)
        installCardContent(infoStack, into: infoCard)

        let selectedStack = RPUI.cardBodyStack([
            RPUI.sectionHeader("Выбранный пакет"),
            selectedTitleLabel,
            selectedDetailsLabel,
        ], spacing: 8)
        installCardContent(selectedStack, into: selectedCard)

        let installedContent = RPUI.cardBodyStack([
            RPUI.sectionHeader("Установленные пакеты"),
            installedStack,
        ], spacing: 12)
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
        details.text = "\(record.architecture) · \(record.files.count) файлов\n\(record.rootPath)"

        let texts = UIStackView(arrangedSubviews: [title, details])
        texts.axis = .vertical
        texts.spacing = 3

        let removeButton = UIButton(type: .system)
        var config: UIButton.Configuration = .glass()
        config.title = "Удалить"
        config.image = UIImage(systemName: "trash")
        config.imagePadding = 4
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
            return outgoing
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        removeButton.configuration = config
        removeButton.tintColor = RPTheme.danger
        removeButton.addAction(UIAction { [weak self] _ in
            self?.confirmRemove(record)
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [texts, removeButton])
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .center

        let box = UIView()
        box.backgroundColor = RPTheme.elevated
        box.layer.cornerRadius = RPTheme.innerRadius
        box.layer.cornerCurve = .continuous
        box.layer.borderWidth = 1
        box.layer.borderColor = RPTheme.stroke.cgColor
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
        ])
        return box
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

    /// У ad-hoc подписи без CMS должен быть выставлен флаг CS_ADHOC (0x2) в
    /// CodeDirectory; у Sileo 2.5.1 его нет, и AMFI/iOS 27 считает такую
    /// подпись невалидной ещё до проверки trust cache.
    static func ensureAdHocFlag(atBinary path: String) -> (ok: Bool, message: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return (false, "исполняемый файл не читается: \(path)")
        }
        guard data.count >= 32 else { return (false, "файл слишком мал для Mach-O") }
        func be32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            return data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian
            }
        }
        func le32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            return data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
            }
        }
        guard le32(0) == 0xFEEDFACF else { return (false, "не Mach-O 64-бит") }
        guard let ncmds = le32(16), let sizeofcmds = le32(20),
              ncmds > 0, ncmds < 8192, sizeofcmds > 0, 32 + Int(sizeofcmds) <= data.count else {
            return (false, "заголовок Mach-O повреждён")
        }
        var codeSignatureOffset: Int?
        var codeSignatureSize: Int?
        var offset = 32
        for _ in 0..<Int(ncmds) {
            guard let cmd = le32(offset), let cmdsize = le32(offset + 4), cmdsize >= 8 else { break }
            if cmd == 0x1D {
                guard let dataoff = le32(offset + 8), let datasize = le32(offset + 12) else { break }
                codeSignatureOffset = Int(dataoff)
                codeSignatureSize = Int(datasize)
                break
            }
            offset += Int(cmdsize)
        }
        guard let signatureOffset = codeSignatureOffset, let signatureSize = codeSignatureSize,
              signatureSize >= 12, signatureOffset + signatureSize <= data.count else {
            return (false, "нет LC_CODE_SIGNATURE")
        }
        guard be32(signatureOffset) == 0xFADE0CC0,
              let blobCount = be32(signatureOffset + 8) else {
            return (false, "SuperBlob подписи не распознан")
        }
        for index in 0..<Int(blobCount) {
            let entry = signatureOffset + 12 + index * 8
            guard let blobType = be32(entry), let blobOffset = be32(entry + 4) else { break }
            guard blobType == 0 else { continue }
            let blobStart = signatureOffset + Int(blobOffset)
            guard be32(blobStart) == 0xFADE0C02, let flags = be32(blobStart + 12) else {
                return (false, "CodeDirectory не распознан")
            }
            if flags & 0x2 != 0 {
                return (true, "CS_ADHOC уже выставлен")
            }
            let newFlags = flags | 0x2
            var encoded = newFlags.bigEndian
            var bytes = data
            withUnsafeBytes(of: &encoded) { raw in
                bytes.replaceSubrange((blobStart + 12)..<(blobStart + 16), with: raw)
            }
            do {
                try bytes.write(to: URL(fileURLWithPath: path), options: .atomic)
                return (true, "в CodeDirectory добавлен флаг CS_ADHOC")
            } catch {
                return (false, "не удалось записать \(path): \(error.localizedDescription)")
            }
        }
        return (false, "в подписи нет CodeDirectory (возможно, CMS-подпись не нужна)")
    }

    /// Подготовка бандла к запуску на стоковом iOS 27: выставить CS_ADHOC
    /// у главного бинарника и его dylib из /var/jb, если они ad-hoc.
    static func prepareBundleForLaunch(atBundlePath bundlePath: String) -> [String] {
        var messages: [String] = []
        if let executable = executablePath(atBundlePath: bundlePath) {
            let fix = ensureAdHocFlag(atBinary: executable)
            messages.append("CS_ADHOC: \(fix.message)")
            for dep in dependentDylibPaths(atBinary: executable) where dep.hasPrefix("/var/jb/") {
                let mapped = SileoInstaller.installRoot + "/" + String(dep.dropFirst("/var/jb/".count))
                if FileManager.default.fileExists(atPath: mapped) {
                    _ = ensureAdHocFlag(atBinary: mapped)
                }
            }
        }
        return messages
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
        // Собираем Sileo и все его rootless-dylib в один вызов: поиск и чтение
        // таблицы trust cache выполняются один раз, а не для каждой зависимости
        // (иначе шаг установки зависал на десятки секунд).
        var binaries: [(name: String, path: String)] = [(name: "Sileo", path: executable)]
        var depFailures: [String] = []
        let fm = FileManager.default
        for dep in dependentDylibPaths(atBinary: executable) {
            guard dep.hasPrefix("/var/jb/") else { continue }
            let mapped = SileoInstaller.installRoot + "/" + String(dep.dropFirst("/var/jb/".count))
            guard fm.fileExists(atPath: mapped) else { continue }
            let inspected = BinaryCodeSignature.inspect(binaryAt: mapped)
            if inspected.info != nil {
                binaries.append((name: dep, path: mapped))
            } else {
                depFailures.append("\(dep): \(inspected.error ?? "нет подписи")")
            }
        }
        let report = KernelTrustCache.add(binaries: binaries)
        for line in report.details {
            DiagnosticsManager.shared.log("[TrustCache] \(line)")
        }
        guard report.success else {
            let message = "trust cache не обновлён: \(report.error ?? "неизвестная ошибка")"
            DiagnosticsManager.shared.log("[TrustCache] \(message)")
            return (false, message)
        }
        let addedDeps = max(0, report.added.count - (report.added.contains("Sileo") ? 1 : 0))
        var message = report.added.contains("Sileo")
            ? "cdhash Sileo добавлен в trust cache ядра"
            : "cdhash Sileo уже был в trust cache ядра"
        if addedDeps > 0 {
            message += ", зависимостей добавлено: \(addedDeps)"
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
        for line in prepareBundleForLaunch(atBundlePath: bundlePath) {
            DiagnosticsManager.shared.log("[Sileo] \(line)")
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
                // Перед передачей фокуса Sileo останавливаем Terminus и
                // восстанавливаем очередь сокета-носителя: приложение уйдёт в
                // фон/может быть завершено системой, а активный carrier при
                // закрытии fd паникует ядро в sbflush.
                DispatchQueue.global(qos: .userInitiated).async {
                    let stopStatus = RPJKrwDeinit()
                    let stopFailed = stopStatus != 0
                    let stopDetail = stopFailed ? RPJKrwLastError() : ""
                    if stopFailed {
                        DiagnosticsManager.shared.log("[Sileo] krw_deinit перед запуском Sileo: код \(stopStatus), \(stopDetail)")
                    } else {
                        DiagnosticsManager.shared.log("[Sileo] Terminus остановлен перед запуском Sileo.")
                    }
                    DispatchQueue.main.async {
                        guard !stopFailed else {
                            completion(false, "Sileo зарегистрирован, но Terminus не остановлен перед запуском (код \(stopStatus)): \(stopDetail). Нажмите Stop и повторите, чтобы не получить панику ядра.")
                            return
                        }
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