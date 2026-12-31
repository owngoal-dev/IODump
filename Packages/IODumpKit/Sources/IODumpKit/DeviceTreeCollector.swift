import CIOKitBridge
import Foundation

public enum DeviceTreeCollectorError: LocalizedError {
    case iokitUnavailable
    case captureFailed(Int32)
    case missingDeviceTreeRoot

    public var errorDescription: String? {
        switch self {
        case .iokitUnavailable:
            return "IOKit.framework is not available in this runtime environment."
        case let .captureFailed(code):
            return "Failed to read IODeviceTree from IOKit (kern_return_t \(code))."
        case .missingDeviceTreeRoot:
            return "The captured IOKit registry did not contain a device-tree root entry."
        }
    }
}

public struct CaptureDiagnostics: Codable, Equatable, Sendable {
    public let nodeCount: Int
    public let propertyCount: Int
    public let propertyReadFailures: Int
    public let hasChosenNode: Bool
    public let hasArmIONode: Bool
    public let hasPMGRNode: Bool
    public let hasLockRegsNode: Bool

    public init(
        nodeCount: Int,
        propertyCount: Int,
        propertyReadFailures: Int,
        hasChosenNode: Bool,
        hasArmIONode: Bool,
        hasPMGRNode: Bool,
        hasLockRegsNode: Bool
    ) {
        self.nodeCount = nodeCount
        self.propertyCount = propertyCount
        self.propertyReadFailures = propertyReadFailures
        self.hasChosenNode = hasChosenNode
        self.hasArmIONode = hasArmIONode
        self.hasPMGRNode = hasPMGRNode
        self.hasLockRegsNode = hasLockRegsNode
    }

    public var looksComplete: Bool {
        hasChosenNode && hasArmIONode && propertyReadFailures == 0
    }
}

public struct CapturedDeviceTree {
    public let deviceInfo: DeviceInfo
    public let sanitizedRegistryRoot: [String: Any]
    public let treeRoot: DeviceTreeNode
    public let sanitizationReport: SanitizationReport
    public let diagnostics: CaptureDiagnostics
    public let capturedAt: Date

    public init(
        deviceInfo: DeviceInfo,
        sanitizedRegistryRoot: [String: Any],
        treeRoot: DeviceTreeNode,
        sanitizationReport: SanitizationReport,
        diagnostics: CaptureDiagnostics,
        capturedAt: Date
    ) {
        self.deviceInfo = deviceInfo
        self.sanitizedRegistryRoot = sanitizedRegistryRoot
        self.treeRoot = treeRoot
        self.sanitizationReport = sanitizationReport
        self.diagnostics = diagnostics
        self.capturedAt = capturedAt
    }
}

public struct DeviceTreeCollector {
    private let sanitizer: PrivacySanitizer

    public init(sanitizer: PrivacySanitizer = PrivacySanitizer()) {
        self.sanitizer = sanitizer
    }

    public static var isIOKitAvailable: Bool {
        iodump_iokit_is_available()
    }

    /// Captures and immediately sanitizes the live device's `IODeviceTree`.
    /// Raw sensitive values are never written to disk and are discarded once sanitization returns.
    public func captureSanitized(deviceInfo: DeviceInfo = .current()) throws -> CapturedDeviceTree {
        guard iodump_iokit_is_available() else {
            throw DeviceTreeCollectorError.iokitUnavailable
        }

        let result = iodump_capture_device_tree()
        guard result.errorCode == 0, let cfRoot = result.rootEntry else {
            throw DeviceTreeCollectorError.captureFailed(result.errorCode)
        }

        // Transfer ownership from the +1 CF result into ARC.
        let nsDict = cfRoot.takeRetainedValue() as NSDictionary

        guard let rawRoot = nsDict as? [String: Any] else {
            throw DeviceTreeCollectorError.missingDeviceTreeRoot
        }

        return try process(
            rawRoot: rawRoot,
            propertyReadFailures: Int(result.propertyReadFailures),
            deviceInfo: deviceInfo
        )
    }

    /// Processes an in-memory `ioreg`-style root dictionary through the same sanitization and diagnostic pipeline.
    public func process(
        rawRoot: [String: Any],
        propertyReadFailures: Int = 0,
        deviceInfo: DeviceInfo = .current(),
        capturedAt: Date = Date()
    ) throws -> CapturedDeviceTree {
        let (sanitizedRoot, report) = sanitizer.sanitize(rootRegistryDictionary: rawRoot)

        guard let deviceTreeDict = Self.extractDeviceTreeRoot(from: sanitizedRoot) else {
            throw DeviceTreeCollectorError.missingDeviceTreeRoot
        }

        let treeNode = DeviceTreeNode.fromDeviceTreeDictionary(deviceTreeDict)
        let diagnostics = Self.diagnose(tree: treeNode, propertyReadFailures: propertyReadFailures)

        return CapturedDeviceTree(
            deviceInfo: deviceInfo,
            sanitizedRegistryRoot: sanitizedRoot,
            treeRoot: treeNode,
            sanitizationReport: report,
            diagnostics: diagnostics,
            capturedAt: capturedAt
        )
    }

    public static func extractDeviceTreeRoot(from registryRoot: [String: Any]) -> [String: Any]? {
        if (registryRoot["IORegistryEntryName"] as? String) == "device-tree" {
            return registryRoot
        }
        guard let children = registryRoot["IORegistryEntryChildren"] as? [[String: Any]] else {
            return nil
        }
        return children.first { ($0["IORegistryEntryName"] as? String) == "device-tree" }
    }

    public static func diagnose(tree: DeviceTreeNode, propertyReadFailures: Int) -> CaptureDiagnostics {
        var paths = Set<String>()
        func walk(_ node: DeviceTreeNode) {
            paths.insert(node.path)
            for child in node.children {
                walk(child)
            }
        }
        walk(tree)

        return CaptureDiagnostics(
            nodeCount: tree.totalNodeCount,
            propertyCount: tree.totalPropertyCount,
            propertyReadFailures: propertyReadFailures,
            hasChosenNode: paths.contains("/chosen"),
            hasArmIONode: paths.contains("/arm-io"),
            hasPMGRNode: paths.contains("/arm-io/pmgr"),
            hasLockRegsNode: paths.contains("/chosen/lock-regs")
        )
    }
}
