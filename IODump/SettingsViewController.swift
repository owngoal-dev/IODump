import UIKit

final class SettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case backend
        case about
    }

    private let backendState: BackendState

    init(backendState: BackendState) {
        self.backendState = backendState
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Settings")
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .backend:
            return String(localized: "Service")
        case .about:
            return String(localized: "About")
        case nil:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .backend:
            return 1
        case .about:
            return 2
        case nil:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
        guard let section = Section(rawValue: indexPath.section) else { return cell }

        switch section {
        case .backend:
            var config = UIListContentConfiguration.valueCell()
            config.text = String(localized: "Status")
            switch backendState {
            case .connecting:
                config.secondaryText = String(localized: "Connecting…")
            case .privileged:
                config.secondaryText = String(localized: "Connected")
            case .inProcess:
                config.secondaryText = String(localized: "Limited")
            }
            cell.contentConfiguration = config
            cell.accessoryType = .none
            cell.selectionStyle = .none
            return cell

        case .about:
            if indexPath.row == 0 {
                let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
                let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
                var config = UIListContentConfiguration.valueCell()
                config.text = "IODump"
                config.secondaryText = "\(version) (\(build))"
                config.image = UIImage(named: "AppIconMark")
                config.imageProperties.maximumSize = CGSize(width: 28, height: 28)
                config.imageProperties.cornerRadius = 6
                cell.contentConfiguration = config
                cell.accessoryType = .none
                cell.selectionStyle = .none
                return cell
            }

            var config = UIListContentConfiguration.cell()
            config.text = String(localized: "Licenses")
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if Section(rawValue: indexPath.section) == .about && indexPath.row == 1 {
            navigationController?.pushViewController(LicensesViewController(), animated: true)
        }
    }
}
