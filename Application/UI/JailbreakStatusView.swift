import UIKit

// MARK: - Jailbreak Status View
// Главная стеклянная карточка состояния сессии Terminus (kernel R/W).

final class JailbreakStatusView: GlassCardView {
    private let statusImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 40, weight: .semibold)
        return imageView
    }()

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 20, weight: .bold)
        label.numberOfLines = 0
        return label
    }()

    private let detailsLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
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
        let stack = UIStackView(arrangedSubviews: [statusImageView, statusLabel, detailsLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(14, after: statusImageView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -24),
        ])
    }

    private func apply(title: String, titleColor: UIColor, symbol: String, tint: UIColor, details: String) {
        UIView.transition(with: contentView, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.statusLabel.text = title
            self.statusLabel.textColor = titleColor
            self.statusImageView.image = UIImage(systemName: symbol)
            self.statusImageView.tintColor = tint
            self.detailsLabel.text = details
        }
    }

    /// isJailbroken означает активную сессию kernel R/W Terminus (не rootless /var/jb).
    func configure(isJailbroken: Bool, iOSVersion: String, buildNumber: String,
                   compatibilityText: String? = nil) {
        if isJailbroken {
            apply(
                title: "Kernel R/W активен",
                titleColor: .systemGreen,
                symbol: "checkmark.shield.fill",
                tint: .systemGreen,
                details: "iOS \(iOSVersion) (\(buildNumber))\nTerminus: примитив чтения/записи ядра работает\nProcursus bootstrap и Sileo ставятся кнопкой Jailbreak"
            )
        } else {
            let compat = compatibilityText ?? "Поддерживаемый диапазон: iOS 27.0–27.2.1"
            apply(
                title: "Сессия ядра не запущена",
                titleColor: .systemOrange,
                symbol: "shield.slash",
                tint: .systemOrange,
                details: "iOS \(iOSVersion) (\(buildNumber))\n\(compat)\nkrw_init запускается кнопкой Jailbreak"
            )
        }
    }

    func configureLoading(message: String = "Terminus: инициализация ANE / KASLR / socket carrier… Холодный старт может занять несколько минут.") {
        apply(
            title: "Запуск Terminus…",
            titleColor: .label,
            symbol: "arrow.triangle.2.circlepath",
            tint: .systemBlue,
            details: message
        )
    }
}
