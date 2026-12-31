/// The wire between the app, CLI, and daemon: a closed list of operations, and
/// never `exec(path, argv)`. Add an operation here, in `IODumpd/main.swift`, and
/// in `AGENTS.md` together.
enum AppProtocol {
    static let serviceName = "wiki.qaq.iodump.service"
    static let clientEntitlement = "wiki.qaq.iodump.client"

    /// Executables allowed to connect, relative to the install root.
    static let clientPaths = [
        "/Applications/IODump.app/IODump",
        "/usr/bin/iodump",
    ]

    static let operationKey = "op"
    static let rootKey = "root"
    static let okKey = "ok"
    static let errorKey = "error"
    static let archiveFDKey = "archive_fd"

    /// Answers the install root the daemon derived from its own path.
    static let hello = "hello"

    /// Captures and sanitizes the live IODeviceTree as root, writes the `.iotd`
    /// XML archive to an unlinked `0600` temporary file, and returns its fd.
    static let dump = "dump"
}
