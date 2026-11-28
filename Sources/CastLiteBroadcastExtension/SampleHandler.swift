import Foundation
import CastCore

#if canImport(ReplayKit)
import ReplayKit
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(Network)
import Network
#endif

public class SampleHandler: RPBroadcastSampleHandler {
    private let pipeline: BroadcastExtensionPipeline
    private let castTransportFactory: MirrorSession.CastTransportFactory?

    public override init() {
        self.pipeline = BroadcastExtensionPipeline()
        #if canImport(Network)
        self.castTransportFactory = { _ in NWConnectionCastTransport() }
        #else
        self.castTransportFactory = nil
        #endif
        super.init()
    }

    public init(
        pipeline: BroadcastExtensionPipeline,
        castTransportFactory: MirrorSession.CastTransportFactory? = nil
    ) {
        self.pipeline = pipeline
        #if canImport(Network)
        self.castTransportFactory = castTransportFactory ?? { _ in NWConnectionCastTransport() }
        #else
        self.castTransportFactory = castTransportFactory
        #endif
        super.init()
    }

    public override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        Task {
            do {
                _ = try await pipeline.start(castTransportFactory: self.castTransportFactory)
            } catch {
                #if canImport(ReplayKit)
                self.finishBroadcastWithError(error)
                #endif
            }
        }
    }

    public override func broadcastPaused() {
        // Paused state
    }

    public override func broadcastResumed() {
        // Resumed state
    }

    public override func broadcastFinished() {
        Task {
            await pipeline.finish()
        }
    }

    public override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        _ = pipeline.processSampleBuffer(sampleBuffer, with: sampleBufferType)
    }
}
#else
/// Non-Darwin / Linux stub maintaining clean compilation and testability outside iOS.
public class SampleHandler {
    public let pipeline: BroadcastExtensionPipeline
    public let castTransportFactory: MirrorSession.CastTransportFactory?

    public init(
        pipeline: BroadcastExtensionPipeline = BroadcastExtensionPipeline(),
        castTransportFactory: MirrorSession.CastTransportFactory? = nil
    ) {
        self.pipeline = pipeline
        self.castTransportFactory = castTransportFactory
    }

    public var isBroadcasting: Bool {
        pipeline.isBroadcasting
    }

    @discardableResult
    public func start(
        discoveryFallback: @escaping MirrorSession.DiscoveryFallback = { [] },
        castTransportFactory: MirrorSession.CastTransportFactory? = nil,
        hostResolver: @escaping MirrorSession.HostResolver = { try NetworkInterfaceHelper.shared.resolveStreamIP().host }
    ) async throws -> String {
        let factory = castTransportFactory ?? self.castTransportFactory
        return try await pipeline.start(
            discoveryFallback: discoveryFallback,
            castTransportFactory: factory,
            hostResolver: hostResolver
        )
    }

    public func finish() async {
        await pipeline.finish()
    }

    @discardableResult
    public func processVideoFrame(width: Int = 1080, height: Int = 1920) -> Bool {
        pipeline.processVideoFrame(width: width, height: height)
    }
}
#endif
