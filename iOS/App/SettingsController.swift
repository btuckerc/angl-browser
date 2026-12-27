import UIKit

final class SettingsController: UITableViewController {
    private enum Item: String {
        case search = "Search Engine", appearance = "Appearance", javascript = "JavaScript"
        case blocker = "Block Ads & Trackers", clean = "Remove Tracking Parameters"
        case clear = "Clear History and Closed Tabs", sites = "Clear Website Data"
        case about = "About angl", license = "License"
    }

    private unowned let browser: BrowserViewController
    private let space: BrowserSpace
    private var model: BrowserModel { browser.model }
    var isCurrent: Bool { model.space === space }
    private var groups: [[Item]] {
        [[.search, .appearance], [.blocker, .clean, .javascript], space.isPrivate ? [.sites] : [.clear, .sites], [.about, .license]]
    }

    init(browser: BrowserViewController) {
        self.browser = browser
        space = browser.model.space
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        tableView.backgroundColor = Chrome.base
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isCurrent { dismiss(animated: false) }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["Browser", "Pages", "Privacy", "angl"][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: "Start a search with g, d, k, w, yt or gh followed by a space to choose Google, DuckDuckGo, Kagi, Wikipedia, YouTube or GitHub."
        case 1: "New page loads use these defaults unless you’ve set a site override. WebKit filters requests to a bundled list of advertising and tracking hosts."
        case 2: space.isPrivate
            ? "Clearing removes website data for this Private session. Browser settings apply outside Private too."
            : "Website data includes cookies and storage for this Space and all Spaces sharing its container. Bookmarks and open tabs are kept."
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = groups[indexPath.section][indexPath.row]
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = Chrome.raised
        var config = UIListContentConfiguration.valueCell()
        config.text = item.rawValue
        config.textProperties.color = Chrome.ink
        config.textProperties.numberOfLines = 0
        config.secondaryTextProperties.color = Chrome.secondary
        cell.accessibilityIdentifier = item.rawValue
        switch item {
        case .search:
            config.secondaryText = model.preferences.search.rawValue
            cell.accessoryType = .disclosureIndicator
        case .appearance:
            config.secondaryText = model.preferences.appearance.rawValue.capitalized
            cell.accessoryType = .disclosureIndicator
        case .javascript, .clean, .blocker:
            let key: WritableKeyPath<BrowserPreferences, Bool> = switch item {
            case .javascript: \.javascript
            case .blocker: \.blocker
            default: \.cleanURLs
            }
            let control = UISwitch()
            control.onTintColor = Chrome.accent
            control.isOn = model.preferences[keyPath: key]
            control.accessibilityLabel = item.rawValue
            control.addAction(UIAction { [weak self, weak control] _ in
                guard let self, isCurrent, let control else { return }
                model.preferences[keyPath: key] = control.isOn
            }, for: .valueChanged)
            cell.accessoryView = control
            cell.selectionStyle = .none
        case .clear, .sites: config.textProperties.color = .systemRed
        case .about, .license: cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard isCurrent else { return }
        let item = groups[indexPath.section][indexPath.row]
        switch item {
        case .appearance:
            choose(item, options: [Theme.Appearance.system, .light, .dark], name: { $0.rawValue.capitalized }, at: indexPath) {
                [weak self] appearance in
                self?.model.preferences.appearance = appearance
                self?.browser.applyAppearance()
                self?.navigationController?.overrideUserInterfaceStyle = self?.browser.overrideUserInterfaceStyle ?? .unspecified
            }
        case .search:
            choose(item, options: BrowserSearch.allCases, name: { $0.rawValue }, at: indexPath) { [weak self] engine in
                self?.model.preferences.search = engine
            }
        case .clear, .sites:
            let message = item == .clear ? "This permanently removes visits and recently closed tabs. Archived tabs are kept."
                : "You’ll be signed out of websites in this container. Open pages will reload and unsaved changes may be lost."
            let alert = UIAlertController(title: item.rawValue + "?", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
                guard let self, isCurrent else { return }
                if item == .clear {
                    guard !space.isPrivate else { return }
                    model.history?.clear(since: nil)
                    model.history?.clearRecovery(reason: .closed)
                } else {
                    clearConfirmedWebsiteData()
                }
            })
            present(alert, animated: true)
        case .about, .license:
            let details = UIViewController()
            details.title = item.rawValue
            let text = UITextView()
            text.isEditable = false
            text.backgroundColor = Chrome.base
            text.textColor = Chrome.ink
            text.font = .preferredFont(forTextStyle: .body)
            text.adjustsFontForContentSizeCategory = true
            text.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 16, right: 16)
            details.view = text
            if item == .about {
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? ""
                let build = info?["CFBundleVersion"] as? String ?? ""
                text.text = """
                angl \(version) (\(build))

                A native WebKit browser for iPhone and iPad.

                Long-press a link to open a child tab. Touch and hold a tab to pin it, archive it or group it in a folder. The Space name above the tab tree lets you keep cookies separate or share them.

                Type > to search commands, t for tabs, b for bookmarks, h for history, c for closed tabs or a for the archive. Follow a letter with a space.

                angl saves your regular tabs, history, bookmarks and settings locally. Device backups can include them. Search goes to your chosen search provider. Private tabs use temporary website storage and aren’t saved in history or restored on launch. Downloads you export and links you share can outlast a private session.

                Source and license
                https://github.com/btuckerc/angl-browser
                """
            } else if let file = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
                text.text = try? String(contentsOf: file, encoding: .utf8)
            }
            navigationController?.pushViewController(details, animated: true)
        case .clean, .javascript, .blocker: break
        }
    }

    func clearConfirmedWebsiteData() {
        guard isCurrent, let navigationController, browser.presentedViewController === navigationController else { return }
        browser.dismiss(animated: true) { [weak browser, space] in
            browser?.clearWebsiteData(in: space)
        }
    }

    private func choose<T>(_ item: Item, options: [T], name: (T) -> String, at row: IndexPath,
                           select: @escaping (T) -> Void) {
        let picker = UIAlertController(title: item.rawValue, message: nil, preferredStyle: .actionSheet)
        for value in options {
            picker.addAction(UIAlertAction(title: name(value), style: .default) { [weak self] _ in
                guard let self, isCurrent else { return }
                select(value)
                tableView.reloadData()
            })
        }
        picker.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        picker.popoverPresentationController?.sourceView = tableView
        picker.popoverPresentationController?.sourceRect = tableView.rectForRow(at: row)
        present(picker, animated: true)
    }
}
