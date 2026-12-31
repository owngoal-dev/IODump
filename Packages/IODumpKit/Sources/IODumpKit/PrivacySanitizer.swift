import Foundation

public enum RedactionCategory: String, Codable, CaseIterable, Sendable {
    case deviceIdentifier = "Device Identifier"
    case hardwareSerial = "Hardware Serial"
    case networkMAC = "Network MAC Address"
    case cellularIdentifier = "Cellular Identifier"
    case nonceOrSecret = "Nonce, Seed, or Ticket"
    case nvramOption = "NVRAM Option"
    case syscfgBlob = "Raw SysCfg Data"
    case fingerprintMatch = "Embedded Fingerprint Match"
}

public struct RedactedEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let key: String
    public let category: RedactionCategory
    public let byteCount: Int

    public init(path: String, key: String, category: RedactionCategory, byteCount: Int) {
        self.id = "\(path)::\(key)"
        self.path = path
        self.key = key
        self.category = category
        self.byteCount = byteCount
    }
}

public struct SanitizationReport: Codable, Equatable, Sendable {
    public let redactedEntries: [RedactedEntry]
    public let fingerprintProbeCount: Int

    public init(redactedEntries: [RedactedEntry], fingerprintProbeCount: Int) {
        self.redactedEntries = redactedEntries
        self.fingerprintProbeCount = fingerprintProbeCount
    }

    public var redactedCount: Int {
        redactedEntries.count
    }

    public var countsByCategory: [(category: RedactionCategory, count: Int)] {
        RedactionCategory.allCases.compactMap { category in
            let count = redactedEntries.filter { $0.category == category }.count
            return count > 0 ? (category, count) : nil
        }
    }
}

/// Removes device-unique identifiers, MAC addresses, nonces, secrets, raw syscfg blobs,
/// and NVRAM variables from an `IODeviceTree` dictionary while preserving all hardware
/// descriptors needed for board analysis.
public struct PrivacySanitizer {
    public init() {}

    public func sanitize(rootRegistryDictionary: [String: Any]) -> (sanitized: [String: Any], report: SanitizationReport) {
        // Stage 0: Collect concrete byte/string fingerprints of this device's unique identifiers
        // before stripping them, so Stage 2 can catch copies hidden in unknown properties or blobs.
        var fingerprints = FingerprintSet()
        collectFingerprints(from: rootRegistryDictionary, path: "", into: &fingerprints)

        var redacted: [RedactedEntry] = []

        // Stage 1: Rule-based stripping by path and property key.
        let stage1 = sanitizeNode(
            rootRegistryDictionary,
            path: "",
            redacted: &redacted
        )

        // Stage 2: Defense-in-depth value scan across all remaining properties.
        let stage2: [String: Any]
        if !fingerprints.isEmpty {
            stage2 = scrubFingerprints(
                stage1,
                path: "",
                fingerprints: fingerprints,
                redacted: &redacted
            )
        } else {
            stage2 = stage1
        }

        redacted.sort { lhs, rhs in
            if lhs.path != rhs.path {
                return lhs.path < rhs.path
            }
            return lhs.key < rhs.key
        }

        let report = SanitizationReport(
            redactedEntries: redacted,
            fingerprintProbeCount: fingerprints.count
        )
        return (stage2, report)
    }

    /// Scans an already-exported tree dictionary and returns any keys that still match redaction rules.
    public func auditForRemainingSensitiveKeys(in rootRegistryDictionary: [String: Any]) -> [RedactedEntry] {
        var findings: [RedactedEntry] = []
        auditNode(rootRegistryDictionary, path: "", findings: &findings)
        return findings
    }

    // MARK: - Classification Rules

    private static let structuralKeys: Set<String> = [
        "IORegistryEntryChildren",
        "IORegistryEntryName",
        "IORegistryEntryID",
        "IOObjectClass",
        "IOObjectRetainCount",
        "IOServiceBusyState",
        "IOServiceBusyTime",
        "IOServiceState",
        "name",
        "AAPL,phandle",
    ]

    /// Keys that contain a sensitive-looking substring (e.g. "nonce", "udid")
    /// but are public hardware or policy flags, never per-device secrets.
    private static let safeKeyAllowlist: Set<String> = [
        "allow-ap-nonce-retrieval",
        "allow-ecid-mismatch",
        "boot-nonce-hash-method",
        "force-sep-nonce",
        "ncm-control-ecid-mac",
        "udid-version",
        "unique-model",
    ]

    private static let exactKeyCategories: [String: RedactionCategory] = [
        // Device identifiers
        "unique-chip-id": .deviceIdentifier,
        "ecid": .deviceIdentifier,
        "apecid": .deviceIdentifier,
        "die-id": .deviceIdentifier,
        "unique-device-id": .deviceIdentifier,
        "unique-device-id-string": .deviceIdentifier,
        "ioplatformuuid": .deviceIdentifier,
        "uuid": .deviceIdentifier,
        "udid": .deviceIdentifier,
        "apfs-preboot-uuid": .deviceIdentifier,
        "boot-uuid": .deviceIdentifier,
        "boot-objects-path": .deviceIdentifier,
        "system-group-uuid": .deviceIdentifier,
        "seid": .deviceIdentifier,
        "se-id": .deviceIdentifier,
        "eid": .deviceIdentifier,
        "euicc-id": .deviceIdentifier,

        // Hardware serial numbers
        "serial-number": .hardwareSerial,
        "ioplatformserialnumber": .hardwareSerial,
        "mlb-serial-number": .hardwareSerial,
        "board-serial-number": .hardwareSerial,
        "srnm": .hardwareSerial,
        "snum": .hardwareSerial,

        // Network MACs
        "local-mac-address": .networkMAC,
        "bt-address": .networkMAC,
        "wifi-address": .networkMAC,
        "ethernet-address": .networkMAC,

        // Cellular identifiers
        "imei": .cellularIdentifier,
        "imei2": .cellularIdentifier,
        "meid": .cellularIdentifier,
        "iccid": .cellularIdentifier,
        "imsi": .cellularIdentifier,
        "baseband-sn": .cellularIdentifier,
        "baseband-cert-id": .cellularIdentifier,
        "baseband-nonce": .cellularIdentifier,
        "baseband-key-hash-information": .cellularIdentifier,

        // Nonces, seeds, tickets, keys, boot-args
        "random-seed": .nonceOrSecret,
        "cl4-entropy": .nonceOrSecret,
        "boot-nonce": .nonceOrSecret,
        "ap-nonce": .nonceOrSecret,
        "sep-nonce": .nonceOrSecret,
        "bnch": .nonceOrSecret,
        "snon": .nonceOrSecret,
        "boot-manifest-hash": .nonceOrSecret,
        "ap-ticket": .nonceOrSecret,
        "apticket": .nonceOrSecret,
        "im4m": .nonceOrSecret,
        "boot-args": .nonceOrSecret,
        "uid-aes-key": .nonceOrSecret,
        "gid-aes-key": .nonceOrSecret,
        "nvram-proxy-data": .nvramOption,

        // Raw syscfg payloads (embed plaintext serials & MAC addresses)
        "syscfg-v2-data": .syscfgBlob,
        "syscfg-data": .syscfgBlob,
        "syscfg": .syscfgBlob,
    ]

    public static func classify(path: String, key: String) -> RedactionCategory? {
        if structuralKeys.contains(key) {
            return nil
        }

        // Everything under /options (NVRAM) can contain user preferences, Find My tokens,
        // boot volume UUIDs, and nonces. Strip all non-structural properties there.
        if path == "/options" || path.hasPrefix("/options/") {
            return .nvramOption
        }

        let lower = key.lowercased()
        if safeKeyAllowlist.contains(lower) {
            return nil
        }

        if let exact = exactKeyCategories[lower] {
            return exact
        }

        if lower.contains("serial-number") ||
            lower.contains("serial_number") ||
            lower.contains("serialnumber") ||
            lower.hasSuffix("-serial") ||
            lower.hasSuffix("_serial")
        {
            return .hardwareSerial
        }

        if lower.contains("mac-address") || lower.contains("mac_address") {
            return .networkMAC
        }

        if lower.contains("unique-chip-id") ||
            lower.contains("unique-device-id") ||
            lower.contains("-uuid") ||
            lower.contains("_uuid")
        {
            return .deviceIdentifier
        }

        if lower.contains("imei") || lower.contains("meid") || lower.contains("iccid") {
            return .cellularIdentifier
        }

        if lower.contains("boot-nonce") ||
            lower.contains("ap-nonce") ||
            lower.contains("sep-nonce") ||
            lower.contains("random-seed") ||
            lower.hasSuffix("-entropy")
        {
            return .nonceOrSecret
        }

        if lower.hasPrefix("syscfg") && (lower.contains("data") || lower.contains("raw")) {
            return .syscfgBlob
        }

        return nil
    }

    // MARK: - Tree Traversal

    private func childDisplayPath(parentPath: String, name: String) -> String {
        if parentPath.isEmpty {
            if name == "Root" || name == "device-tree" {
                return name == "device-tree" ? "/" : ""
            }
            return "/\(name)"
        }
        if parentPath == "/" {
            return "/\(name)"
        }
        return "\(parentPath)/\(name)"
    }

    private func sanitizeNode(
        _ node: [String: Any],
        path: String,
        redacted: inout [RedactedEntry]
    ) -> [String: Any] {
        let name = (node["IORegistryEntryName"] as? String) ?? ""
        let currentPath = childDisplayPath(parentPath: path, name: name)
        let displayPath = currentPath.isEmpty ? "/" : currentPath

        var output: [String: Any] = [:]
        output.reserveCapacity(node.count)

        for (key, value) in node {
            if key == "IORegistryEntryChildren", let children = value as? [[String: Any]] {
                output[key] = children.map { child in
                    sanitizeNode(child, path: currentPath, redacted: &redacted)
                }
                continue
            }

            if let category = Self.classify(path: displayPath, key: key) {
                redacted.append(
                    RedactedEntry(
                        path: displayPath,
                        key: key,
                        category: category,
                        byteCount: Self.approximateByteCount(of: value)
                    )
                )
                continue
            }

            output[key] = value
        }

        return output
    }

    private func auditNode(
        _ node: [String: Any],
        path: String,
        findings: inout [RedactedEntry]
    ) {
        let name = (node["IORegistryEntryName"] as? String) ?? ""
        let currentPath = childDisplayPath(parentPath: path, name: name)
        let displayPath = currentPath.isEmpty ? "/" : currentPath

        for (key, value) in node {
            if key == "IORegistryEntryChildren", let children = value as? [[String: Any]] {
                for child in children {
                    auditNode(child, path: currentPath, findings: &findings)
                }
                continue
            }

            if let category = Self.classify(path: displayPath, key: key) {
                findings.append(
                    RedactedEntry(
                        path: displayPath,
                        key: key,
                        category: category,
                        byteCount: Self.approximateByteCount(of: value)
                    )
                )
            }
        }
    }

    // MARK: - Defense-in-Depth Fingerprint Scrubbing

    private struct FingerprintSet {
        var asciiStrings: Set<String> = []
        var rawBlobs: Set<Data> = []

        var isEmpty: Bool {
            asciiStrings.isEmpty && rawBlobs.isEmpty
        }

        var count: Int {
            asciiStrings.count + rawBlobs.count
        }

        mutating func addASCII(_ candidate: String, minimumLength: Int = 8) {
            let trimmed = candidate.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            guard trimmed.count >= minimumLength else { return }
            guard trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else { return }
            // Avoid generic placeholder strings like "00000000" or "Unknown"
            let uniqueChars = Set(trimmed)
            guard uniqueChars.count >= 3 else { return }
            asciiStrings.insert(trimmed)
            if let data = trimmed.data(using: .ascii) {
                rawBlobs.insert(data)
            }
        }

        mutating func addRawBytes(_ data: Data, expectedLengths: ClosedRange<Int>) {
            guard expectedLengths.contains(data.count) else { return }
            // Ignore all-zero or all-0xFF dummy values
            if data.allSatisfy({ $0 == 0 }) || data.allSatisfy({ $0 == 0xFF }) {
                return
            }
            rawBlobs.insert(data)
            if data.count == 6 {
                let colonHex = data.map { String(format: "%02x", $0) }.joined(separator: ":")
                asciiStrings.insert(colonHex)
                asciiStrings.insert(colonHex.uppercased())
            }
        }

        func matches(_ value: Any) -> Bool {
            switch value {
            case let string as String:
                return matchesString(string)
            case let data as Data:
                return matchesData(data)
            case let array as [Any]:
                return array.contains { matches($0) }
            case let dict as [String: Any]:
                return dict.values.contains { matches($0) }
            default:
                return false
            }
        }

        private func matchesString(_ text: String) -> Bool {
            guard !text.isEmpty else { return false }
            for needle in asciiStrings where text.contains(needle) {
                return true
            }
            return false
        }

        private func matchesData(_ data: Data) -> Bool {
            guard data.count >= 6 else { return false }
            for blob in rawBlobs where data.count >= blob.count {
                if data.range(of: blob) != nil {
                    return true
                }
            }
            return false
        }
    }

    private func collectFingerprints(
        from node: [String: Any],
        path: String,
        into fingerprints: inout FingerprintSet
    ) {
        let name = (node["IORegistryEntryName"] as? String) ?? ""
        let currentPath = childDisplayPath(parentPath: path, name: name)

        for (key, value) in node {
            if key == "IORegistryEntryChildren", let children = value as? [[String: Any]] {
                for child in children {
                    collectFingerprints(from: child, path: currentPath, into: &fingerprints)
                }
                continue
            }

            let lower = key.lowercased()
            if lower == "serial-number" ||
                lower == "ioplatformserialnumber" ||
                lower == "mlb-serial-number" ||
                lower == "ioplatformuuid" ||
                lower == "unique-device-id-string"
            {
                if let str = value as? String {
                    fingerprints.addASCII(str)
                } else if let data = value as? Data, let str = String(bytes: data, encoding: .ascii) {
                    fingerprints.addASCII(str)
                }
            } else if lower == "unique-chip-id" || lower == "die-id" {
                if let data = value as? Data {
                    fingerprints.addRawBytes(data, expectedLengths: 8...8)
                }
            } else if lower.contains("mac-address") || lower == "local-mac-address" {
                if let data = value as? Data {
                    fingerprints.addRawBytes(data, expectedLengths: 6...6)
                }
            }
        }
    }

    private func scrubFingerprints(
        _ node: [String: Any],
        path: String,
        fingerprints: FingerprintSet,
        redacted: inout [RedactedEntry]
    ) -> [String: Any] {
        let name = (node["IORegistryEntryName"] as? String) ?? ""
        let currentPath = childDisplayPath(parentPath: path, name: name)
        let displayPath = currentPath.isEmpty ? "/" : currentPath

        var output: [String: Any] = [:]
        output.reserveCapacity(node.count)

        for (key, value) in node {
            if key == "IORegistryEntryChildren", let children = value as? [[String: Any]] {
                output[key] = children.map { child in
                    scrubFingerprints(child, path: currentPath, fingerprints: fingerprints, redacted: &redacted)
                }
                continue
            }

            if Self.structuralKeys.contains(key) {
                output[key] = value
                continue
            }

            if fingerprints.matches(value) {
                redacted.append(
                    RedactedEntry(
                        path: displayPath,
                        key: key,
                        category: .fingerprintMatch,
                        byteCount: Self.approximateByteCount(of: value)
                    )
                )
                continue
            }

            output[key] = value
        }

        return output
    }

    private static func approximateByteCount(of value: Any) -> Int {
        switch value {
        case let data as Data:
            return data.count
        case let string as String:
            return string.utf8.count
        case is NSNumber:
            return 8
        case let array as [Any]:
            return array.reduce(0) { $0 + approximateByteCount(of: $1) }
        case let dict as [String: Any]:
            return dict.values.reduce(0) { $0 + approximateByteCount(of: $1) }
        default:
            return 0
        }
    }
}
