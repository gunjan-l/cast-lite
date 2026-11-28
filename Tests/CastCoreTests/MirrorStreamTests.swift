import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CastCore

final class MirrorStreamTests: XCTestCase {

    // MARK: - Helpers

    private func get(_ port: UInt16, _ path: String) async throws -> (status: Int, headers: HTTPURLResponse, body: Data) {
        let url = URL(string: "http://127.0.0.1:\(port)\(path)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = response as! HTTPURLResponse
        return (http.statusCode, http, data)
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private func startedStream() async throws -> (MirrorStream, MockStreamEngine, UInt16) {
        let engine = MockStreamEngine(port: 0, autoGenerate: false)
        let stream = MirrorStream(engine: engine)
        let port = try await stream.start()
        return (stream, engine, port)
    }

    // MARK: - Playlist availability

    func testPlaylistIsNotServedUntilFirstSegmentCompletes() async throws {
        let (stream, engine, port) = try await startedStream()

        var r = try await get(port, "/stream.m3u8")
        XCTAssertEqual(r.status, 404)

        // Produce first segment
        engine.produceSegment()
        r = try await get(port, "/stream.m3u8")
        XCTAssertEqual(r.status, 200)
        let contentType = r.headers.value(forHTTPHeaderField: "Content-Type") ?? ""
        XCTAssertTrue(contentType.contains("application/vnd.apple.mpegurl") || contentType.contains("application/x-mpegURL"))
        XCTAssertTrue(text(r.body).contains("segment0.ts"))
        await stream.stop()
    }

    // MARK: - Viewer, hls.js, debug

    func testViewAndHlsJsAreServedWithCorrectContentTypes() async throws {
        let (stream, _, port) = try await startedStream()

        let view = try await get(port, "/view")
        XCTAssertEqual(view.status, 200)
        XCTAssertTrue(view.headers.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/html") == true)
        let html = text(view.body)
        XCTAssertTrue(html.contains("/stream.m3u8"))
        XCTAssertTrue(html.contains("/hls.js"))
        XCTAssertTrue(html.lowercased().contains("waiting for stream"))

        let js = try await get(port, "/hls.js")
        XCTAssertEqual(js.status, 200)
        XCTAssertTrue(js.headers.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/javascript") == true)
        XCTAssertGreaterThan(js.body.count, 100_000)
        XCTAssertTrue(text(js.body).contains("Hls"))
        await stream.stop()
    }

    func testDebugReportsPhaseAndSegmentCount() async throws {
        let (stream, engine, port) = try await startedStream()

        func debug() async throws -> [String: Any] {
            let r = try await get(port, "/debug")
            XCTAssertEqual(r.status, 200)
            XCTAssertTrue(r.headers.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true)
            return try JSONSerialization.jsonObject(with: r.body) as! [String: Any]
        }

        var info = try await debug()
        XCTAssertEqual(info["phase"] as? String, "waiting-for-stream")
        XCTAssertEqual(info["segmentCount"] as? Int, 0)

        engine.produceSegment()
        engine.produceSegment()
        info = try await debug()
        XCTAssertEqual(info["phase"] as? String, "streaming")
        XCTAssertEqual(info["segmentCount"] as? Int, 2)

        let snapshot = stream.status()
        XCTAssertEqual(snapshot.phase, .streaming)
        XCTAssertEqual(snapshot.segmentCount, 2)
        XCTAssertEqual(snapshot.port, port)
        await stream.stop()
        XCTAssertEqual(stream.status().phase, .stopped)
    }

    func testMJPEGAndFrameRoutesAreGone() async throws {
        let (stream, _, port) = try await startedStream()
        for path in ["/stream", "/frame", "/status"] {
            let r = try await get(port, path)
            XCTAssertEqual(r.status, 404, path)
        }
        await stream.stop()
    }

    func testLifecycleStartAndStop() async throws {
        let stream = MirrorStream(port: 0)
        XCTAssertFalse(stream.isStreaming)
        XCTAssertEqual(stream.status().phase, .idle)

        let port = try await stream.start()
        XCTAssertGreaterThan(port, 0)
        XCTAssertTrue(stream.isStreaming)
        XCTAssertEqual(stream.boundPort, port)

        await stream.stop()
        XCTAssertFalse(stream.isStreaming)
        XCTAssertEqual(stream.status().phase, .stopped)
    }
}
