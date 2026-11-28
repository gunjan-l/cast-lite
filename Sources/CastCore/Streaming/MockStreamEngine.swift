import Foundation

/// Platform-neutral mock streaming engine conforming to `LiveStreamingEngine`.
/// Serves sliding-window HLS playlists and valid synthetic MPEG-TS segments.
/// Compiles and runs on Linux inside Podman without Darwin dependencies.
public final class MockStreamEngine: LiveStreamingEngine, @unchecked Sendable {
    public struct Segment: Sendable {
        public let sequenceNumber: Int
        public let filename: String
        public let duration: Double
        public let data: Data

        public init(sequenceNumber: Int, filename: String, duration: Double, data: Data) {
            self.sequenceNumber = sequenceNumber
            self.filename = filename
            self.duration = duration
            self.data = data
        }
    }

    public static let defaultWindowSize: Int = 4
    public static let defaultSegmentDuration: Double = 1.0

    private let requestedPort: UInt16
    private let windowSize: Int
    private let segmentDuration: Double
    private let autoGenerate: Bool
    private let hostResolver: @Sendable () -> String?

    private let server: HTTPServer
    private let lock = NSLock()

    private var running = false
    private var stopped = false
    private var boundPortInternal: UInt16 = 0
    private var completedSegmentCount = 0
    private var patContinuityCounter: UInt8 = 0
    private var pmtContinuityCounter: UInt8 = 0
    private var videoContinuityCounter: UInt8 = 0
    private var window: [Segment] = []
    private var debugProvider: (@Sendable () -> Data)?
    private var generationTask: Task<Void, Never>?
    private var customRoutes: [String: HTTPServer.RouteHandler] = [:]

    public init(
        port: UInt16 = 8080,
        windowSize: Int = MockStreamEngine.defaultWindowSize,
        segmentDuration: Double = MockStreamEngine.defaultSegmentDuration,
        autoGenerate: Bool = true,
        hostResolver: (@Sendable () -> String?)? = nil
    ) {
        self.requestedPort = port
        self.windowSize = max(1, windowSize)
        self.segmentDuration = segmentDuration > 0 ? segmentDuration : 1.0
        self.autoGenerate = autoGenerate
        self.hostResolver = hostResolver ?? {
            NetworkInterfaceHelper.shared.getFirstNonLoopbackIPv4Address()?.address ?? "127.0.0.1"
        }
        self.server = HTTPServer(port: port)
    }

    public var isStreaming: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    public var boundPort: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return boundPortInternal
    }

    public var streamURL: String? {
        lock.lock(); defer { lock.unlock() }
        guard running, boundPortInternal > 0 else { return nil }
        let host = hostResolver() ?? "127.0.0.1"
        return "http://\(host):\(boundPortInternal)/playlist.m3u8"
    }

    public var viewerURL: String? {
        lock.lock(); defer { lock.unlock() }
        guard running, boundPortInternal > 0 else { return nil }
        let host = hostResolver() ?? "127.0.0.1"
        return "http://\(host):\(boundPortInternal)/view"
    }

    public var status: LiveStreamStatus {
        lock.lock(); defer { lock.unlock() }
        let phase: LiveStreamPhase
        if running {
            phase = completedSegmentCount > 0 ? .streaming : .waitingForStream
        } else {
            phase = stopped ? .stopped : .idle
        }
        let url: String? = (running && boundPortInternal > 0)
            ? "http://\(hostResolver() ?? "127.0.0.1"):\(boundPortInternal)/playlist.m3u8"
            : nil
        let viewer: String? = (running && boundPortInternal > 0)
            ? "http://\(hostResolver() ?? "127.0.0.1"):\(boundPortInternal)/view"
            : nil
        return LiveStreamStatus(
            phase: phase,
            port: boundPortInternal,
            segmentCount: completedSegmentCount,
            streamURL: url,
            viewerURL: viewer
        )
    }

    public func setDebugProvider(_ provider: (@Sendable () -> Data)?) {
        lock.lock(); defer { lock.unlock() }
        debugProvider = provider
    }

    public func registerRoute(path: String, handler: @escaping HTTPServer.RouteHandler) async {
        lock.lock()
        customRoutes[path] = handler
        let isRunning = self.running
        lock.unlock()

        if isRunning {
            await server.registerRoute(path: path, handler: handler)
        }
    }

    public func start() async throws -> UInt16 {
        lock.lock()
        if running {
            let port = boundPortInternal
            lock.unlock()
            return port
        }
        lock.unlock()

        let owner = self

        // 1. Live HLS playlist route
        await server.registerRoute(path: "/playlist.m3u8") { _ in
            guard let playlist = owner.generatePlaylist() else {
                return HTTPResponse.notFound()
            }
            return HTTPResponse(
                statusCode: 200,
                statusText: "OK",
                headers: [
                    "Content-Type": "application/vnd.apple.mpegurl",
                    "Cache-Control": "no-cache, no-store, must-revalidate",
                    "Access-Control-Allow-Origin": "*"
                ],
                body: Data(playlist.utf8)
            )
        }

        // Compatibility alias for stream.m3u8
        await server.registerRoute(path: "/stream.m3u8") { _ in
            guard let playlist = owner.generatePlaylist() else {
                return HTTPResponse.notFound()
            }
            return HTTPResponse(
                statusCode: 200,
                statusText: "OK",
                headers: [
                    "Content-Type": "application/vnd.apple.mpegurl",
                    "Cache-Control": "no-cache, no-store, must-revalidate",
                    "Access-Control-Allow-Origin": "*"
                ],
                body: Data(playlist.utf8)
            )
        }

        // 2. Browser viewer routes
        await server.registerRoute(path: "/view") { _ in
            HTTPResponse.ok(body: MirrorViewerPage.html, contentType: "text/html; charset=utf-8")
        }

        await server.registerRoute(path: "/hls.js") { _ in
            HTTPResponse.ok(data: MirrorViewerPage.hlsJS, contentType: "application/javascript; charset=utf-8")
        }

        // 3. Debug status route
        await server.registerRoute(path: "/debug") { _ in
            if let custom = owner.currentDebugProvider() {
                return HTTPResponse.ok(data: custom(), contentType: "application/json")
            }
            let currentStatus = owner.status
            let encoder = JSONEncoder()
            let data = (try? encoder.encode(currentStatus)) ?? Data("{}".utf8)
            return HTTPResponse.ok(data: data, contentType: "application/json")
        }

        // Register any pre-registered custom routes
        let preRegisteredRoutes: [String: HTTPServer.RouteHandler]
        lock.lock()
        preRegisteredRoutes = customRoutes
        lock.unlock()

        for (path, handler) in preRegisteredRoutes {
            await server.registerRoute(path: path, handler: handler)
        }

        // 3. Fallback handler for *.ts segments
        await server.setFallbackHandler { request in
            let path = request.path.components(separatedBy: "?").first ?? request.path
            guard path.hasSuffix(".ts"),
                  let name = path.components(separatedBy: "/").last,
                  let data = owner.segmentData(named: name) else {
                return HTTPResponse.notFound()
            }
            return HTTPResponse(
                statusCode: 200,
                statusText: "OK",
                headers: [
                    "Content-Type": "video/mp2t",
                    "Content-Length": "\(data.count)",
                    "Cache-Control": "no-cache",
                    "Access-Control-Allow-Origin": "*"
                ],
                body: data
            )
        }

        let port = try await server.start()
        lock.lock()
        boundPortInternal = port
        running = true
        stopped = false
        lock.unlock()

        if autoGenerate {
            startAutoGeneration()
        }

        return port
    }

    public func stop() async {
        generationTask?.cancel()
        generationTask = nil

        lock.lock()
        let wasRunning = running
        running = false
        stopped = true
        boundPortInternal = 0
        lock.unlock()

        guard wasRunning else { return }
        await server.stop()
    }

    /// Produces one synthetic MPEG-TS segment and appends it to the sliding window.
    @discardableResult
    public func produceSegment() -> Segment {
        lock.lock()
        defer { lock.unlock() }

        let seq = completedSegmentCount
        completedSegmentCount += 1

        let data = generateSyntheticTSData(sequenceNumber: seq)
        let filename = "segment\(seq).ts"
        let segment = Segment(
            sequenceNumber: seq,
            filename: filename,
            duration: segmentDuration,
            data: data
        )

        window.append(segment)
        if window.count > windowSize {
            window.removeFirst(window.count - windowSize)
        }

        return segment
    }

    private func startAutoGeneration() {
        let intervalNanos = UInt64(segmentDuration * 1_000_000_000)
        generationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNanos)
                guard let self = self, self.isStreaming else { break }
                self.produceSegment()
            }
        }
    }

    private func generateSyntheticTSData(sequenceNumber: Int) -> Data {
        var data = generatePATPacket()
        data.append(generatePMTPacket())
        data.append(generateVideoPacket(sequenceNumber: sequenceNumber))
        return data
    }

    private func generatePATPacket() -> Data {
        var packet = Data(repeating: 0xFF, count: 188)
        packet[0] = 0x47
        packet[1] = 0x40
        packet[2] = 0x00
        packet[3] = 0x10 | (patContinuityCounter & 0x0F)
        patContinuityCounter = (patContinuityCounter + 1) & 0x0F
        packet[4] = 0x00

        var patTable = Data([
            0x00,
            0xB0, 0x0D,
            0x00, 0x01,
            0xC1,
            0x00, 0x00,
            0x00, 0x01,
            0xF0, 0x00
        ])
        var crcBE = Self.crc32(patTable).bigEndian
        patTable.append(Data(bytes: &crcBE, count: 4))

        packet.replaceSubrange(5..<(5 + patTable.count), with: patTable)
        return packet
    }

    private func generatePMTPacket() -> Data {
        var packet = Data(repeating: 0xFF, count: 188)
        packet[0] = 0x47
        packet[1] = 0x50
        packet[2] = 0x00
        packet[3] = 0x10 | (pmtContinuityCounter & 0x0F)
        pmtContinuityCounter = (pmtContinuityCounter + 1) & 0x0F
        packet[4] = 0x00

        var pmtTable = Data([
            0x02,
            0xB0, 0x12,
            0x00, 0x01,
            0xC1,
            0x00, 0x00,
            0xE1, 0x00,
            0xF0, 0x00,
            0x1B,
            0xE1, 0x00,
            0xF0, 0x00
        ])
        var crcBE = Self.crc32(pmtTable).bigEndian
        pmtTable.append(Data(bytes: &crcBE, count: 4))

        packet.replaceSubrange(5..<(5 + pmtTable.count), with: pmtTable)
        return packet
    }

    private func generateVideoPacket(sequenceNumber: Int) -> Data {
        var packet = Data(repeating: 0xFF, count: 188)
        packet[0] = 0x47
        packet[1] = 0x41
        packet[2] = 0x00
        packet[3] = 0x30 | (videoContinuityCounter & 0x0F)
        videoContinuityCounter = (videoContinuityCounter + 1) & 0x0F

        packet[4] = 0x07
        packet[5] = 0x50

        let ticks = Int64((Double(sequenceNumber) * segmentDuration * 90_000).rounded())
        let pcrTicks = max(0, ticks - 9_000)
        let base = UInt64(bitPattern: pcrTicks) & 0x1_FFFF_FFFF
        let pcrBytes: [UInt8] = [
            UInt8((base >> 25) & 0xFF),
            UInt8((base >> 17) & 0xFF),
            UInt8((base >> 9) & 0xFF),
            UInt8((base >> 1) & 0xFF),
            UInt8(((base & 1) << 7) | 0x7E),
            0x00
        ]
        packet.replaceSubrange(6..<12, with: pcrBytes)

        let ptsVal = UInt64(bitPattern: ticks) & 0x1_FFFF_FFFF
        let pesHeader: [UInt8] = [
            0x00, 0x00, 0x01, 0xE0, 0x00, 0x00, 0x80, 0x80, 0x05,
            0x21 | UInt8((ptsVal >> 29) & 0x0E),
            UInt8((ptsVal >> 22) & 0xFF),
            0x01 | UInt8((ptsVal >> 14) & 0xFE),
            UInt8((ptsVal >> 7) & 0xFF),
            0x01 | UInt8((ptsVal << 1) & 0xFE)
        ]
        packet.replaceSubrange(12..<(12 + pesHeader.count), with: pesHeader)

        let nalPayload: [UInt8] = [
            0x00, 0x00, 0x00, 0x01, 0x09, 0xF0,
            0x00, 0x00, 0x00, 0x01, 0x67, 0x4D, 0x40, 0x1F,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xEE, 0x3C, 0x80,
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x00, 0x10
        ]
        let nalStart = 12 + pesHeader.count
        packet.replaceSubrange(nalStart..<(nalStart + nalPayload.count), with: nalPayload)

        return packet
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            for bit in 0..<8 {
                let bitVal = ((byte >> (7 - bit)) & 1) == 1
                let c15 = ((crc >> 31) & 1) == 1
                crc = crc << 1
                if c15 != bitVal {
                    crc ^= 0x04C11DB7
                }
            }
        }
        return crc
    }

    private func generatePlaylist() -> String? {
        lock.lock()
        defer { lock.unlock() }

        guard let first = window.first else { return nil }
        let target = max(1, Int(segmentDuration.rounded(.up)))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:\(first.sequenceNumber)"
        ]
        for seg in window {
            lines.append(String(format: "#EXTINF:%.3f,", seg.duration))
            lines.append(seg.filename)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func segmentData(named name: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return window.first(where: { $0.filename == name })?.data
    }

    private func currentDebugProvider() -> (@Sendable () -> Data)? {
        lock.lock()
        defer { lock.unlock() }
        return debugProvider
    }
}
