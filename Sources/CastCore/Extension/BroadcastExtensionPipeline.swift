import Foundation

#if canImport(Darwin)
import Darwin
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(ReplayKit)
import ReplayKit
#endif
#endif

/// Direct pipeline running inside the ReplayKit Broadcast Extension.
/// Orchestrates LiveStreamingEngine (HaishinKit on Darwin / Mock on Linux) and MirrorSession,
/// enforces 45 MB dirty resident memory ceiling, adapts video orientation, and terminates cleanly.
public final class BroadcastExtensionPipeline: @unchecked Sendable {
    public let userDefaults: UserDefaults?
    public let memoryGuard: ExtensionMemoryGuard
    public let orientationAdapter: OrientationAdapter

    private let lock = NSLock()
    private var internalSession: MirrorSession?
    private var internalEngine: (any LiveStreamingEngine)?
    private var broadcasting = false
    private var activeOrientation: DisplayOrientation = .portrait
    private var activeDimensions: FittedDimensions

    public init(
        userDefaults: UserDefaults? = nil,
        memoryLimitBytes: Int = ExtensionMemoryGuard.ceilingBytes,
        memoryProvider: (@Sendable () -> Int)? = nil,
        targetWidth: Int = 1280,
        targetHeight: Int = 720
    ) {
        self.userDefaults = userDefaults ?? AppGroupHandoff.appGroupDefaults()
        self.memoryGuard = ExtensionMemoryGuard(
            maxLimitBytes: memoryLimitBytes,
            memoryProvider: memoryProvider
        )
        self.orientationAdapter = OrientationAdapter(
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
        self.activeDimensions = FittedDimensions(
            renderWidth: targetWidth,
            renderHeight: targetHeight,
            offsetX: 0,
            offsetY: 0,
            isPillarboxed: false
        )
    }

    /// Indicates whether the pipeline is currently broadcasting.
    public var isBroadcasting: Bool {
        lock.lock(); defer { lock.unlock() }
        return broadcasting
    }

    /// The current display orientation adapted by the video pipeline.
    public var currentOrientation: DisplayOrientation {
        lock.lock(); defer { lock.unlock() }
        return activeOrientation
    }

    /// The current fitted canvas dimensions adapted by the video pipeline.
    public var currentDimensions: FittedDimensions {
        lock.lock(); defer { lock.unlock() }
        return activeDimensions
    }

    /// The active MirrorSession instance.
    public var session: MirrorSession? {
        lock.lock(); defer { lock.unlock() }
        return internalSession
    }

    /// The active LiveStreamingEngine instance.
    public var streamingEngine: (any LiveStreamingEngine)? {
        lock.lock(); defer { lock.unlock() }
        return internalEngine
    }

    /// Starts the live broadcast pipeline using handoff from App Group UserDefaults.
    @discardableResult
    public func start(
        discoveryFallback: @escaping MirrorSession.DiscoveryFallback = { [] },
        castTransportFactory: MirrorSession.CastTransportFactory? = nil,
        hostResolver: @escaping MirrorSession.HostResolver = { try NetworkInterfaceHelper.shared.resolveStreamIP().host }
    ) async throws -> String {
        lock.lock()
        if broadcasting, let session = internalSession {
            let streamURL = session.status().streamURL ?? ""
            lock.unlock()
            return streamURL
        }
        lock.unlock()

        // 1. Read handoff from App Group storage
        let handoff: MirrorHandoff?
        if let defaults = userDefaults {
            handoff = AppGroupHandoff.readHandoff(from: defaults)
        } else {
            handoff = nil
        }

        let quality = handoff?.quality ?? .high
        let haishinQuality: HaishinKitQuality = (quality == .high) ? .high : .lowBandwidth
        let settings = HaishinKitSettings.forQuality(haishinQuality)

        // 2. Instantiate LiveStreamingEngine (HaishinKit on Darwin, Mock on non-Darwin)
        let engine: any LiveStreamingEngine
        #if canImport(Darwin) && canImport(HaishinKit)
        engine = HaishinKitStreamEngine(settings: settings, port: 8080)
        #else
        engine = MockStreamEngine(
            port: 8080,
            windowSize: settings.windowSize,
            segmentDuration: settings.targetDuration,
            autoGenerate: true
        )
        #endif

        // 3. Create MirrorSession wired directly to LiveStreamingEngine
        let session = MirrorSession(
            port: 8080,
            streamingEngine: engine,
            discoveryFallback: discoveryFallback,
            castTransportFactory: castTransportFactory,
            hostResolver: hostResolver
        )

        lock.lock()
        internalEngine = engine
        internalSession = session
        broadcasting = true
        lock.unlock()

        do {
            let url = try await session.start(handoff: handoff)
            return url
        } catch {
            lock.lock()
            internalEngine = nil
            internalSession = nil
            broadcasting = false
            lock.unlock()
            await engine.stop()
            throw error
        }
    }

    /// Cleanly terminates the live broadcast pipeline, stopping stream engine and Cast session.
    public func finish() async {
        lock.lock()
        guard broadcasting else {
            lock.unlock()
            return
        }
        let session = internalSession
        let engine = internalEngine
        internalSession = nil
        internalEngine = nil
        broadcasting = false
        lock.unlock()

        if let session {
            await session.stop()
        }
        if let engine {
            await engine.stop()
        }
    }

    #if canImport(CoreMedia)
    /// Ingests a CMSampleBuffer frame from ReplayKit, enforcing the memory guard ceiling
    /// and adapting orientation.
    public func processSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard isBroadcasting else { return false }

        // Strictly enforce 45 MB ceiling: drop frame if memory usage is too high
        if memoryGuard.shouldDropFrame() {
            return false
        }

        // Adapt orientation and video frame canvas dimensions
        let orientation = orientationAdapter.orientation(for: sampleBuffer)
        let dims = orientationAdapter.calculateFittedDimensions(for: sampleBuffer)
        lock.lock()
        self.activeOrientation = orientation
        self.activeDimensions = dims
        lock.unlock()

        // Pass frame to streaming engine
        #if canImport(Darwin) && canImport(HaishinKit)
        if let haishin = internalEngine as? HaishinKitStreamEngine {
            haishin.append(sampleBuffer)
            return true
        }
        #endif

        return true
    }
    #endif

    #if canImport(ReplayKit) && canImport(CoreMedia)
    /// Ingests a CMSampleBuffer from RPBroadcastSampleHandler with type discriminator.
    public func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) -> Bool {
        guard isBroadcasting else { return false }

        if memoryGuard.shouldDropFrame() {
            return false
        }

        switch sampleBufferType {
        case .video:
            return processSampleBuffer(sampleBuffer)
        case .audioApp, .audioMic:
            // Audio mirroring is out of scope for v1 (PMT carries video only per spec)
            return false
        @unknown default:
            return false
        }
    }
    #endif

    /// Generic frame processing hook for platform-neutral testing and validation.
    @discardableResult
    public func processVideoFrame(width: Int, height: Int) -> Bool {
        guard isBroadcasting else { return false }

        if memoryGuard.shouldDropFrame() {
            return false
        }

        let orientation = orientationAdapter.orientation(width: width, height: height)
        let dims = orientationAdapter.calculateFittedDimensions(inputWidth: width, inputHeight: height)

        lock.lock()
        self.activeOrientation = orientation
        self.activeDimensions = dims
        lock.unlock()

        return true
    }
}
