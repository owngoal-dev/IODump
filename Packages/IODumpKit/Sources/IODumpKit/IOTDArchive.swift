import Foundation

public enum IOTDArchiveError: LocalizedError {
    case encodingFailed(String)
    case decodingFailed(String)
    case invalidStructure(String)
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .encodingFailed(reason):
            return "Could not encode .iotd archive: \(reason)"
        case let .decodingFailed(reason):
            return "Could not decode .iotd archive: \(reason)"
        case let .invalidStructure(reason):
            return "Invalid .iotd archive structure: \(reason)"
        case let .exportFailed(reason):
            return "Could not write .iotd archive: \(reason)"
        }
    }
}

public struct IOTDMetadata: Codable, Equatable, Sendable {
    public let formatVersion: Int
    public let generator: String
    public let sanitized: Bool
    public let exportedAtISO8601: String
    public let deviceInfo: DeviceInfo
    public let diagnostics: CaptureDiagnostics
    public let redactedCount: Int
    public let redactedKeys: [String]
    public let redactedEntries: [RedactedEntry]

    public init(
        formatVersion: Int = 1,
        generator: String = "IODump",
        sanitized: Bool = true,
        exportedAtISO8601: String,
        deviceInfo: DeviceInfo,
        diagnostics: CaptureDiagnostics,
        redactedCount: Int,
        redactedKeys: [String],
        redactedEntries: [RedactedEntry] = []
    ) {
        self.formatVersion = formatVersion
        self.generator = generator
        self.sanitized = sanitized
        self.exportedAtISO8601 = exportedAtISO8601
        self.deviceInfo = deviceInfo
        self.diagnostics = diagnostics
        self.redactedCount = redactedCount
        self.redactedKeys = redactedKeys
        self.redactedEntries = redactedEntries
    }

    func toPropertyListDictionary() -> [String: Any] {
        let encodedEntries: [[String: Any]] = redactedEntries.map { entry in
            [
                "path": entry.path,
                "key": entry.key,
                "category": entry.category.rawValue,
                "byteCount": entry.byteCount,
            ]
        }
        return [
            "formatVersion": formatVersion,
            "generator": generator,
            "sanitized": sanitized,
            "exportedAt": exportedAtISO8601,
            "productType": deviceInfo.productType,
            "hardwareModel": deviceInfo.hardwareModel,
            "osName": deviceInfo.osName,
            "osVersion": deviceInfo.osVersion,
            "buildVersion": deviceInfo.buildVersion,
            "kernelRelease": deviceInfo.kernelRelease,
            "cpuCount": deviceInfo.cpuCount,
            "physicalMemoryBytes": NSNumber(value: deviceInfo.physicalMemoryBytes),
            "nodeCount": diagnostics.nodeCount,
            "propertyCount": diagnostics.propertyCount,
            "propertyReadFailures": diagnostics.propertyReadFailures,
            "hasChosenNode": diagnostics.hasChosenNode,
            "hasArmIONode": diagnostics.hasArmIONode,
            "hasPMGRNode": diagnostics.hasPMGRNode,
            "hasLockRegsNode": diagnostics.hasLockRegsNode,
            "redactedCount": redactedCount,
            "redactedKeys": redactedKeys,
            "redactedEntries": encodedEntries,
        ]
    }

    static func fromPropertyListDictionary(_ dict: [String: Any]) -> IOTDMetadata? {
        guard let formatVersion = dict["formatVersion"] as? Int,
              let productType = dict["productType"] as? String,
              let hardwareModel = dict["hardwareModel"] as? String,
              let osVersion = dict["osVersion"] as? String,
              let buildVersion = dict["buildVersion"] as? String
        else {
            return nil
        }

        let deviceInfo = DeviceInfo(
            productType: productType,
            hardwareModel: hardwareModel,
            osName: (dict["osName"] as? String) ?? "iOS",
            osVersion: osVersion,
            buildVersion: buildVersion,
            kernelRelease: (dict["kernelRelease"] as? String) ?? "Unknown",
            cpuCount: (dict["cpuCount"] as? Int) ?? 0,
            physicalMemoryBytes: (dict["physicalMemoryBytes"] as? NSNumber)?.uint64Value ?? 0
        )

        let diagnostics = CaptureDiagnostics(
            nodeCount: (dict["nodeCount"] as? Int) ?? 0,
            propertyCount: (dict["propertyCount"] as? Int) ?? 0,
            propertyReadFailures: (dict["propertyReadFailures"] as? Int) ?? 0,
            hasChosenNode: (dict["hasChosenNode"] as? Bool) ?? false,
            hasArmIONode: (dict["hasArmIONode"] as? Bool) ?? false,
            hasPMGRNode: (dict["hasPMGRNode"] as? Bool) ?? false,
            hasLockRegsNode: (dict["hasLockRegsNode"] as? Bool) ?? false
        )

        let rawEntries = (dict["redactedEntries"] as? [[String: Any]]) ?? []
        let parsedEntries: [RedactedEntry] = rawEntries.compactMap { item in
            guard let path = item["path"] as? String,
                  let key = item["key"] as? String,
                  let categoryRaw = item["category"] as? String,
                  let category = RedactionCategory(rawValue: categoryRaw)
            else {
                return nil
            }
            return RedactedEntry(
                path: path,
                key: key,
                category: category,
                byteCount: (item["byteCount"] as? Int) ?? 0
            )
        }

        return IOTDMetadata(
            formatVersion: formatVersion,
            generator: (dict["generator"] as? String) ?? "IODump",
            sanitized: (dict["sanitized"] as? Bool) ?? false,
            exportedAtISO8601: (dict["exportedAt"] as? String) ?? "",
            deviceInfo: deviceInfo,
            diagnostics: diagnostics,
            redactedCount: (dict["redactedCount"] as? Int) ?? parsedEntries.count,
            redactedKeys: (dict["redactedKeys"] as? [String]) ?? [],
            redactedEntries: parsedEntries
        )
    }
}

public struct DecodedIOTDArchive {
    public let metadata: IOTDMetadata?
    public let registryRoot: [String: Any]
    public let treeRoot: DeviceTreeNode
    public let diagnostics: CaptureDiagnostics
    public let remainingSensitiveKeys: [RedactedEntry]
}

/// Encodes and decodes `.iotd` (IOTree Dump) archives.
///
/// The `.iotd` format is a standard UTF-8 XML Property List whose top-level structure is
/// directly compatible with `ioreg -a -l -p IODeviceTree` (`IORegistryEntryChildren`
/// containing the `device-tree` entry), enriched with a top-level `IODumpMetadata` dictionary.
public enum IOTDArchive {
    public static let fileExtension = "iotd"
    public static let formatVersion = 1
    public static let metadataKey = "IODumpMetadata"

    /// Serializes a sanitized capture into XML Property List bytes suitable for saving as `.iotd`.
    public static func encode(_ capture: CapturedDeviceTree, appVersion: String = "1.0.0") throws -> Data {
        var root = capture.sanitizedRegistryRoot

        // Ensure the top-level entry follows `ioreg -a -l -p IODeviceTree` conventions.
        if root["IORegistryEntryName"] == nil {
            root["IORegistryEntryName"] = "Root"
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let metadata = IOTDMetadata(
            formatVersion: formatVersion,
            generator: "IODump/\(appVersion)",
            sanitized: true,
            exportedAtISO8601: formatter.string(from: capture.capturedAt),
            deviceInfo: capture.deviceInfo,
            diagnostics: capture.diagnostics,
            redactedCount: capture.sanitizationReport.redactedCount,
            redactedKeys: capture.sanitizationReport.redactedEntries.map { "\($0.path):\($0.key)" },
            redactedEntries: capture.sanitizationReport.redactedEntries
        )

        root[metadataKey] = metadata.toPropertyListDictionary()

        let plistSafeRoot = sanitizeForXMLPropertyList(root)
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: plistSafeRoot,
                format: .xml,
                options: 0
            )
        } catch {
            throw IOTDArchiveError.encodingFailed(error.localizedDescription)
        }
    }

    /// Parses and audits an `.iotd` (or raw `ioreg -a -l -p IODeviceTree`) XML/binary plist.
    public static func decode(_ data: Data) throws -> DecodedIOTDArchive {
        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw IOTDArchiveError.decodingFailed(error.localizedDescription)
        }

        guard let root = parsed as? [String: Any] else {
            throw IOTDArchiveError.invalidStructure("Top-level plist object must be a dictionary.")
        }

        guard let deviceTreeDict = DeviceTreeCollector.extractDeviceTreeRoot(from: root) else {
            throw IOTDArchiveError.invalidStructure("Missing 'device-tree' entry under IORegistryEntryChildren.")
        }

        let metadata = (root[metadataKey] as? [String: Any]).flatMap(IOTDMetadata.fromPropertyListDictionary)
        let treeNode = DeviceTreeNode.fromDeviceTreeDictionary(deviceTreeDict)
        let diagnostics = DeviceTreeCollector.diagnose(
            tree: treeNode,
            propertyReadFailures: metadata?.diagnostics.propertyReadFailures ?? 0
        )
        let remainingSensitiveKeys = PrivacySanitizer().auditForRemainingSensitiveKeys(in: root)

        return DecodedIOTDArchive(
            metadata: metadata,
            registryRoot: root,
            treeRoot: treeNode,
            diagnostics: diagnostics,
            remainingSensitiveKeys: remainingSensitiveKeys
        )
    }

    /// Writes an encoded `.iotd` archive as `filename` inside the first writable directory
    /// in `candidateDirectories`.
    ///
    /// Unsandboxed installs without a Debian `postinst` hook (such as TrollStore `.tipa`)
    /// share `HOME=/var/mobile`, where `/var/mobile/Documents` is often owned by `root` and
    /// not writable by `mobile`. Trying app-scoped fallback directories lets export work
    /// across jailbreak `.deb`, TrollStore `.tipa`, and sandboxed `.ipa` installs.
    public static func writeExport(
        _ data: Data,
        filename: String,
        candidateDirectories: [URL],
        fileManager: FileManager = .default
    ) throws -> URL {
        guard !candidateDirectories.isEmpty else {
            throw IOTDArchiveError.exportFailed("No candidate export directory was provided.")
        }

        var lastError: Error?
        for directory in candidateDirectories {
            do {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                let destination = directory.appendingPathComponent(filename)
                try data.write(to: destination, options: .atomic)
                return destination
            } catch {
                lastError = error
            }
        }
        throw lastError ?? IOTDArchiveError.exportFailed("No writable export directory was available.")
    }

    /// Recursively ensures every value in the dictionary tree is a valid XML Property List type.
    private static func sanitizeForXMLPropertyList(_ value: Any) -> Any {
        switch value {
        case let dict as [String: Any]:
            var result: [String: Any] = [:]
            result.reserveCapacity(dict.count)
            for (k, v) in dict {
                result[k] = sanitizeForXMLPropertyList(v)
            }
            return result
        case let array as [Any]:
            return array.map { sanitizeForXMLPropertyList($0) }
        case is String, is Data, is Date, is NSNumber:
            return value
        default:
            return String(describing: value)
        }
    }
}
