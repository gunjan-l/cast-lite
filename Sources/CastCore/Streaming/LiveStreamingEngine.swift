import Foundation

/// Represents the high-level phase of the live streaming engine.
public enum LiveStreamPhase: String, Sendable, Codable, Equatable {
    case idle
    case waitingForStream = "waiting-for-stream"
    case streaming
    case stopped
    case failed
}

/// Snapshot of the live streaming engine status.
public struct LiveStreamStatus: Sendable, Codable, Equatable {
    public let phase: LiveStreamPhase
    public let port: UInt16
    public let segmentCount: Int
    public let streamURL: String?
    public let viewerURL: String?

    public init(
        phase: LiveStreamPhase,
        port: UInt16,
        segmentCount: Int,
        streamURL: String? = nil,
        viewerURL: String? = nil
    ) {
        self.phase = phase
        self.port = port
        self.segmentCount = segmentCount
        self.streamURL = streamURL
        self.viewerURL = viewerURL
    }
}

/// Unified protocol decoupling platform-specific live streaming implementations.
/// `MockStreamEngine` runs on Linux/Darwin; `HaishinKitStreamEngine` runs on Darwin/iOS.
public protocol LiveStreamingEngine: AnyObject, Sendable {
    /// Indicates whether the engine is actively running and serving HTTP requests.
    var isStreaming: Bool { get }

    /// The local port the HTTP server is bound to (0 when not running).
    var boundPort: UInt16 { get }

    /// The published stream URL (e.g. `http://<ip>:<port>/playlist.m3u8`), nil when not streaming.
    var streamURL: String? { get }

    /// The published browser viewer URL (e.g. `http://<ip>:<port>/view`), nil when not streaming.
    var viewerURL: String? { get }

    /// Snapshot of current stream engine status.
    var status: LiveStreamStatus { get }

    /// Starts the streaming server and returns the bound port.
    func start() async throws -> UInt16

    /// Stops the streaming server and cleans up resources.
    func stop() async

    /// Replaces the default `/debug` JSON stats body with custom data.
    func setDebugProvider(_ provider: (@Sendable () -> Data)?)

    /// Registers a custom HTTP route handler on the underlying server.
    func registerRoute(path: String, handler: @escaping HTTPServer.RouteHandler) async
}

public extension LiveStreamingEngine {
    /// Convenience alias for boundPort.
    var port: UInt16 { boundPort }

    /// Convenience snapshot method.
    func currentStatus() -> LiveStreamStatus { status }

    /// Default viewer URL derived from streamURL or port when running.
    var viewerURL: String? {
        guard isStreaming, boundPort > 0 else { return nil }
        if let sURL = streamURL, let url = URL(string: sURL), let host = url.host {
            let portStr = url.port.map { ":\($0)" } ?? ""
            return "\(url.scheme ?? "http")://\(host)\(portStr)/view"
        }
        return nil
    }
}
