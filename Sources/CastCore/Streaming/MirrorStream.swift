import Foundation

public enum MirrorStreamPhase: String, Sendable {
    case idle
    case waitingForStream = "waiting-for-stream"
    case streaming
    case stopped
}

public struct MirrorStreamStatus: Sendable, Equatable {
    public let phase: MirrorStreamPhase
    /// Bound HTTP port; 0 while not running.
    public let port: UInt16
    /// Segments completed since start (not just those still in the playlist window).
    public let segmentCount: Int

    public init(phase: MirrorStreamPhase, port: UInt16, segmentCount: Int) {
        self.phase = phase
        self.port = port
        self.segmentCount = segmentCount
    }
}

/// Streaming coordinator backed by `LiveStreamingEngine`.
/// Serves `/view`, `/hls.js`, `/playlist.m3u8`, `/stream.m3u8`, `segmentN.ts` and `/debug`.
public final class MirrorStream: @unchecked Sendable {
    private let engine: any LiveStreamingEngine

    public init(engine: any LiveStreamingEngine) {
        self.engine = engine
    }

    public init(port: UInt16 = 8080, windowSize: Int = 4) {
        self.engine = MockStreamEngine(port: port, windowSize: windowSize, autoGenerate: false)
    }

    public var isStreaming: Bool {
        engine.isStreaming
    }

    public var boundPort: UInt16 {
        engine.boundPort
    }

    public var streamURL: String? {
        engine.streamURL
    }

    public var viewerURL: String? {
        engine.viewerURL
    }

    public var underlyingEngine: any LiveStreamingEngine {
        engine
    }

    public func setDebugProvider(_ provider: (@Sendable () -> Data)?) {
        engine.setDebugProvider(provider)
    }

    public func registerRoute(path: String, handler: @escaping HTTPServer.RouteHandler) async {
        await engine.registerRoute(path: path, handler: handler)
    }

    public func start() async throws -> UInt16 {
        try await engine.start()
    }

    public func stop() async {
        await engine.stop()
    }

    public func status() -> MirrorStreamStatus {
        let s = engine.status
        let phase: MirrorStreamPhase
        switch s.phase {
        case .idle: phase = .idle
        case .waitingForStream: phase = .waitingForStream
        case .streaming: phase = .streaming
        case .stopped: phase = .stopped
        case .failed: phase = .stopped
        }
        return MirrorStreamStatus(phase: phase, port: s.port, segmentCount: s.segmentCount)
    }
}

public enum MirrorViewerPage: Sendable {
    public static let hlsJS: Data = {
        let source = BundledHLSJS.source
        return Data(bytes: source.utf8Start, count: source.utf8CodeUnitCount)
    }()

    public static let html: String = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Cast-Lite Mirror</title>
    <style>
    html, body { margin: 0; height: 100%; background: #000; color: #ccc; font-family: -apple-system, system-ui, sans-serif; }
    video { width: 100%; height: 100%; background: #000; display: none; }
    #status { position: fixed; inset: 0; display: flex; align-items: center; justify-content: center; font-size: 1.2rem; }
    </style>
    </head>
    <body>
    <div id="status">Waiting for stream...</div>
    <video id="v" controls autoplay muted playsinline></video>
    <script src="/hls.js"></script>
    <script>
    (function () {
      var src = "/stream.m3u8";
      var video = document.getElementById("v");
      var status = document.getElementById("status");
      function show() { status.style.display = "none"; video.style.display = "block"; }
      function waitThenStart() {
        fetch("/stream.m3u8", { cache: "no-store" }).then(function (r) {
          if (r.ok) { src = "/stream.m3u8"; start(); }
          else {
            fetch("/playlist.m3u8", { cache: "no-store" }).then(function (r2) {
              if (r2.ok) { src = "/playlist.m3u8"; start(); }
              else { setTimeout(waitThenStart, 1000); }
            }).catch(function () { setTimeout(waitThenStart, 1000); });
          }
        }).catch(function () { setTimeout(waitThenStart, 1000); });
      }
      function start() {
        if (window.Hls && Hls.isSupported()) {
          var hls = new Hls({
            liveSyncDurationCount: 3,
            enableWorker: true,
            lowLatencyMode: true
          });
          hls.loadSource(src);
          hls.attachMedia(video);
          hls.on(Hls.Events.MANIFEST_PARSED, function () {
            show();
            video.play().catch(function(e) { console.warn(e); });
          });
          hls.on(Hls.Events.ERROR, function (event, data) {
            if (data.fatal) {
              switch (data.type) {
                case Hls.ErrorTypes.NETWORK_ERROR:
                  hls.startLoad();
                  break;
                case Hls.ErrorTypes.MEDIA_ERROR:
                  hls.recoverMediaError();
                  break;
                default:
                  hls.destroy();
                  setTimeout(waitThenStart, 1000);
                  break;
              }
            }
          });
        } else if (video.canPlayType("application/vnd.apple.mpegurl")) {
          video.src = src;
          video.addEventListener("loadedmetadata", function () {
            show();
            video.play().catch(function(e) { console.warn(e); });
          });
        } else {
          status.textContent = "This browser cannot play HLS.";
        }
      }
      waitThenStart();
    })();
    </script>
    </body>
    </html>
    """
}
