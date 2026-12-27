import UIKit

/// The Mac's colour pairs, resolved against the live trait collection.
@MainActor
enum Chrome {
    static let base = color(\.bg.base)
    static let sidebar = color(\.bg.sidebar)
    static let raised = color(\.bg.raised)
    static let selected = color(\.bg.selected)
    static let ink = color(\.fg.primary)
    static let secondary = color(\.fg.secondary)
    static let muted = color(\.fg.muted)
    static let accent = color(\.accent)
    static let warning = color(\.warn)
    static let border = color(\.resolvedBorder)
    static let privacy = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#caafff") : UIColor(hex: "#6933ab") }

    private static func color(_ key: KeyPath<Theme.Colors, String>) -> UIColor {
        let dark = Theme().color[keyPath: key], light = Theme.Colors.light[keyPath: key]
        return UIColor { traits in UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light) }
    }
}

extension UIColor {
    convenience init(hex: String) {
        let n = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat(n >> 16 & 255) / 255, green: CGFloat(n >> 8 & 255) / 255,
                  blue: CGFloat(n & 255) / 255, alpha: 1)
    }
}

extension UIView {
    func fill(_ container: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            topAnchor.constraint(equalTo: container.topAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

extension UIStackView {
    convenience init(_ views: [UIView], axis: NSLayoutConstraint.Axis = .horizontal, spacing: CGFloat = 0,
                     alignment: UIStackView.Alignment = .fill) {
        self.init(arrangedSubviews: views)
        self.axis = axis
        self.alignment = alignment
        self.spacing = spacing
    }
}

extension UIButton {
    static func tool(_ symbol: String, _ label: String, id: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)), for: .normal)
        button.tintColor = Chrome.ink
        button.accessibilityIdentifier = id
        button.accessibilityLabel = label
        return button
    }

    func onTap(_ handler: @escaping @MainActor () -> Void) {
        addAction(UIAction { _ in handler() }, for: .touchUpInside)
    }
}

extension UIAction {
    convenience init(_ title: String, _ symbol: String, enabled: Bool = true, destructive: Bool = false,
                     checked: Bool = false, handler: @escaping @MainActor () -> Void) {
        var attributes = UIMenuElement.Attributes()
        if destructive { attributes.insert(.destructive) }
        if !enabled { attributes.insert(.disabled) }
        self.init(title: title, image: UIImage(systemName: symbol), attributes: attributes,
                  state: checked ? .on : .off) { _ in handler() }
    }
}

/// Three interlocking chevrons from packaging/angl.svg, drawn once at the
/// display scale so the mark follows the system appearance without an image fetch.
@MainActor
private func makeMark() -> UIImage {
    let points: [[CGPoint]] = [
        [.init(x: 447, y: 6), .init(x: 839, y: 685), .init(x: 769, y: 685),
         .init(x: 447, y: 126), .init(x: 70, y: 780), .init(x: 0, y: 780)],
        [.init(x: 1000, y: 774), .init(x: 216, y: 774), .init(x: 250, y: 714),
         .init(x: 896, y: 714), .init(x: 519, y: 60), .init(x: 553, y: 0)],
        [.init(x: 58, y: 869), .init(x: 451, y: 190), .init(x: 485, y: 250),
         .init(x: 163, y: 809), .init(x: 917, y: 809), .init(x: 952, y: 869)]
    ]
    return UIGraphicsImageRenderer(size: .init(width: 64, height: 56)).image { context in
        context.cgContext.scaleBy(x: 0.064, y: 0.064)
        for path in points {
            context.cgContext.addLines(between: path)
            context.cgContext.closePath()
            context.cgContext.fillPath()
        }
    }.withRenderingMode(.alwaysTemplate)
}

final class StartView: UIScrollView {
    let address = UIButton(type: .system)
    let space = UIButton(type: .system)
    let bookmarks = UIButton(type: .system)
    let history = UIButton(type: .system)
    let commands = UIButton(type: .system)
    private let note = UILabel()
    private let mark = UIImageView(image: makeMark())
    private let shortcuts = UIStackView()

    init() {
        super.init(frame: .zero)
        backgroundColor = Chrome.base
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        let title = UILabel()
        title.text = "angl"
        title.font = .systemFont(ofSize: 41, weight: .medium)
        title.textColor = Chrome.ink
        let heading = UIStackView([mark, title], spacing: 12, alignment: .center)
        mark.contentMode = .scaleAspectFit
        mark.widthAnchor.constraint(equalToConstant: 46).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 40).isActive = true

        address.accessibilityIdentifier = "startSearch"
        address.accessibilityLabel = "Search or enter address"
        var field = UIButton.Configuration.filled()
        field.title = "Search or enter address"
        field.image = UIImage(systemName: "magnifyingglass")
        field.preferredSymbolConfigurationForImage = .init(pointSize: 19)
        field.titleLineBreakMode = .byWordWrapping
        field.imagePadding = 10
        field.contentInsets = .init(top: 15, leading: 17, bottom: 15, trailing: 17)
        field.baseForegroundColor = Chrome.secondary
        field.baseBackgroundColor = Chrome.raised
        field.background.strokeColor = Chrome.border
        field.background.strokeWidth = 1
        field.cornerStyle = .large
        address.configuration = field
        address.contentHorizontalAlignment = .leading
        space.accessibilityIdentifier = "startSpace"

        for (button, text, symbol) in [(bookmarks, "Bookmarks", "bookmark"),
                                        (history, "History", "clock.arrow.circlepath"),
                                        (commands, "Commands", "command")] {
            var item = UIButton.Configuration.plain()
            item.image = UIImage(systemName: symbol)
            item.preferredSymbolConfigurationForImage = .init(pointSize: 20)
            item.imagePadding = 9
            item.baseForegroundColor = Chrome.secondary
            item.title = text
            item.titleTextAttributesTransformer = .init { incoming in
                var outgoing = incoming
                outgoing.font = .preferredFont(forTextStyle: .footnote)
                return outgoing
            }
            item.contentInsets = .init(top: 10, leading: 3, bottom: 10, trailing: 3)
            button.configuration = item
            button.accessibilityIdentifier = "start" + text
            shortcuts.addArrangedSubview(button)
        }
        shortcuts.distribution = .fillEqually
        note.numberOfLines = 0
        note.textAlignment = .center
        note.font = .preferredFont(forTextStyle: .subheadline)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = Chrome.secondary
        note.text = "Private tabs stay off your history. Leaving Private closes them and discards their website data."

        let stack = UIStackView([heading, space, address, shortcuts, note], axis: .vertical,
                                spacing: 12, alignment: .center)
        stack.setCustomSpacing(6, after: heading)
        stack.setCustomSpacing(23, after: space)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let preferredWidth = stack.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor, constant: -40)
        preferredWidth.priority = UILayoutPriority(999)
        let center = stack.centerYAnchor.constraint(equalTo: contentLayoutGuide.centerYAnchor, constant: -18)
        let height = contentLayoutGuide.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor)
        height.priority = .defaultLow
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 500), preferredWidth,
            stack.centerXAnchor.constraint(equalTo: frameLayoutGuide.centerXAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentLayoutGuide.bottomAnchor, constant: -24),
            contentLayoutGuide.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
            contentLayoutGuide.heightAnchor.constraint(greaterThanOrEqualTo: frameLayoutGuide.heightAnchor),
            center, height,
            address.widthAnchor.constraint(equalTo: stack.widthAnchor),
            space.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            shortcuts.widthAnchor.constraint(equalTo: stack.widthAnchor),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: StartView, _) in view.sizeShortcuts() }
        sizeShortcuts()
    }

    private func sizeShortcuts() {
        let vertical = traitCollection.preferredContentSizeCategory >= .extraExtraLarge
        shortcuts.axis = vertical ? .vertical : .horizontal
        for case let button as UIButton in shortcuts.arrangedSubviews {
            button.configuration?.imagePlacement = vertical ? .leading : .top
        }
    }

    func update(for current: BrowserSpace) {
        var config = UIButton.Configuration.plain()
        config.title = current.info.name
        config.image = UIImage(systemName: current.isPrivate ? "theatermasks.fill" : "square.fill")
        config.imagePadding = 7
        config.preferredSymbolConfigurationForImage = .init(pointSize: 11)
        config.imageColorTransformer = .init { _ in UIColor(hex: current.info.color) }
        config.baseForegroundColor = Chrome.secondary
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = .init(top: 12, leading: 12, bottom: 12, trailing: 12)
        space.configuration = config
        space.accessibilityHint = current.isPrivate ? "Leave Private" : "Show Spaces"
        bookmarks.isHidden = current.isPrivate
        history.isHidden = current.isPrivate
        note.isHidden = !current.isPrivate
        mark.tintColor = current.isPrivate ? Chrome.privacy : Chrome.ink
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// On phones the pill sits above thumb-reachable controls. Wider windows use
/// the same controls in one row above the page.
final class AddressStrip: UIView {
    let back = UIButton.tool("chevron.backward", "Back", id: "back")
    let forward = UIButton.tool("chevron.forward", "Forward", id: "forward")
    let newTab = UIButton.tool("plus", "New Tab", id: "newTab")
    let tabs = UIButton.tool("square.on.square", "Tabs", id: "tabs")
    let more = UIButton.tool("ellipsis", "Browser menu", id: "menu")
    let site = UIButton.tool("slider.horizontal.3", "Site controls", id: "site")
    let reload = UIButton.tool("arrow.clockwise", "Reload", id: "reload")
    let address = UIButton(type: .system)
    let progress = UIProgressView(progressViewStyle: .bar)
    private let pill = UIView()
    private let seam = UIView()
    private var displayingStop = false
    private var showingSidebar = false
    private var privateMode = false
    private var insecure: Bool?
    private var tabRevision = -1
    private var tabSpace: Workspace?
    var wide = false
    var blank = true

    var stripHeight: CGFloat { wide ? 60 : (blank ? 54 : 108) }

    init() {
        super.init(frame: .zero)
        backgroundColor = Chrome.sidebar
        seam.backgroundColor = Chrome.border
        pill.backgroundColor = Chrome.raised
        pill.layer.cornerRadius = 17
        pill.layer.cornerCurve = .continuous
        address.accessibilityIdentifier = "address"
        address.accessibilityLabel = "Address"
        address.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        address.titleLabel?.lineBreakMode = .byTruncatingHead
        address.setTitleColor(Chrome.ink, for: .normal)
        progress.trackTintColor = .clear
        progress.isHidden = true
        for item in [site, address, reload] { pill.addSubview(item) }
        for item in [back, forward, newTab, tabs, more, pill, seam, progress] { addSubview(item) }
        more.showsMenuAsPrimaryAction = true
        site.showsMenuAsPrimaryAction = true
        more.accessibilityHint = "Show browser actions and settings"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if wide {
            for (i, button) in [tabs, back, forward].enumerated() {
                button.frame = CGRect(x: 6 + i * 46, y: 6, width: 46, height: 48)
            }
            newTab.frame = CGRect(x: width - 98, y: 6, width: 46, height: 48)
            more.frame = CGRect(x: width - 52, y: 6, width: 46, height: 48)
            pill.frame = CGRect(x: 152, y: 8, width: max(1, width - 258), height: 44)
        } else {
            let controls = [back, forward, newTab, tabs, more]
            let step = (width - 12) / CGFloat(controls.count)
            for (i, button) in controls.enumerated() {
                button.frame = CGRect(x: 6 + CGFloat(i) * step, y: bounds.height - 50, width: step, height: 48).integral
            }
            pill.frame = CGRect(x: 12, y: 8, width: max(1, width - 24), height: 44)
        }
        pill.isHidden = blank && !wide
        site.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        reload.frame = CGRect(x: pill.bounds.width - 44, y: 0, width: 44, height: 44)
        address.frame = CGRect(x: 44, y: 0, width: max(1, pill.bounds.width - 88), height: 44)
        seam.frame = CGRect(x: 0, y: wide ? bounds.height - 0.5 : 0, width: width, height: 0.5)
        progress.frame = CGRect(x: 0, y: wide ? bounds.height - 2 : 0, width: width, height: 2)
    }

    func update(model: BrowserModel, page: BrowserPage?, usingSidebar: Bool) {
        let web = page?.webView
        let url = page == nil ? model.current.url : page?.address
        let loading = web?.isLoading == true
        if displayingStop != loading {
            displayingStop = loading
            reload.setImage(UIImage(systemName: loading ? "xmark" : "arrow.clockwise"), for: .normal)
            reload.accessibilityLabel = loading ? "Stop" : "Reload"
        }
        if showingSidebar != usingSidebar || privateMode != model.isPrivate {
            showingSidebar = usingSidebar
            privateMode = model.isPrivate
            let icon = privateMode ? "theatermasks.fill" : (usingSidebar ? "sidebar.left" : "square.on.square")
            tabs.setImage(UIImage(systemName: icon), for: .normal)
            tabs.tintColor = privateMode ? Chrome.privacy : Chrome.ink
            pill.backgroundColor = privateMode ? Chrome.privacy.withAlphaComponent(0.11) : Chrome.raised
            insecure = nil
        }
        if tabRevision != TabTree.revision || tabSpace != model.space.info {
            tabRevision = TabTree.revision
            tabSpace = model.space.info
            tabs.accessibilityValue = "\(model.tree.allTabs.count) open, \(model.space.info.name)"
        }
        let creator = url == nil ? page?.displayOrigin : nil
        let unsecured = (url ?? creator)?.scheme?.lowercased() == "http"
        let title = url?.displayHost ?? creator.map { "Opened by " + $0.displayHost } ?? "Search or enter address"
        let value = url?.absoluteString ?? creator.map { "Opened by " + $0.absoluteString }
        if address.currentTitle != title { address.setTitle(title, for: .normal) }
        if address.accessibilityValue != value { address.accessibilityValue = value }
        if unsecured != insecure {
            insecure = unsecured
            site.setImage(UIImage(systemName: unsecured ? "exclamationmark.triangle" : "slider.horizontal.3"), for: .normal)
            site.accessibilityLabel = unsecured ? "Not secure. Site controls" : "Site controls"
            site.tintColor = unsecured ? Chrome.warning : (model.isPrivate ? Chrome.privacy : Chrome.accent)
        }
        site.isEnabled = url != nil
        reload.isEnabled = url != nil || web != nil
        back.isEnabled = page?.canGoBack == true
        forward.isEnabled = web?.canGoForward == true
        progress.isHidden = !loading
        progress.progress = Float(web?.estimatedProgress ?? 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
