import Darwin
import Dispatch
import Foundation
import XPC

// On-demand root LaunchDaemon: launchd starts iodumpd when the app or CLI looks
// up wiki.qaq.iodump.service, and iodumpd exits 3 seconds after the last client
// disconnects.

private let idleExitDelay: DispatchTimeInterval = .seconds(3)
private let executableSuffix = "/usr/libexec/iodumpd"
private let queue = DispatchQueue(label: "wiki.qaq.iodumpd")

guard let ownPath = executablePath(pid: getpid()), ownPath.hasSuffix(executableSuffix) else {
    NSLog("iodumpd: refusing to start from an unrecognised path")
    exit(EX_CONFIG)
}
private let installRoot = String(ownPath.dropLast(executableSuffix.count))
private let authenticator = PeerAuthenticator(installRoot: installRoot)

private var peers = 0
private var idleGeneration = 0

private func scheduleIdleExit() {
    idleGeneration += 1
    let generation = idleGeneration
    queue.asyncAfter(deadline: .now() + idleExitDelay) {
        if peers == 0 && generation == idleGeneration {
            exit(EX_OK)
        }
    }
}

/// Writes `data` into an unlinked `0600` temporary file and returns a seeked-to-0
/// file descriptor for XPC transfer. The raw tree never touches disk.
@Sendable
private func makeAnonymousFD(containing data: Data) -> Int32 {
    var template = Array("/tmp/iodumpd-archive.XXXXXX".utf8CString)
    let fd = template.withUnsafeMutableBufferPointer { buffer -> Int32 in
        guard let base = buffer.baseAddress else { return -1 }
        return mkstemp(base)
    }
    guard fd >= 0 else { return -1 }

    // Immediately unlink so no residual file remains on disk after the fd closes.
    _ = template.withUnsafeBufferPointer { buffer -> Int32 in
        guard let base = buffer.baseAddress else { return -1 }
        return unlink(base)
    }

    let written = data.withUnsafeBytes { rawBuffer -> Bool in
        guard let base = rawBuffer.baseAddress else { return true }
        var offset = 0
        while offset < rawBuffer.count {
            let chunk = write(fd, base.advanced(by: offset), rawBuffer.count - offset)
            if chunk <= 0 {
                if chunk < 0 && errno == EINTR { continue }
                return false
            }
            offset += chunk
        }
        return true
    }

    guard written, lseek(fd, 0, SEEK_SET) == 0 else {
        close(fd)
        return -1
    }
    return fd
}

@Sendable
private func handleDump(into reply: xpc_object_t) {
    do {
        let collector = DeviceTreeCollector()
        let capture = try collector.captureSanitized()
        let archiveData = try IOTDArchive.encode(capture)
        let fd = makeAnonymousFD(containing: archiveData)
        guard fd >= 0 else {
            xpc_dictionary_set_bool(reply, AppProtocol.okKey, false)
            xpc_dictionary_set_string(reply, AppProtocol.errorKey, "Failed to allocate transfer file descriptor.")
            return
        }
        xpc_dictionary_set_bool(reply, AppProtocol.okKey, true)
        xpc_dictionary_set_fd(reply, AppProtocol.archiveFDKey, fd)
        close(fd)
    } catch {
        xpc_dictionary_set_bool(reply, AppProtocol.okKey, false)
        xpc_dictionary_set_string(reply, AppProtocol.errorKey, error.localizedDescription)
    }
}

private func handle(_ message: xpc_object_t, from peer: xpc_connection_t) {
    guard xpc_get_type(message) == AppXPC.typeDictionary,
          let operation = xpc_dictionary_get_string(message, AppProtocol.operationKey),
          let reply = xpc_dictionary_create_reply(message) else { return }

    switch String(cString: operation) {
    case AppProtocol.hello:
        xpc_dictionary_set_string(reply, AppProtocol.rootKey, installRoot)
    case AppProtocol.dump:
        handleDump(into: reply)
    default:
        return
    }
    xpc_connection_send_message(peer, reply)
}

guard let listener = AppProtocol.serviceName.withCString({
    daemonCreateMachServiceListener($0, queue, machServiceListener)
}) else {
    exit(EX_UNAVAILABLE)
}

xpc_connection_set_event_handler(listener) { peer in
    guard xpc_get_type(peer) == AppXPC.typeConnection else { return }
    guard authenticator.authenticate(peer) else {
        xpc_connection_cancel(peer)
        return
    }
    peers += 1
    idleGeneration += 1
    xpc_connection_set_event_handler(peer) { message in
        guard xpc_get_type(message) != AppXPC.typeError else {
            peers -= 1
            if peers == 0 { scheduleIdleExit() }
            return
        }
        handle(message, from: peer)
    }
    xpc_connection_activate(peer)
}
xpc_connection_activate(listener)
scheduleIdleExit()
dispatchMain()
