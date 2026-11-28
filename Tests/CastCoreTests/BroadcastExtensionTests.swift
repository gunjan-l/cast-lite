import XCTest
import Foundation
@testable import CastCore
@testable import CastLiteBroadcastExtension

final class BroadcastExtensionTests: XCTestCase {

    private final class MemoryBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _bytes: Int
        init(_ bytes: Int) { self._bytes = bytes }
        var bytes: Int {
            get { lock.lock(); defer { lock.unlock() }; return _bytes }
            set { lock.lock(); _bytes = newValue; lock.unlock() }
        }
    }

    // MARK: - App Group ID Resolution & ALTAppGroups Fallback

    func testResolveAppGroupIDWithALTAppGroupsArray() {
        let info: [String: Any] = [
            "ALTAppGroups": ["group.com.castlite.altstore123", "group.com.castlite.backup"]
        ]
        let groupID = AppGroupHandoff.resolveAppGroupID(infoDictionary: info)
        XCTAssertEqual(groupID, "group.com.castlite.altstore123")
    }

    func testResolveAppGroupIDWithALTAppGroupsString() {
        let info: [String: Any] = [
            "ALTAppGroups": "group.com.castlite.custom"
        ]
        let groupID = AppGroupHandoff.resolveAppGroupID(infoDictionary: info)
        XCTAssertEqual(groupID, "group.com.castlite.custom")
    }

    func testResolveAppGroupIDFallbackWhenALTAppGroupsMissing() {
        let info: [String: Any] = [:]
        let groupID = AppGroupHandoff.resolveAppGroupID(infoDictionary: info)
        XCTAssertEqual(groupID, "group.com.castlite")
    }

    func testResolveAppGroupIDFallbackWhenALTAppGroupsEmpty() {
        let info: [String: Any] = [
            "ALTAppGroups": [String]()
        ]
        let groupID = AppGroupHandoff.resolveAppGroupID(infoDictionary: info)
        XCTAssertEqual(groupID, "group.com.castlite")
    }

    func testResolveAppGroupIDCustomFallback() {
        let info: [String: Any] = [:]
        let groupID = AppGroupHandoff.resolveAppGroupID(infoDictionary: info, defaultID: "group.custom.fallback")
        XCTAssertEqual(groupID, "group.custom.fallback")
    }

    // MARK: - App Group Handoff Read & Write

    func testWriteAndReadHandoffSelectedTV() {
        let suiteName = "test.group.handoff.tv.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let device = DiscoveredDevice(
            id: "living-room-tv",
            name: "Living Room TV",
            type: .chromecast,
            ipAddress: "192.168.1.105",
            port: 8009
        )
        let handoff = MirrorHandoff(selection: .device(device), quality: .high)

        AppGroupHandoff.writeHandoff(handoff, to: defaults)

        let loaded = AppGroupHandoff.readHandoff(from: defaults)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.quality, .high)
        if case .device(let loadedDevice) = loaded?.selection {
            XCTAssertEqual(loadedDevice.id, "living-room-tv")
            XCTAssertEqual(loadedDevice.name, "Living Room TV")
            XCTAssertEqual(loadedDevice.ipAddress, "192.168.1.105")
            XCTAssertEqual(loadedDevice.port, 8009)
            XCTAssertEqual(loadedDevice.type, .chromecast)
        } else {
            XCTFail("Expected .device selection but got \(String(describing: loaded?.selection))")
        }
    }

    func testWriteAndReadHandoffLowBandwidth() {
        let suiteName = "test.group.handoff.low.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let device = DiscoveredDevice(
            id: "bedroom-tv",
            name: "Bedroom TV",
            type: .chromecast,
            ipAddress: "192.168.1.110",
            port: 8009
        )
        let handoff = MirrorHandoff(selection: .device(device), quality: .lowBandwidth)

        AppGroupHandoff.writeHandoff(handoff, to: defaults)

        let loaded = AppGroupHandoff.readHandoff(from: defaults)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.quality, .lowBandwidth)
        if case .device(let loadedDevice) = loaded?.selection {
            XCTAssertEqual(loadedDevice.id, "bedroom-tv")
        } else {
            XCTFail("Expected .device selection")
        }
    }

    func testWriteAndReadHandoffBrowserOnly() {
        let suiteName = "test.group.handoff.browser.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let handoff = MirrorHandoff(selection: .noneSelected, quality: .high)

        AppGroupHandoff.writeHandoff(handoff, to: defaults)

        let loaded = AppGroupHandoff.readHandoff(from: defaults)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.selection, .noneSelected)
        XCTAssertEqual(loaded?.quality, .high)
    }

    func testReadHandoffReturnsNilWhenNoHandoffStored() {
        let suiteName = "test.group.handoff.empty.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let loaded = AppGroupHandoff.readHandoff(from: defaults)
        XCTAssertNil(loaded, "Should return nil when no handoff keys exist")
    }

    // MARK: - Extension Memory Guard (45 MB Ceiling)

    func testMemoryGuardCeilingIs45MB() {
        XCTAssertEqual(ExtensionMemoryGuard.ceilingBytes, 45 * 1024 * 1024)
    }

    func testMemoryGuardUnderCeilingDoesNotDropFrame() {
        let box = MemoryBox(30 * 1024 * 1024) // 30 MB
        let guard_ = ExtensionMemoryGuard(memoryProvider: { box.bytes })

        XCTAssertFalse(guard_.isExceedingCeiling)
        XCTAssertFalse(guard_.shouldDropFrame())
        XCTAssertEqual(guard_.currentResidentMemoryBytes, 30 * 1024 * 1024)

        box.bytes = 44 * 1024 * 1024
        XCTAssertFalse(guard_.shouldDropFrame())
    }

    func testMemoryGuardAtOrAboveCeilingDropsFrame() {
        let box = MemoryBox(45 * 1024 * 1024 + 1) // 45 MB + 1 byte
        let guard_ = ExtensionMemoryGuard(memoryProvider: { box.bytes })

        XCTAssertTrue(guard_.isExceedingCeiling)
        XCTAssertTrue(guard_.shouldDropFrame())

        box.bytes = 48 * 1024 * 1024 // 48 MB
        XCTAssertTrue(guard_.shouldDropFrame())
    }

    func testMemoryGuardCustomCeiling() {
        let box = MemoryBox(25 * 1024 * 1024)
        let guard_ = ExtensionMemoryGuard(maxLimitBytes: 20 * 1024 * 1024, memoryProvider: { box.bytes })

        XCTAssertTrue(guard_.shouldDropFrame())

        box.bytes = 15 * 1024 * 1024
        XCTAssertFalse(guard_.shouldDropFrame())
    }

    // MARK: - Orientation Adaptation

    func testOrientationDetectionFromDimensions() {
        let adapter = OrientationAdapter()

        let portrait = adapter.orientation(width: 1080, height: 1920)
        XCTAssertEqual(portrait, .portrait)
        XCTAssertTrue(portrait.isPortrait)
        XCTAssertFalse(portrait.isLandscape)

        let landscape = adapter.orientation(width: 1920, height: 1080)
        XCTAssertEqual(landscape, .landscapeRight)
        XCTAssertTrue(landscape.isLandscape)
        XCTAssertFalse(landscape.isPortrait)
    }

    func testOrientationDetectionFromReplayKitValues() {
        let adapter = OrientationAdapter()

        XCTAssertEqual(adapter.orientation(fromReplayKitOrientation: 1), .portrait)
        XCTAssertEqual(adapter.orientation(fromReplayKitOrientation: 3), .portraitUpsideDown)
        XCTAssertEqual(adapter.orientation(fromReplayKitOrientation: 6), .landscapeLeft)
        XCTAssertEqual(adapter.orientation(fromReplayKitOrientation: 8), .landscapeRight)
        XCTAssertEqual(adapter.orientation(fromReplayKitOrientation: 99), .portrait)
    }

    func testPortraitPillarboxCalculation() {
        let adapter = OrientationAdapter(targetWidth: 1280, targetHeight: 720)

        // 1080x1920 portrait frame scaled to 720 height:
        // scale = 720 / 1920 = 0.375
        // scaledWidth = 1080 * 0.375 = 405
        // offsetX = (1280 - 405) / 2 = 437 (integer division)
        let dims = adapter.calculateFittedDimensions(inputWidth: 1080, inputHeight: 1920)

        XCTAssertTrue(dims.isPillarboxed)
        XCTAssertEqual(dims.renderHeight, 720)
        XCTAssertEqual(dims.renderWidth, 405)
        XCTAssertEqual(dims.offsetX, 437)
        XCTAssertEqual(dims.offsetY, 0)
    }

    func testLandscapeWidescreenCalculation() {
        let adapter = OrientationAdapter(targetWidth: 1280, targetHeight: 720)

        let dims = adapter.calculateFittedDimensions(inputWidth: 1920, inputHeight: 1080)

        XCTAssertFalse(dims.isPillarboxed)
        XCTAssertEqual(dims.renderWidth, 1280)
        XCTAssertEqual(dims.renderHeight, 720)
        XCTAssertEqual(dims.offsetX, 0)
        XCTAssertEqual(dims.offsetY, 0)
    }

    // MARK: - Extension Direct Pipeline Lifecycle

    func testExtensionLifecycleWithTVHandoff() async throws {
        let suiteName = "test.group.lifecycle.tv.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("UserDefaults suite failed")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tv = DiscoveredDevice(
            id: "target-tv",
            name: "Target TV",
            type: .chromecast,
            ipAddress: "192.168.1.120",
            port: 8009
        )
        AppGroupHandoff.writeHandoff(MirrorHandoff(selection: .device(tv), quality: .high), to: defaults)

        let box = MemoryBox(25 * 1024 * 1024)
        let pipeline = BroadcastExtensionPipeline(
            userDefaults: defaults,
            memoryLimitBytes: ExtensionMemoryGuard.ceilingBytes,
            memoryProvider: { box.bytes }
        )

        let mockTransport = MockCastTransport()
        let viewerURL = try await pipeline.start(
            discoveryFallback: { [tv] },
            castTransportFactory: { _ in mockTransport },
            hostResolver: { "192.168.1.50" }
        )

        XCTAssertTrue(pipeline.isBroadcasting)
        XCTAssertNotNil(pipeline.session)
        XCTAssertNotNil(pipeline.streamingEngine)
        XCTAssertTrue(viewerURL.contains("192.168.1.50"))

        let status = pipeline.session?.status()
        XCTAssertEqual(status?.target, .cast(tv))
        XCTAssertEqual(status?.handoffSource, .selectedDevice(id: "target-tv"))

        // Process a video frame under memory limit
        let processed = pipeline.processVideoFrame(width: 1080, height: 1920)
        XCTAssertTrue(processed, "Frame should be processed under 45 MB ceiling")

        // Exceed memory limit -> frame should be dropped
        box.bytes = 46 * 1024 * 1024
        let dropped = pipeline.processVideoFrame(width: 1080, height: 1920)
        XCTAssertFalse(dropped, "Frame should be dropped when memory exceeds 45 MB")

        // Clean stop
        await pipeline.finish()
        XCTAssertFalse(pipeline.isBroadcasting)
        XCTAssertNil(pipeline.session)
        XCTAssertNil(pipeline.streamingEngine)
    }

    func testExtensionLifecycleWithBrowserOnlyHandoff() async throws {
        let suiteName = "test.group.lifecycle.browser.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("UserDefaults suite failed")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppGroupHandoff.writeHandoff(MirrorHandoff(selection: .noneSelected, quality: .lowBandwidth), to: defaults)

        let pipeline = BroadcastExtensionPipeline(userDefaults: defaults)

        let viewerURL = try await pipeline.start(hostResolver: { "192.168.1.50" })

        XCTAssertTrue(pipeline.isBroadcasting)
        XCTAssertEqual(pipeline.session?.status().target, .browserOnly)
        XCTAssertEqual(pipeline.session?.status().handoffSource, .noneSelected)
        XCTAssertEqual(pipeline.session?.status().quality, .lowBandwidth)
        XCTAssertTrue(viewerURL.contains("/view"))

        await pipeline.finish()
        XCTAssertFalse(pipeline.isBroadcasting)
    }

    func testClearHandoffRemovesAllKeys() {
        let suiteName = "test.group.clear.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("UserDefaults suite failed")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let device = DiscoveredDevice(id: "tv-clear", name: "TV", type: .chromecast, ipAddress: "192.168.1.99", port: 8009)
        AppGroupHandoff.writeHandoff(MirrorHandoff(selection: .device(device), quality: .high), to: defaults)
        XCTAssertNotNil(AppGroupHandoff.readHandoff(from: defaults))

        AppGroupHandoff.clearHandoff(from: defaults)
        XCTAssertNil(AppGroupHandoff.readHandoff(from: defaults))
    }

    func testSampleHandlerDirectLifecycle() async throws {
        let suiteName = "test.group.samplehandler.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("UserDefaults suite failed")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppGroupHandoff.writeHandoff(MirrorHandoff(selection: .noneSelected, quality: .high), to: defaults)

        let box = MemoryBox(20 * 1024 * 1024)
        let pipeline = BroadcastExtensionPipeline(
            userDefaults: defaults,
            memoryLimitBytes: ExtensionMemoryGuard.ceilingBytes,
            memoryProvider: { box.bytes }
        )

        let handler = SampleHandler(pipeline: pipeline)
        XCTAssertFalse(handler.isBroadcasting)

        #if !canImport(ReplayKit)
        let url = try await handler.start(hostResolver: { "192.168.1.50" })
        XCTAssertTrue(handler.isBroadcasting)
        XCTAssertTrue(url.contains("/view"))

        let processed = handler.processVideoFrame(width: 1080, height: 1920)
        XCTAssertTrue(processed)

        box.bytes = 46 * 1024 * 1024
        let dropped = handler.processVideoFrame(width: 1080, height: 1920)
        XCTAssertFalse(dropped)

        await handler.finish()
        XCTAssertFalse(handler.isBroadcasting)
        #endif
    }

    func testVideoProcessingPipelineAdaptsOrientationAndCanvasDimensions() async throws {
        let suiteName = "test.group.orientation.pipeline.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("UserDefaults suite failed")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppGroupHandoff.writeHandoff(MirrorHandoff(selection: .noneSelected, quality: .high), to: defaults)

        let pipeline = BroadcastExtensionPipeline(
            userDefaults: defaults,
            targetWidth: 1280,
            targetHeight: 720
        )

        _ = try await pipeline.start(hostResolver: { "192.168.1.50" })

        // Initial orientation and canvas defaults
        XCTAssertEqual(pipeline.currentOrientation, .portrait)

        // 1. Process portrait frame (e.g. 1080x1920)
        let portraitProcessed = pipeline.processVideoFrame(width: 1080, height: 1920)
        XCTAssertTrue(portraitProcessed)
        XCTAssertEqual(pipeline.currentOrientation, .portrait)
        XCTAssertTrue(pipeline.currentDimensions.isPillarboxed)
        XCTAssertEqual(pipeline.currentDimensions.renderHeight, 720)
        XCTAssertEqual(pipeline.currentDimensions.renderWidth, 405)
        XCTAssertEqual(pipeline.currentDimensions.offsetX, 437)

        // 2. Rotate to landscape frame (e.g. 1920x1080)
        let landscapeProcessed = pipeline.processVideoFrame(width: 1920, height: 1080)
        XCTAssertTrue(landscapeProcessed)
        XCTAssertEqual(pipeline.currentOrientation, .landscapeRight)
        XCTAssertFalse(pipeline.currentDimensions.isPillarboxed)
        XCTAssertEqual(pipeline.currentDimensions.renderWidth, 1280)
        XCTAssertEqual(pipeline.currentDimensions.renderHeight, 720)
        XCTAssertEqual(pipeline.currentDimensions.offsetX, 0)

        await pipeline.finish()
    }

    func testSampleHandlerDirectInitiatesCastTransportWhenTargetPresent() async throws {
        let suiteName = "test.group.samplehandler.cast.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("UserDefaults suite failed")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tv = DiscoveredDevice(
            id: "cast-target-tv",
            name: "Cast Target TV",
            type: .chromecast,
            ipAddress: "192.168.1.130",
            port: 8009
        )
        AppGroupHandoff.writeHandoff(MirrorHandoff(selection: .device(tv), quality: .high), to: defaults)

        let pipeline = BroadcastExtensionPipeline(userDefaults: defaults)
        let mockTransport = MockCastTransport()
        let handler = SampleHandler(
            pipeline: pipeline,
            castTransportFactory: { _ in mockTransport }
        )

        #if !canImport(ReplayKit)
        let url = try await handler.start(
            discoveryFallback: { [tv] },
            hostResolver: { "192.168.1.50" }
        )
        XCTAssertTrue(handler.isBroadcasting)
        XCTAssertTrue(url.contains("192.168.1.50"))
        XCTAssertEqual(pipeline.session?.status().target, .cast(tv))

        await handler.finish()
        XCTAssertFalse(handler.isBroadcasting)
        #endif
    }
}
