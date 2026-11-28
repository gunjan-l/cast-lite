import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CastCore

final class HaishinKitStreamEngineTests: XCTestCase {

    private func get(_ port: UInt16, _ path: String) async throws -> (status: Int, response: HTTPURLResponse, body: Data) {
        let url = URL(string: "http://127.0.0.1:\(port)\(path)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            XCTFail("Response is not HTTPURLResponse")
            throw URLError(.badServerResponse)
        }
        return (http.statusCode, http, data)
    }

    // MARK: - Hardware Encoder & Segmenter Settings Tests

    func testDefaultEncoderSettings() {
        let settings = HaishinKitSettings.default

        XCTAssertEqual(settings.width, 1280)
        XCTAssertEqual(settings.height, 720)
        XCTAssertEqual(settings.fps, 30)
        XCTAssertEqual(settings.bitrate, 2_500_000, "Default high bitrate must be 2.5 Mbps")
        XCTAssertEqual(settings.keyframeIntervalFrames, 30, "GOP must be 30 frames (1.0s at 30 fps)")
        XCTAssertEqual(settings.keyframeIntervalDuration, 1.0, "Keyframe interval must be 1.0s")
        XCTAssertFalse(settings.allowFrameReordering, "B-frames must be disabled (allowFrameReordering = false)")
        XCTAssertEqual(settings.windowSize, 4, "Sliding HLS window must be 4 segments")
        XCTAssertEqual(settings.targetDuration, 1.0, "Target segment duration must be 1.0s")
        XCTAssertEqual(settings.memoryLimitBytes, 20 * 1024 * 1024, "Memory limit must be capped under 20 MB")
        XCTAssertEqual(settings.quality, .high)
    }

    func testLowBandwidthEncoderSettings() {
        let settings = HaishinKitSettings.lowBandwidth

        XCTAssertEqual(settings.width, 1280)
        XCTAssertEqual(settings.height, 720)
        XCTAssertEqual(settings.fps, 30)
        XCTAssertEqual(settings.bitrate, 1_500_000, "Low bandwidth bitrate must be 1.5 Mbps")
        XCTAssertEqual(settings.keyframeIntervalFrames, 30)
        XCTAssertEqual(settings.keyframeIntervalDuration, 1.0)
        XCTAssertFalse(settings.allowFrameReordering, "B-frames must be disabled")
        XCTAssertEqual(settings.windowSize, 4)
        XCTAssertEqual(settings.targetDuration, 1.0)
        XCTAssertEqual(settings.memoryLimitBytes, 20 * 1024 * 1024)
        XCTAssertEqual(settings.quality, .lowBandwidth)
    }

    func testQualityFactorySwitching() {
        let high = HaishinKitSettings.forQuality(.high)
        let low = HaishinKitSettings.forQuality(.lowBandwidth)

        XCTAssertEqual(high.bitrate, HaishinKitSettings.highBitrate)
        XCTAssertEqual(low.bitrate, HaishinKitSettings.lowBandwidthBitrate)
        XCTAssertEqual(high.quality, .high)
        XCTAssertEqual(low.quality, .lowBandwidth)
    }

    func testCustomEncoderSettingsInitialization() {
        let custom = HaishinKitSettings(
            width: 1920,
            height: 1080,
            fps: 60,
            bitrate: 4_000_000,
            keyframeIntervalFrames: 60,
            keyframeIntervalDuration: 1.0,
            allowFrameReordering: false,
            windowSize: 6,
            targetDuration: 1.0,
            memoryLimitBytes: 30 * 1024 * 1024,
            quality: .high
        )

        XCTAssertEqual(custom.width, 1920)
        XCTAssertEqual(custom.height, 1080)
        XCTAssertEqual(custom.fps, 60)
        XCTAssertEqual(custom.bitrate, 4_000_000)
        XCTAssertEqual(custom.keyframeIntervalFrames, 60)
        XCTAssertEqual(custom.windowSize, 6)
        XCTAssertEqual(custom.memoryLimitBytes, 30 * 1024 * 1024)
    }

    // MARK: - Protocol Conformance Tests

    func testHaishinKitStreamEngineConformsToLiveStreamingEngine() async throws {
        let engine: any LiveStreamingEngine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false
        )

        XCTAssertFalse(engine.isStreaming)
        XCTAssertEqual(engine.boundPort, 0)
        XCTAssertEqual(engine.port, 0)
        XCTAssertNil(engine.streamURL)

        let initialStatus = engine.status
        XCTAssertEqual(initialStatus.phase, .idle)
        XCTAssertEqual(initialStatus.segmentCount, 0)
        XCTAssertEqual(initialStatus.port, 0)
        XCTAssertNil(initialStatus.streamURL)
    }

    // MARK: - Mock Fallback Lifecycle Tests (Linux / Platform-Neutral)

    func testMockFallbackFlagOnLinux() {
        let engine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false
        )

        #if !canImport(Darwin) || !canImport(HaishinKit)
        XCTAssertTrue(engine.isMockFallback, "Engine must run in mock fallback mode when Darwin/HaishinKit is absent")
        #endif
    }

    func testLifecycleStartAndStop() async throws {
        let engine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false,
            hostResolver: { "127.0.0.1" }
        )

        let boundPort = try await engine.start()
        XCTAssertGreaterThan(boundPort, 0)
        XCTAssertTrue(engine.isStreaming)
        XCTAssertEqual(engine.boundPort, boundPort)
        XCTAssertEqual(engine.port, boundPort)
        XCTAssertEqual(engine.streamURL, "http://127.0.0.1:\(boundPort)/playlist.m3u8")

        let runningStatus = engine.status
        XCTAssertEqual(runningStatus.phase, .waitingForStream)
        XCTAssertEqual(runningStatus.segmentCount, 0)
        XCTAssertEqual(runningStatus.port, boundPort)
        XCTAssertEqual(runningStatus.streamURL, "http://127.0.0.1:\(boundPort)/playlist.m3u8")

        await engine.stop()
        XCTAssertFalse(engine.isStreaming)
        XCTAssertEqual(engine.boundPort, 0)
        XCTAssertNil(engine.streamURL)
        XCTAssertEqual(engine.status.phase, .stopped)
    }

    // MARK: - HTTP Manifest, TS Segments & CORS Headers Tests

    func testHLSManifestAndCORSServing() async throws {
        let engine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false,
            hostResolver: { "127.0.0.1" }
        )
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Initial manifest returns 404 until first segment exists
        let initialResp = try await get(port, "/playlist.m3u8")
        XCTAssertEqual(initialResp.status, 404)

        // Produce one segment
        engine.produceMockSegment()
        XCTAssertEqual(engine.status.phase, .streaming)
        XCTAssertEqual(engine.status.segmentCount, 1)

        let (status, response, body) = try await get(port, "/playlist.m3u8")
        XCTAssertEqual(status, 200)

        // Verify CORS header
        XCTAssertEqual(
            response.value(forHTTPHeaderField: "Access-Control-Allow-Origin"),
            "*",
            "Manifest must include Access-Control-Allow-Origin: * header"
        )

        // Verify MIME type
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        XCTAssertTrue(
            contentType.contains("application/vnd.apple.mpegurl") || contentType.contains("application/x-mpegURL"),
            "Expected Apple HLS MIME type, got: \(contentType)"
        )

        // Verify manifest structure
        let playlist = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(playlist.contains("#EXTM3U"))
        XCTAssertTrue(playlist.contains("#EXT-X-VERSION:3"))
        XCTAssertTrue(playlist.contains("#EXT-X-TARGETDURATION:1"))
        XCTAssertTrue(playlist.contains("#EXT-X-MEDIA-SEQUENCE:0"))
        XCTAssertTrue(playlist.contains("segment0.ts"))
    }

    func testTSSegmentServingAndMIME() async throws {
        let engine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false
        )
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        engine.produceMockSegment()

        let (status, response, body) = try await get(port, "/segment0.ts")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "video/mp2t")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")

        // TS packets must be multiples of 188 bytes starting with 0x47 sync byte
        XCTAssertFalse(body.isEmpty)
        XCTAssertEqual(body.count % 188, 0)
        let bytes = [UInt8](body)
        XCTAssertEqual(bytes[0], 0x47, "First byte of MPEG-TS must be sync byte 0x47")
    }

    func testCORSPreflightOptions() async throws {
        let engine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false
        )
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/playlist.m3u8")!)
        request.httpMethod = "OPTIONS"

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            XCTFail("Response is not HTTPURLResponse")
            return
        }

        XCTAssertEqual(httpResponse.statusCode, 204)
        XCTAssertEqual(httpResponse.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")
    }

    // MARK: - Sliding Window & Memory Purging Tests

    func testSlidingWindowFourSegmentsPurgesOld() async throws {
        let engine = HaishinKitStreamEngine(
            settings: HaishinKitSettings(windowSize: 4),
            port: 0,
            autoGenerateMockSegments: false
        )
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Produce 4 segments (0, 1, 2, 3)
        for _ in 0..<4 {
            engine.produceMockSegment()
        }
        XCTAssertEqual(engine.status.segmentCount, 4)

        let (_, _, body4) = try await get(port, "/playlist.m3u8")
        let playlist4 = String(decoding: body4, as: UTF8.self)
        XCTAssertTrue(playlist4.contains("#EXT-X-MEDIA-SEQUENCE:0"))
        XCTAssertTrue(playlist4.contains("segment0.ts"))
        XCTAssertTrue(playlist4.contains("segment3.ts"))

        // Produce 5th segment: rolls window to 4 items and purges segment 0
        engine.produceMockSegment()
        XCTAssertEqual(engine.status.segmentCount, 5)

        let (_, _, body5) = try await get(port, "/playlist.m3u8")
        let playlist5 = String(decoding: body5, as: UTF8.self)
        XCTAssertTrue(playlist5.contains("#EXT-X-MEDIA-SEQUENCE:1"))
        XCTAssertFalse(playlist5.contains("segment0.ts"), "Older segment0 must be purged from playlist")
        XCTAssertTrue(playlist5.contains("segment4.ts"))

        // Purged segment must return 404 to verify memory release
        let purgedResp = try await get(port, "/segment0.ts")
        XCTAssertEqual(purgedResp.status, 404, "Purged segment must return 404")

        // Active segment must return 200
        let activeResp = try await get(port, "/segment4.ts")
        XCTAssertEqual(activeResp.status, 200)
    }

    // MARK: - Custom Routes & Debug Provider Tests

    func testDebugRouteAndCustomRouteRegistration() async throws {
        let engine = HaishinKitStreamEngine(
            settings: .default,
            port: 0,
            autoGenerateMockSegments: false,
            hostResolver: { "127.0.0.1" }
        )
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        engine.produceMockSegment()

        // Default debug route
        let (debugStatus, debugResp, debugBody) = try await get(port, "/debug")
        XCTAssertEqual(debugStatus, 200)
        XCTAssertEqual(debugResp.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(debugResp.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")

        let decoded = try JSONDecoder().decode(LiveStreamStatus.self, from: debugBody)
        XCTAssertEqual(decoded.phase, .streaming)
        XCTAssertEqual(decoded.port, port)
        XCTAssertEqual(decoded.segmentCount, 1)

        // Custom route registration
        await engine.registerRoute(path: "/engine-stats") { _ in
            HTTPResponse.ok(body: "{\"engine\":\"haishinkit\"}", contentType: "application/json")
        }

        let (statsStatus, _, statsBody) = try await get(port, "/engine-stats")
        XCTAssertEqual(statsStatus, 200)
        XCTAssertEqual(String(decoding: statsBody, as: UTF8.self), "{\"engine\":\"haishinkit\"}")

        // Custom debug provider
        engine.setDebugProvider {
            Data("{\"custom\":\"haishinkit\"}".utf8)
        }
        let (_, _, customDebugBody) = try await get(port, "/debug")
        XCTAssertEqual(String(decoding: customDebugBody, as: UTF8.self), "{\"custom\":\"haishinkit\"}")
    }
}
