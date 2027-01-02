import UIKit

// MARK: - RecPlay Design System
// Единая система оформления: спокойные системные поверхности, скруглённые
// карточки с тонкой обводкой, один акцентный цвет и понятная типографика.

enum RPTheme {
    /// Основной акцент интерфейса (адаптивный синий).
    static let accent = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.42, green: 0.68, blue: 1.00, alpha: 1)
            : UIColor(red: 0.10, green: 0.40, blue: 0.92, alpha: 1)
    }
    static let success = UIColor.systemGreen
    static let warning = UIColor.systemOrange
    static let danger = UIColor.systemRed
    static let purple = UIColor.systemPurple
    static let teal = UIColor.systemTeal

    static let background = UIColor.systemGroupedBackground
    static let card = UIColor.secondarySystemGroupedBackground
    static let elevated = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.16, alpha: 1)
            : UIColor(white: 0.96, alpha: 1)
    }
    static let subtleFill = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.06)
            : UIColor.black.withAlphaComponent(0.04)
    }
    static let stroke = UIColor.separator.withAlphaComponent(0.35)

    static let cardRadius: CGFloat = 24
    static let innerRadius: CGFloat = 16
    static let pageInset: CGFloat = 18

    static func displayFont(_ size: CGFloat, weight: UIFont.Weight = .bold) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }
}

// MARK: - Glass Card
// Имя класса сохранено для совместимости; поверхность теперь спокойная
// системная карточка без тяжёлых слоёв и градиентов.

class GlassCardView: UIView {
    let contentView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupCard()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupCard()
    }

    private func setupCard() {
        backgroundColor = RPTheme.card
        layer.cornerRadius = RPTheme.cardRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = RPTheme.stroke.cgColor
        clipsToBounds = true

        contentView.backgroundColor = .clear
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)

        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = RPTheme.stroke.cgColor
    }
}

// MARK: - Reusable UI atoms

final class RPIconBadge: UIView {
    private let imageView = UIImageView()
    private let side: CGFloat

    init(symbol: String, tint: UIColor, side: CGFloat = 44, pointSize: CGFloat? = nil) {
        self.side = side
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = tint.withAlphaComponent(0.14)
        layer.cornerRadius = side * 0.30
        layer.cornerCurve = .continuous

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = tint
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: pointSize ?? side * 0.44,
            weight: .semibold
        )
        imageView.image = UIImage(systemName: symbol)
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func set(symbol: String, tint: UIColor) {
        imageView.image = UIImage(systemName: symbol)
        imageView.tintColor = tint
        backgroundColor = tint.withAlphaComponent(0.14)
    }
}

final class RPPillView: UIView {
    private let label = UILabel()
    private var tintColorValue: UIColor = RPTheme.accent

    init(text: String = "", tint: UIColor = RPTheme.accent) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textAlignment = .center
        label.numberOfLines = 1
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
        ])
        set(text: text, tint: tint)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    func set(text: String, tint: UIColor) {
        tintColorValue = tint
        label.text = text
        label.textColor = tint
        backgroundColor = tint.withAlphaComponent(0.14)
    }
}

final class RPFeatureButton: UIButton {
    enum Style {
        case card
        case filled(UIColor)
    }

    private let badge: RPIconBadge
    private let featureTitleLabel = UILabel()
    private let featureSubtitleLabel = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
    private let style: Style

    init(title: String,
         subtitle: String? = nil,
         symbol: String,
         tint: UIColor,
         style: Style = .card,
         height: CGFloat = 96) {
        self.style = style
        self.badge = RPIconBadge(symbol: symbol, tint: tint, side: 38, pointSize: 16)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        switch style {
        case .card:
            backgroundColor = RPTheme.card
            layer.borderWidth = 1
            layer.borderColor = RPTheme.stroke.cgColor
            featureTitleLabel.textColor = .label
            featureSubtitleLabel.textColor = .secondaryLabel
            chevron.tintColor = .tertiaryLabel
            badge.set(symbol: symbol, tint: tint)
        case .filled(let color):
            backgroundColor = color
            layer.borderWidth = 0
            featureTitleLabel.textColor = .white
            featureSubtitleLabel.textColor = UIColor.white.withAlphaComponent(0.78)
            chevron.tintColor = UIColor.white.withAlphaComponent(0.75)
            badge.set(symbol: symbol, tint: .white)
            badge.backgroundColor = UIColor.white.withAlphaComponent(0.20)
        }

        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true

        featureTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        featureTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        featureTitleLabel.numberOfLines = 2
        featureTitleLabel.text = title

        featureSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        featureSubtitleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        featureSubtitleLabel.numberOfLines = 2
        featureSubtitleLabel.text = subtitle

        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.contentMode = .scaleAspectFit
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)

        for view in [badge, featureTitleLabel, featureSubtitleLabel, chevron] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }

        let textStack = UIStackView(arrangedSubviews: [featureTitleLabel, featureSubtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.alignment = .leading
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.isUserInteractionEnabled = false
        addSubview(textStack)
        if subtitle == nil { featureSubtitleLabel.isHidden = true }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: height),
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            chevron.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            chevron.heightAnchor.constraint(equalToConstant: 14),
            textStack.leadingAnchor.constraint(equalTo: badge.leadingAnchor),
            textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            textStack.topAnchor.constraint(equalTo: badge.bottomAnchor, constant: 10),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),
        ])

        accessibilityLabel = [title, subtitle].compactMap { $0 }.joined(separator: ", ")
        addTarget(self, action: #selector(touchDown), for: .touchDown)
        addTarget(self, action: #selector(touchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func touchDown() {
        UIView.animate(withDuration: 0.12) {
            self.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
            self.alpha = 0.88
        }
    }

    @objc private func touchUp() {
        UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.7,
                       initialSpringVelocity: 0.4, options: [.allowUserInteraction]) {
            self.transform = .identity
            self.alpha = 1
        }
    }

    override var isEnabled: Bool {
        didSet { alpha = isEnabled ? 1 : 0.4 }
    }

    override var isHighlighted: Bool {
        didSet {
            if !isHighlighted {
                UIView.animate(withDuration: 0.2) {
                    self.transform = .identity
                    self.alpha = self.isEnabled ? 1 : 0.4
                }
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if case .card = style {
            layer.borderColor = RPTheme.stroke.cgColor
        }
    }
}

enum RPUI {
    static func sectionHeader(_ title: String, subtitle: String? = nil) -> UIView {
        let titleLabel = UILabel()
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        titleLabel.text = title.uppercased()
        titleLabel.numberOfLines = 0

        guard let subtitle = subtitle, !subtitle.isEmpty else { return titleLabel }

        let subtitleLabel = UILabel()
        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = .tertiaryLabel
        subtitleLabel.text = subtitle
        subtitleLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 2
        return stack
    }

    static func cardBodyStack(_ views: [UIView], spacing: CGFloat = 10) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = spacing
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    static func makeButton(title: String,
                           subtitle: String? = nil,
                           symbol: String,
                           tint: UIColor,
                           prominent: Bool = false,
                           target: Any?,
                           action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        if let subtitle = subtitle {
            config.subtitle = subtitle
            config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 11, weight: .medium)
                return outgoing
            }
        }
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: prominent ? 16 : 15, weight: .semibold)
            return outgoing
        }
        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(target, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: prominent ? 54 : 48).isActive = true
        return button
    }
}

// MARK: - Device Info Card
// Компактная карточка устройства: модель, версия iOS, сборка и совместимость.

final class DeviceInfoCard: GlassCardView {
    private let badge = RPIconBadge(symbol: "iphone", tint: RPTheme.accent, side: 42, pointSize: 18)

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabel
        label.text = "УСТРОЙСТВО"
        return label
    }()

    private let deviceLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        label.textColor = .label
        label.numberOfLines = 0
        return label
    }()

    private let buildLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }()

    private let compatibilityLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.numberOfLines = 0
        return label
    }()

    private let statusDot: UIView = {
        let dot = UIView()
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        return dot
    }()

    private var compatibilityText = ""

    var summaryText: String {
        [deviceLabel.text, buildLabel.text, compatibilityLabel.text].compactMap { $0 }.joined(separator: "\n")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupContent()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupContent()
    }

    private func setupContent() {
        let texts = UIStackView(arrangedSubviews: [titleLabel, deviceLabel, buildLabel])
        texts.axis = .vertical
        texts.spacing = 3
        texts.alignment = .fill

        let compatibilityRow = UIStackView(arrangedSubviews: [statusDot, compatibilityLabel])
        compatibilityRow.axis = .horizontal
        compatibilityRow.spacing = 8
        compatibilityRow.alignment = .top
        compatibilityRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
            statusDot.topAnchor.constraint(equalTo: compatibilityRow.topAnchor, constant: 4),
        ])

        let topRow = UIStackView(arrangedSubviews: [badge, texts])
        topRow.axis = .horizontal
        topRow.spacing = 12
        topRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [topRow, compatibilityRow])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
    }

    func configure(profile: DeviceProfile) {
        deviceLabel.text = profile.machine
        buildLabel.text = "iOS \(profile.iOSVersion) · сборка \(profile.buildNumber)"
        compatibilityText = profile.compatibility.localizedTitle
        compatibilityLabel.text = compatibilityText

        let color: UIColor
        switch profile.compatibility {
        case .supported:
            color = RPTheme.success
        case .requiresVerification:
            color = RPTheme.warning
        case .unsupported:
            color = RPTheme.danger
        }
        compatibilityLabel.textColor = color
        statusDot.backgroundColor = color
        badge.set(symbol: "iphone", tint: color == RPTheme.danger ? RPTheme.danger : RPTheme.accent)
    }
}
