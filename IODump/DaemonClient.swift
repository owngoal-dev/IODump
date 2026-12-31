import Darwin
import Dispatch
import Foundation
import XPC

@_silgen_name("xpc_connection_create_mach_service")
private func appCreateMachServiceConnection(
    _ name: UnsafePointer<CChar>,
    _ queue: DispatchQueue?,
    _ flags: UInt64
) -> xpc_connection_t?

enum BackendState: Equatable {
    case connecting
    case privileged(installRoot: String)
    case inProcess

    var isPrivileged: Bool {
        if case .privileged = self { return true }
        return false
    }
}

struct DumpSnapshot {
    let archiveData: Data
    let decoded: DecodedIOTDArchive
    let deviceInfo: DeviceInfo
    let redactedEntries: [RedactedEntry]
}

enum DaemonClientError: LocalizedError {
    case invalidReply
    case daemonError(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidReply:
            return String(localized: "The background helper returned an invalid response.")
        case let .daemonError(message):
            return message
        case .timeout:
            return String(localized: "Timed out waiting for the background helper.")
        }
    }
}

/// Resolves the backend at runtime (`hello` -> `.privileged(installRoot:)` or
/// `.inProcess` after `gracePeriod`) and performs sanitized `.iotd` captures
/// through `iodumpd` when available, or directly in-process otherwise.
final class DaemonClient {
    private static let gracePeriod: TimeInterval = 3
    private static let helloTimeout: DispatchTimeInterval = .seconds(5)
    private static let dumpTimeout: DispatchTimeInterval = .seconds(20)
    private static let retryDelay: DispatchTimeInterval = .seconds(1)

    private let queue = DispatchQueue(label: "wiki.qaq.iodump.client")
    private var firstMiss: Date?
    private var helloGeneration = 0
    private var dumpGeneration = 0
    private(set) var state: BackendState = .connecting

    func resolveBackend(_ completion: @escaping (BackendState) -> Void) {
        queue.async {
            self.firstMiss = nil
            self.state = .connecting
            self.attemptHello(completion)
        }
    }

    func captureDump(_ completion: @escaping (Result<DumpSnapshot, Error>) -> Void) {
        queue.async {
            if self.state.isPrivileged {
                self.captureViaDaemon { result in
                    switch result {
                    case .success:
                        DispatchQueue.main.async { completion(result) }
                    case .failure:
                        self.captureInProcess(completion)
                    }
                }
            } else {
                self.captureInProcess(completion)
            }
        }
    }

    // MARK: - Hello Handshake

    private func attemptHello(_ completion: @escaping (BackendState) -> Void) {
        helloGeneration += 1
        let current = helloGeneration
        guard let connection = AppProtocol.serviceName.withCString({
            appCreateMachServiceConnection($0, queue, 0)
        }) else {
            missedHello(completion)
            return
        }
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_activate(connection)

        let request = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(request, AppProtocol.operationKey, AppProtocol.hello)
        xpc_connection_send_message_with_reply(connection, request, queue) { reply in
            guard current == self.helloGeneration else { return }
            self.helloGeneration += 1
            xpc_connection_cancel(connection)
            if xpc_get_type(reply) == AppXPC.typeDictionary,
               let root = xpc_dictionary_get_string(reply, AppProtocol.rootKey)
            {
                let value = String(cString: root)
                let resolved: BackendState = .privileged(installRoot: value.isEmpty ? "/" : value)
                self.state = resolved
                DispatchQueue.main.async { completion(resolved) }
            } else {
                self.missedHello(completion)
            }
        }
        queue.asyncAfter(deadline: .now() + Self.helloTimeout) {
            guard current == self.helloGeneration else { return }
            self.helloGeneration += 1
            xpc_connection_cancel(connection)
            self.missedHello(completion)
        }
    }

    private func missedHello(_ completion: @escaping (BackendState) -> Void) {
        let first = firstMiss ?? Date()
        firstMiss = first
        guard Date().timeIntervalSince(first) < Self.gracePeriod else {
            state = .inProcess
            DispatchQueue.main.async { completion(.inProcess) }
            return
        }
        queue.asyncAfter(deadline: .now() + Self.retryDelay) {
            self.attemptHello(completion)
        }
    }

    // MARK: - Capture Paths

    private func captureViaDaemon(_ completion: @escaping (Result<DumpSnapshot, Error>) -> Void) {
        dumpGeneration += 1
        let current = dumpGeneration
        guard let connection = AppProtocol.serviceName.withCString({
            appCreateMachServiceConnection($0, queue, 0)
        }) else {
            completion(.failure(DaemonClientError.invalidReply))
            return
        }
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_activate(connection)

        let request = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(request, AppProtocol.operationKey, AppProtocol.dump)
        xpc_connection_send_message_with_reply(connection, request, queue) { reply in
            guard current == self.dumpGeneration else { return }
            self.dumpGeneration += 1
            xpc_connection_cancel(connection)

            guard xpc_get_type(reply) == AppXPC.typeDictionary else {
                completion(.failure(DaemonClientError.invalidReply))
                return
            }
            guard xpc_dictionary_get_bool(reply, AppProtocol.okKey) else {
                let message = xpc_dictionary_get_string(reply, AppProtocol.errorKey).map { String(cString: $0) }
                completion(.failure(DaemonClientError.daemonError(message ?? "Unknown daemon error")))
                return
            }
            let fd = xpc_dictionary_dup_fd(reply, AppProtocol.archiveFDKey)
            guard fd >= 0, let data = Self.readAllBytes(from: fd) else {
                completion(.failure(DaemonClientError.invalidReply))
                return
            }
            do {
                let decoded = try IOTDArchive.decode(data)
                let info = decoded.metadata?.deviceInfo ?? DeviceInfo.current()
                let entries = decoded.metadata?.redactedEntries ?? []
                completion(.success(DumpSnapshot(
                    archiveData: data,
                    decoded: decoded,
                    deviceInfo: info,
                    redactedEntries: entries
                )))
            } catch {
                completion(.failure(error))
            }
        }
        queue.asyncAfter(deadline: .now() + Self.dumpTimeout) {
            guard current == self.dumpGeneration else { return }
            self.dumpGeneration += 1
            xpc_connection_cancel(connection)
            completion(.failure(DaemonClientError.timeout))
        }
    }

    private func captureInProcess(_ completion: @escaping (Result<DumpSnapshot, Error>) -> Void) {
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        do {
            let capture = try DeviceTreeCollector().captureSanitized()
            let data = try IOTDArchive.encode(capture, appVersion: appVersion)
            let decoded = try IOTDArchive.decode(data)
            let snapshot = DumpSnapshot(
                archiveData: data,
                decoded: decoded,
                deviceInfo: capture.deviceInfo,
                redactedEntries: capture.sanitizationReport.redactedEntries
            )
            DispatchQueue.main.async { completion(.success(snapshot)) }
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
        }
    }

    private static func readAllBytes(from fd: Int32) -> Data? {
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
}
