import UIKit

/// The address field, commands and local collections share one keyboard path.
/// Prefixes match the Mac palette and are parsed by the same Omnibox code.
final class PaletteController: UIViewController, UITextFieldDelegate, UITableViewDataSource, UITableViewDelegate {
    private enum Choice {
        case url(URL), tab(TabNode), command(BrowserCommand), bookmark(Bookmark), visit(HistoryItem)
        case recovery(RecoverySummary)
    }
    private struct Row {
        let title: String
        let detail: String?
        let icon: String
        let choice: Choice
    }

    private unowned let browser: BrowserViewController
    private let target: BrowserTarget
    private var isCurrent: Bool { target.isCurrent(in: browser) && !isBeingDismissed && !cancelled }
    private var cancelled = false
    private var model: BrowserModel { browser.model }
    private let field = UITextField()
    private let table = UITableView(frame: .zero, style: .plain)
    private let scope = UIButton.tool("line.3.horizontal.decrease", "Search in", id: "searchScope")
    private let selectAll: Bool
    private let focus: Bool
    private var rows: [Row] = []
    private var queryTask: Task<Void, Never>?
    private var selected: Int?
    private var parsed: OmniboxInput { Omnibox.parse(field.text ?? "", settings: model.preferences.search.settings) }

    init(browser: BrowserViewController, text: String, selectAll: Bool, focus: Bool) {
        self.browser = browser
        target = BrowserTarget(browser)
        self.selectAll = selectAll
        self.focus = focus
        field.text = text
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 615, height: 680)
        sheetPresentationController?.prefersGrabberVisible = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Chrome.base
        view.tintColor = model.isPrivate ? Chrome.privacy : Chrome.accent
        field.delegate = self
        field.accessibilityIdentifier = "addressField"
        field.accessibilityLabel = "Address or search"
        field.borderStyle = .none
        field.keyboardType = .webSearch
        field.returnKeyType = .go
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.textContentType = .URL
        field.clearButtonMode = .whileEditing
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = Chrome.ink
        field.placeholder = model.isPrivate ? "Private search" : "Search or enter address"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addAction(UIAction { [weak self] _ in self?.search() }, for: .editingChanged)
        let done = UIButton.tool("xmark.circle.fill", "Cancel", id: "closePalette")
        done.tintColor = Chrome.muted
        done.onTap { [weak self] in self?.dismiss(animated: true) }
        scope.showsMenuAsPrimaryAction = true
        scope.menu = scopeMenu()
        scope.tintColor = view.tintColor
        let entry = UIStackView([scope, field, done])
        entry.backgroundColor = Chrome.raised
        entry.layer.cornerRadius = 15
        entry.layer.cornerCurve = .continuous
        entry.translatesAutoresizingMaskIntoConstraints = false
        table.translatesAutoresizingMaskIntoConstraints = false
        table.keyboardDismissMode = .onDrag
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.estimatedRowHeight = 58
        table.rowHeight = UITableView.automaticDimension
        table.register(UITableViewCell.self, forCellReuseIdentifier: "option")
        table.dataSource = self
        table.delegate = self
        view.addSubview(entry)
        view.addSubview(table)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            done.widthAnchor.constraint(equalToConstant: 44), scope.widthAnchor.constraint(equalToConstant: 44),
            entry.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
            entry.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
            entry.topAnchor.constraint(equalTo: safe.topAnchor, constant: 22),
            entry.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
            entry.heightAnchor.constraint(greaterThanOrEqualTo: field.heightAnchor),
            table.topAnchor.constraint(equalTo: entry.bottomAnchor, constant: 10),
            table.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            table.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            table.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        search()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard isCurrent else { cancelIfStale(); return }
        if focus { field.becomeFirstResponder() }
        if selectAll { field.selectAll(nil) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        queryTask?.cancel()
    }

    func cancelIfStale() {
        guard cancelled || !target.isCurrent(in: browser) else { return }
        cancelled = true
        queryTask?.cancel()
        field.text = nil
        rows.removeAll()
        if table.window != nil { table.reloadData() }
        if !isBeingPresented, !isBeingDismissed { dismiss(animated: false) }
    }

    private func scopeMenu() -> UIMenu {
        var options = [("", "Web", "magnifyingglass"), ("t ", "Tabs", "square.on.square"), (">", "Commands", "command")]
        if !model.isPrivate {
            options += [("b ", "Bookmarks", "bookmark"), ("h ", "History", "clock"),
                        ("c ", "Closed Tabs", "arrow.uturn.backward"), ("a ", "Archive", "archivebox")]
        }
        return UIMenu(children: options.map { prefix, label, icon in
            UIAction(label, icon) { [weak self] in
                guard let self, isCurrent else { return }
                field.text = prefix
                search()
                field.becomeFirstResponder()
            }
        })
    }

    private func search() {
        guard isCurrent else { return }
        selected = nil
        queryTask?.cancel()
        let raw = field.text ?? ""
        rows = []
        var filter: OmniboxInput.Scope?
        var needle = raw
        var heading = ""
        switch parsed {
        case .command(let query):
            heading = "Commands"
            let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
            for item in BrowserCommand.allCases where item != .commands && browser.available(item) {
                if terms.allSatisfy({ item.rawValue.lowercased().contains($0) }) {
                    rows.append(Row(title: item.rawValue, detail: nil, icon: item.symbol, choice: .command(item)))
                }
            }
            render(heading)
            return
        case .filter(let scope, let term):
            filter = scope
            needle = term
            heading = switch scope {
            case .tabs: "Tabs"
            case .history: "History"
            case .bookmarks: "Bookmarks"
            case .closed: "Closed Tabs"
            case .archive: "Archive"
            }
        case .empty:
            heading = "Quick Access"
            for command in [BrowserCommand.tabs, .bookmarks, .history, .commands, .closed, .archive] where browser.available(command) {
                rows.append(Row(title: command.rawValue, detail: nil, icon: command.symbol, choice: .command(command)))
            }
        case .navigate(let url):
            if let route = Self.internalRoute(url), browser.available(route) {
                rows = [Row(title: route.rawValue, detail: nil, icon: route.symbol, choice: .command(route))]
                render("")
                return
            }
            if url.isWebPage {
                let typed = Omnibox.urlIfAddress(raw.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
                rows.append(Row(title: typed ? Omnibox.display(url) : raw,
                                detail: typed ? "Open address" : "Search · " + url.displayHost,
                                icon: typed ? "globe" : "magnifyingglass", choice: .url(url)))
            }
        }

        var seen: Set<String> = []
        if filter == nil || filter == .tabs {
            let terms = needle.lowercased().split(whereSeparator: \.isWhitespace)
            for node in model.tree.allTabs.sorted(by: { $0.lastActive > $1.lastActive }) {
                if filter == nil, node === model.current || node.url == nil { continue }
                let address = node.url?.absoluteString ?? ""
                let text = (node.displayName + " " + address).lowercased()
                guard terms.allSatisfy({ text.contains($0) }) else { continue }
                rows.append(Row(title: node.displayName, detail: "Tab · " + (node.url?.displayHost ?? model.space.info.name),
                                icon: "square.on.square", choice: .tab(node)))
                seen.insert(address)
                if filter == nil, rows.count >= 10 { break }
            }
        }
        guard !model.isPrivate else { render(heading); return }
        if filter == .bookmarks || (filter == nil && !needle.isEmpty) {
            for bookmark in model.bookmarks.search(needle, limit: filter == nil ? 8 : .max) {
                guard let url = bookmark.url, seen.insert(url).inserted else { continue }
                rows.append(Row(title: bookmark.title, detail: url,
                                icon: bookmark.favorite ? "star.fill" : "bookmark", choice: .bookmark(bookmark)))
            }
        }
        if filter == .bookmarks || filter == .tabs || (filter == nil && needle.isEmpty) {
            render(heading)
            return
        }
        render(heading, pending: true)
        guard let store = model.history else { render(heading); return }
        let text = needle
        let scope = filter
        queryTask = Task { [weak self] in
            if !text.isEmpty {
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            }
            if scope == .closed || scope == .archive {
                let records = await Task.detached(priority: .userInitiated) {
                    store.recovery(reason: scope == .closed ? .closed : .archived, text: text, limit: 500)
                }.value
                guard !Task.isCancelled, let self, isCurrent else { return }
                for entry in records {
                    rows.append(Row(title: entry.title.isEmpty ? entry.url : entry.title, detail: entry.url,
                                    icon: scope == .closed ? "arrow.uturn.backward" : "archivebox", choice: .recovery(entry)))
                }
            } else {
                let items = await Task.detached(priority: .userInitiated) {
                    if scope == .history {
                        return store.query(text, limit: 500, offset: 0, recent: true)
                    }
                    return store.suggest(text, limit: 10)
                }.value
                guard !Task.isCancelled, let self, isCurrent else { return }
                for item in items where !seen.contains(item.url) {
                    rows.append(Row(title: item.title.isEmpty ? item.url : item.title, detail: item.url,
                                    icon: "clock", choice: .visit(item)))
                }
            }
            self?.render(heading)
        }
    }

    private static func internalRoute(_ url: URL) -> BrowserCommand? {
        guard url.scheme == "angl" else { return nil }
        switch url.host() {
        case "settings": return .settings
        case "spaces", "tabs": return .tabs
        case "history": return .history
        case "bookmarks": return .bookmarks
        case "archive": return .archive
        case "closed": return .closed
        default: return nil
        }
    }

    private var heading = ""
    private func render(_ heading: String, pending: Bool = false) {
        self.heading = heading
        table.reloadData()
        if rows.isEmpty, !pending {
            var config = UIContentUnavailableConfiguration.search()
            config.text = heading.isEmpty ? "No Matches" : "No \(heading)"
            config.secondaryText = "Try another search or change the filter."
            table.backgroundView = UIContentUnavailableView(configuration: config)
        } else {
            table.backgroundView = nil
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard isCurrent else { return false }
        if let selected, rows.indices.contains(selected) { choose(rows[selected].choice) }
        else if parsed != .empty, let first = rows.first { choose(first.choice) }
        return false
    }

    private func choose(_ choice: Choice) {
        guard isCurrent else { return }
        dismiss(animated: true) { [self, weak browser] in
            guard let browser, !self.cancelled, self.target.isCurrent(in: browser), browser.canPresent else { return }
            switch choice {
            case .url(let url): browser.navigate(url)
            case .tab(let tab):
                browser.model.select(tab)
                browser.showCurrent()
            case .command(let item): target.execute(item, in: browser)
            case .bookmark(let bookmark):
                if let url = bookmark.url.flatMap(URL.init(string:)) { browser.navigate(url) }
            case .visit(let item):
                if let url = URL(string: item.url) { browser.navigate(url) }
            case .recovery(let record):
                if browser.model.reopen(record.id) { browser.showCurrent() }
            }
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        heading.isEmpty ? nil : heading
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "option", for: indexPath)
        let row = rows[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.text = row.title
        config.textProperties.numberOfLines = 2
        config.textProperties.color = Chrome.ink
        config.secondaryText = row.detail
        config.secondaryTextProperties.numberOfLines = 1
        config.secondaryTextProperties.color = Chrome.muted
        config.image = UIImage(systemName: row.icon)
        config.imageProperties.tintColor = view.tintColor
        config.imageProperties.maximumSize = CGSize(width: 20, height: 20)
        config.directionalLayoutMargins = .init(top: 14, leading: 15, bottom: 14, trailing: 15)
        cell.contentConfiguration = config
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = indexPath.row == selected ? Chrome.selected : .clear
        background.cornerRadius = 10
        cell.backgroundConfiguration = background
        cell.accessibilityIdentifier = "result-\(indexPath.row)"
        cell.accessibilityTraits = .button
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard rows.indices.contains(indexPath.row) else { return }
        choose(rows[indexPath.row].choice)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
      -> UISwipeActionsConfiguration? {
        guard isCurrent, rows.indices.contains(indexPath.row) else { return nil }
        let choice = rows[indexPath.row].choice
        switch choice {
        case .bookmark, .visit, .recovery: break
        default: return nil
        }
        let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, finish in
            guard let self, isCurrent, !model.isPrivate else { finish(false); return }
            switch choice {
            case .bookmark(let item): model.bookmarks.remove(id: item.id)
            case .visit(let item):
                if let url = URL(string: item.url) { model.history?.delete(url: url) }
            case .recovery(let item): model.history?.deleteRecovery(id: item.id)
            default: break
            }
            finish(true)
            search()
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape].map { input in
            let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(moveSelection(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func moveSelection(_ command: UIKeyCommand) {
        if command.input == UIKeyCommand.inputEscape { dismiss(animated: true); return }
        guard !rows.isEmpty else { return }
        let down = command.input == UIKeyCommand.inputDownArrow
        let index = min(rows.count - 1, max(0, (selected ?? (down ? -1 : rows.count)) + (down ? 1 : -1)))
        selected = index
        table.reloadData()
        table.scrollToRow(at: IndexPath(row: index, section: 0), at: .none, animated: false)
    }
}
