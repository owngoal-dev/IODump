import UIKit

final class TreeBrowserViewController: UITableViewController, UISearchResultsUpdating {
    private let node: DeviceTreeNode
    private let isRoot: Bool
    private var searchResults: [DeviceTreeNode] = []
    private var isSearching = false

    private lazy var searchController: UISearchController = {
        let controller = UISearchController(searchResultsController: nil)
        controller.searchResultsUpdater = self
        controller.obscuresBackgroundDuringPresentation = false
        controller.searchBar.placeholder = String(localized: "Search nodes or keys")
        return controller
    }()

    init(node: DeviceTreeNode, isRoot: Bool) {
        self.node = node
        self.isRoot = isRoot
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = isRoot ? String(localized: "Device Tree") : node.name
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.searchController = searchController
        definesPresentationContext = true

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "NodeCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PropCell")
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            isSearching = false
            searchResults = []
        } else {
            isSearching = true
            searchResults = node.search(query)
        }
        tableView.reloadData()
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        if isSearching { return 1 }
        return 2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if isSearching {
            return String(localized: "Matches")
        }
        if section == 0 {
            return node.children.isEmpty ? nil : String(localized: "Child Nodes")
        }
        return node.properties.isEmpty ? nil : String(localized: "Properties")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if isSearching {
            return searchResults.count
        }
        return section == 0 ? node.children.count : node.properties.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isSearching {
            let cell = tableView.dequeueReusableCell(withIdentifier: "NodeCell", for: indexPath)
            let match = searchResults[indexPath.row]
            var config = UIListContentConfiguration.subtitleCell()
            config.text = match.name
            config.textProperties.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
            config.secondaryText = match.path
            config.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            config.secondaryTextProperties.color = .secondaryLabel
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            return cell
        }

        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "NodeCell", for: indexPath)
            let child = node.children[indexPath.row]
            var config = UIListContentConfiguration.valueCell()
            config.text = child.name
            config.textProperties.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
            config.secondaryText = "\(child.properties.count)"
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "PropCell", for: indexPath)
        let prop = node.properties[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.text = prop.key
        config.textProperties.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        config.secondaryText = prop.formattedValue
        config.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        config.secondaryTextProperties.color = .secondaryLabel
        config.secondaryTextProperties.numberOfLines = 3
        cell.contentConfiguration = config
        cell.accessoryType = .none
        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        if isSearching {
            let target = searchResults[indexPath.row]
            navigationController?.pushViewController(
                TreeBrowserViewController(node: target, isRoot: false),
                animated: true
            )
            return
        }

        if indexPath.section == 0 {
            let child = node.children[indexPath.row]
            navigationController?.pushViewController(
                TreeBrowserViewController(node: child, isRoot: false),
                animated: true
            )
        } else {
            let prop = node.properties[indexPath.row]
            UIPasteboard.general.string = "\(node.path) \(prop.key) = \(prop.formattedValue)"
        }
    }
}
