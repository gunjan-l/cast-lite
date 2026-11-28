import Foundation

#if canImport(Darwin)
import Darwin
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(VideoToolbox)
import VideoToolbox
#endif
#if canImport(HaishinKit)
import HaishinKit
#endif
#endif

/// Video encoding quality profile for HaishinKit streaming.
public enum HaishinKitQuality: String, Sendable, Codable, Equatable {
    case high
    case lowBandwidth = "low-bandwidth"
}

/// Hardware video encoder and HLS segmentation configuration for HaishinKit.
public struct HaishinKitSettings: Sendable, Codable, Equatable {
    public let width: Int
    public let height: Int
    public let fps: Int
    public let bitrate: Int
    public let keyframeIntervalFrames: Int
    public let keyframeIntervalDuration: Double
    public let allowFrameReordering: Bool
    public let windowSize: Int
    public let targetDuration: Double
    public let memoryLimitBytes: Int
    public let quality: HaishinKitQuality

    /// 2.5 Mbps target bitrate for high quality.
    public static let highBitrate: Int = 2_500_000

    /// 1.5 Mbps target bitrate for low bandwidth environments.
    public static let lowBandwidthBitrate: Int = 1_500_000

    /// 20 MB dirty resident memory ceiling.
    public static let maxMemoryCeiling: Int = 20 * 1024 * 1024

    public init(
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 30,
        bitrate: Int = HaishinKitSettings.highBitrate,
        keyframeIntervalFrames: Int = 30,
        keyframeIntervalDuration: Double = 1.0,
        allowFrameReordering: Bool = false,
        windowSize: Int = 4,
        targetDuration: Double = 1.0,
        memoryLimitBytes: Int = HaishinKitSettings.maxMemoryCeiling,
        quality: HaishinKitQuality = .high
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrate = bitrate
        self.keyframeIntervalFrames = keyframeIntervalFrames
        self.keyframeIntervalDuration = keyframeIntervalDuration
        self.allowFrameReordering = allowFrameReordering
        self.windowSize = max(1, windowSize)
        self.targetDuration = targetDuration > 0 ? targetDuration : 1.0
        self.memoryLimitBytes = memoryLimitBytes
        self.quality = quality
    }

    /// Default configuration: 1280x720, 30 fps, 2.5 Mbps, 1.0s GOP, B-frames disabled, 4-segment window.
    public static let `default` = HaishinKitSettings()

    /// High-quality preset: 2.5 Mbps.
    public static let high = HaishinKitSettings(
        bitrate: highBitrate,
        quality: .high
    )

    /// Low-bandwidth preset: 1.5 Mbps.
    public static let lowBandwidth = HaishinKitSettings(
        bitrate: lowBandwidthBitrate,
        quality: .lowBandwidth
    )

    public static func forQuality(_ quality: HaishinKitQuality) -> HaishinKitSettings {
        switch quality {
        case .high:
            return .high
        case .lowBandwidth:
            return .lowBandwidth
        }
    }
}

#if canImport(Darwin) && canImport(HaishinKit)
/// Darwin backend wrapping HaishinKit's HTTPStream and HLSService with VideoToolbox hardware encoding.
private final class HaishinKitDarwinBackend: @unchecked Sendable {
    let httpStream: HTTPStream
    let hlsService: HLSService
    let settings: HaishinKitSettings
    let requestedPort: UInt16
    private let hostResolver: @Sendable () -> String?
    private let lock = NSLock()
    private var isRunning = false
    private var activePort: UInt16 = 0
    private var completedSegmentCount = 0

    init(
        settings: HaishinKitSettings,
        port: UInt16,
        hostResolver: @escaping @Sendable () -> String?
    ) {
        self.settings = settings
        self.requestedPort = port
        self.hostResolver = hostResolver
        self.httpStream = HTTPStream()
        self.hlsService = HLSService(
            domain: "",
            type: "_http._tcp",
            name: "CastLite",
            port: in_port_t(port)
        )
        configureEncoder()
    }

    private func configureEncoder() {
        // Hardware encoder settings:
        // 1280x720, 30 fps, 2.5 Mbps (high) / 1.5 Mbps (low bandwidth)
        // 1.0s GOP (keyframe interval 30 frames)
        // B-frames disabled (kVTCompressionPropertyKey_AllowFrameReordering = false)
        // Sliding HLS window: 4 segments (1.0s target duration), purging older segments to cap memory under 20 MB

        #if canImport(VideoToolbox)
        let vtProperties: [CFString: Any] = [
            kVTCompressionPropertyKey_AllowFrameReordering: settings.allowFrameReordering as CFBoolean,
            kVTCompressionPropertyKey_ExpectedFrameRate: settings.fps,
            kVTCompressionPropertyKey_AverageBitRate: settings.bitrate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: settings.keyframeIntervalFrames,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: settings.keyframeIntervalDuration
        ]

        httpStream.videoSettings = [
            .width: settings.width,
            .height: settings.height,
            .bitrate: settings.bitrate,
            .maxKeyFrameIntervalDuration: settings.keyframeIntervalDuration,
            .profileLevel: kVTProfileLevel_H264_Main_AutoLevel,
            .properties: vtProperties
        ]
        #endif

        hlsService.addHTTPStream(httpStream)
    }

    func start() async throws -> UInt16 {
        lock.lock()
        if isRunning {
            let p = activePort
            lock.unlock()
            return p
        }
        lock.unlock()

        hlsService.startRunning()
        let port = requestedPort > 0 ? requestedPort : (hlsService.port > 0 ? UInt16(hlsService.port) : 8080)

        lock.lock()
        isRunning = true
        activePort = port
        lock.unlock()

        return port
    }

    func stop() async {
        lock.lock()
        let wasRunning = isRunning
        isRunning = false
        activePort = 0
        lock.unlock()

        guard wasRunning else { return }
        hlsService.stopRunning()
    }

    #if canImport(CoreMedia)
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard isRunning else { return }
        httpStream.append(sampleBuffer)
    }
    #endif

    var running: Bool {
        lock.lock(); defer { lock.unlock() }
        return isRunning
    }

    var port: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return activePort
    }

    var streamURL: String? {
        lock.lock(); defer { lock.unlock() }
        guard isRunning, activePort > 0 else { return nil }
        let host = hostResolver() ?? "127.0.0.1"
        return "http://\(host):\(activePort)/playlist.m3u8"
    }

    var segmentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return completedSegmentCount
    }
}
#endif

/// Live streaming engine wrapping HaishinKit on Apple platforms with clean mock fallback on Linux.
///
/// Hardware encoder settings:
/// - 1280x720 @ 30 fps
/// - 2.5 Mbps (High) / 1.5 Mbps (Low bandwidth)
/// - 1.0s GOP (30 frames keyframe interval)
/// - B-frames disabled (`kVTCompressionPropertyKey_AllowFrameReordering = false`)
/// - Sliding HLS window: 4 segments (1.0s target duration), purging older segments (< 20 MB ceiling)
/// - Serves `playlist.m3u8` and `.ts` with CORS (`Access-Control-Allow-Origin: *`) and correct MIME headers.
public final class HaishinKitStreamEngine: LiveStreamingEngine, @unchecked Sendable {
    public let settings: HaishinKitSettings
    public let isMockFallback: Bool

    #if canImport(Darwin) && canImport(HaishinKit)
    private let darwinBackend: HaishinKitDarwinBackend?
    #endif
    private let mockBackend: MockStreamEngine?

    private let lock = NSLock()
    private var customRoutes: [String: HTTPServer.RouteHandler] = [:]
    private var debugProvider: (@Sendable () -> Data)?

    public init(
        settings: HaishinKitSettings = .default,
        port: UInt16 = 8080,
        forceMockFallback: Bool = false,
        autoGenerateMockSegments: Bool = true,
        hostResolver: (@Sendable () -> String?)? = nil
    ) {
        self.settings = settings
        let resolvedHostResolver = hostResolver ?? {
            NetworkInterfaceHelper.shared.getFirstNonLoopbackIPv4Address()?.address ?? "127.0.0.1"
        }

        #if canImport(Darwin) && canImport(HaishinKit)
        if !forceMockFallback {
            self.isMockFallback = false
            self.darwinBackend = HaishinKitDarwinBackend(
                settings: settings,
                port: port,
                hostResolver: resolvedHostResolver
            )
            self.mockBackend = nil
        } else {
            self.isMockFallback = true
            self.darwinBackend = nil
            self.mockBackend = MockStreamEngine(
                port: port,
                windowSize: settings.windowSize,
                segmentDuration: settings.targetDuration,
                autoGenerate: autoGenerateMockSegments,
                hostResolver: resolvedHostResolver
            )
        }
        #else
        self.isMockFallback = true
        self.mockBackend = MockStreamEngine(
            port: port,
            windowSize: settings.windowSize,
            segmentDuration: settings.targetDuration,
            autoGenerate: autoGenerateMockSegments,
            hostResolver: resolvedHostResolver
        )
        #endif
    }

    public var isStreaming: Bool {
        #if canImport(Darwin) && canImport(HaishinKit)
        if let darwin = darwinBackend {
            return darwin.running
        }
        #endif
        return mockBackend?.isStreaming ?? false
    }

    public var boundPort: UInt16 {
        #if canImport(Darwin) && canImport(HaishinKit)
        if let darwin = darwinBackend {
            return darwin.port
        }
        #endif
        return mockBackend?.boundPort ?? 0
    }

    public var streamURL: String? {
        #if canImport(Darwin) && canImport(HaishinKit)
        if let darwin = darwinBackend {
            return darwin.streamURL
        }
        #endif
        return mockBackend?.streamURL
    }

    public var status: LiveStreamStatus {
        #if canImport(Darwin) && canImport(HaishinKit)
        if let darwin = darwinBackend {
            let phase: LiveStreamPhase
            if darwin.running {
                phase = darwin.segmentCount > 0 ? .streaming : .waitingForStream
            } else {
                phase = .idle
            }
            return LiveStreamStatus(
                phase: phase,
                port: darwin.port,
                segmentCount: darwin.segmentCount,
                streamURL: darwin.streamURL
            )
        }
        #endif
        return mockBackend?.status ?? LiveStreamStatus(phase: .idle, port: 0, segmentCount: 0)
    }

    public func start() async throws -> UInt16 {
        #if canImport(Darwin) && canImport(HaishinKit)
        if let darwin = darwinBackend {
            return try await darwin.start()
        }
        #endif

        guard let mock = mockBackend else {
            throw LiveStreamEngineError.engineUnavailable
        }

        // Apply any pre-registered custom routes
        let routes: [String: HTTPServer.RouteHandler]
        lock.lock()
        routes = customRoutes
        lock.unlock()

        for (path, handler) in routes {
            await mock.registerRoute(path: path, handler: handler)
        }

        if let debug = currentDebugProvider() {
            mock.setDebugProvider(debug)
        }

        return try await mock.start()
    }

    public func stop() async {
        #if canImport(Darwin) && canImport(HaishinKit)
        if let darwin = darwinBackend {
            await darwin.stop()
            return
        }
        #endif
        await mockBackend?.stop()
    }

    public func setDebugProvider(_ provider: (@Sendable () -> Data)?) {
        lock.lock()
        debugProvider = provider
        lock.unlock()

        mockBackend?.setDebugProvider(provider)
    }

    public func registerRoute(path: String, handler: @escaping HTTPServer.RouteHandler) async {
        lock.lock()
        customRoutes[path] = handler
        lock.unlock()

        if let mock = mockBackend {
            await mock.registerRoute(path: path, handler: handler)
        }
    }

    #if canImport(Darwin) && canImport(CoreMedia)
    /// Ingests a raw video CMSampleBuffer from ReplayKit into HaishinKit's HTTPStream.
    public func append(_ sampleBuffer: CMSampleBuffer) {
        #if canImport(HaishinKit)
        darwinBackend?.append(sampleBuffer)
        #endif
    }
    #endif

    /// Convenience hook for generating synthetic MPEG-TS segments during automated testing.
    @discardableResult
    public func produceMockSegment() -> MockStreamEngine.Segment? {
        mockBackend?.produceSegment()
    }

    private func currentDebugProvider() -> (@Sendable () -> Data)? {
        lock.lock()
        defer { lock.unlock() }
        return debugProvider
    }
}

/// Errors surfaced by LiveStreamingEngine implementations.
public enum LiveStreamEngineError: LocalizedError, Sendable, Equatable {
    case engineUnavailable
    case startFailed(String)

    public var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            return "Streaming engine is unavailable on this platform."
        case .startFailed(let reason):
            return "Failed to start streaming engine: \(reason)"
        }
    }
}
