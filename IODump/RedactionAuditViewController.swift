import UIKit

final class RedactionAuditViewController: UITableViewController {
    private struct Group {
        let category: RedactionCategory
        let entries: [RedactedEntry]
    }

    private let groups: [Group]

    init(entries: [RedactedEntry]) {
        self.groups = RedactionCategory.allCases.compactMap { category in
            let matching = entries.filter { $0.category == category }
            return matching.isEmpty ? nil : Group(category: category, entries: matching)
        }
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Privacy Audit")
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "RedactedCell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        max(groups.count, 1)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !groups.isEmpty else { return nil }
        let group = groups[section]
        return "\(localizedCategoryName(group.category)) (\(group.entries.count))"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups.isEmpty ? 1 : groups[section].entries.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "RedactedCell", for: indexPath)
        cell.selectionStyle = .none

        if groups.isEmpty {
            var config = UIListContentConfiguration.cell()
            config.text = String(localized: "No private properties were found in this tree.")
            config.textProperties.color = .secondaryLabel
            cell.contentConfiguration = config
            return cell
        }

        let entry = groups[indexPath.section].entries[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.text = entry.key
        config.textProperties.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        config.secondaryText = "\(entry.path) · \(entry.byteCount) B"
        config.secondaryTextProperties.color = .secondaryLabel
        config.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        cell.contentConfiguration = config
        return cell
    }

    private func localizedCategoryName(_ category: RedactionCategory) -> String {
        switch category {
        case .deviceIdentifier:
            return String(localized: "Device Identifier")
        case .hardwareSerial:
            return String(localized: "Hardware Serial")
        case .networkMAC:
            return String(localized: "Network MAC Address")
        case .cellularIdentifier:
            return String(localized: "Cellular Identifier")
        case .nonceOrSecret:
            return String(localized: "Nonce, Seed, or Ticket")
        case .nvramOption:
            return String(localized: "NVRAM Option")
        case .syscfgBlob:
            return String(localized: "Raw SysCfg Data")
        case .fingerprintMatch:
            return String(localized: "Embedded Fingerprint Match")
        }
    }
}
