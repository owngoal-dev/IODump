import Foundation

/// Public, non-identifying hardware and OS metadata collected alongside a device tree dump.
public struct DeviceInfo: Codable, Equatable, Sendable {
    public let productType: String
    public let hardwareModel: String
    public let osName: String
    public let osVersion: String
    public let buildVersion: String
    public let kernelRelease: String
    public let cpuCount: Int
    public let physicalMemoryBytes: UInt64

    public init(
        productType: String,
        hardwareModel: String,
        osName: String,
        osVersion: String,
        buildVersion: String,
        kernelRelease: String,
        cpuCount: Int,
        physicalMemoryBytes: UInt64
    ) {
        self.productType = productType
        self.hardwareModel = hardwareModel
        self.osName = osName
        self.osVersion = osVersion
        self.buildVersion = buildVersion
        self.kernelRelease = kernelRelease
        self.cpuCount = cpuCount
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    /// Reads public device metadata from the running OS via `sysctlbyname`.
    public static func current() -> DeviceInfo {
        let productType = sysctlString("hw.machine") ?? "Unknown"
        let hardwareModel = sysctlString("hw.model") ?? "Unknown"
        let osVersion = sysctlString("kern.osproductversion") ?? ProcessInfo.processInfo.operatingSystemVersionString
        let buildVersion = sysctlString("kern.osversion") ?? "Unknown"
        let kernelRelease = sysctlString("kern.osrelease") ?? "Unknown"
        let cpuCount = Int(sysctlInt64("hw.ncpu") ?? Int64(ProcessInfo.processInfo.processorCount))
        let physicalMemory = UInt64(sysctlInt64("hw.memsize") ?? Int64(ProcessInfo.processInfo.physicalMemory))

        #if os(iOS)
        let osName: String
        if productType.hasPrefix("iPad") {
            osName = "iPadOS"
        } else {
            osName = "iOS"
        }
        #elseif os(macOS)
        let osName = "macOS"
        #else
        let osName = "Darwin"
        #endif

        return DeviceInfo(
            productType: productType,
            hardwareModel: hardwareModel,
            osName: osName,
            osVersion: osVersion,
            buildVersion: buildVersion,
            kernelRelease: kernelRelease,
            cpuCount: cpuCount,
            physicalMemoryBytes: physicalMemory
        )
    }

    public var formattedMemory: String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: physicalMemoryBytes), countStyle: .memory)
    }

    public var displayOSVersion: String {
        "\(osName) \(osVersion) (\(buildVersion))"
    }

    public var suggestedFilename: String {
        let parts = [productType, hardwareModel, osVersion, buildVersion]
            .map { sanitizeFilenameComponent($0) }
            .filter { !$0.isEmpty }
        let stem = parts.isEmpty ? "device-tree" : parts.joined(separator: "_")
        return "\(stem).iotd"
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        return String(cString: buffer)
    }

    private static func sysctlInt64(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            return nil
        }
        return value
    }

    private func sanitizeFilenameComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".,-_"))
        let scalars = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
    }
}
