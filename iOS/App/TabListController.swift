import UIKit

/// One tab tree implementation for the docked iPad sidebar and the phone sheet.
final class TabListController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private unowned let browser: BrowserViewController
    private var model: BrowserModel { browser.model }
    private let embedded: Bool
    private let spaces = UIButton(type: .system)
    private let add = UIButton.tool("plus", "New Tab", id: "addTab")
    private let done = UIButton.tool("checkmark", "Done", id: "closeTabs")
    private let search = UIButton.tool("magnifyingglass", "Search Tabs", id: "searchTabs")
    private let privacy = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)
    private var nodes: [TabNode] = []
    private var displayedSpace: Workspace?
    private var revision = -1
    private var selected: UUID?
    private var rowByID: [UUID: Int] = [:]

    init(browser: BrowserViewController, embedded: Bool) {
        self.browser = browser
        self.embedded = embedded
        super.init(nibName: nil, bundle: nil)
        if !embedded {
            modalPresentationStyle = .pageSheet
            sheetPresentationController?.prefersGrabberVisible = true
            sheetPresentationController?.detents = [.medium(), .large()]
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Chrome.sidebar
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .none
        table.backgroundColor = .clear
        table.estimatedRowHeight = 58
        table.rowHeight = UITableView.automaticDimension
        table.register(UITableViewCell.self, forCellReuseIdentifier: "tab")
        table.accessibilityIdentifier = "tabTree"
        spaces.accessibilityIdentifier = "spaces"
        spaces.contentHorizontalAlignment = .leading
        spaces.showsMenuAsPrimaryAction = true
        spaces.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            complete(self?.spaceMenu() ?? [])
        }])
        spaces.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        privacy.accessibilityIdentifier = "privacy"
        privacy.onTap { [weak self] in
            self?.finish { browser in browser.model.isPrivate ? browser.leavePrivate() : browser.enterPrivate() }
        }
        add.onTap { [weak self] in self?.finish { $0.openTab(focus: true) } }
        search.onTap { [weak self] in self?.finish { $0.showPalette(with: "t ") } }
        done.onTap { [weak self] in self?.dismiss(animated: true) }
        let header = UIStackView(embedded ? [spaces, add] : [spaces, add, done])
        let footer = UIStackView([privacy, search])
        for button in [search, add, done] { button.widthAnchor.constraint(equalToConstant: 44).isActive = true }
        let stack = UIStackView([header, table, footer], axis: .vertical, spacing: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: embedded ? 7 : 18),
            stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 46),
            footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 46)
        ])
        refresh()
    }

    private func finish(for node: TabNode? = nil, _ action: @escaping @MainActor (BrowserViewController) -> Void) {
        let browser = browser
        let space = model.space
        let perform = {
            guard browser.model.space === space, browser.canPresent else { return }
            if let node, space.tree.node(node.id) !== node { return }
            action(browser)
        }
        if embedded { perform() }
        else { dismiss(animated: true, completion: perform) }
    }

    func refresh(force: Bool = false) {
        guard isViewLoaded else { return }
        let current = model.space
        let previous = selected
        selected = current.current.id
        let sameSpace = displayedSpace?.id == current.info.id
        if displayedSpace != current.info {
            configureHeader(current)
            displayedSpace = current.info
        }
        // Selection does not change the tree. Redraw only the two visible
        // highlights unless selection expanded a previously hidden branch.
        if !force, sameSpace, revision == TabTree.revision, rowByID[current.current.id] != nil {
            guard previous != selected else { return }
            for id in [previous, selected].compactMap({ $0 }) {
                if let row = rowByID[id],
                   let cell = table.cellForRow(at: IndexPath(row: row, section: 0)) {
                    highlight(cell, active: id == selected)
                }
            }
            return
        }
        revision = TabTree.revision
        nodes = current.tree.pinned + current.tree.visibleNodes
        rowByID = [:]
        for (index, node) in nodes.enumerated() { rowByID[node.id] = index }
        table.reloadData()
    }

    private func configureHeader(_ current: BrowserSpace) {
        let tint = UIColor(hex: current.info.color)
        var config = UIButton.Configuration.plain()
        config.title = current.info.name
        config.image = UIImage(systemName: current.isPrivate ? "theatermasks.fill" : "square.fill")
        config.preferredSymbolConfigurationForImage = .init(pointSize: 13)
        config.imageColorTransformer = .init { _ in tint }
        config.imagePadding = 9
        config.baseForegroundColor = Chrome.ink
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = .init(top: 9, leading: 9, bottom: 9, trailing: 9)
        config.indicator = .popup
        spaces.configuration = config
        spaces.accessibilityLabel = "Spaces"
        spaces.accessibilityValue = current.info.name
        var button = UIButton.Configuration.tinted()
        button.image = UIImage(systemName: current.isPrivate ? "xmark" : "theatermasks")
        button.imagePadding = 8
        button.title = current.isPrivate ? "Leave Private" : "Private"
        button.baseForegroundColor = Chrome.privacy
        button.cornerStyle = .large
        privacy.configuration = button
    }

    func updateTitle(_ node: TabNode) {
        guard let row = rowByID[node.id],
              let cell = table.cellForRow(at: IndexPath(row: row, section: 0)) else { return }
        configure(cell, node: node, row: row)
    }

    func spaceMenu() -> [UIMenuElement] {
        let source = model.space
        if source.isPrivate {
            return [UIAction("Leave Private", "theatermasks") { [weak self] in
                guard let self, model.space === source else { return }
                finish { $0.leavePrivate() }
            }]
        }
        let list = model.spaces.map { space in
            let symbol = UIImage(systemName: "square.fill")?.withTintColor(UIColor(hex: space.info.color), renderingMode: .alwaysOriginal)
            let action = UIAction(title: space.info.name, image: symbol, state: space === model.space ? .on : .off) { [weak self] _ in
                guard let self, model.space === source else { return }
                model.switchTo(space)
                browser.showCurrent()
            }
            let others = model.spaces.filter { $0 !== space && $0.info.containerID == space.info.containerID }
            action.subtitle = others.isEmpty ? "Isolated" : "Shares data with " + others.map(\.info.name).joined(separator: ", ")
            return action
        }
        let edits = [
            UIAction("New Space", "plus") { [weak self] in self?.editSpace(source, new: true) },
            UIAction("Rename Space", "pencil") { [weak self] in self?.editSpace(source, new: false) },
            UIAction("Delete Space", "trash", enabled: model.spaces.count > 1, destructive: true) { [weak self] in
                self?.removeSpace(source)
            }
        ]
        return [UIMenu(title: "Spaces", options: .displayInline, children: list),
                UIMenu(options: .displayInline, children: edits)]
    }

    private func editSpace(_ source: BrowserSpace, new: Bool) {
        guard model.space === source else { return }
        let host = embedded ? browser as UIViewController : self
        let title = new ? "New Space" : "Rename Space"
        let message = new ? "Isolate cookies and website data, or share them with \(model.space.info.name)." : nil
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { [self] field in
            field.placeholder = "Space name"
            field.accessibilityIdentifier = "spaceName"
            if !new { field.text = model.space.info.name }
        }
        for isolated in (new ? [true, false] : [true]) {
            let label = new ? (isolated ? "Create Isolated Space" : "Share Website Data") : "Rename"
            let action = UIAlertAction(title: label, style: .default) { [weak alert, weak self] _ in
                guard let self, model.space === source, let name = alert?.textFields?.first?.text else { return }
                if new { model.addSpace(name: name, isolated: isolated) }
                else { model.renameSpace(name) }
                browser.showCurrent()
            }
            alert.addAction(action)
            if isolated { alert.preferredAction = action }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        host.present(alert, animated: true)
    }

    private func removeSpace(_ source: BrowserSpace) {
        guard model.space === source else { return }
        let host = embedded ? browser as UIViewController : self
        let shared = model.spaces.contains { $0 !== model.space && $0.info.containerID == model.space.info.containerID }
        let message = shared ? "This closes its tabs. Shared website data stays in the other Spaces."
                             : "This closes its tabs and deletes this Space’s cookies and website data."
        let alert = UIAlertController(title: "Delete \(model.space.info.name)?", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Delete Space", style: .destructive) { [weak self] _ in
            self?.browser.deleteSpace(source)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        host.present(alert, animated: true)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { nodes.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "tab", for: indexPath)
        configure(cell, node: nodes[indexPath.row], row: indexPath.row)
        return cell
    }

    private func configure(_ cell: UITableViewCell, node: TabNode, row: Int) {
        let pinned = model.tree.isPinned(node)
        var config = UIListContentConfiguration.subtitleCell()
        config.text = node.displayName
        config.textProperties.font = .preferredFont(forTextStyle: .body)
        config.textProperties.color = Chrome.ink
        config.textProperties.numberOfLines = 1
        if node.isFolder || node.collapsed {
            let count = node.descendantCount(tabsOnly: true)
            config.secondaryText = count == 1 ? "1 tab" : "\(count) tabs"
        } else if let url = node.url, !node.title.isEmpty {
            config.secondaryText = url.displayHost
        }
        config.secondaryTextProperties.color = Chrome.secondary
        config.secondaryTextProperties.numberOfLines = 1
        config.image = UIImage(systemName: pinned ? "pin.fill" : node.isFolder ? "folder" :
            (node.url == nil ? "plus.square" : (node.depth > 0 ? "arrow.turn.down.right" : "globe")))
        config.imageProperties.tintColor = Chrome.secondary
        config.imageProperties.maximumSize = .init(width: 18, height: 18)
        config.imageToTextPadding = 9
        config.directionalLayoutMargins = .init(top: 12, leading: 10 + CGFloat(min(node.depth, 4)) * 13,
                                                bottom: 12, trailing: 2)
        cell.contentConfiguration = config
        highlight(cell, active: node === model.current)
        cell.accessibilityIdentifier = "tab-\(row)"
        cell.accessibilityHint = node.isFolder ? "Expand or collapse" : "Select tab. Touch and hold for more actions."
        if !node.children.isEmpty {
            let toggle = UIButton.tool(node.collapsed ? "chevron.forward" : "chevron.down",
                                       node.collapsed ? "Expand" : "Collapse", id: "expand-\(row)")
            toggle.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            toggle.onTap { [weak self] in self?.collapse(node) }
            cell.accessoryView = toggle
        } else {
            let close = UIButton.tool("xmark", "Close " + node.displayName, id: "close-\(row)")
            close.tintColor = Chrome.secondary
            close.setPreferredSymbolConfiguration(.init(pointSize: 13, weight: .medium), forImageIn: .normal)
            close.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            close.onTap { [weak self] in self?.browser.close(node) }
            cell.accessoryView = close
        }
    }

    private func highlight(_ cell: UITableViewCell, active: Bool) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = active ? Chrome.selected : .clear
        background.cornerRadius = 12
        cell.backgroundConfiguration = background
        cell.accessibilityTraits = active ? [.button, .selected] : [.button]
    }

    private func collapse(_ node: TabNode) {
        guard model.tree.node(node.id) === node else { return }
        node.collapsed.toggle()
        if !model.isPrivate { model.changed() }
        browser.refreshTabs(force: true)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        let node = nodes[indexPath.row]
        if node.isFolder { collapse(node); return }
        finish(for: node) { browser in
            browser.model.select(node)
            browser.showCurrent()
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
      -> UISwipeActionsConfiguration? {
        let node = nodes[indexPath.row]
        let close = UIContextualAction(style: .destructive, title: node.isFolder ? "Ungroup" : "Close") { [weak self] _, _, finish in
            finish(true)
            self?.browser.close(node)
        }
        return UISwipeActionsConfiguration(actions: [close])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
      -> UIContextMenuConfiguration? {
        let node = nodes[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.menu(for: node)
        }
    }

    private func menu(for node: TabNode) -> UIMenu? {
        guard model.tree.node(node.id) === node else { return nil }
        var items: [UIMenuElement] = []
        let tree = model.tree
        let pinned = tree.isPinned(node)
        if !pinned {
            items.append(UIAction(node.isFolder ? "New Tab in Folder" : "New Child Tab", "plus") { [weak self] in
                self?.finish(for: node) { $0.openTab(parent: node, focus: true) }
            })
        }
        if let url = node.url {
            items.append(UIAction("Duplicate", "plus.square.on.square") { [weak self] in
                self?.finish(for: node) { browser in
                    guard node.url == url else { return }
                    browser.openTab(url: url, parent: node)
                }
            })
            items.append(UIAction("Copy Link", "doc.on.doc") { [weak self] in
                guard let self, model.tree.node(node.id) === node, node.url == url else { return }
                UIPasteboard.general.url = url
            })
        }
        if !node.isFolder {
            items.append(UIAction(pinned ? "Unpin" : "Pin", pinned ? "pin.slash" : "pin") { [weak self] in
                guard let self, model.tree === tree, tree.node(node.id) === node else { return }
                if pinned { tree.unpin(node) } else { tree.pin(node) }
                if !model.isPrivate { model.changed() }
                browser.refreshTabs(force: true)
            })
        }
        if !pinned {
            if node.depth > 0 {
                items.append(UIAction("Move to Top Level", "arrow.up.left") { [weak self] in
                    guard let self, model.tree === tree, tree.node(node.id) === node else { return }
                    tree.insert(node)
                    if !model.isPrivate { model.changed() }
                    browser.refreshTabs(force: true)
                })
            }
            items.append(UIAction(node.isFolder ? "Rename Folder" : "Group in Folder", "folder.badge.plus") { [weak self] in
                self?.nameFolder(node)
            })
        }
        if !model.isPrivate, model.history != nil, node.url != nil {
            items.append(UIAction("Archive Tab", "archivebox") { [weak self] in self?.browser.close(node, archive: true) })
        }
        items.append(UIAction(node.isFolder ? "Ungroup" : "Close Tab", "xmark", destructive: true) { [weak self] in
            self?.browser.close(node)
        })
        if !node.children.isEmpty {
            items.append(UIAction("Close Branch", "trash", destructive: true) { [weak self] in
                self?.browser.close(node, subtree: true)
            })
        }
        return UIMenu(children: items)
    }

    private func nameFolder(_ node: TabNode) {
        guard model.tree.node(node.id) === node else { return }
        let host = embedded ? browser as UIViewController : self
        let alert = UIAlertController(title: node.isFolder ? "Rename Folder" : "New Folder", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Folder name"
            if node.isFolder { field.text = node.title }
        }
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak alert, weak self] _ in
            guard let self, let name = BrowserModel.validName(alert?.textFields?.first?.text ?? ""),
                  model.tree.node(node.id) === node else { return }
            if node.isFolder { node.title = name } else { model.tree.group([node], name: name) }
            if !model.isPrivate { model.changed() }
            browser.refreshTabs(force: true)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        host.present(alert, animated: true)
    }
}
