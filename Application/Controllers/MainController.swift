import UIKit
import QuartzCore
import ObjectiveC
import Darwin

// MARK: - Haptics
// Короткая вибрация Taptic Engine на каждом шаге джейлбрейка; ошибка — два импульса.

enum HapticFeedback {
    private static let stepGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let errorGenerator = UIImpactFeedbackGenerator(style: .medium)

    static func stepStarted() {
        stepGenerator.prepare()
        stepGenerator.impactOccurred(intensity: 0.65)
    }

    static func errorOccurred() {
        errorGenerator.prepare()
        errorGenerator.impactOccurred(intensity: 0.9)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) {
            errorGenerator.impactOccurred(intensity: 0.9)
        }
    }
}

// MARK: - Light green dot mesh background
// Светло-зелёный фон с плавно движущейся 3D-сеткой из точек (перспективная
// проекция волны на плоскости). Рисование идёт на 30 к/с через CADisplayLink.

final class BlueDotMeshBackgroundView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private var gradientLayer: CAGradientLayer { layer as! CAGradientLayer }
    private let glowLayer = CAGradientLayer()
    private var displayLink: CADisplayLink?
    private var phase: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        displayLink?.invalidate()
    }

    private func configure() {
        isUserInteractionEnabled = false
        isOpaque = true
        backgroundColor = UIColor(red: 0.84, green: 0.97, blue: 0.87, alpha: 1)
        gradientLayer.colors = [
            UIColor(red: 0.88, green: 0.98, blue: 0.89, alpha: 1).cgColor,
            UIColor(red: 0.64, green: 0.92, blue: 0.72, alpha: 1).cgColor,
            UIColor(red: 0.42, green: 0.82, blue: 0.56, alpha: 1).cgColor,
        ]
        gradientLayer.locations = [0, 0.55, 1]
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)

        glowLayer.type = .radial
        glowLayer.colors = [
            UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.55).cgColor,
            UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0).cgColor,
        ]
        glowLayer.locations = [0, 1]
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glowLayer)
        contentMode = .redraw
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let glowSize = max(bounds.width, bounds.height) * 0.95
        glowLayer.frame = CGRect(x: bounds.midX - glowSize / 2,
                                 y: bounds.midY - glowSize / 2 - bounds.height * 0.12,
                                 width: glowSize, height: glowSize)
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopAnimating()
        } else {
            startAnimating()
        }
    }

    private func startAnimating() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimating() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        phase += CGFloat(min(link.duration, 1.0 / 24.0))
        if phase > 600 { phase -= 600 }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),
              bounds.width > 0, bounds.height > 0 else { return }
        let width = bounds.width
        let height = bounds.height
        let centerX = width / 2
        let centerY = height * 0.46
        let focal = Double(max(width, height)) * 0.98
        let columns = 20
        let rows = 26
        let spacing = 0.68
        let halfCols = Double(columns - 1) / 2
        let halfRows = Double(rows - 1) / 2
        let time = Double(phase)
        let sway = sin(time * 0.28) * 0.5
        let cosY = cos(sway)
        let sinY = sin(sway)
        let tilt = 0.98
        let cosX = cos(tilt)
        let sinX = sin(tilt)
        let camera = 22.0
        let baseColor = UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)

        context.setFillColor(UIColor.clear.cgColor)
        for row in 0..<rows {
            let z = (Double(row) - halfRows) * spacing
            for col in 0..<columns {
                let x = (Double(col) - halfCols) * spacing
                let wave = sin(x * 0.55 + time * 1.05) * 0.55
                    + cos(z * 0.48 - time * 0.82) * 0.45
                let y = wave * 0.75
                let y1 = y * cosX - z * sinX
                let z1 = y * sinX + z * cosX
                let x2 = x * cosY + z1 * sinY
                let z2 = -x * sinY + z1 * cosY
                let depth = z2 + camera
                guard depth > 2 else { continue }
                let scale = focal / depth
                let screenX = centerX + CGFloat(x2 * scale)
                let screenY = centerY + CGFloat(y1 * scale)
                guard screenX > -12, screenX < width + 12,
                      screenY > -12, screenY < height + 12 else { continue }
                let radius = CGFloat(max(0.7, min(3.1, 0.055 * scale)))
                let alpha = CGFloat(max(0.14, min(0.62, 0.64 - (depth - 12.0) * 0.022)))
                if radius > 1.55 {
                    let glowRadius = radius * 2.35
                    context.setFillColor(baseColor.withAlphaComponent(alpha * 0.16).cgColor)
                    context.fillEllipse(in: CGRect(x: screenX - glowRadius, y: screenY - glowRadius,
                                                   width: glowRadius * 2, height: glowRadius * 2))
                }
                context.setFillColor(baseColor.withAlphaComponent(alpha).cgColor)
                context.fillEllipse(in: CGRect(x: screenX - radius, y: screenY - radius,
                                               width: radius * 2, height: radius * 2))
            }
        }
    }
}

// MARK: - Main View Controller
// Простой экран в духе Dopamine: голубой фон с 3D-сеткой из точек, карточка
// устройства, одна большая кнопка Jailbreak (весь процесс автоматизирован),
// нативный Liquid Glass (UIGlassEffect и UIButton.Configuration.glass/prominentGlass),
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

    private let backgroundView = BlueDotMeshBackgroundView()
    private let statusView = JailbreakStatusView()
    private let deviceInfoCard = DeviceInfoCard()
    private let warningCard = GlassCardView()
    private let logCard = GlassCardView()
    private let creditsCard = GlassCardView()

    private lazy var jailbreakButton: UIButton = makeGlassButton(
        title: "Jailbreak",
        symbol: "lock.open.fill",
        tint: UIColor(red: 0.05, green: 0.30, blue: 0.16, alpha: 1),
        prominent: true,
        action: #selector(jailbreakTapped(_:))
    )
    private lazy var statusButton: UIButton = makeGlassButton(
        title: "Состояние",
        symbol: "speedometer",
        tint: .systemPurple,
        action: #selector(statusTapped(_:))
    )
    private lazy var readOnlyButton: UIButton = makeGlassButton(
        title: "Read-only",
        symbol: "memorychip",
        tint: .systemTeal,
        action: #selector(readOnlyTapped(_:))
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
    private lazy var removeJailbreakButton: UIButton = makeGlassButton(
        title: "Удалить джейлбрейк",
        symbol: "trash",
        tint: .systemRed,
        action: #selector(removeJailbreakTapped(_:))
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
            "• При уходе приложения в фон сессия ядра корректно завершается через krw_deinit автоматически.\n" +
            "• Кнопка Jailbreak ставит Procursus bootstrap, Sileo и добавляет их cdhash в trust cache; внедрение твиков пока не выполняется."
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
    private var lastUnsupportedState: Bool?
    private var isRemovingJailbreak = false
    private var isUnsupportedDevice = false

    private let heroIconView: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "lock.open.fill"))
        imageView.contentMode = .scaleAspectFit
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 54, weight: .semibold)
        imageView.tintColor = UIColor(red: 0.06, green: 0.38, blue: 0.20, alpha: 1)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    private let heroTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 34, weight: .heavy)
        label.textColor = UIColor(red: 0.04, green: 0.24, blue: 0.13, alpha: 1)
        label.textAlignment = .center
        label.text = "RecPlay"
        return label
    }()
    private let heroSubtitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.textColor = UIColor(red: 0.12, green: 0.36, blue: 0.22, alpha: 0.85)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = "Jailbreak"
        return label
    }()
    private let heroDeviceLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        label.textColor = UIColor(red: 0.14, green: 0.38, blue: 0.24, alpha: 0.72)
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()
    private let heroFootLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = UIColor(red: 0.14, green: 0.38, blue: 0.24, alpha: 0.62)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = "RecPlay Studio · Terminus"
        return label
    }()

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
        navigationItem.largeTitleDisplayMode = .never
        overrideUserInterfaceStyle = .light
        view.backgroundColor = UIColor(red: 0.84, green: 0.97, blue: 0.87, alpha: 1)

        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)
        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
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

    private func makeGlassButton(title: String, subtitle: String? = nil, symbol: String,
                                 tint: UIColor, prominent: Bool = false,
                                 action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.subtitle = subtitle
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: prominent ? 20 : 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: prominent ? 21 : 15, weight: .bold)
            return outgoing
        }
        if subtitle != nil {
            config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: prominent ? 12 : 11, weight: .medium)
                return outgoing
            }
        }

        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: prominent ? 70 : 50).isActive = true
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
        let nentroeStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.systemBlue,
            .link: URL(string: "https://t.me/nentroe") as Any,
            .paragraphStyle: paragraph,
        ]
        result.append(NSAttributedString(string: "@nentroe", attributes: nentroeStyle))
        result.append(NSAttributedString(string: " — компилятор\n", attributes: roleStyle))
        let chapezStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.systemBlue,
            .link: URL(string: "https://t.me/chapez") as Any,
            .paragraphStyle: paragraph,
        ]
        result.append(NSAttributedString(string: "@chapez", attributes: chapezStyle))
        result.append(NSAttributedString(string: " — разработчик\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "Telegram-канал: ", attributes: roleStyle))
        result.append(NSAttributedString(string: "t.me/recplaylive_official", attributes: channelLinkStyle))
        result.append(NSAttributedString(string: "\nСоздатель: ", attributes: roleStyle))
        result.append(NSAttributedString(string: "@recplay_official", attributes: authorLinkStyle))
        return result
    }

    private func setupLayout() {
        let heroStack = UIStackView(arrangedSubviews: [heroIconView, heroTitleLabel,
                                                       heroSubtitleLabel, heroDeviceLabel])
        heroStack.axis = .vertical
        heroStack.alignment = .center
        heroStack.spacing = 8
        heroStack.setCustomSpacing(18, after: heroIconView)
        heroStack.setCustomSpacing(4, after: heroTitleLabel)
        heroStack.translatesAutoresizingMaskIntoConstraints = false

        jailbreakButton.translatesAutoresizingMaskIntoConstraints = false
        heroFootLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(heroStack)
        view.addSubview(heroFootLabel)
        view.addSubview(jailbreakButton)

        NSLayoutConstraint.activate([
            heroIconView.widthAnchor.constraint(equalToConstant: 84),
            heroIconView.heightAnchor.constraint(equalToConstant: 84),

            heroStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            heroStack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -36),
            heroStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            heroStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

            jailbreakButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            jailbreakButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            jailbreakButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            jailbreakButton.heightAnchor.constraint(equalToConstant: 68),

            heroFootLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            heroFootLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            heroFootLabel.bottomAnchor.constraint(equalTo: jailbreakButton.topAnchor, constant: -16),
        ])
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
        heroDeviceLabel.text = "\(profile.machine) · iOS \(profile.iOSVersion) (\(profile.buildNumber))"
        updateJailbreakButton(profile: profile)

        guard !jailbreakManager.isBusy else { return }
        let ready = jailbreakManager.backend.isKernelReady
        statusView.configure(
            isJailbroken: ready,
            iOSVersion: profile.iOSVersion,
            buildNumber: profile.buildNumber,
            compatibilityText: profile.compatibility.localizedTitle
        )
    }

    private func updateJailbreakButton(profile: DeviceProfile) {
        let unsupported = profile.compatibility == .unsupported
        isUnsupportedDevice = unsupported
        let stateKey = unsupported
        if lastUnsupportedState == stateKey && jailbreakButton.configuration?.title != nil {
            jailbreakButton.isEnabled = !jailbreakManager.isBusy && !unsupported
            return
        }
        lastUnsupportedState = stateKey
        var config = jailbreakButton.configuration ?? .prominentGlass()
        config.title = unsupported ? "Unsupported" : "Jailbreak"
        config.subtitle = nil
        config.image = UIImage(systemName: unsupported ? "lock.slash.fill" : "lock.open.fill")
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: unsupported ? 21 : 23, weight: .bold)
            return outgoing
        }
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: 21, weight: .semibold)
        jailbreakButton.configuration = config
        jailbreakButton.tintColor = unsupported
            ? UIColor(red: 0.55, green: 0.26, blue: 0.03, alpha: 1)
            : UIColor(red: 0.05, green: 0.30, blue: 0.16, alpha: 1)
        heroIconView.image = UIImage(systemName: unsupported ? "lock.slash.fill" : "lock.open.fill")
        heroIconView.tintColor = unsupported
            ? UIColor(red: 0.55, green: 0.26, blue: 0.03, alpha: 1)
            : UIColor(red: 0.06, green: 0.38, blue: 0.20, alpha: 1)
        heroSubtitleLabel.text = unsupported ? "iOS \(profile.iOSVersion) не поддерживается" : "Jailbreak"
        jailbreakButton.isEnabled = !jailbreakManager.isBusy && !unsupported
    }

    private func updateButtons(busy: Bool) {
        jailbreakButton.isEnabled = !busy && !isUnsupportedDevice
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

    @objc private func jailbreakTapped(_ sender: UIButton) {
        let profile = jailbreakManager.backend.getDeviceProfile()
        if profile.compatibility == .unsupported {
            HapticFeedback.errorOccurred()
            showAlert(
                title: "Unsupported",
                message: "iOS \(profile.iOSVersion) (\(profile.buildNumber)) не поддерживается Terminus. " +
                    "Нужна iOS 27.0–27.2.1: в iOS 27.3 beta 1 (24C5037i) уязвимость закрыта."
            )
            return
        }
        HapticFeedback.stepStarted()
        let controller = SileoInstallerViewController(jailbreakManager: jailbreakManager, autoStart: true)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true)
    }

    @objc private func statusTapped(_ sender: UIButton) {
        let controller = StatusDashboardViewController(jailbreakManager: jailbreakManager)
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
    }

    @objc private func readOnlyTapped(_ sender: UIButton) {
        let controller = ReadOnlyDiagnosticsViewController(jailbreakManager: jailbreakManager)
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

    @objc private func removeJailbreakTapped(_ sender: UIButton) {
        guard !jailbreakManager.isBusy, !isRemovingJailbreak else { return }
        let alert = UIAlertController(
            title: "Удалить джейлбрейк?",
            message: "Будут удалены Procursus bootstrap и Sileo из \(SileoInstaller.installRoot) " +
                "или Documents/jbroot (если установлено туда). Остальные данные не затрагиваются.\n\n" +
                "Записи trust cache (Sileo, dpkg) остаются в силе до перезагрузки устройства.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
            self?.startRemoveJailbreak()
        })
        present(alert, animated: true)
    }

    private func startRemoveJailbreak() {
        guard !isRemovingJailbreak, !jailbreakManager.isBusy else { return }
        isRemovingJailbreak = true
        updateButtons(busy: true)
        DiagnosticsManager.shared.log("[Installer] Удаление джейлбрейка: Procursus bootstrap и Sileo…")
        let installer = SileoInstaller()
        installer.removeJailbreak(log: { line in
            DiagnosticsManager.shared.log("[Installer] \(line)")
        }, completion: { [weak self] outcome in
            guard let self = self else { return }
            self.isRemovingJailbreak = false
            self.updateButtons(busy: self.jailbreakManager.isBusy)
            let trustNote = "Записи trust cache (Sileo, dpkg) остаются в силе до перезагрузки устройства."
            let statusText = outcome.success ? "готово" : "с ошибками"
            DiagnosticsManager.shared.log("[Installer] Удаление: \(statusText) — \(outcome.message)")
            DiagnosticsManager.shared.log("[Installer] \(trustNote)")
            for error in outcome.errors {
                DiagnosticsManager.shared.log("[Installer] Ошибка удаления: \(error)")
            }
            let title: String
            if !outcome.errors.isEmpty {
                title = "Удаление завершено с ошибками"
            } else if outcome.filesDeleted == 0 && outcome.directoriesDeleted == 0 {
                title = "Удалять нечего"
            } else {
                title = "Джейлбрейк удалён"
            }
            let alert = UIAlertController(title: title,
                                          message: outcome.message + "\n\n" + trustNote,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        })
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



// MARK: - Smooth spinner
// Кольцо загрузки из гладкой линии: дуга с круглыми концами вращается
// линейно и без рывков (CABasicAnimation rotation.z).

final class SmoothSpinnerView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear
        isUserInteractionEnabled = false
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.lineWidth = 2.6
        shapeLayer.lineCap = .round
        shapeLayer.strokeStart = 0
        shapeLayer.strokeEnd = 0.72
        layer.addSublayer(shapeLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = shapeLayer.lineWidth / 2
        shapeLayer.frame = bounds
        shapeLayer.path = UIBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).cgPath
    }

    func start(color: UIColor) {
        shapeLayer.strokeColor = color.cgColor
        guard layer.animation(forKey: "spin") == nil else { return }
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0
        rotation.toValue = CGFloat.pi * 2
        rotation.duration = 0.9
        rotation.repeatCount = .infinity
        rotation.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(rotation, forKey: "spin")
    }

    func stop() {
        layer.removeAnimation(forKey: "spin")
    }
}

// MARK: - Stage Row View
// Строка этапа джейлбрейка: активный этап с гладким колесом загрузки,
// завершённый уходит вниз и становится тусклее.

final class JailbreakStageRowView: GlassCardView {
    private let spinner = SmoothSpinnerView()
    private let checkView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private(set) var isFailedState = false

    init(title: String, detail: String) {
        super.init(frame: .zero)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.widthAnchor.constraint(equalToConstant: 24).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: 24).isActive = true

        checkView.contentMode = .scaleAspectFit
        checkView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        checkView.translatesAutoresizingMaskIntoConstraints = false
        checkView.widthAnchor.constraint(equalToConstant: 24).isActive = true
        checkView.heightAnchor.constraint(equalToConstant: 24).isActive = true
        checkView.isHidden = true

        let indicator = UIView()
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.addSubview(spinner)
        indicator.addSubview(checkView)
        NSLayoutConstraint.activate([
            indicator.widthAnchor.constraint(equalToConstant: 24),
            indicator.heightAnchor.constraint(equalToConstant: 24),
            spinner.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
            checkView.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            checkView.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
        ])

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = UIColor(red: 0.04, green: 0.24, blue: 0.13, alpha: 1)
        titleLabel.numberOfLines = 0
        titleLabel.text = title

        detailLabel.font = .systemFont(ofSize: 12, weight: .medium)
        detailLabel.textColor = UIColor(red: 0.12, green: 0.36, blue: 0.22, alpha: 0.78)
        detailLabel.numberOfLines = 0
        detailLabel.text = detail

        let texts = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        texts.axis = .vertical
        texts.spacing = 2
        texts.alignment = .fill

        let row = UIStackView(arrangedSubviews: [indicator, texts])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyRunning(detail: String) {
        isFailedState = false
        spinner.isHidden = false
        checkView.isHidden = true
        spinner.start(color: UIColor(red: 0.06, green: 0.42, blue: 0.22, alpha: 1))
        detailLabel.text = detail
        detailLabel.textColor = UIColor(red: 0.12, green: 0.36, blue: 0.22, alpha: 0.82)
        alpha = 1
    }

    func applyDone(detail: String) {
        isFailedState = false
        spinner.stop()
        spinner.isHidden = true
        checkView.image = UIImage(systemName: "checkmark.circle.fill")
        checkView.tintColor = UIColor(red: 0.08, green: 0.48, blue: 0.24, alpha: 1)
        checkView.isHidden = false
        detailLabel.text = detail
        detailLabel.textColor = UIColor(red: 0.12, green: 0.36, blue: 0.22, alpha: 0.68)
    }

    func applyFailed(detail: String) {
        isFailedState = true
        spinner.stop()
        spinner.isHidden = true
        checkView.image = UIImage(systemName: "xmark.octagon.fill")
        checkView.tintColor = .systemRed
        checkView.isHidden = false
        detailLabel.text = detail
        detailLabel.textColor = .systemRed
        alpha = 1
    }
}

// MARK: - Sileo Installer View Controller
// Экран джейлбрейка в духе Dopamine: светло-зелёный фон, этапы выходят
// снизу из кнопки, активный этап показывает гладкое колесо загрузки,
// завершённый уходит вниз и тускнеет. Одна кнопка Jailbreak внизу.

final class SileoInstallerViewController: UIViewController {
    private enum StepState {
        case idle
        case running
        case done
        case failed
    }

    private let jailbreakManager: JailbreakManager
    private let installer = SileoInstaller()

    private let backgroundView = BlueDotMeshBackgroundView()
    private let scrollView = UIScrollView()
    private let stageListView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()
    private var stageRows: [Int: JailbreakStageRowView] = [:]
    private var currentRunningStage: Int?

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

    private let stepContentView = UIView()
    private let stepCaptionLabel = UILabel()
    private let stepIconView = UIImageView()
    private let stepTitleLabel = UILabel()
    private let stepDetailLabel = UILabel()
    private let stepProgressView = UIProgressView(progressViewStyle: .bar)

    private var stepStates: [Int: StepState] = [:]
    private var stepDetails: [Int: String] = [:]
    private var displayedStage: SileoInstallStage?
    private var displayedState: StepState = .idle
    private var transitionWorkItem: DispatchWorkItem?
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
        label.text = "Terminus → Procursus bootstrap → Sileo \(SileoInstaller.packageVersion) → trust cache"
        return label
    }()

    private lazy var installButton: UIButton = makeInstallerButton(
        title: "Jailbreak",
        symbol: "lock.open.fill",
        tint: UIColor(red: 0.05, green: 0.30, blue: 0.16, alpha: 1),
        prominent: true,
        action: #selector(installTapped)
    )
    private lazy var packagesButton: UIButton = makeInstallerButton(
        title: "Пакеты",
        symbol: "shippingbox",
        tint: .white,
        prominent: false,
        action: #selector(packagesTapped)
    )
    private lazy var shareLogButton: UIButton = makeInstallerButton(
        title: "Поделиться логом",
        symbol: "square.and.arrow.up",
        tint: .white,
        prominent: false,
        action: #selector(shareInstallerLogTapped(_:))
    )
    private lazy var checkInstallButton: UIButton = makeInstallerButton(
        title: "Проверить установку",
        symbol: "checkmark.shield",
        tint: .white,
        prominent: false,
        action: #selector(checkInstallationTapped)
    )
    private var isCheckingInstallation = false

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
        transitionWorkItem?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Jailbreak"
        overrideUserInterfaceStyle = .light
        view.backgroundColor = UIColor(red: 0.84, green: 0.97, blue: 0.87, alpha: 1)

        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)
        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        configureNavigationBar()
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(closeTapped))

        setupLayout()
        showIdlePlaceholder()
        refreshKernelStep()
        updateInstallButtonTitle()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !isInstalling {
            refreshKernelStep()
            refreshTrustAndProcessStatus()
            updateInstallButtonTitle()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoStart && !didAutoStart {
            didAutoStart = true
            automatedJailbreakStart()
        }
    }

    private func configureNavigationBar() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: UIColor(red: 0.04, green: 0.24, blue: 0.13, alpha: 1)]
        navigationController?.navigationBar.standardAppearance = appearance
        navigationController?.navigationBar.scrollEdgeAppearance = appearance
        navigationController?.navigationBar.compactAppearance = appearance
        navigationController?.navigationBar.tintColor = UIColor(red: 0.05, green: 0.30, blue: 0.16, alpha: 1)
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
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: prominent ? 21 : 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: prominent ? 23 : 17, weight: .bold)
            return outgoing
        }
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: prominent ? 68 : 54).isActive = true
        return button
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = .clear
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)
        scrollView.addSubview(stageListView)

        let profile = jailbreakManager.backend.getDeviceProfile()
        let headerIcon = UIImageView(image: UIImage(systemName: "lock.open.fill"))
        headerIcon.contentMode = .scaleAspectFit
        headerIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold)
        headerIcon.tintColor = UIColor(red: 0.06, green: 0.38, blue: 0.20, alpha: 1)
        headerIcon.translatesAutoresizingMaskIntoConstraints = false
        headerIcon.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let headerTitle = UILabel()
        headerTitle.font = .systemFont(ofSize: 26, weight: .heavy)
        headerTitle.textColor = UIColor(red: 0.04, green: 0.24, blue: 0.13, alpha: 1)
        headerTitle.textAlignment = .center
        headerTitle.text = "Jailbreak"

        let headerDevice = UILabel()
        headerDevice.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        headerDevice.textColor = UIColor(red: 0.14, green: 0.38, blue: 0.24, alpha: 0.72)
        headerDevice.textAlignment = .center
        headerDevice.text = "\(profile.machine) · iOS \(profile.iOSVersion) (\(profile.buildNumber))"

        let header = UIStackView(arrangedSubviews: [headerIcon, headerTitle, headerDevice])
        header.axis = .vertical
        header.alignment = .center
        header.spacing = 4
        header.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(header)

        resultLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        resultLabel.textColor = UIColor(red: 0.10, green: 0.34, blue: 0.20, alpha: 0.86)
        resultLabel.textAlignment = .center
        resultLabel.numberOfLines = 0
        resultLabel.text = "Procursus bootstrap · Sileo \(SileoInstaller.packageVersion)"
        resultLabel.translatesAutoresizingMaskIntoConstraints = false

        installButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(installButton)
        view.addSubview(resultLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: resultLabel.topAnchor, constant: -12),

            header.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            header.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),

            stageListView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 26),
            stageListView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            stageListView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            stageListView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),

            resultLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            resultLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            resultLabel.bottomAnchor.constraint(equalTo: installButton.topAnchor, constant: -12),

            installButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            installButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            installButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            installButton.heightAnchor.constraint(equalToConstant: 68),
        ])
    }

    // MARK: - Показ одного шага с плавной заменой

    private func defaultDetail(for state: StepState) -> String {
        switch state {
        case .idle: return "ожидание"
        case .running: return "выполняется…"
        case .done: return "готово"
        case .failed: return "ошибка"
        }
    }

    private func showIdlePlaceholder() {
        displayedStage = nil
        displayedState = .idle
        clearStageRail()
        resultLabel.text = "Procursus bootstrap · Sileo \(SileoInstaller.packageVersion)"
        resultLabel.textColor = UIColor(red: 0.10, green: 0.34, blue: 0.20, alpha: 0.86)
    }

    private func clearStageRail() {
        transitionWorkItem?.cancel()
        transitionWorkItem = nil
        currentRunningStage = nil
        for view in stageListView.arrangedSubviews {
            stageListView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        stageRows.removeAll()
    }

    private func clearShowcase() {
        clearStageRail()
        showIdlePlaceholder()
    }

    private func stageRailTitle(_ stage: SileoInstallStage) -> String {
        switch stage {
        case .kernel: return "Terminus"
        case .bootstrap: return "Procursus bootstrap"
        case .download: return "Подготовка Sileo"
        case .unpack: return "Распаковка Sileo"
        case .install: return "Установка Sileo"
        case .trustCache: return "Trust cache"
        case .respring: return "Респринг"
        case .launch: return "Запуск Sileo"
        }
    }

    private func setStep(_ stage: SileoInstallStage, state: StepState, detail: String? = nil) {
        let text = detail ?? defaultDetail(for: state)
        let raw = stage.rawValue
        stepStates[raw] = state
        stepDetails[raw] = text

        switch state {
        case .idle:
            if let row = stageRows.removeValue(forKey: raw) {
                if currentRunningStage == raw { currentRunningStage = nil }
                UIView.animate(withDuration: 0.22, animations: {
                    row.alpha = 0
                    row.transform = CGAffineTransform(translationX: 0, y: 24)
                }, completion: { _ in
                    self.stageListView.removeArrangedSubview(row)
                    row.removeFromSuperview()
                    self.updateStageDimming()
                })
            }
        case .running:
            if let existing = stageRows[raw] {
                existing.applyRunning(detail: text)
                currentRunningStage = raw
                updateStageDimming()
                return
            }
            let row = JailbreakStageRowView(title: stageRailTitle(stage), detail: text)
            row.applyRunning(detail: text)
            row.alpha = 0
            row.transform = CGAffineTransform(translationX: 0, y: 72)
                .scaledBy(x: 0.94, y: 0.94)
            stageRows[raw] = row
            currentRunningStage = raw
            stageListView.insertArrangedSubview(row, at: 0)
            stageListView.layoutIfNeeded()
            HapticFeedback.stepStarted()
            UIView.animate(withDuration: 0.46, delay: 0, usingSpringWithDamping: 0.82,
                           initialSpringVelocity: 0.30, options: [.allowUserInteraction]) {
                row.alpha = 1
                row.transform = .identity
                self.stageListView.layoutIfNeeded()
            } completion: { _ in
                self.updateStageDimming()
            }
            scrollView.setContentOffset(.zero, animated: true)
        case .done, .failed:
            let row: JailbreakStageRowView
            if let existing = stageRows[raw] {
                row = existing
            } else {
                row = JailbreakStageRowView(title: stageRailTitle(stage), detail: text)
                stageRows[raw] = row
                stageListView.insertArrangedSubview(row, at: 0)
            }
            if state == .done {
                row.applyDone(detail: text)
            } else {
                row.applyFailed(detail: text)
                HapticFeedback.errorOccurred()
            }
            if currentRunningStage == raw { currentRunningStage = nil }
            updateStageDimming()
        }
    }

    private func updateStageDimming() {
        for (index, view) in stageListView.arrangedSubviews.enumerated() {
            guard let row = view as? JailbreakStageRowView else { continue }
            let isCurrent = stageRows.first(where: { $0.value === row })?.key == currentRunningStage
            if isCurrent || row.isFailedState {
                row.alpha = 1
            } else {
                row.alpha = max(0.30, 0.58 - CGFloat(index) * 0.045)
            }
        }
    }

    private func schedulePresentation(stage: SileoInstallStage, state: StepState,
                                      detail: String, delay: TimeInterval) {
        transitionWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.transitionWorkItem = nil
            self.present(stage: stage, state: state, detail: detail)
        }
        transitionWorkItem = work
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            work.perform()
        }
    }

    private func present(stage: SileoInstallStage, state: StepState, detail: String) {
        if displayedStage == stage && displayedState == state {
            updateDetailOnly(detail)
            return
        }
        if state == .running { HapticFeedback.stepStarted() }
        if state == .failed { HapticFeedback.errorOccurred() }

        let animateIn: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.applyShowcase(stage: stage, state: state, detail: detail)
            self.stepContentView.transform = CGAffineTransform(translationX: 0, y: 16)
                .scaledBy(x: 0.96, y: 0.96)
            UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.82,
                           initialSpringVelocity: 0.35, options: [.allowUserInteraction]) {
                self.stepContentView.alpha = 1
                self.stepContentView.transform = .identity
            }
        }

        if displayedStage == nil || stepContentView.alpha < 0.05 {
            applyShowcase(stage: stage, state: state, detail: detail)
            stepContentView.alpha = 0
            stepContentView.transform = CGAffineTransform(translationX: 0, y: 16)
                .scaledBy(x: 0.96, y: 0.96)
            UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.82,
                           initialSpringVelocity: 0.35, options: [.allowUserInteraction]) {
                self.stepContentView.alpha = 1
                self.stepContentView.transform = .identity
            }
        } else {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
                self.stepContentView.alpha = 0
                self.stepContentView.transform = CGAffineTransform(translationX: 0, y: -14)
                    .scaledBy(x: 0.96, y: 0.96)
            } completion: { _ in
                animateIn()
            }
        }
    }

    private func applyShowcase(stage: SileoInstallStage, state: StepState, detail: String) {
        displayedStage = stage
        displayedState = state
        stepIconView.layer.removeAnimation(forKey: "pulse")
        let symbol: String
        let tint: UIColor
        let stateWord: String
        switch state {
        case .idle:
            symbol = "circle"
            tint = .secondaryLabel
            stateWord = "ОЖИДАНИЕ"
        case .running:
            symbol = "circle.dotted"
            tint = .systemCyan
            stateWord = "ВЫПОЛНЯЕТСЯ"
        case .done:
            symbol = "checkmark.circle.fill"
            tint = .systemGreen
            stateWord = "ГОТОВО"
        case .failed:
            symbol = "xmark.octagon.fill"
            tint = .systemRed
            stateWord = "ОШИБКА"
        }
        stepIconView.image = UIImage(systemName: symbol)
        stepIconView.tintColor = tint
        stepCaptionLabel.text = "ШАГ \(stage.rawValue + 1) ИЗ \(SileoInstallStage.allCases.count) · \(stateWord)"
        stepCaptionLabel.textColor = state == .failed ? .systemRed : .secondaryLabel
        stepTitleLabel.text = stage.title
        stepDetailLabel.text = detail
        stepDetailLabel.textColor = state == .failed ? .systemRed : .secondaryLabel

        if state == .running {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.45
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            stepIconView.layer.add(pulse, forKey: "pulse")
        }
        if let fraction = progressFraction(from: detail) {
            stepProgressView.isHidden = false
            stepProgressView.setProgress(fraction, animated: true)
        } else if state == .done {
            stepProgressView.isHidden = false
            stepProgressView.setProgress(1.0, animated: true)
        } else {
            stepProgressView.isHidden = true
        }
    }

    private func updateDetailOnly(_ detail: String) {
        stepDetailLabel.text = detail
        if let fraction = progressFraction(from: detail) {
            stepProgressView.isHidden = false
            stepProgressView.setProgress(fraction, animated: true)
        }
    }

    private func progressFraction(from detail: String) -> Float? {
        guard let percentIndex = detail.firstIndex(of: "%") else { return nil }
        let prefix = detail[..<percentIndex]
        var numberText = ""
        for ch in prefix.reversed() {
            if ch.isNumber {
                numberText = String(ch) + numberText
            } else {
                break
            }
        }
        guard let value = Float(numberText) else { return nil }
        return max(0, min(1, value / 100))
    }

    private func refreshKernelStep() {
        if jailbreakManager.backend.isKernelReady {
            setStep(.kernel, state: .done, detail: "Kernel R/W активен")
        } else if jailbreakManager.isBusy {
            setStep(.kernel, state: .running, detail: "Terminus запускается…")
        } else {
            setStep(.kernel, state: .idle, detail: "не запущена — нажмите Jailbreak")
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
        let currentLines = DiagnosticsManager.shared.getLogs()
        let previousLog = DiagnosticsManager.shared.previousSessionLog()
        guard !currentLines.isEmpty || previousLog != nil else {
            let alert = UIAlertController(
                title: "Журнал установки пуст",
                message: "Запустите джейлбрейк — шаги, cdhash, trust cache, респринг и запуск появятся в журнале и в файле Documents/RecPlayLogs.",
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
            var body = header + "\n"
            if let previousLog = previousLog {
                body += "--- предыдущий запуск (до перезагрузки) ---\n" + previousLog
                if !previousLog.hasSuffix("\n") { body += "\n" }
            }
            if !currentLines.isEmpty {
                body += "--- текущий запуск ---\n" + currentLines.joined(separator: "\n") + "\n"
            }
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

    // MARK: - Проверка и восстановление установки

    @objc private func checkInstallationTapped() {
        guard !isInstalling else {
            let alert = UIAlertController(title: "Проверка установки",
                                          message: "Дождитесь завершения установки и повторите проверку.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        guard !isCheckingInstallation else { return }
        isCheckingInstallation = true
        checkInstallButton.isEnabled = false
        installButton.isEnabled = false
        DiagnosticsManager.shared.log("[Installer] Проверка установки…")
        let installer = self.installer
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = installer.checkInstallation()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isCheckingInstallation = false
                self.checkInstallButton.isEnabled = true
                self.installButton.isEnabled = !self.isInstalling
                self.updateInstallButtonTitle()
                self.showInstallCheckReport(report)
            }
        }
    }

    private func showInstallCheckReport(_ report: SileoInstaller.InstallCheckReport) {
        let passedCount = report.items.filter { $0.passed }.count
        var messageLines: [String] = []
        for item in report.items {
            let status = item.passed ? "OK" : "ОШИБКА"
            DiagnosticsManager.shared.log("[Installer] Проверка: \(item.title) — \(status): \(item.detail)")
            messageLines.append("\(status) · \(item.title)\n\(item.detail)")
        }
        DiagnosticsManager.shared.log("[Installer] Проверка завершена: пройдено \(passedCount) из \(report.items.count); нехватка файлов: \(report.needsRestore ? "да" : "нет")")

        if report.needsRestore {
            if report.canRestore {
                messageLines.append("Не хватает файлов: их можно восстановить из уже скачанных архива bootstrap и .deb без повторной загрузки.")
            } else if let note = report.missingArchivesNote {
                messageLines.append("Восстановить без повторной загрузки нельзя: \(note).")
            }
        } else if passedCount == report.items.count {
            messageLines.append("Установка в порядке.")
        }

        resultLabel.textColor = passedCount == report.items.count ? .systemGreen : .systemOrange
        resultLabel.text = "Проверка установки: пройдено \(passedCount) из \(report.items.count) пунктов. Подробности в журнале."

        let alert = UIAlertController(title: "Проверка установки",
                                      message: messageLines.joined(separator: "\n\n"),
                                      preferredStyle: .alert)
        if report.canRestore {
            alert.addAction(UIAlertAction(title: "Восстановить", style: .default) { [weak self] _ in
                self?.startRestoreInstallation(report)
            })
        }
        alert.addAction(UIAlertAction(title: "Закрыть", style: .cancel))
        present(alert, animated: true)
    }

    private func startRestoreInstallation(_ report: SileoInstaller.InstallCheckReport) {
        guard !isInstalling, !isCheckingInstallation else { return }
        isCheckingInstallation = true
        checkInstallButton.isEnabled = false
        installButton.isEnabled = false
        resultLabel.textColor = .secondaryLabel
        resultLabel.text = "Восстановление установки из скачанных архивов…"
        if let note = report.missingArchivesNote {
            DiagnosticsManager.shared.log("[Installer] Восстановление: недоступно без загрузки — \(note)")
        }
        DiagnosticsManager.shared.log("[Installer] Восстановление установки из скачанных архивов…")
        installer.restoreInstallation(from: report, log: { line in
            DiagnosticsManager.shared.log("[Installer] \(line)")
        }, completion: { [weak self] outcome in
            guard let self = self else { return }
            self.isCheckingInstallation = false
            self.checkInstallButton.isEnabled = true
            self.installButton.isEnabled = !self.isInstalling
            self.updateInstallButtonTitle()
            DiagnosticsManager.shared.log("[Installer] Восстановление: \(outcome.success ? "готово" : "ошибка") — \(outcome.message)")
            self.resultLabel.textColor = outcome.success ? .systemGreen : .systemOrange
            self.resultLabel.text = outcome.message
            let alert = UIAlertController(title: outcome.success ? "Установка восстановлена" : "Восстановление не удалось",
                                          message: outcome.message,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        })
    }

    @objc private func installTapped() {
        guard !isInstalling else { return }
        automatedJailbreakStart()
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
        DiagnosticsManager.shared.log("[Installer] beginInstall: kernel_ready=\(jailbreakManager.backend.isKernelReady), bootstrap_installed=\(installer.isBootstrapInstalled()), root=\(SileoInstaller.installRoot)")
        if let sileoRoot = installer.installedSileoRoot(),
           installer.isBootstrapInstalled() || sileoRoot != SileoInstaller.installRoot {
            DiagnosticsManager.shared.log("[Installer] Обнаружен установленный Sileo в \(sileoRoot) — выполненные шаги пропускаются.")
            resumeFromInstalled(sileoRoot: sileoRoot)
            return
        }
        startBootstrap()
    }

    /// Кнопка всегда называется «Jailbreak»: если часть шагов уже выполнена,
    /// нажатие продолжит с недостающего этапа.
    private func updateInstallButtonTitle() {
        guard !isInstalling else { return }
        if var config = installButton.configuration, config.title != "Jailbreak" {
            config.title = "Jailbreak"
            installButton.configuration = config
        }
        installButton.isEnabled = true
    }

    /// Продолжение после сбоя: Sileo.app уже установлен — пропускаем загрузку и
    /// распаковку, отмечаем выполненные шаги и переходим к недостающему (trust cache).
    private func resumeFromInstalled(sileoRoot: String) {
        let systemRoot = (sileoRoot == SileoInstaller.installRoot)
        setStep(.bootstrap, state: .done, detail: "уже установлено: \(SileoInstaller.installRoot)/usr/bin/dpkg")
        setStep(.download, state: .done, detail: "уже установлено: Sileo.app в \(sileoRoot)")
        setStep(.unpack, state: .done, detail: "уже установлено")
        setStep(.install, state: .done, detail: "Sileo.app в \(sileoRoot)")
        DiagnosticsManager.shared.log("[Installer] Продолжение после сбоя: Sileo уже установлен в \(sileoRoot) — загрузка и распаковка пропущены.")
        if systemRoot {
            let bundlePath = "\(SileoInstaller.installRoot)/Applications/Sileo.app"
            if let registerError = RespringHelper.registerApp(atBundlePath: bundlePath) {
                DiagnosticsManager.shared.log("[Installer] uicache: \(registerError)")
            } else {
                DiagnosticsManager.shared.log("[Installer] uicache: Sileo.app зарегистрирован в LaunchServices.")
            }
            checkTrustCacheOrAdd(systemRoot: sileoRoot)
        } else {
            setStep(.trustCache, state: .idle, detail: "не применяется: Sileo в Documents/jbroot")
            setStep(.respring, state: .done, detail: "не требуется: Sileo в контейнере приложения")
            setStep(.launch, state: .idle, detail: "запуск Sileo возможен только из /var/jb")
            finish(success: true, note: "Sileo уже установлен в Documents/jbroot — повторная загрузка не потребовалась.")
        }
    }

    /// Проверяет trust cache перед повторной установкой: если cdhash Sileo и dpkg
    /// уже доверены, шаг считается выполненным и установка завершается без записи.
    private func checkTrustCacheOrAdd(systemRoot: String) {
        let sileoBinary = "\(systemRoot)/Applications/Sileo.app/Sileo"
        let dpkgBinary = "\(systemRoot)/usr/bin/dpkg"
        setStep(.trustCache, state: .running, detail: "проверка cdhash Sileo и dpkg в trust cache…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = KernelTrustCache.checkTrust(binaries: [
                (name: "Sileo", path: sileoBinary),
                (name: "dpkg", path: dpkgBinary),
            ])
            DispatchQueue.main.async {
                guard let self = self else { return }
                if report.success {
                    self.setStep(.trustCache, state: .done, detail: "уже доверены: Sileo, dpkg")
                    DiagnosticsManager.shared.log("[Installer] Продолжение: cdhash Sileo и dpkg уже в trust cache, запись не требуется.")
                    self.finishAllDone()
                } else {
                    self.startTrustCache()
                }
            }
        }
    }

    /// Всё уже установлено: показываем итог и сразу открываем Sileo.
    private func finishAllDone() {
        isInstalling = false
        installButton.isEnabled = true
        updateInstallButtonTitle()
        setStep(.respring, state: .idle, detail: "не требуется: всё уже установлено")
        setStep(.launch, state: .idle, detail: "Sileo готов к запуску")
        resultLabel.textColor = UIColor(red: 0.08, green: 0.42, blue: 0.22, alpha: 1)
        resultLabel.text = "Всё уже установлено: bootstrap, Sileo и trust cache на месте."
        DiagnosticsManager.shared.log("[Installer] Всё уже установлено — открываю Sileo.")
        openInstalledSileo()
    }

    private func openInstalledSileo() {
        if let error = RespringHelper.openApp(bundleIdentifier: SileoInstaller.appBundleIdentifier) {
            resultLabel.textColor = .systemOrange
            resultLabel.text = "Sileo не открылся: \(error)"
            DiagnosticsManager.shared.log("[Installer] Sileo не открылся: \(error)")
            return
        }
        DiagnosticsManager.shared.log("[Installer] Sileo: запрос запуска отправлен (LSApplicationWorkspace).")
        pollSileoProcess(attemptsLeft: 12)
    }

    private func startBootstrap() {
        if installer.isBootstrapInstalled() {
            setStep(.bootstrap, state: .done, detail: "уже установлен: \(SileoInstaller.installRoot)/usr/bin/dpkg")
            DiagnosticsManager.shared.log("[Installer] Procursus bootstrap уже установлен в \(SileoInstaller.installRoot).")
            startSileoDownload()
            return
        }
        setStep(.bootstrap, state: .running, detail: "подготовка Procursus bootstrap…")
        DiagnosticsManager.shared.log("[Installer] Подготовка Procursus bootstrap \(SileoInstaller.bootstrapVersion)…")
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
        setStep(.download, state: .running, detail: "подготовка встроенного .deb…")
        DiagnosticsManager.shared.log("[Installer] Подготовка \(SileoInstaller.packageIdentifier) \(SileoInstaller.packageVersion) из встроенного пакета…")

        var lastLoggedPercent = -10
        installer.downloadPackage(progress: { [weak self] value in
            self?.setStep(.download, state: .running, detail: String(format: "%.0f%%", value * 100))
            let percent = Int((value * 100).rounded())
            if percent >= lastLoggedPercent + 10 {
                lastLoggedPercent = percent
                DiagnosticsManager.shared.log("[Installer] Sileo: загрузка \(percent)%")
            }
        }, completion: { [weak self] url, error in
            guard let self = self else { return }
            guard let debURL = url else {
                self.setStep(.download, state: .failed, detail: error ?? "ошибка загрузки")
                DiagnosticsManager.shared.log("[Installer] Загрузка не удалась: \(error ?? "?")")
                self.finish(success: false)
                return
            }
            self.setStep(.download, state: .done, detail: "файл сохранён")
            var sizeText = "размер неизвестен"
            if let attrs = try? FileManager.default.attributesOfItem(atPath: debURL.path),
               let bytes = attrs[.size] as? NSNumber {
                sizeText = "\(bytes.intValue) байт"
            }
            DiagnosticsManager.shared.log("[Installer] Sileo: .deb скачан и проверен (\(sizeText))")
            self.startUnpack(debURL)
        })
    }

    private func startUnpack(_ debURL: URL) {
        setStep(.unpack, state: .running, detail: "разбор ar и tar…")
        DiagnosticsManager.shared.log("[Installer] Sileo: разбор ar-контейнера и распаковка data.tar…")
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
            DiagnosticsManager.shared.log("[Installer] Sileo: data.tar распакован в staging")
            self.startInstall(stagingDir)
        })
    }

    private func startInstall(_ stagingDir: URL) {
        setStep(.install, state: .running, detail: "копирование в \(SileoInstaller.installRoot)…")
        DiagnosticsManager.shared.log("[Installer] Sileo: копирование в \(SileoInstaller.installRoot)…")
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

    /// После успешной установки и джейлбрейка сразу делает респринг и открывает
    /// Sileo, без лишних диалогов и второй кнопки.
    private func promptRespringAfterSuccess() {
        DiagnosticsManager.shared.log("[Installer] Установка завершена — выполняю респринг и запуск Sileo.")
        startRespring()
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
            let bundleID = SileoInstaller.appBundleIdentifier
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
        } else if let detail = stepDetails[SileoInstallStage.launch.rawValue],
                  detail.hasPrefix("Sileo запущен") {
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
        updateInstallButtonTitle()
        DiagnosticsUploader.upload(reason: success ? "install-finished" : "install-incomplete")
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



// MARK: - Read-only diagnostics screen
// Экран «Read-only»: показывает read-only сегменты образов ядра (__TEXT,
// __TEXT_EXEC, __DATA_CONST и т.п.) и кандидатов trust cache с меткой
// writable / read-only. Данные берутся только из активной сессии Terminus.

final class ReadOnlyDiagnosticsViewController: UIViewController {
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
    private let summaryLabel = UILabel()
    private let detailLabel = UILabel()
    private let resultsStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .fill
        return stack
    }()
    private let footerLabel = UILabel()

    private lazy var refreshButton: UIButton = makeReadOnlyButton(
        title: "Обновить",
        symbol: "arrow.clockwise",
        tint: .systemBlue,
        prominent: true,
        action: #selector(refreshTapped(_:))
    )
    private lazy var copyButton: UIButton = makeReadOnlyButton(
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
        title = "Read-only"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(closeTapped))
        setupLayout()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    // MARK: - Layout

    private func makeReadOnlyButton(title: String, symbol: String, tint: UIColor,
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

        let headerTitle = UILabel()
        headerTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        headerTitle.textColor = .secondaryLabel
        headerTitle.text = "ЗАЩИТА ПАМЯТИ ОТ ЗАПИСИ"

        summaryLabel.font = .systemFont(ofSize: 20, weight: .bold)
        summaryLabel.textColor = .label
        summaryLabel.numberOfLines = 0
        summaryLabel.text = "Проверка…"

        detailLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        detailLabel.text = "…"

        let headerStack = UIStackView(arrangedSubviews: [headerTitle, summaryLabel, detailLabel])
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerCard.contentView.addSubview(headerStack)
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: headerCard.contentView.topAnchor, constant: 16),
            headerStack.leadingAnchor.constraint(equalTo: headerCard.contentView.leadingAnchor, constant: 18),
            headerStack.trailingAnchor.constraint(equalTo: headerCard.contentView.trailingAnchor, constant: -18),
            headerStack.bottomAnchor.constraint(equalTo: headerCard.contentView.bottomAnchor, constant: -16),
        ])

        footerLabel.font = .systemFont(ofSize: 12, weight: .regular)
        footerLabel.textColor = .secondaryLabel
        footerLabel.numberOfLines = 0
        footerLabel.textAlignment = .center
        footerLabel.text = "Проверка не выполнялась."

        stackView.addArrangedSubview(headerCard)
        stackView.addArrangedSubview(resultsStack)
        stackView.addArrangedSubview(refreshButton)
        stackView.addArrangedSubview(copyButton)
        stackView.addArrangedSubview(footerLabel)
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func refreshTapped(_ sender: UIButton) {
        refresh()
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

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshButton.isEnabled = false
        summaryLabel.text = "Проверка…"
        summaryLabel.textColor = .secondaryLabel
        footerLabel.text = "Чтение образов ядра…"
        footerLabel.textColor = .secondaryLabel

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = KernelTrustCache.readOnlyDiagnostics()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRefreshing = false
                self.refreshButton.isEnabled = true
                self.apply(report)
            }
        }
    }

    private func apply(_ report: KernelTrustCache.ReadOnlyReport) {
        for view in resultsStack.arrangedSubviews {
            resultsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let stamp = Self.timestamp()
        var lines: [String] = []
        lines.append("RecPlayJailbreak — Read-only отчёт (\(stamp))")

        if !report.kernelReady {
            summaryLabel.text = "Сессия Terminus не активна"
            summaryLabel.textColor = .systemOrange
            detailLabel.text = report.error ?? "Данные недоступны без Kernel R/W"
            lines.append("Сессия Terminus не активна")
            resultsStack.addArrangedSubview(makeInfoCard(
                title: "Нет данных",
                text: "Запустите Terminus (Jailbreak), затем вернитесь на этот экран.",
                color: .secondaryLabel))
            latestReport = lines.joined(separator: "\n")
            footerLabel.text = "Обновлено: \(stamp). Сессия Terminus не активна."
            footerLabel.textColor = .secondaryLabel
            return
        }

        if let error = report.error {
            summaryLabel.text = "Карта образов недоступна"
            summaryLabel.textColor = .systemOrange
            detailLabel.text = error
            lines.append("Ошибка: \(error)")
            latestReport = lines.joined(separator: "\n")
            footerLabel.text = "Обновлено: \(stamp). Карта образов недоступна."
            footerLabel.textColor = .secondaryLabel
            return
        }

        let segCount = report.readOnlySegments.count
        let writableCandidates = report.candidates.filter { $0.readOnlyReason == nil }.count
        summaryLabel.text = "Запись в read-only защищена"
        summaryLabel.textColor = .systemGreen
        let zoneSuffix: String
        if let zone = report.zoneReadOnly {
            zoneSuffix = String(format: " · RO-зона zone map: 0x%llx–0x%llx", zone.lowerBound, zone.upperBound)
        } else {
            zoneSuffix = ""
        }
        detailLabel.text = "Образов ядра: \(report.imagesCount) · read-only сегментов: \(segCount) · writable trust cache: \(writableCandidates) из \(report.candidates.count)\(zoneSuffix)"
        lines.append("Образов ядра: \(report.imagesCount)")
        lines.append("Read-only сегментов: \(segCount)")
        if let zone = report.zoneReadOnly {
            lines.append(String(format: "RO-зона zone map: 0x%llx–0x%llx (proc_ro, ucred)", zone.lowerBound, zone.upperBound))
            let range = String(format: "0x%llx  +0x%llx", zone.lowerBound, zone.upperBound - zone.lowerBound)
            resultsStack.addArrangedSubview(makeSegmentCard(title: "zone map: RO-подкарта (proc_ro, ucred)", range: range))
        }
        lines.append("Кандидатов trust cache: \(report.candidates.count), writable: \(writableCandidates)")

        if report.readOnlySegments.isEmpty {
            resultsStack.addArrangedSubview(makeInfoCard(title: "Read-only сегменты",
                                                         text: "Не найдено ни одного read-only сегмента.",
                                                         color: .secondaryLabel))
        } else {
            for segment in report.readOnlySegments {
                let title = "\(segment.image):\(segment.name)"
                let range = String(format: "0x%llx  +0x%llx", segment.start, segment.size)
                resultsStack.addArrangedSubview(makeSegmentCard(title: title, range: range))
                lines.append("[read-only] \(title) \(range)")
            }
        }

        if report.candidates.isEmpty {
            resultsStack.addArrangedSubview(makeInfoCard(title: "Кандидаты trust cache",
                                                         text: "Кандидаты не найдены.",
                                                         color: .secondaryLabel))
        } else {
            for candidate in report.candidates {
                let title = String(format: "0x%llx", candidate.address)
                if let reason = candidate.readOnlyReason {
                    let detail = "read-only: \(reason) · \(candidate.source)"
                    resultsStack.addArrangedSubview(makeInfoCard(title: title, text: detail, color: .systemOrange))
                    lines.append("[read-only] trust cache \(title) — \(detail)")
                } else {
                    let detail = "writable · \(candidate.source)"
                    resultsStack.addArrangedSubview(makeInfoCard(title: title, text: detail, color: .systemGreen))
                    lines.append("[writable] trust cache \(title) — \(detail)")
                }
            }
        }

        latestReport = lines.joined(separator: "\n")
        footerLabel.text = "Обновлено: \(stamp). Данные считаны с ядра (read-only guard)."
        footerLabel.textColor = .secondaryLabel
    }

    private func makeSegmentCard(title: String, range: String) -> GlassCardView {
        let card = GlassCardView()
        let titleLabel = UILabel()
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.text = title

        let rangeLabel = UILabel()
        rangeLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        rangeLabel.textColor = .systemOrange
        rangeLabel.numberOfLines = 0
        rangeLabel.text = range

        let stack = UIStackView(arrangedSubviews: [titleLabel, rangeLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -12),
        ])
        return card
    }

    private func makeInfoCard(title: String, text: String, color: UIColor) -> GlassCardView {
        let card = GlassCardView()
        let titleLabel = UILabel()
        titleLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.text = title

        let textLabel = UILabel()
        textLabel.font = .systemFont(ofSize: 12, weight: .regular)
        textLabel.textColor = color
        textLabel.numberOfLines = 0
        textLabel.text = text

        let stack = UIStackView(arrangedSubviews: [titleLabel, textLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -12),
        ])
        return card
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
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
