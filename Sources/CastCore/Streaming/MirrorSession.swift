import Foundation

public enum MirrorQuality: String, Sendable, Equatable, Codable {
    case high
    case lowBandwidth = "low-bandwidth"
}

/// What the app wrote before the broadcast: a TV or "none", plus the quality mode.
public struct MirrorHandoff: Sendable, Equatable, Codable {
    public enum Selection: Sendable, Equatable, Codable {
        case device(DiscoveredDevice)
        case noneSelected
    }

    public let selection: Selection
    public let quality: MirrorQuality

    public init(selection: Selection, quality: MirrorQuality) {
        self.selection = selection
        self.quality = quality
    }
}

/// Where the handoff said to send the stream, as observed in the status snapshot.
public enum HandoffSource: Sendable, Equatable, CustomStringConvertible {
    case selectedDevice(id: String)
    case noneSelected
    /// No handoff was readable; the target came from the discovery fallback.
    case noHandoff

    public var description: String {
        switch self {
        case .selectedDevice(let id): return "selected device \(id)"
        case .noneSelected: return "none selected"
        case .noHandoff: return "no handoff"
        }
    }
}

public enum MirrorTarget: Sendable, Equatable {
    case browserOnly
    case cast(DiscoveredDevice)
}

public enum MirrorSessionPhase: String, Sendable, Equatable {
    case idle
    case waitingForStream = "waiting-for-stream"
    case streaming
    case ended
    case failed
}

public struct MirrorSessionStatus: Sendable, Equatable {
    public let phase: MirrorSessionPhase
    /// `http://<wifi-ip>:<port>/view`; nil until started.
    public let streamURL: String?
    /// Browser viewer URL alias for streamURL.
    public var viewerURL: String? { streamURL }
    /// Bound HTTP port; 0 while not running.
    public let port: UInt16
    public let segmentCount: Int
    public let lastError: String?
    public let handoffSource: HandoffSource
    public let target: MirrorTarget
    public let quality: MirrorQuality
    /// Cast session phase; nil for browser-only sessions.
    public let castPhase: CastPhase?
}

/// Owns the lifecycle of one broadcast on top of `MirrorStream`. Platform-neutral; the single test seam.
/// For `.cast` targets the HTTP server and stream start first; the Cast session starts in the background once the
/// first HLS segment exists. Cast failures never stop the server and never fail `start`.
public final class MirrorSession: @unchecked Sendable {
    public typealias DiscoveryFallback = @Sendable () async -> [DiscoveredDevice]
    public typealias CastTransportFactory = @Sendable (DiscoveredDevice) -> CastTransport
    public typealias HostResolver = @Sendable () throws -> String

    private let stream: MirrorStream
    private let streamingEngine: (any LiveStreamingEngine)?
    private let discoveryFallback: DiscoveryFallback
    let castTransportFactory: CastTransportFactory?
    private let hostResolver: HostResolver

    private let lock = NSLock()
    private var ended = false
    private var failed = false
    private var started = false
    private var streamURL: String?
    private var lastError: String?
    private var handoffSource: HandoffSource = .noHandoff
    private var target: MirrorTarget = .browserOnly
    private var quality: MirrorQuality = .high
    private var castPhase: CastPhase?
    private var coordinator: CastSessionCoordinator?
    private var castTask: Task<Void, Never>?

    public init(
        port: UInt16 = 8080,
        streamingEngine: (any LiveStreamingEngine)? = nil,
        discoveryFallback: @escaping DiscoveryFallback = { [] },
        castTransportFactory: CastTransportFactory? = nil,
        hostResolver: @escaping HostResolver = { try NetworkInterfaceHelper.shared.resolveStreamIP().host }
    ) {
        self.streamingEngine = streamingEngine
        self.stream = MirrorStream(port: port)
        self.discoveryFallback = discoveryFallback
        self.castTransportFactory = castTransportFactory
        self.hostResolver = hostResolver
        if let engine = streamingEngine {
            engine.setDebugProvider { [weak self] in self?.debugJSON() ?? Data("{}".utf8) }
        } else {
            stream.setDebugProvider { [weak self] in self?.debugJSON() ?? Data("{}".utf8) }
        }
    }

    /// Resolves the target, starts the HTTP server and stream, and returns the browser viewer URL.
    /// Throws `StreamURLError.noWiFiIPv4Address` (and releases the server) when no Wi-Fi address exists.
    @discardableResult
    public func start(handoff: MirrorHandoff?) async throws -> String {
        lock.lock()
        if started, let url = streamURL { lock.unlock(); return url }
        started = true
        ended = false
        failed = false
        lastError = nil
        lock.unlock()

        let (resolvedTarget, source) = await resolveTarget(handoff)
        lock.lock()
        target = resolvedTarget
        handoffSource = source
        quality = handoff?.quality ?? .high
        lock.unlock()

        do {
            let port: UInt16
            if let engine = streamingEngine {
                port = try await engine.start()
            } else {
                port = try await stream.start()
            }
            let host: String
            do {
                host = try hostResolver()
            } catch {
                if let engine = streamingEngine {
                    await engine.stop()
                } else {
                    await stream.stop()
                }
                throw error
            }

            if case .cast = resolvedTarget {
                let lower = host.lowercased()
                if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]" {
                    if let engine = streamingEngine {
                        await engine.stop()
                    } else {
                        await stream.stop()
                    }
                    let failure = CastFailure.networkUnavailable("Cannot cast loopback host to TV (\(host))")
                    lock.lock()
                    failed = true
                    started = false
                    castPhase = .failed(failure)
                    lastError = failure.message
                    lock.unlock()
                    throw failure
                }
            }

            let url = NetworkInterfaceHelper.formatStreamURL(host: host, port: port, path: "view")
            lock.lock(); streamURL = url; lock.unlock()
            if case .cast(let device) = resolvedTarget, castTransportFactory != nil {
                let streamPath = (streamingEngine != nil) ? "playlist.m3u8" : "stream.m3u8"
                let castMediaURL = "http://\(host):\(port)/\(streamPath)"
                let task = Task<Void, Never> { [weak self] in
                    guard let self else { return }
                    await self.cast(to: device, streamURL: castMediaURL)
                }
                lock.lock(); castTask = task; lock.unlock()
            }
            return url
        } catch {
            lock.lock()
            failed = true
            started = false
            let failure = Self.castFailure(from: error)
            lastError = (error as? StreamURLError)?.errorDescription ?? failure.message
            if case .cast = target {
                castPhase = .failed(failure)
            }
            lock.unlock()
            throw error
        }
    }

    /// Feed one encoded frame. Safe to call from the encoder's callback thread.
    public func append(_ accessUnit: AccessUnit) {
        stream.append(accessUnit)
    }

    public func stop() async {
        lock.lock()
        let wasStarted = started
        started = false
        if wasStarted { ended = true }
        let coordinator = self.coordinator
        self.coordinator = nil
        let task = castTask
        lock.unlock()
        task?.cancel()
        if let coordinator {
            await coordinator.setOnPhaseChanged(nil)
            do {
                try await coordinator.stop()
                lock.lock()
                if wasStarted { castPhase = .ended("stopped") }
                lock.unlock()
            } catch {
                let failure = Self.castFailure(from: error)
                lock.lock()
                castPhase = .failed(failure)
                lastError = failure.message
                lock.unlock()
            }
        }
        if let engine = streamingEngine {
            await engine.stop()
        } else {
            await stream.stop()
        }
    }

    /// Waits for the background Cast task to finish (playing, failed, or cancelled by `stop`). For tests.
    func awaitCastSettled() async {
        lock.lock(); let task = castTask; lock.unlock()
        await task?.value
    }

    /// Never throws: a Cast failure is recorded in `castPhase` and `lastError` while HTTP keeps serving.
    /// Waits for the first segment so the TV finds `/stream.m3u8` when it fetches it after LOAD.
    private func cast(to device: DiscoveredDevice, streamURL: String) async {
        guard let factory = castTransportFactory else { return }
        if let components = URLComponents(string: streamURL), let host = components.host {
            let lower = host.lowercased()
            if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]" {
                let failure = CastFailure.networkUnavailable("Cannot cast loopback URL to TV (\(host))")
                lock.lock()
                if !ended {
                    castPhase = .failed(failure)
                    lastError = failure.message
                }
                lock.unlock()
                return
            }
        }
        while currentSegmentCount() == 0 {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let coordinator = CastSessionCoordinator(transportFactory: factory)
        lock.lock()
        if Task.isCancelled || ended {
            lock.unlock()
            return
        }
        self.coordinator = coordinator
        castPhase = .idle
        lock.unlock()
        await coordinator.setOnPhaseChanged { [weak self] phase in self?.castPhaseChanged(phase) }
        do {
            try await coordinator.castMedia(url: streamURL, to: device, title: "Screen Mirror")
        } catch {
            let failure = Self.castFailure(from: error)
            lock.lock()
            if !ended {
                castPhase = .failed(failure)
                lastError = failure.message
            }
            lock.unlock()
        }
    }

    private func currentSegmentCount() -> Int {
        streamingEngine?.status.segmentCount ?? stream.status().segmentCount
    }

    private static func castFailure(from error: Error) -> CastFailure {
        if let failure = error as? CastFailure { return failure }
        if let streamURLError = error as? StreamURLError {
            return .networkUnavailable(streamURLError.localizedDescription)
        }
        return .connectionFailed(error.localizedDescription)
    }

    private func castPhaseChanged(_ phase: CastPhase) {
        lock.lock()
        castPhase = phase
        if case .failed(let failure) = phase { lastError = failure.message }
        let shouldEndSession: Bool
        if case .ended = phase {
            shouldEndSession = started && !ended
            ended = true
            started = false
        } else {
            shouldEndSession = false
        }
        lock.unlock()

        if shouldEndSession {
            Task { [weak self] in
                if let engine = self?.streamingEngine {
                    await engine.stop()
                } else {
                    await self?.stream.stop()
                }
            }
        }
    }

    public func status() -> MirrorSessionStatus {
        let count = currentSegmentCount()
        let port = streamingEngine?.boundPort ?? stream.status().port
        lock.lock(); defer { lock.unlock() }
        let phase: MirrorSessionPhase
        if failed {
            phase = .failed
        } else if ended {
            phase = .ended
        } else if !started {
            phase = .idle
        } else {
            phase = count > 0 ? .streaming : .waitingForStream
        }
        return MirrorSessionStatus(
            phase: phase,
            streamURL: streamURL,
            port: port,
            segmentCount: count,
            lastError: lastError,
            handoffSource: handoffSource,
            target: target,
            quality: quality,
            castPhase: castPhase
        )
    }

    private func resolveTarget(_ handoff: MirrorHandoff?) async -> (MirrorTarget, HandoffSource) {
        guard let handoff else {
            let tvs = await discoveryFallback().filter { $0.type == .chromecast }
            if tvs.count == 1 { return (.cast(tvs[0]), .noHandoff) }
            return (.browserOnly, .noHandoff)
        }
        switch handoff.selection {
        case .device(let device): return (.cast(device), .selectedDevice(id: device.id))
        case .noneSelected: return (.browserOnly, .noneSelected)
        }
    }

    private static func name(_ phase: CastPhase) -> String {
        switch phase {
        case .idle: return "idle"
        case .connecting: return "connecting"
        case .launching: return "launching"
        case .loading: return "loading"
        case .buffering: return "buffering"
        case .playing: return "playing"
        case .ended: return "ended"
        case .failed: return "failed"
        }
    }

    private func debugJSON() -> Data {
        let s = status()
        let object: [String: Any] = [
            "phase": s.phase.rawValue,
            "segmentCount": s.segmentCount,
            "port": Int(s.port),
            "streamURL": s.streamURL ?? NSNull(),
            "lastError": s.lastError ?? NSNull(),
            "castPhase": s.castPhase.map(Self.name) ?? NSNull(),
            "handoffSource": s.handoffSource.description
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }
}