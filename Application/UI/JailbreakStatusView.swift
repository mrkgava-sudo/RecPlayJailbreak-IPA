import UIKit

// MARK: - Jailbreak Status View
// Главная карточка состояния сессии Terminus (kernel R/W).

final class JailbreakStatusView: GlassCardView {
    private let iconBadge = RPIconBadge(symbol: "shield.slash", tint: RPTheme.warning, side: 54, pointSize: 22)

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 22, weight: .bold)
        label.numberOfLines = 0
        return label
    }()

    private let detailsLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }()

    private let statePill = RPPillView(text: "ОЖИДАНИЕ", tint: RPTheme.warning)

    private let footerLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .tertiaryLabel
        label.numberOfLines = 0
        label.text = "Terminus · ANE + socket carrier"
        return label
    }()

    /// Только для чтения — используется в unit-тестах.
    var statusText: String { statusLabel.text ?? "" }
    var detailsText: String { detailsLabel.text ?? "" }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupContent()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupContent()
    }

    private func setupContent() {
        let header = UIStackView(arrangedSubviews: [iconBadge, statePill])
        header.axis = .horizontal
        header.alignment = .top
        header.distribution = .equalSpacing

        let stack = UIStackView(arrangedSubviews: [header, statusLabel, detailsLabel, footerLabel])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 10
        stack.setCustomSpacing(14, after: header)
        stack.setCustomSpacing(6, after: statusLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -18),
        ])
    }

    private func apply(title: String,
                       titleColor: UIColor,
                       symbol: String,
                       tint: UIColor,
                       pillText: String,
                       details: String) {
        let update = {
            self.statusLabel.text = title
            self.statusLabel.textColor = titleColor
            self.detailsLabel.text = details
            self.iconBadge.set(symbol: symbol, tint: tint)
            self.statePill.set(text: pillText, tint: tint)
            self.footerLabel.text = "Terminus · ANE + socket carrier"
        }
        UIView.transition(with: contentView, duration: 0.25,
                          options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: update)
    }

    /// isJailbroken означает активную сессию kernel R/W Terminus (не rootless /var/jb).
    func configure(isJailbroken: Bool, iOSVersion: String, buildNumber: String,
                   compatibilityText: String? = nil) {
        if isJailbroken {
            apply(
                title: "Kernel R/W активен",
                titleColor: .label,
                symbol: "checkmark.shield.fill",
                tint: RPTheme.success,
                pillText: "АКТИВЕН",
                details: "iOS \(iOSVersion) (\(buildNumber))\nПримитив чтения и записи памяти ядра готов к работе."
            )
        } else {
            let compat = compatibilityText ?? "Поддерживаемый диапазон: iOS 27.0–27.2.1"
            apply(
                title: "Сессия ядра не запущена",
                titleColor: .label,
                symbol: "shield.slash.fill",
                tint: RPTheme.warning,
                pillText: "НЕ ЗАПУЩЕН",
                details: "iOS \(iOSVersion) (\(buildNumber))\n\(compat)\nНажмите Start, чтобы запустить Terminus (krw_init)."
            )
        }
    }

    func configureLoading(message: String = "Terminus: инициализация ANE / KASLR / socket carrier… Холодный старт может занять несколько минут.") {
        apply(
            title: "Запуск Terminus…",
            titleColor: .label,
            symbol: "arrow.triangle.2.circlepath",
            tint: RPTheme.accent,
            pillText: "ЗАПУСК",
            details: message
        )
    }
}
