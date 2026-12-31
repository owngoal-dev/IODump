import Foundation
@testable import IODumpKit
import XCTest

final class IODumpKitTests: XCTestCase {
    private func makeSyntheticRegistryTree() -> [String: Any] {
        let fakeSerial = "C02FAKE12345"
        let fakeMLB = "F1723456789ABCDEF"
        let fakeUUID = "11223344-5566-7788-99AA-BBCCDDEEFF00"
        let fakeECID = Data([0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0])
        let fakeWiFiMAC = Data([0xAA, 0xBB, 0xCC, 0x11, 0x22, 0x33])

        var hiddenBlob = Data([0x01, 0x02, 0x03, 0x04])
        hiddenBlob.append(Data(fakeSerial.utf8))
        hiddenBlob.append(Data([0x00, 0x00]))

        let hiddenMACBlob = Data([0xDE, 0xAD]) + fakeWiFiMAC + Data([0xBE, 0xEF])

        let chosen: [String: Any] = [
            "IORegistryEntryName": "chosen",
            "chip-id": Data([0x10, 0x81, 0x00, 0x00]),
            "board-id": Data([0x08, 0x00, 0x00, 0x00]),
            "dram-vendor-id": Data([0x01, 0x00, 0x00, 0x00]),
            "allow-ap-nonce-retrieval": Data(),
            "boot-nonce-hash-method": Data("sha2-384\0".utf8),
            "unique-chip-id": fakeECID,
            "die-id": fakeECID,
            "mac-address-wifi0": fakeWiFiMAC,
            "mac-address-bluetooth0": Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66]),
            "random-seed": Data(repeating: 0x5A, count: 64),
            "cl4-entropy": Data(repeating: 0x3C, count: 32),
            "boot-objects-path": Data("/\(fakeUUID)/boot/deadbeef\0".utf8),
            "boot-nonce": Data(repeating: 0x77, count: 8),
            "syscfg-v2-data": Data("SrNmC02FAKE12345".utf8),
            "boot-uuid": Data("\(fakeUUID)\0".utf8),
            "IORegistryEntryChildren": [
                [
                    "IORegistryEntryName": "lock-regs",
                    "name": Data("lock-regs\0".utf8),
                ] as [String: Any],
                [
                    "IORegistryEntryName": "manifest-properties",
                    "CHIP": Data([0x10, 0x81, 0x00, 0x00]),
                    "BORD": Data([0x08, 0x00, 0x00, 0x00]),
                    "ECID": fakeECID,
                    "BNCH": Data(repeating: 0xAB, count: 32),
                ] as [String: Any],
            ],
        ]

        let pmgr: [String: Any] = [
            "IORegistryEntryName": "pmgr",
            "compatible": Data("pmgr1,t8110\0".utf8),
            "voltage-states1": Data([0x01, 0x00, 0x00, 0x00, 0x20, 0x03, 0x00, 0x00]),
            "bridge-settings-0": Data([0x00, 0x00, 0x00, 0x00, 0x10, 0x04, 0x00, 0x00]),
            "mystery-vendor-blob": hiddenBlob,
            "mystery-radio-blob": hiddenMACBlob,
        ]

        let armIO: [String: Any] = [
            "IORegistryEntryName": "arm-io",
            "clock-frequencies": Data([0x00, 0x36, 0x6E, 0x01]),
            "IORegistryEntryChildren": [pmgr],
        ]

        let options: [String: Any] = [
            "IORegistryEntryName": "options",
            "boot-args": Data("-v\0".utf8),
            "fmm-mobileme-token-FMM": Data("secret-find-my-token".utf8),
            "SystemAudioVolume": Data([0x40]),
        ]

        let product: [String: Any] = [
            "IORegistryEntryName": "product",
            "fdr-product-type": Data("iPhone14,4\0".utf8),
            "udid-version": Data([0x02, 0x00, 0x00, 0x00]),
            "camera-module-serial": Data("CAM-SER-9999\0".utf8),
        ]

        let deviceTree: [String: Any] = [
            "IORegistryEntryName": "device-tree",
            "model": Data("iPhone14,4\0".utf8),
            "model-number": Data("MLK03\0".utf8),
            "region-info": Data("LL/A\0".utf8),
            "IOPlatformSerialNumber": fakeSerial,
            "IOPlatformUUID": fakeUUID,
            "serial-number": Data("\(fakeSerial)\0".utf8),
            "mlb-serial-number": Data("\(fakeMLB)\0".utf8),
            "IORegistryEntryChildren": [chosen, armIO, options, product],
        ]

        return [
            "IORegistryEntryName": "Root",
            "IORegistryEntryChildren": [deviceTree],
        ]
    }

    func testSanitizerStripsPrivateValuesAndPreservesHardware() throws {
        let raw = makeSyntheticRegistryTree()
        let collector = DeviceTreeCollector()
        let info = DeviceInfo(
            productType: "iPhone14,4",
            hardwareModel: "D16AP",
            osName: "iOS",
            osVersion: "18.6.2",
            buildVersion: "22G100",
            kernelRelease: "24.6.0",
            cpuCount: 6,
            physicalMemoryBytes: 4 * 1024 * 1024 * 1024
        )

        let capture = try collector.process(rawRoot: raw, deviceInfo: info)
        let data = try IOTDArchive.encode(capture)

        XCTAssertTrue(data.starts(with: Data("<?xml".utf8)))

        let xmlString = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(xmlString.contains("C02FAKE12345"))
        XCTAssertFalse(xmlString.contains("F1723456789ABCDEF"))
        XCTAssertFalse(xmlString.contains("11223344-5566-7788-99AA-BBCCDDEEFF00"))
        XCTAssertFalse(xmlString.contains("secret-find-my-token"))
        XCTAssertFalse(xmlString.contains("CAM-SER-9999"))

        let fingerprintMatches = capture.sanitizationReport.redactedEntries.filter {
            $0.category == .fingerprintMatch
        }
        XCTAssertTrue(fingerprintMatches.contains { $0.key == "mystery-vendor-blob" })
        XCTAssertTrue(fingerprintMatches.contains { $0.key == "mystery-radio-blob" })

        let decoded = try IOTDArchive.decode(data)
        XCTAssertTrue(decoded.remainingSensitiveKeys.isEmpty)
        XCTAssertEqual(decoded.metadata?.deviceInfo.productType, "iPhone14,4")
        XCTAssertEqual(decoded.metadata?.deviceInfo.buildVersion, "22G100")
        XCTAssertEqual(decoded.metadata?.redactedEntries.count, capture.sanitizationReport.redactedCount)
        XCTAssertTrue(decoded.diagnostics.hasChosenNode)
        XCTAssertTrue(decoded.diagnostics.hasArmIONode)
        XCTAssertTrue(decoded.diagnostics.hasPMGRNode)
        XCTAssertTrue(decoded.diagnostics.hasLockRegsNode)

        let chosenNode = try XCTUnwrap(decoded.treeRoot.children.first { $0.name == "chosen" })
        let chosenKeys = Set(chosenNode.properties.map(\.key))
        XCTAssertTrue(chosenKeys.contains("chip-id"))
        XCTAssertTrue(chosenKeys.contains("board-id"))
        XCTAssertTrue(chosenKeys.contains("allow-ap-nonce-retrieval"))
        XCTAssertTrue(chosenKeys.contains("boot-nonce-hash-method"))
        XCTAssertFalse(chosenKeys.contains("unique-chip-id"))
        XCTAssertFalse(chosenKeys.contains("mac-address-wifi0"))
        XCTAssertFalse(chosenKeys.contains("random-seed"))
        XCTAssertFalse(chosenKeys.contains("cl4-entropy"))
        XCTAssertFalse(chosenKeys.contains("boot-objects-path"))
        XCTAssertFalse(chosenKeys.contains("syscfg-v2-data"))

        let productNode = try XCTUnwrap(decoded.treeRoot.children.first { $0.name == "product" })
        let productKeys = Set(productNode.properties.map(\.key))
        XCTAssertTrue(productKeys.contains("fdr-product-type"))
        XCTAssertTrue(productKeys.contains("udid-version"))
        XCTAssertFalse(productKeys.contains("camera-module-serial"))

        let optionsNode = try XCTUnwrap(decoded.treeRoot.children.first { $0.name == "options" })
        XCTAssertTrue(optionsNode.properties.isEmpty)
    }

    func testSuggestedFilenameIncludesModelAndBuild() {
        let info = DeviceInfo(
            productType: "iPhone16,2",
            hardwareModel: "D84AP",
            osName: "iOS",
            osVersion: "18.3.1",
            buildVersion: "22D72",
            kernelRelease: "24.3.0",
            cpuCount: 6,
            physicalMemoryBytes: 8 * 1024 * 1024 * 1024
        )
        XCTAssertEqual(info.suggestedFilename, "iPhone16,2_D84AP_18.3.1_22D72.iotd")
    }

    func testWriteExportFallsBackWhenDocumentsIsNotWritable() throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("iodump-export-test-\(UUID().uuidString)", isDirectory: true)
        let readOnlyDocuments = sandbox.appendingPathComponent("Documents", isDirectory: true)
        let blockedFile = sandbox.appendingPathComponent("blocked-path", isDirectory: false)
        let fallbackCaches = sandbox.appendingPathComponent("Caches/wiki.qaq.iodump", isDirectory: true)
        try fileManager.createDirectory(at: readOnlyDocuments, withIntermediateDirectories: true)
        try Data("not-a-directory".utf8).write(to: blockedFile)
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDocuments.path)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDocuments.path)
            try? fileManager.removeItem(at: sandbox)
        }

        let payload = Data("<plist/>".utf8)
        let filename = "iPhone11,6_D331pAP_15.1_19B74.iotd"
        let candidates: [URL] = [
            readOnlyDocuments.appendingPathComponent("wiki.qaq.iodump", isDirectory: true),
            blockedFile,
            fallbackCaches,
        ]

        let writtenURL = try IOTDArchive.writeExport(
            payload,
            filename: filename,
            candidateDirectories: candidates,
            fileManager: fileManager
        )

        XCTAssertEqual(writtenURL.lastPathComponent, filename)
        if geteuid() != 0 {
            XCTAssertEqual(
                writtenURL.deletingLastPathComponent().standardizedFileURL,
                fallbackCaches.standardizedFileURL
            )
        }
        XCTAssertEqual(try Data(contentsOf: writtenURL), payload)
    }

    func testWriteExportPrefersPrimaryWritableDirectory() throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("iodump-export-primary-\(UUID().uuidString)", isDirectory: true)
        let primary = sandbox.appendingPathComponent("Documents/wiki.qaq.iodump", isDirectory: true)
        let secondary = sandbox.appendingPathComponent("Caches/wiki.qaq.iodump", isDirectory: true)
        defer { try? fileManager.removeItem(at: sandbox) }

        let payload = Data("<plist version=\"1.0\"/>".utf8)
        let filename = "iPhone14,4_D16AP_18.6.2_22G100.iotd"
        let writtenURL = try IOTDArchive.writeExport(
            payload,
            filename: filename,
            candidateDirectories: [primary, secondary],
            fileManager: fileManager
        )

        XCTAssertEqual(
            writtenURL.deletingLastPathComponent().standardizedFileURL,
            primary.standardizedFileURL
        )
        XCTAssertEqual(try Data(contentsOf: writtenURL), payload)
        XCTAssertFalse(fileManager.fileExists(atPath: secondary.path))
    }

    func testLiveHostCaptureAndRoundTrip() throws {
        guard DeviceTreeCollector.isIOKitAvailable else {
            throw XCTSkip("IOKit not available in this test host")
        }

        let collector = DeviceTreeCollector()
        let capture = try collector.captureSanitized()
        XCTAssertGreaterThan(capture.diagnostics.nodeCount, 10)
        XCTAssertTrue(capture.diagnostics.hasChosenNode)

        let data = try IOTDArchive.encode(capture)
        XCTAssertTrue(data.starts(with: Data("<?xml".utf8)))

        let decoded = try IOTDArchive.decode(data)
        XCTAssertTrue(decoded.remainingSensitiveKeys.isEmpty)
        XCTAssertEqual(decoded.diagnostics.nodeCount, capture.diagnostics.nodeCount)
    }
}
