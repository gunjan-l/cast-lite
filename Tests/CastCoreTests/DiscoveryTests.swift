import XCTest
import Foundation
@testable import CastCore

final class DiscoveryTests: XCTestCase {

    /* Non-Chromecast SSDP discovery tests commented out per single-goal requirement (Chromecast only)
    func testParseSSDPResponseRoku() { ... }
    func testParseSSDPResponseDLNAMediaRenderer() { ... }
    func testParseSSDPInvalidPacketIgnored() { ... }
    */

    func testDiscoveryEngineAggregationAndTimeout() async {
        let engine = DiscoveryEngine(offlineTimeout: 0.2) // 200ms timeout for test

        let device1 = DiscoveredDevice(
            id: "dev-1",
            name: "Living Room TV",
            type: .chromecast,
            ipAddress: "192.168.1.50",
            port: 8009,
            locationURL: nil,
            lastSeen: Date()
        )

        await engine.addOrUpdateDevice(device1)
        var devices = await engine.devices
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.id, "dev-1")

        // Wait past offline timeout
        try? await Task.sleep(nanoseconds: 300_000_000) // 300ms
        await engine.pruneStaleDevices()
        devices = await engine.devices
        XCTAssertTrue(devices.isEmpty)
    }

    func testMDNSChromecastParsing() {
        let chromecast = MDNSParser.parseChromecast(name: "Chromecast-Ultra", ipAddress: "192.168.1.60", port: 8009)
        XCTAssertEqual(chromecast.type, .chromecast)
        XCTAssertEqual(chromecast.name, "Chromecast-Ultra")
        XCTAssertEqual(chromecast.port, 8009)
    }

    /* Non-Chromecast SSDP tests commented out per single-goal requirement
    func testMockSSDPPacketIngestionAndRegistration() async { ... }
    func testMockSSDPRealTimeNotifications() async { ... }
    func testMockSSDPGracefulShutdownAndErrorHandling() async { ... }
    func testSendSSDPMSearchUsesTransport() async { ... }
    func testDefaultSSDPTransportLoopbackSendAndReceive() throws { ... }
    func testGenericDLNASSDPPacketYieldsSmartTVNotSmartTVTV() { ... }
    func testDiscoveryEnginePreservesExistingDeviceNameOnGenericUpdate() async { ... }
    func testSendAllSSDPMSearchesSendsMultipleTargets() async { ... }
    func testPeriodicProbeCadence() async { ... }
    func testDefaultSSDPTransportUsesNetworkHelperInterface() throws { ... }
    */

    func testBonjourChromecastDiscoveryIntegration() async {
        let mockBonjour = MockBonjourDiscoveryProvider()
        let mockTransport = MockSSDPTransport()
        let engine = DiscoveryEngine(transport: mockTransport, bonjourProvider: mockBonjour)

        let expectation = expectation(description: "Chromecast device discovered via Bonjour")
        await engine.setOnDevicesChanged { devices in
            if devices.contains(where: { $0.id == "chromecast-192.168.1.55:8009" }) {
                expectation.fulfill()
            }
        }

        await engine.startDiscovery()
        XCTAssertTrue(mockBonjour.isBrowsing)

        let chromecast = MDNSParser.parseChromecast(name: "Basement TV", ipAddress: "192.168.1.55", port: 8009)
        mockBonjour.simulateDeviceFound(chromecast)

        await fulfillment(of: [expectation], timeout: 2.0)

        let devices = await engine.devices
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.name, "Basement TV")
        XCTAssertEqual(devices.first?.type, .chromecast)

        await engine.stopDiscovery()
        XCTAssertFalse(mockBonjour.isBrowsing)
    }

    func testMDNSTXTRecordParsing() {
        // Construct raw DNS-SD TXT payload: <len>fn=Living Room<len>md=Chromecast Ultra
        var rawData = Data()
        let item1 = "fn=Living Room"
        rawData.append(UInt8(item1.utf8.count))
        rawData.append(Data(item1.utf8))

        let item2 = "md=Chromecast Ultra"
        rawData.append(UInt8(item2.utf8.count))
        rawData.append(Data(item2.utf8))

        let parsed = MDNSParser.parseTXTRecord(data: rawData)
        XCTAssertEqual(parsed["fn"], "Living Room")
        XCTAssertEqual(parsed["md"], "Chromecast Ultra")
    }

    func testStaleChromecastEntryIsPruned() async {
        let engine = DiscoveryEngine(offlineTimeout: 0.1, bonjourProvider: nil)
        await engine.addOrUpdateDevice(MDNSParser.parseChromecast(name: "Cast TV", ipAddress: "192.168.1.99"))
        var devices = await engine.devices
        XCTAssertEqual(devices.count, 1)

        try? await Task.sleep(nanoseconds: 150_000_000)
        await engine.pruneStaleDevices()

        devices = await engine.devices
        XCTAssertTrue(devices.isEmpty)
    }

    func testDeviceEqualityAndHashingUseIdOnly() {
        let a = DiscoveredDevice(id: "x", name: "One", type: .chromecast, ipAddress: "1.1.1.1", port: 1, lastSeen: Date(timeIntervalSince1970: 0))
        let b = DiscoveredDevice(id: "x", name: "Two", type: .chromecast, ipAddress: "1.1.1.1", port: 1, lastSeen: Date())
        let c = DiscoveredDevice(id: "y", name: "One", type: .chromecast, ipAddress: "1.1.1.1", port: 1, lastSeen: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(a, b)
        XCTAssertEqual(Set([a, b]).count, 1)
        XCTAssertNotEqual(a, c)
    }

    /* Non-Chromecast SSDP suppression and arrival tests commented out per single-goal requirement (Chromecast only)
    private func samsungPacket(usn: String) -> String { ... }
    func testSSDPEntryWithChromecastIPIsSuppressed() async { ... }
    func testChromecastArrivingAfterSSDPReplacesSSDPEntry() async { ... }
    func testSuppressedSSDPEntryKeepsChromecastFresh() async { ... }
    */

    func testBonjourRemovalRemovesChromecastEntry() async {
        let mockBonjour = MockBonjourDiscoveryProvider()
        let engine = DiscoveryEngine(transport: MockSSDPTransport(), bonjourProvider: mockBonjour)
        await engine.startDiscovery()

        let chromecast = MDNSParser.parseChromecast(name: "Basement TV", ipAddress: "192.168.1.55", port: 8009)
        mockBonjour.simulateDeviceFound(chromecast)
        for _ in 0..<40 where await engine.devices.isEmpty {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        var devices = await engine.devices
        XCTAssertEqual(devices.count, 1)

        mockBonjour.simulateDeviceRemoved(id: chromecast.id)
        for _ in 0..<40 where !(await engine.devices.isEmpty) {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        devices = await engine.devices
        XCTAssertTrue(devices.isEmpty)

        await engine.stopDiscovery()
    }

    func testReselectingSameDeviceIsNoOp() async {
        let recorder = SelectionRecorder()
        let controller = DeviceSelectionController { device in await recorder.finish(device?.id) }
        let a = DiscoveredDevice(id: "a", name: "A", type: .chromecast, ipAddress: "1.1.1.1", port: 8009)
        let aLater = DiscoveredDevice(id: "a", name: "Renamed", type: .chromecast, ipAddress: "1.1.1.1", port: 8009)

        controller.select(a)
        controller.select(aLater)
        await controller.waitUntilIdle()

        let finished = await recorder.finished
        XCTAssertEqual(finished, ["a"])
    }

    func testRapidSelectionCancelsEarlierWork() async {
        let recorder = SelectionRecorder()
        let controller = DeviceSelectionController { device in
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
                await recorder.finish(device?.id)
            } catch {}
        }
        let a = DiscoveredDevice(id: "a", name: "A", type: .chromecast, ipAddress: "1.1.1.1", port: 8009)
        let b = DiscoveredDevice(id: "b", name: "B", type: .chromecast, ipAddress: "1.1.1.2", port: 8009)
        let c = DiscoveredDevice(id: "c", name: "C", type: .chromecast, ipAddress: "1.1.1.3", port: 8009)

        controller.select(a)
        controller.select(b)
        controller.select(c)
        await controller.waitUntilIdle()

        let finished = await recorder.finished
        XCTAssertEqual(finished, ["c"])
    }

    /* Non-Chromecast SSDP tests commented out per single-goal requirement (Chromecast only)
    func testSSDPParserNormalizesUSNBaseUUID() { ... }
    func testParseSSDPWithUnixNewlines() { ... }
    func testSSDPByebyeRemovesDevice() async { ... }
    */

    func testMDNSTXTRecordZeroLengthEntryIgnored() {
        var rawData = Data()
        // 0-length entry (0x00 byte)
        rawData.append(0)
        let parsed = MDNSParser.parseTXTRecord(data: rawData)
        XCTAssertFalse(parsed.keys.contains(""))
        XCTAssertTrue(parsed.isEmpty)
    }

    func testRestartDiscoveryRestartsBonjourAndProbes() async {
        let mockBonjour = MockBonjourDiscoveryProvider()
        let mockTransport = MockSSDPTransport()
        let engine = DiscoveryEngine(transport: mockTransport, bonjourProvider: mockBonjour)

        await engine.startDiscovery()
        XCTAssertTrue(mockBonjour.isBrowsing)

        // restartDiscovery should cycle browsing
        await engine.restartDiscovery()
        XCTAssertTrue(mockBonjour.isBrowsing)

        await engine.stopDiscovery()
    }

    func testNegativeProbeIntervalClamped() async {
        let mockTransport = MockSSDPTransport()
        let engine = DiscoveryEngine(probeInterval: -5.0, transport: mockTransport)
        // Should not trap or crash
        await engine.startDiscovery()
        let searching = await engine.isSearching
        XCTAssertTrue(searching)
        await engine.stopDiscovery()
    }

    func testBonjourDeduplicatorDeduplicatesSameDeviceIdAcrossEndpoints() {
        let deduplicator = BonjourDeduplicator()
        let tv1 = DiscoveredDevice(
            id: "chromecast-tv-uuid-1234",
            name: "Living Room TV",
            type: .chromecast,
            ipAddress: "192.168.1.50",
            port: 8009
        )
        let (added1, isNew1) = deduplicator.addOrUpdate(key: "endpoint-wifi", device: tv1)
        XCTAssertTrue(isNew1)
        XCTAssertEqual(added1.name, "Living Room TV")
        XCTAssertEqual(deduplicator.activeDeviceCount, 1)

        // Same TV announced over another interface/endpoint key with same device id
        let tv1Ethernet = DiscoveredDevice(
            id: "chromecast-tv-uuid-1234",
            name: "Living Room TV",
            type: .chromecast,
            ipAddress: "192.168.1.51",
            port: 8009
        )
        let (added2, isNew2) = deduplicator.addOrUpdate(key: "endpoint-eth", device: tv1Ethernet)
        XCTAssertFalse(isNew2)
        XCTAssertEqual(added2.id, "chromecast-tv-uuid-1234")
        XCTAssertEqual(deduplicator.activeDeviceCount, 1)
        XCTAssertEqual(deduplicator.activeDevices.count, 1)
    }

    func testBonjourDeduplicatorDisappearanceWhenAllEndpointsRemoved() {
        let deduplicator = BonjourDeduplicator()
        let tv = DiscoveredDevice(
            id: "chromecast-tv-uuid-1234",
            name: "Living Room TV",
            type: .chromecast,
            ipAddress: "192.168.1.50",
            port: 8009
        )
        _ = deduplicator.addOrUpdate(key: "endpoint-wifi", device: tv)
        _ = deduplicator.addOrUpdate(key: "endpoint-eth", device: tv)
        XCTAssertEqual(deduplicator.activeDeviceCount, 1)

        // Removing one endpoint should not trigger device removal because TV is still on Wi-Fi
        let removed1 = deduplicator.remove(key: "endpoint-eth")
        XCTAssertNil(removed1)
        XCTAssertEqual(deduplicator.activeDeviceCount, 1)

        // Removing the last endpoint triggers device disappearance
        let removed2 = deduplicator.remove(key: "endpoint-wifi")
        XCTAssertEqual(removed2, "chromecast-tv-uuid-1234")
        XCTAssertEqual(deduplicator.activeDeviceCount, 0)
        XCTAssertTrue(deduplicator.activeDevices.isEmpty)
    }

    func testMDNSChromecastParsingWithTXTRecordFriendlyNameAndID() {
        var rawData = Data()
        let item1 = "fn=Bedroom TV"
        rawData.append(UInt8(item1.utf8.count))
        rawData.append(Data(item1.utf8))

        let item2 = "id=b43d234a"
        rawData.append(UInt8(item2.utf8.count))
        rawData.append(Data(item2.utf8))

        let item3 = "md=Chromecast Ultra"
        rawData.append(UInt8(item3.utf8.count))
        rawData.append(Data(item3.utf8))

        let device = MDNSParser.parseChromecast(name: "Chromecast-dev", ipAddress: "192.168.1.80", port: 8009, txtData: rawData)
        XCTAssertEqual(device.id, "chromecast-b43d234a")
        XCTAssertEqual(device.name, "Bedroom TV")
        XCTAssertEqual(device.ipAddress, "192.168.1.80")
        XCTAssertEqual(device.port, 8009)
        XCTAssertEqual(device.type, DeviceType.chromecast)
    }

    func testDiscoveryEngineDeduplicatesChromecastByDeviceId() async {
        let engine = DiscoveryEngine(offlineTimeout: 60.0)
        let tvA = DiscoveredDevice(
            id: "chromecast-unique-id",
            name: "Living Room TV",
            type: .chromecast,
            ipAddress: "192.168.1.50",
            port: 8009
        )
        let tvB = DiscoveredDevice(
            id: "chromecast-unique-id",
            name: "Living Room TV (Updated)",
            type: .chromecast,
            ipAddress: "192.168.1.50",
            port: 8009
        )

        await engine.addOrUpdateDevice(tvA)
        var devices = await engine.devices
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.name, "Living Room TV")

        // Re-adding with same id updates existing device, no duplicate
        await engine.addOrUpdateDevice(tvB)
        devices = await engine.devices
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.name, "Living Room TV (Updated)")
    }

    func testDiscoveryEngineHandlesBonjourErrorAndGuidance() async {
        let mockBonjour = MockBonjourDiscoveryProvider()
        let engine = DiscoveryEngine(bonjourProvider: mockBonjour)

        let expectation = expectation(description: "Bonjour error received with privacy guidance")
        await engine.setOnDiscoveryError { error in
            if case .permissionDenied = error {
                XCTAssertTrue(error.guidance.contains("Local Network"))
                expectation.fulfill()
            }
        }

        await engine.startDiscovery()
        mockBonjour.simulateError(.permissionDenied("Local network access denied"))

        await fulfillment(of: [expectation], timeout: 2.0)
        let lastError = await engine.lastDiscoveryError
        XCTAssertEqual(lastError, BonjourDiscoveryError.permissionDenied("Local network access denied"))

        await engine.stopDiscovery()
    }

    func testBonjourErrorClassifierDetectsDefunctConnection() {
        let errStr1 = "The operation couldn't be completed. (Network.NWError error -65569 - DefunctConnection)"
        let errStr2 = "kDNSServiceErr_DefunctConnection: daemon connection lost (-65569)"
        let unrelated = "Connection reset by peer"

        XCTAssertTrue(BonjourErrorClassifier.isDefunctConnection(errorDescription: errStr1))
        XCTAssertTrue(BonjourErrorClassifier.isDefunctConnection(errorDescription: errStr2))
        XCTAssertFalse(BonjourErrorClassifier.isDefunctConnection(errorDescription: unrelated))
    }

    func testBonjourErrorClassifierDetectsPermissionDenied() {
        let perr1 = "Local network access denied: EPERM"
        let perr2 = "POSIXError: EACCES"
        let unrelated = "Timeout connecting to host"

        XCTAssertTrue(BonjourErrorClassifier.isPermissionDenied(errorDescription: perr1))
        XCTAssertTrue(BonjourErrorClassifier.isPermissionDenied(errorDescription: perr2))
        XCTAssertFalse(BonjourErrorClassifier.isPermissionDenied(errorDescription: unrelated))
    }

    /* Non-Chromecast IPv6 DLNA URL formatting test commented out per single-goal requirement
    func testDiscoveredDeviceIPv6URLFormatting() { ... }
    */
}

private actor SelectionRecorder {
    private(set) var finished: [String?] = []
    func finish(_ id: String?) { finished.append(id) }
}