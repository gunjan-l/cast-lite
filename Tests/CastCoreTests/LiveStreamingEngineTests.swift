import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CastCore

final class LiveStreamingEngineTests: XCTestCase {

    private func get(_ port: UInt16, _ path: String) async throws -> (status: Int, response: HTTPURLResponse, body: Data) {
        let url = URL(string: "http://127.0.0.1:\(port)\(path)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            XCTFail("Response is not HTTPURLResponse")
            throw URLError(.badServerResponse)
        }
        return (http.statusCode, http, data)
    }

    func testMockStreamEngineConformsToLiveStreamingEngine() async throws {
        let engine: any LiveStreamingEngine = MockStreamEngine(port: 0, autoGenerate: false)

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

    func testLifecycleStartAndStop() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false, hostResolver: { "127.0.0.1" })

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

    func testHLSPlaylistAndMIMETypes() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false, hostResolver: { "127.0.0.1" })
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Before any segments are produced, playlist should return 404
        let initialResp = try await get(port, "/playlist.m3u8")
        XCTAssertEqual(initialResp.status, 404)

        // Produce one segment
        engine.produceSegment()
        XCTAssertEqual(engine.status.phase, .streaming)
        XCTAssertEqual(engine.status.segmentCount, 1)

        let (status, response, body) = try await get(port, "/playlist.m3u8")
        XCTAssertEqual(status, 200)

        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        XCTAssertTrue(
            contentType.contains("application/vnd.apple.mpegurl") || contentType.contains("application/x-mpegURL"),
            "Expected Apple HLS MIME type, got: \(contentType)"
        )
        XCTAssertEqual(response.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")

        let playlist = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(playlist.contains("#EXTM3U"))
        XCTAssertTrue(playlist.contains("#EXT-X-VERSION:3"))
        XCTAssertTrue(playlist.contains("#EXT-X-TARGETDURATION:1"))
        XCTAssertTrue(playlist.contains("#EXT-X-MEDIA-SEQUENCE:0"))
        XCTAssertTrue(playlist.contains("#EXTINF:1.000,"))
        XCTAssertTrue(playlist.contains("segment0.ts"))

        // Also check alias /stream.m3u8
        let streamAlias = try await get(port, "/stream.m3u8")
        XCTAssertEqual(streamAlias.status, 200)
    }

    func testMPEGTSPacketFormatAndSyncByte() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false)
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        engine.produceSegment()

        let (status, response, body) = try await get(port, "/segment0.ts")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "video/mp2t")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")

        // TS segments must consist of 188-byte packets
        XCTAssertFalse(body.isEmpty)
        XCTAssertEqual(body.count % 188, 0, "MPEG-TS data must be multiple of 188 bytes")

        let bytes = [UInt8](body)
        let packetCount = bytes.count / 188
        XCTAssertGreaterThanOrEqual(packetCount, 2, "Must contain at least PAT and PMT")

        for i in 0..<packetCount {
            XCTAssertEqual(bytes[i * 188], 0x47, "Packet \(i) must start with sync byte 0x47")
        }

        // First packet must be PAT (PID 0x0000)
        let patPID = (UInt16(bytes[1] & 0x1F) << 8) | UInt16(bytes[2])
        XCTAssertEqual(patPID, 0x0000, "First packet must be PAT with PID 0")

        // Second packet must be PMT (PID 0x1000)
        let pmtPID = (UInt16(bytes[188 + 1] & 0x1F) << 8) | UInt16(bytes[188 + 2])
        XCTAssertEqual(pmtPID, 0x1000, "Second packet must be PMT with PID 0x1000")

        // Video packets must follow with PID 0x0100
        let videoPID = (UInt16(bytes[2 * 188 + 1] & 0x1F) << 8) | UInt16(bytes[2 * 188 + 2])
        XCTAssertEqual(videoPID, 0x0100, "Third packet must be video packet with PID 0x0100")
    }

    func testPreflightCORSOptions() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false)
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
        XCTAssertNotNil(httpResponse.value(forHTTPHeaderField: "Access-Control-Allow-Methods"))
    }

    func testAutoGenerationTimer() async throws {
        // Fast interval: 0.05 seconds per segment
        let engine = MockStreamEngine(port: 0, segmentDuration: 0.05, autoGenerate: true)
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Wait ~150ms for auto-generation to produce at least 2 segments
        try await Task.sleep(nanoseconds: 150_000_000)

        let status = engine.status
        XCTAssertGreaterThanOrEqual(status.segmentCount, 2)
        XCTAssertEqual(status.phase, .streaming)

        let (httpStatus, _, body) = try await get(port, "/playlist.m3u8")
        XCTAssertEqual(httpStatus, 200)
        let playlist = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(playlist.contains("#EXTM3U"))
    }

    func testSlidingWindowFourSegments() async throws {
        let engine = MockStreamEngine(port: 0, windowSize: 4, autoGenerate: false)
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Produce 4 segments (0, 1, 2, 3)
        for _ in 0..<4 {
            engine.produceSegment()
        }
        XCTAssertEqual(engine.status.segmentCount, 4)

        let (_, _, body4) = try await get(port, "/playlist.m3u8")
        let playlist4 = String(decoding: body4, as: UTF8.self)
        XCTAssertTrue(playlist4.contains("#EXT-X-MEDIA-SEQUENCE:0"))
        XCTAssertTrue(playlist4.contains("segment0.ts"))
        XCTAssertTrue(playlist4.contains("segment1.ts"))
        XCTAssertTrue(playlist4.contains("segment2.ts"))
        XCTAssertTrue(playlist4.contains("segment3.ts"))
        XCTAssertFalse(playlist4.contains("segment4.ts"))

        // Produce 5th segment (segment 4) - should roll window and purge segment0
        engine.produceSegment()
        XCTAssertEqual(engine.status.segmentCount, 5)

        let (_, _, body5) = try await get(port, "/playlist.m3u8")
        let playlist5 = String(decoding: body5, as: UTF8.self)
        XCTAssertTrue(playlist5.contains("#EXT-X-MEDIA-SEQUENCE:1"))
        XCTAssertFalse(playlist5.contains("segment0.ts"))
        XCTAssertTrue(playlist5.contains("segment1.ts"))
        XCTAssertTrue(playlist5.contains("segment2.ts"))
        XCTAssertTrue(playlist5.contains("segment3.ts"))
        XCTAssertTrue(playlist5.contains("segment4.ts"))

        // segment0.ts was purged from memory, so requesting it must return 404
        let purgedResp = try await get(port, "/segment0.ts")
        XCTAssertEqual(purgedResp.status, 404)

        // segment4.ts must be available
        let activeResp = try await get(port, "/segment4.ts")
        XCTAssertEqual(activeResp.status, 200)

        // Produce 6th segment (segment 5) - rolls sequence to 2 and purges segment1
        engine.produceSegment()
        let (_, _, body6) = try await get(port, "/playlist.m3u8")
        let playlist6 = String(decoding: body6, as: UTF8.self)
        XCTAssertTrue(playlist6.contains("#EXT-X-MEDIA-SEQUENCE:2"))
        XCTAssertFalse(playlist6.contains("segment1.ts"))
        XCTAssertTrue(playlist6.contains("segment5.ts"))

        let purgedResp1 = try await get(port, "/segment1.ts")
        XCTAssertEqual(purgedResp1.status, 404)
    }

    func testDebugRouteServesJSONStats() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false, hostResolver: { "127.0.0.1" })
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        engine.produceSegment()

        let (status, response, body) = try await get(port, "/debug")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")

        let decoded = try JSONDecoder().decode(LiveStreamStatus.self, from: body)
        XCTAssertEqual(decoded.phase, .streaming)
        XCTAssertEqual(decoded.port, port)
        XCTAssertEqual(decoded.segmentCount, 1)
        XCTAssertEqual(decoded.streamURL, "http://127.0.0.1:\(port)/playlist.m3u8")
    }

    func testCustomDebugProviderAndRouteRegistration() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false)
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Extensible route handler
        await engine.registerRoute(path: "/custom-health") { _ in
            HTTPResponse.ok(body: "{\"health\":\"healthy\"}", contentType: "application/json")
        }

        let customRouteResp = try await get(port, "/custom-health")
        XCTAssertEqual(customRouteResp.status, 200)
        XCTAssertEqual(String(decoding: customRouteResp.body, as: UTF8.self), "{\"health\":\"healthy\"}")

        // Custom debug provider
        engine.setDebugProvider {
            Data("{\"custom\":\"provider\"}".utf8)
        }

        let debugResp = try await get(port, "/debug")
        XCTAssertEqual(debugResp.status, 200)
        XCTAssertEqual(String(decoding: debugResp.body, as: UTF8.self), "{\"custom\":\"provider\"}")
    }

    func testViewerRouteServesHTMLPlayerWithCleanWaitingPlaceholderAndScript() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false, hostResolver: { "127.0.0.1" })
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        let (status, response, body) = try await get(port, "/view")
        XCTAssertEqual(status, 200)
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        XCTAssertTrue(contentType.hasPrefix("text/html"), "Expected text/html, got: \(contentType)")

        let html = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(html.contains("Waiting for stream..."), "Must have clean waiting placeholder")
        XCTAssertTrue(html.contains("<script src=\"/hls.js\"></script>"), "Must reference bundled hls.js")
        XCTAssertTrue(html.contains("<video"), "Must contain HTML5 video element")
        XCTAssertTrue(html.contains("liveSyncDurationCount"), "Must configure low-latency live playback")
    }

    func testBundledHLSJSServedOfflineWithoutInternet() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false)
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        let (status, response, body) = try await get(port, "/hls.js")
        XCTAssertEqual(status, 200)
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        XCTAssertTrue(contentType.hasPrefix("application/javascript"), "Expected JS MIME type, got: \(contentType)")
        XCTAssertGreaterThan(body.count, 100_000, "Bundled hls.js must be a complete script > 100KB")
        let script = String(decoding: body.prefix(500), as: UTF8.self)
        XCTAssertTrue(script.contains("hls.js") || script.contains("Hls") || script.contains("function"), "Valid script header")
    }

    func testLiveStreamingEngineExposesViewerURL() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false, hostResolver: { "192.168.1.100" })
        XCTAssertNil(engine.viewerURL)
        XCTAssertNil(engine.status.viewerURL)

        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        XCTAssertEqual(engine.viewerURL, "http://192.168.1.100:\(port)/view")
        XCTAssertEqual(engine.status.viewerURL, "http://192.168.1.100:\(port)/view")

        let (_, _, body) = try await get(port, "/debug")
        let decoded = try JSONDecoder().decode(LiveStreamStatus.self, from: body)
        XCTAssertEqual(decoded.viewerURL, "http://192.168.1.100:\(port)/view")

        await engine.stop()
        XCTAssertNil(engine.viewerURL)
    }

    func testViewerPlaceholderTransitionsWhenSegmentsAreAvailable() async throws {
        let engine = MockStreamEngine(port: 0, autoGenerate: false, hostResolver: { "127.0.0.1" })
        let port = try await engine.start()
        defer { Task { await engine.stop() } }

        // Before segment: engine is waiting for stream, playlist is 404
        XCTAssertEqual(engine.status.phase, .waitingForStream)
        let beforeResp = try await get(port, "/stream.m3u8")
        XCTAssertEqual(beforeResp.status, 404)

        // Viewer HTML page is served
        let viewResp = try await get(port, "/view")
        XCTAssertEqual(viewResp.status, 200)
        let html = String(decoding: viewResp.body, as: UTF8.self)
        XCTAssertTrue(html.contains("Waiting for stream..."))

        // Produce a segment
        engine.produceSegment()
        XCTAssertEqual(engine.status.phase, .streaming)

        // Stream playlist is now available (200 OK) for low-latency player to begin
        let afterResp = try await get(port, "/stream.m3u8")
        XCTAssertEqual(afterResp.status, 200)
    }
}
