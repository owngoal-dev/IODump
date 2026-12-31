import UIKit

final class RootViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case device
        case export
        case inspection
    }

    private let client = DaemonClient()
    private let localDeviceInfo = DeviceInfo.current()

    private var backendState: BackendState = .connecting
    private var snapshot: DumpSnapshot?
    private var captureError: String?
    private var isCapturing = true

    private lazy var refreshBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(refreshTapped)
        )
        item.accessibilityLabel = String(localized: "Refresh")
        return item
    }()

    private lazy var settingsBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            style: .plain,
            target: self,
            action: #selector(settingsTapped)
        )
        item.accessibilityLabel = String(localized: "Settings")
        return item
    }()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "IODump"
        navigationItem.largeTitleDisplayMode = .always
        navigationItem.rightBarButtonItems = [settingsBarItem, refreshBarItem]
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ValueCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ActionCell")

        startResolveAndCapture()
    }

    func openExternalArchive(at url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try IOTDArchive.decode(data)
            let browser = TreeBrowserViewController(node: decoded.treeRoot, isRoot: true)
            navigationController?.pushViewController(browser, animated: true)
        } catch {
            presentErrorAlert(message: error.localizedDescription)
        }
    }

    // MARK: - Capture Lifecycle

    private func startResolveAndCapture() {
        isCapturing = true
        captureError = nil
        refreshBarItem.isEnabled = false
        tableView.reloadData()

        client.resolveBackend { [weak self] state in
            guard let self else { return }
            self.backendState = state
            self.performCapture()
        }
    }

    private func performCapture() {
        isCapturing = true
        captureError = nil
        refreshBarItem.isEnabled = false
        tableView.reloadData()

        client.captureDump { [weak self] result in
            guard let self else { return }
            self.isCapturing = false
            self.refreshBarItem.isEnabled = true
            switch result {
            case let .success(captured):
                self.snapshot = captured
                self.captureError = nil
            case let .failure(error):
                self.snapshot = nil
                self.captureError = error.localizedDescription
            }
            self.tableView.reloadData()
        }
    }

    @objc private func refreshTapped() {
        performCapture()
    }

    @objc private func settingsTapped() {
        let settings = SettingsViewController(backendState: backendState)
        navigationController?.pushViewController(settings, animated: true)
    }

    // MARK: - Export

    private func exportArchive(sourceIndexPath: IndexPath) {
        guard let snapshot else { return }
        do {
            let exportURL = try writeExportFile(snapshot: snapshot)
            let activity = UIActivityViewController(
                activityItems: [exportURL],
                applicationActivities: nil
            )
            if let popover = activity.popoverPresentationController {
                if let cell = tableView.cellForRow(at: sourceIndexPath), cell.window != nil {
                    popover.sourceView = cell
                    popover.sourceRect = cell.bounds
                } else {
                    popover.sourceView = view
                    popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                    popover.permittedArrowDirections = []
                }
            }
            present(activity, animated: true)
        } catch {
            presentErrorAlert(message: error.localizedDescription)
        }
    }

    private func writeExportFile(snapshot: DumpSnapshot) throws -> URL {
        let fileManager = FileManager.default
        let bundleID = Bundle.main.bundleIdentifier ?? "wiki.qaq.iodump"
        var candidates: [URL] = []
        if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            candidates.append(documents.appendingPathComponent(bundleID, isDirectory: true))
        }
        if let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            candidates.append(caches.appendingPathComponent(bundleID, isDirectory: true))
        }
        let tempDir = fileManager.temporaryDirectory
        candidates.append(tempDir.appendingPathComponent(bundleID, isDirectory: true))
        candidates.append(tempDir.appendingPathComponent("\(bundleID)-\(UUID().uuidString)", isDirectory: true))
        let systemTmp = URL(fileURLWithPath: "/tmp", isDirectory: true)
        if tempDir.standardizedFileURL != systemTmp.standardizedFileURL {
            candidates.append(systemTmp.appendingPathComponent("\(bundleID)-\(UUID().uuidString)", isDirectory: true))
        }
        return try IOTDArchive.writeExport(
            snapshot.archiveData,
            filename: snapshot.deviceInfo.suggestedFilename,
            candidateDirectories: candidates,
            fileManager: fileManager
        )
    }

    private func presentErrorAlert(message: String) {
        let alert = UIAlertController(
            title: String(localized: "Unable to Export"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .device:
            return String(localized: "Device")
        case .export:
            return String(localized: "Archive")
        case .inspection:
            return String(localized: "Inspection")
        case nil:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .device:
            return 4
        case .export:
            return 1
        case .inspection:
            return 3
        case nil:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let section = Section(rawValue: indexPath.section) else {
            return UITableViewCell()
        }

        switch section {
        case .device:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ValueCell", for: indexPath)
            let info = snapshot?.deviceInfo ?? localDeviceInfo
            var config = UIListContentConfiguration.valueCell()
            switch indexPath.row {
            case 0:
                config.text = String(localized: "Model")
                config.secondaryText = info.productType
            case 1:
                config.text = String(localized: "Board")
                config.secondaryText = info.hardwareModel
            case 2:
                config.text = String(localized: "System")
                config.secondaryText = info.displayOSVersion
            default:
                config.text = String(localized: "Memory")
                config.secondaryText = info.formattedMemory
            }
            cell.contentConfiguration = config
            cell.accessoryType = .none
            cell.selectionStyle = .none
            return cell

        case .export:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ActionCell", for: indexPath)
            var config = UIListContentConfiguration.valueCell()
            if isCapturing {
                config.text = String(localized: "Capturing Device Tree…")
                config.textProperties.color = .secondaryLabel
                config.image = UIImage(systemName: "square.and.arrow.up")
                config.imageProperties.tintColor = .secondaryLabel
                cell.selectionStyle = .none
                cell.accessoryView = makeSpinner()
            } else if let snapshot {
                config.text = String(localized: "Export .iotd")
                config.textProperties.color = .tintColor
                config.secondaryText = ByteCountFormatter.string(
                    fromByteCount: Int64(snapshot.archiveData.count),
                    countStyle: .file
                )
                config.image = UIImage(systemName: "square.and.arrow.up")
                config.imageProperties.tintColor = .tintColor
                cell.selectionStyle = .default
                cell.accessoryView = nil
            } else {
                config.text = captureError ?? String(localized: "Capture Unavailable")
                config.textProperties.color = .systemRed
                config.image = UIImage(systemName: "exclamationmark.triangle")
                config.imageProperties.tintColor = .systemRed
                cell.selectionStyle = .none
                cell.accessoryView = nil
            }
            cell.contentConfiguration = config
            cell.accessoryType = .none
            return cell

        case .inspection:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ValueCell", for: indexPath)
            var config = UIListContentConfiguration.valueCell()
            switch indexPath.row {
            case 0:
                config.text = String(localized: "Device Tree")
                if let diag = snapshot?.decoded.diagnostics {
                    config.secondaryText = "\(diag.nodeCount) / \(diag.propertyCount)"
                } else {
                    config.secondaryText = isCapturing ? String(localized: "Preparing…") : "—"
                }
                cell.accessoryType = snapshot == nil ? .none : .disclosureIndicator
                cell.selectionStyle = snapshot == nil ? .none : .default
            case 1:
                config.text = String(localized: "Privacy Audit")
                if let snapshot {
                    config.secondaryText = "\(snapshot.redactedEntries.count)"
                } else {
                    config.secondaryText = isCapturing ? String(localized: "Preparing…") : "—"
                }
                cell.accessoryType = snapshot == nil ? .none : .disclosureIndicator
                cell.selectionStyle = snapshot == nil ? .none : .default
            default:
                config.text = String(localized: "Coverage")
                if let diag = snapshot?.decoded.diagnostics {
                    config.secondaryText = diag.looksComplete
                        ? String(localized: "Complete")
                        : String(localized: "Partial")
                } else {
                    config.secondaryText = isCapturing ? String(localized: "Preparing…") : "—"
                }
                cell.accessoryType = .none
                cell.selectionStyle = .none
            }
            cell.contentConfiguration = config
            return cell
        }
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let section = Section(rawValue: indexPath.section), let snapshot else { return }

        switch section {
        case .device:
            break
        case .export:
            exportArchive(sourceIndexPath: indexPath)
        case .inspection:
            if indexPath.row == 0 {
                let browser = TreeBrowserViewController(node: snapshot.decoded.treeRoot, isRoot: true)
                navigationController?.pushViewController(browser, animated: true)
            } else if indexPath.row == 1 {
                let audit = RedactionAuditViewController(entries: snapshot.redactedEntries)
                navigationController?.pushViewController(audit, animated: true)
            }
        }
    }

    private func makeSpinner() -> UIActivityIndicatorView {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        return spinner
    }
}
