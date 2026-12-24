import UIKit

/// Looks exactly like the launch screen (UILaunchScreen in Info.plist), until the page is there.
final class Cover: UIView {
    init() {
        super.init(frame: .zero)
        backgroundColor = .ground
        isAccessibilityElement = false
        accessibilityIdentifier = "cover"
        let mark = UIImageView(image: UIImage(named: "LaunchMark"))
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        NSLayoutConstraint.activate([mark.centerXAnchor.constraint(equalTo: centerXAnchor), mark.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var isUp: Bool { !isHidden && alpha == 1 }

    func appear() {
        layer.removeAllAnimations()
        alpha = 1
        isHidden = false
    }

    func leave() {
        guard isUp else { return }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.1 : 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.alpha = 0 } completion: { done in
            if done { self.isHidden = true }
        }
    }
}

/// The very first start without a connection. After that the pages also open offline.
final class Trouble: UIView {
    var onAgain: () -> Void = {}
    private let title = UILabel()

    init() {
        super.init(frame: .zero)
        backgroundColor = .ground
        accessibilityIdentifier = "trouble"
        let mark = UIImageView(image: UIImage(named: "LaunchMark"))
        mark.contentMode = .scaleAspectFit

        title.text = String(localized: "No connection")
        title.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .semibold))
        title.textColor = .ink
        title.accessibilityTraits = .header

        let text = UILabel()
        text.text = String(localized: "OneSixty needs the internet the first time. After that it also opens without.")
        text.font = .preferredFont(forTextStyle: .body)
        text.textColor = .ink.withAlphaComponent(0.72)

        for label in [title, text] {
            label.numberOfLines = 0
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
        }

        var look = UIButton.Configuration.filled()
        look.title = String(localized: "Try again")
        look.cornerStyle = .capsule
        look.baseBackgroundColor = .ink
        look.baseForegroundColor = .ground
        look.contentInsets = NSDirectionalEdgeInsets(top: 17, leading: 32, bottom: 17, trailing: 32)
        look.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { old in
            var new = old
            new.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
            return new
        }
        let button = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.onAgain() })

        let stack = UIStackView(arrangedSubviews: [mark, title, text, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.setCustomSpacing(32, after: mark)
        stack.setCustomSpacing(12, after: title)
        stack.setCustomSpacing(32, after: text)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let wide = stack.widthAnchor.constraint(equalTo: widthAnchor, constant: -48)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            mark.heightAnchor.constraint(equalToConstant: 96),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            wide, stack.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func arrive() { UIAccessibility.post(notification: .screenChanged, argument: title) }
}
