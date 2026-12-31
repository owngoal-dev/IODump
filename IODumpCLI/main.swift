import Darwin
import Dispatch
import Foundation
import XPC

@_silgen_name("xpc_connection_create_mach_service")
private func cliCreateMachServiceConnection(
    _ name: UnsafePointer<CChar>,
    _ queue: DispatchQueue?,
    _ flags: UInt64
) -> xpc_connection_t?

private func printUsage() {
    let text = """
    iodump — Export sanitized Apple IODeviceTree (.iotd) archives

    Usage:
      iodump dump [-o <path.iotd> | --stdout] [--audit]
      iodump inspect <file.iotd>
      iodump verify <file.iotd>
      iodump --help

    Commands:
      dump      Capture the live device's IODeviceTree, strip private values, and write a .iotd file.
                Defaults to ./<ProductType>_<HardwareModel>_<OSVersion>_<Build>.iotd.
      inspect   Print metadata and node coverage statistics for an existing .iotd file.
      verify    Verify that a .iotd file is valid ioreg-compatible XML and contains no sensitive keys.
    """
    print(text)
}

private func printStderr(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

private func readAllBytes(from fd: Int32) -> Data? {
    defer { close(fd) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = read(fd, &buffer, buffer.count)
        if count > 0 {
            data.append(buffer, count: count)
        } else if count == 0 {
            return data
        } else if errno == EINTR {
            continue
        } else {
            return nil
        }
    }
}

/// Attempts a single bounded dump request through `iodumpd`; returns nil if no daemon answers.
private func requestDumpFromDaemon() -> Data? {
    let queue = DispatchQueue(label: "wiki.qaq.iodump.cli")
    guard let connection = AppProtocol.serviceName.withCString({
        cliCreateMachServiceConnection($0, queue, 0)
    }) else {
        return nil
    }
    xpc_connection_set_event_handler(connection) { _ in }
    xpc_connection_activate(connection)

    let request = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_string(request, AppProtocol.operationKey, AppProtocol.dump)

    let semaphore = DispatchSemaphore(value: 0)
    var payload: Data?

    xpc_connection_send_message_with_reply(connection, request, queue) { reply in
        defer {
            xpc_connection_cancel(connection)
            semaphore.signal()
        }
        guard xpc_get_type(reply) == AppXPC.typeDictionary,
              xpc_dictionary_get_bool(reply, AppProtocol.okKey) else {
            return
        }
        let fd = xpc_dictionary_dup_fd(reply, AppProtocol.archiveFDKey)
        guard fd >= 0 else { return }
        payload = readAllBytes(from: fd)
    }

    if semaphore.wait(timeout: .now() + .seconds(10)) == .timedOut {
        xpc_connection_cancel(connection)
        return nil
    }
    return payload
}

private func runDump(args: [String]) -> Int32 {
    var outputPath: String?
    var toStdout = false
    var showAudit = false

    var index = 0
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "-o", "--output":
            guard index + 1 < args.count else {
                printStderr("error: \(arg) requires a file path")
                return 2
            }
            outputPath = args[index + 1]
            index += 2
        case "--stdout", "-":
            toStdout = true
            index += 1
        case "--audit":
            showAudit = true
            index += 1
        case "-h", "--help":
            printUsage()
            return 0
        default:
            printStderr("error: unknown option '\(arg)'")
            return 2
        }
    }

    do {
        let data: Data
        let sourceLabel: String
        if let daemonData = requestDumpFromDaemon() {
            data = daemonData
            sourceLabel = "iodumpd"
        } else {
            let capture = try DeviceTreeCollector().captureSanitized()
            data = try IOTDArchive.encode(capture)
            sourceLabel = "in-process"
        }

        let decoded = try IOTDArchive.decode(data)
        let info = decoded.metadata?.deviceInfo ?? DeviceInfo.current()

        if toStdout {
            FileHandle.standardOutput.write(data)
        } else {
            let destination = outputPath ?? info.suggestedFilename
            try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
            print("Exported \(destination) (\(sourceLabel))")
            print("  Device:   \(info.productType) (\(info.hardwareModel))")
            print("  OS:       \(info.displayOSVersion)")
            print("  Tree:     \(decoded.diagnostics.nodeCount) nodes, \(decoded.diagnostics.propertyCount) properties")
            print("  Redacted: \(decoded.metadata?.redactedCount ?? 0) private properties removed")
            print("  Size:     \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))")
            if decoded.diagnostics.propertyReadFailures > 0 {
                printStderr("warning: \(decoded.diagnostics.propertyReadFailures) nodes had unreadable properties")
            }
        }

        if showAudit, let entries = decoded.metadata?.redactedEntries {
            printStderr("Redacted properties (\(entries.count)):")
            for entry in entries {
                printStderr("  [\(entry.category.rawValue)] \(entry.path) :: \(entry.key) (\(entry.byteCount) B)")
            }
        }
        return 0
    } catch {
        printStderr("error: \(error.localizedDescription)")
        return 1
    }
}

private func runInspect(args: [String]) -> Int32 {
    guard let filePath = args.first else {
        printStderr("error: inspect requires a .iotd file path")
        return 2
    }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
        let archive = try IOTDArchive.decode(data)

        print("File: \(filePath) (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))")
        if let meta = archive.metadata {
            print("  Format:   .iotd v\(meta.formatVersion) (\(meta.generator))")
            print("  Device:   \(meta.deviceInfo.productType) (\(meta.deviceInfo.hardwareModel))")
            print("  OS:       \(meta.deviceInfo.displayOSVersion)")
            print("  Exported: \(meta.exportedAtISO8601)")
            print("  Redacted: \(meta.redactedCount) properties")
        } else {
            print("  Format:   raw ioreg IODeviceTree plist")
        }
        print("  Tree:     \(archive.diagnostics.nodeCount) nodes, \(archive.diagnostics.propertyCount) properties")
        print("  Coverage: /chosen=\(archive.diagnostics.hasChosenNode) /arm-io=\(archive.diagnostics.hasArmIONode) /arm-io/pmgr=\(archive.diagnostics.hasPMGRNode) /chosen/lock-regs=\(archive.diagnostics.hasLockRegsNode)")
        print("  Audit:    \(archive.remainingSensitiveKeys.isEmpty ? "CLEAN (0 sensitive keys)" : "WARNING (\(archive.remainingSensitiveKeys.count) sensitive keys present)")")
        return 0
    } catch {
        printStderr("error: \(error.localizedDescription)")
        return 1
    }
}

private func runVerify(args: [String]) -> Int32 {
    guard let filePath = args.first else {
        printStderr("error: verify requires a .iotd file path")
        return 2
    }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
        guard data.starts(with: Data("<?xml".utf8)) else {
            printStderr("FAIL: file does not start with an XML Property List header (<?xml)")
            return 1
        }
        let archive = try IOTDArchive.decode(data)
        if !archive.remainingSensitiveKeys.isEmpty {
            printStderr("FAIL: found \(archive.remainingSensitiveKeys.count) sensitive keys:")
            for entry in archive.remainingSensitiveKeys {
                printStderr("  [\(entry.category.rawValue)] \(entry.path) :: \(entry.key)")
            }
            return 1
        }
        print("OK: valid sanitized .iotd (\(archive.diagnostics.nodeCount) nodes, \(archive.diagnostics.propertyCount) properties)")
        return 0
    } catch {
        printStderr("FAIL: \(error.localizedDescription)")
        return 1
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let exitCode: Int32
switch arguments.first {
case nil, "-h", "--help":
    printUsage()
    exitCode = 0
case "dump":
    exitCode = runDump(args: Array(arguments.dropFirst()))
case "inspect":
    exitCode = runInspect(args: Array(arguments.dropFirst()))
case "verify":
    exitCode = runVerify(args: Array(arguments.dropFirst()))
default:
    printStderr("error: unknown command '\(arguments[0])'")
    printUsage()
    exitCode = 2
}

exit(exitCode)
