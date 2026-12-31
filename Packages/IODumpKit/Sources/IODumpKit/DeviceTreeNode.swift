import Foundation

/// Read-only view model of a node in an `IODeviceTree` plist, used for browsing and inspection.
public struct DeviceTreeNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let entryClass: String?
    public let properties: [DeviceTreeProperty]
    public let children: [DeviceTreeNode]

    public init(
        name: String,
        path: String,
        entryClass: String?,
        properties: [DeviceTreeProperty],
        children: [DeviceTreeNode]
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.entryClass = entryClass
        self.properties = properties
        self.children = children
    }

    public var totalNodeCount: Int {
        1 + children.reduce(0) { $0 + $1.totalNodeCount }
    }

    public var totalPropertyCount: Int {
        properties.count + children.reduce(0) { $0 + $1.totalPropertyCount }
    }

    /// Returns a flattened list of all nodes matching `query` by path, node name, or property key.
    public func search(_ query: String) -> [DeviceTreeNode] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        var results: [DeviceTreeNode] = []
        collectMatches(needle: needle, into: &results)
        return results
    }

    private func collectMatches(needle: String, into results: inout [DeviceTreeNode]) {
        let matchesSelf =
            path.lowercased().contains(needle) ||
            name.lowercased().contains(needle) ||
            properties.contains { $0.key.lowercased().contains(needle) }
        if matchesSelf {
            results.append(self)
        }
        for child in children {
            child.collectMatches(needle: needle, into: &results)
        }
    }

    /// Builds a `DeviceTreeNode` hierarchy from a raw `ioreg`-style dictionary rooted at `device-tree`.
    public static func fromDeviceTreeDictionary(_ root: [String: Any]) -> DeviceTreeNode {
        buildNode(from: root, path: "/")
    }

    private static let metadataKeys: Set<String> = [
        "IORegistryEntryChildren",
        "IORegistryEntryName",
        "IORegistryEntryID",
        "IOObjectClass",
        "IOObjectRetainCount",
        "IOServiceBusyState",
        "IOServiceBusyTime",
        "IOServiceState",
    ]

    private static func buildNode(from dict: [String: Any], path: String) -> DeviceTreeNode {
        let name = (dict["IORegistryEntryName"] as? String) ?? "?"
        let entryClass = dict["IOObjectClass"] as? String

        let properties = dict.keys
            .filter { !metadataKeys.contains($0) }
            .sorted()
            .map { key in
                DeviceTreeProperty(key: key, rawValue: dict[key])
            }

        var seenNames: [String: Int] = [:]
        let rawChildren = (dict["IORegistryEntryChildren"] as? [[String: Any]]) ?? []
        let children = rawChildren.map { childDict -> DeviceTreeNode in
            let childName = (childDict["IORegistryEntryName"] as? String) ?? "?"
            let count = (seenNames[childName] ?? 0) + 1
            seenNames[childName] = count
            let suffix = count > 1 ? "[\(count)]" : ""
            let childPath = path == "/" ? "/\(childName)\(suffix)" : "\(path)/\(childName)\(suffix)"
            return buildNode(from: childDict, path: childPath)
        }

        return DeviceTreeNode(
            name: name,
            path: path,
            entryClass: entryClass,
            properties: properties,
            children: children
        )
    }
}

public struct DeviceTreeProperty: Identifiable, Hashable, Sendable {
    public let id: String
    public let key: String
    public let typeDescription: String
    public let byteCount: Int?
    public let formattedValue: String

    public init(key: String, rawValue: Any?) {
        self.id = key
        self.key = key

        switch rawValue {
        case let data as Data:
            self.typeDescription = "Data"
            self.byteCount = data.count
            self.formattedValue = Self.formatData(data)
        case let string as String:
            self.typeDescription = "String"
            self.byteCount = string.utf8.count
            self.formattedValue = "\"\(string)\""
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self.typeDescription = "Bool"
                self.byteCount = nil
                self.formattedValue = number.boolValue ? "true" : "false"
            } else {
                self.typeDescription = "Number"
                self.byteCount = nil
                self.formattedValue = number.stringValue
            }
        case let array as [Any]:
            self.typeDescription = "Array"
            self.byteCount = array.count
            self.formattedValue = "[\(array.count) items]"
        case let dict as [String: Any]:
            self.typeDescription = "Dictionary"
            self.byteCount = dict.count
            self.formattedValue = "{\(dict.count) keys}"
        default:
            self.typeDescription = "Unknown"
            self.byteCount = nil
            self.formattedValue = String(describing: rawValue ?? "nil")
        }
    }

    private static func formatData(_ data: Data) -> String {
        if data.isEmpty {
            return "<empty>"
        }

        if let text = decodeNullTerminatedASCII(data) {
            return text
        }

        if data.count % 4 == 0 && data.count <= 96 {
            var words: [String] = []
            words.reserveCapacity(data.count / 4)
            for offset in stride(from: 0, to: data.count, by: 4) {
                let word = data.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
                    $0.loadUnaligned(as: UInt32.self).littleEndian
                }
                words.append(String(format: "0x%x", word))
            }
            return words.joined(separator: " ")
        }

        let previewCount = min(data.count, 32)
        let hex = data.prefix(previewCount).map { String(format: "%02x", $0) }.joined(separator: " ")
        if data.count > previewCount {
            return "<\(hex) ... (\(data.count) bytes)>"
        }
        return "<\(hex)>"
    }

    private static func decodeNullTerminatedASCII(_ data: Data) -> String? {
        guard data.last == 0 else { return nil }
        let trimmed = data.dropLast()
        if data.count % 4 == 0 && trimmed.count < 3 {
            return nil
        }
        let segments = trimmed.split(separator: 0, omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        var strings: [String] = []
        for segment in segments {
            guard !segment.isEmpty, segment.allSatisfy({ $0 >= 32 && $0 < 127 }) else {
                return nil
            }
            if let s = String(bytes: segment, encoding: .ascii) {
                strings.append("\"\(s)\"")
            } else {
                return nil
            }
        }
        return strings.joined(separator: ", ")
    }
}
