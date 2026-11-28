# Spec: HaishinKit Live Pipeline Integration for Screen Mirroring

Status: ready-for-agent
Scope: Replacing custom MPEG-TS packetizer and HLS streaming pipeline with HaishinKit.swift in the iOS ReplayKit Broadcast Extension, integrating with CastCore Cast V2 signaling to stream iPhone screen to Android TV / Chromecast and local web browsers.

---

## Problem Statement

Cast-Lite suffers from two interconnected failure modes preventing successful screen mirroring to Android TV and Chromecast devices:
1. **Live Pipeline Incompatibility:** The in-house MPEG-TS muxer and HLS server produce invalid H.264 slice headers and timestamps (`ffmpeg: decode_slice_header error`, `Could not find codec parameters`). Chromecast Default Media Receiver (`CC1AD845`) rejects the stream with `LOAD_FAILED` or hangs indefinitely on buffering.
2. **TV Connection & Discovery Breakage:** The app frequently fails to establish or maintain connection to the TV:
   - In `NWConnectionCastTransport`, receiving a transient `.waiting` state during initial ARP/route resolution immediately aborts the connection with an error instead of allowing the connection to complete within the 8-second timeout.
   - Missing or unprompted iOS Local Network privacy entitlements (`NSLocalNetworkUsageDescription` and `NSBonjourServices` for `_googlecast._tcp`) cause iOS 14+ to silently block TLS connections to port 8009.
   - Legacy `NetService.resolve(withTimeout:)` mDNS resolution frequently returns empty address lists on iOS 14+, preventing the TV from even being contacted.
   - Non-Chromecast smart TVs (e.g. Samsung Tizen or LG webOS without Chromecast built-in) refuse port 8009 connections without an actionable error message for the user.

## Solution

Replace the custom video encoding, MPEG-TS muxing, and HLS segmenting modules with **HaishinKit.swift** (`HTTPStream` + `HLSService`), and harden the Cast connection and discovery transport:
1. In the ReplayKit Broadcast Upload Extension, incoming `CMSampleBuffer` video frames from iOS are passed directly to HaishinKit's `HTTPStream`.
2. HaishinKit handles real-time hardware H.264 compression via VideoToolbox, standard MPEG-2 TS muxing (proper PAT/PMT sync bytes `0x47`, PCR, 90 kHz PTS, and Annex-B NAL formatting), and live sliding-window HLS segmentation.
3. HaishinKit's embedded `HLSService` serves the live playlist (`playlist.m3u8`) and `.ts` segments over HTTP on the local Wi-Fi address with appropriate CORS and MIME headers.
4. Encoder settings are strictly tuned (1280x720, 30 fps, 2.5 Mbps, 1.0 s keyframe interval / segment duration) to keep dirty resident memory strictly under Apple's 50 MB ReplayKit extension ceiling.
5. In-repo `CastV2Client` and `CastSessionCoordinator` launch the Chromecast Default Media Receiver and issue a `LOAD` command targeting HaishinKit's local `playlist.m3u8` URL.
6. A clean protocol seam (`LiveStreamingEngine`) decouples platform-specific streaming: `HaishinKitStreamEngine` runs on iOS/macOS, while a platform-neutral `MockStreamEngine` runs on Linux inside Podman containers to keep tests and development harnesses functional without macOS dependencies.
7. `NWConnectionCastTransport` connection logic is fixed: transient `.waiting` states are tolerated during network route lookup while the 8-second connect timeout guards real hangs.
8. Local Network permissions and modern discovery (`_googlecast._tcp`) are verified and prompted upfront with typed user-facing errors when port 8009 is unreachable.

---

## User Stories

### Target Selection & Preparation
1. As an iPhone user, I want my Android TV to appear in the device list via mDNS discovery, so that I can select it as a cast destination.
2. As an iPhone user, I want each TV to appear only once in the device list, so that duplicate discovery records do not confuse me.
3. As an iPhone user, I want the device list to show the TV's friendly name (e.g., "Living Room TV"), so that I know which screen I am selecting.
4. As an iPhone user, I want TVs that disconnect from Wi-Fi to be removed from the device list, so that I do not try to cast to an unavailable TV.
5. As an iPhone user, I want selecting a TV to prime the connection without immediately broadcasting, so that I retain full control over when my screen is shared.
6. As an iPhone user, I want to be able to start mirroring with no TV selected, so that I can stream my screen exclusively to a local web browser.

### Broadcast Lifecycle & Playback
7. As an iPhone user, I want to trigger screen mirroring using the standard iOS system broadcast picker, so that the workflow matches familiar iOS recording behavior.
8. As an iPhone user, I want my live screen to appear on the Android TV within 3 seconds of starting the broadcast, so that the connection feels responsive.
9. As an iPhone user, I want mirroring to continue seamlessly when I switch away from the Cast-Lite app, so that I can present any app or content on my phone.
10. As an iPhone user, I want text and UI details on the TV to be crisp and legible, so that I can show documents, slides, and websites clearly.
11. As an iPhone user, I want the video stream to adapt or maintain steady 30 fps without stuttering, so that animations and scrolling appear smooth on the big screen.
12. As an iPhone user, I want the broadcast extension never to crash due to memory pressure, so that my mirroring session is never abruptly terminated by iOS.
13. As an iPhone user, I want portrait iPhone orientation to display centered with clean pillarbox bars on the TV, so that the aspect ratio is never distorted or stretched.
14. As an iPhone user, I want rotating the phone to landscape to fill the TV display cleanly, so that widescreen photos and videos use the full display area.
15. As an iPhone user, I want the TV to stop playing and return to idle as soon as I stop the broadcast, so that the TV does not remain stuck on a frozen final frame.
16. As an iPhone user, I want mirroring to terminate gracefully if someone presses Back or Home on the TV remote, so that my phone app accurately updates its status to disconnected.

### Local Web Browser Viewer
17. As an iPhone user with a PC or Mac, I want to open a local HTTP URL in Chrome, Safari, or Edge and see my live mirrored screen, so that I can present to any computer on the local network without a TV.
18. As an iPhone user, I want the app to display the exact browser viewer URL while streaming, so that I know what URL to type on my computer.
19. As a browser viewer, I want the web player page to bundle its playback engine (`hls.js`), so that the viewer works on local Wi-Fi networks without an active internet connection.
20. As a browser viewer, I want the web page to display a clear "Waiting for stream..." placeholder before the first video frame arrives, so that I know the connection is active.
21. As an iPhone user, I want both the Android TV and a web browser to be able to display the stream simultaneously, so that a room audience and a remote recording device can view the stream at once.

### Reliability & Error Handling
22. As an iPhone user, I want an immediate explanation if Local Network permission is not granted, with a direct link to iOS Settings, so that I can grant access.
23. As an iPhone user, I want the connection to the TV to not fail immediately when the network takes a few hundred milliseconds to resolve local routes, so that connecting is reliable on home Wi-Fi networks.
24. As an iPhone user, I want the app to inform me if my TV does not support Google Cast (port 8009 closed), so that I know why connecting failed rather than being left on an indefinite spinner.
25. As an iPhone user, I want the app to fail with a clear "No Wi-Fi IP address" error if the phone is not connected to a local network, so that I don't attempt to cast an invalid localhost address.
26. As an iPhone user, I want connection attempts to time out after 8 seconds if the TV is unreachable, so that the app never hangs indefinitely on "Connecting...".
27. As an iPhone user, I want the app to show a specific error message if the TV rejects the stream format, so that I know exactly why streaming failed.
28. As an iPhone user, I want the status indicator to accurately reflect the real state of the receiver (idle, connecting, launching, buffering, playing, failed), so that I can trust the app's feedback.
29. As an iPhone user, I want the mirror session to recover automatically from transient Wi-Fi drops, so that momentary packet loss does not destroy my session.

### Developer & Sideloading Experience
30. As a developer without a Mac, I want all core tests to run inside Podman on Linux, so that I can verify Cast V2 protocols and state machine behavior without macOS tooling.
31. As a developer, I want the stream output to be verifiable with ffmpeg, so that container or codec regressions are caught automatically in tests.
32. As a developer, I want debug statistics (segment count, port, current phase, stream URL) exposed over a `/debug` HTTP route, so that I can inspect extension health on sideloaded test devices.

---

## Implementation Decisions

### 1. HaishinKit Integration Boundary
- Add `HaishinKit.swift` as a Swift Package Manager dependency in the iOS application and Broadcast Upload Extension targets.
- Create a unified `LiveStreamingEngine` protocol interface in `CastCore` with two concrete implementations:
  - `HaishinKitStreamEngine` (available when compiling for Darwin/iOS): wraps HaishinKit's `HTTPStream` and `HLSService`. Ingests `CMSampleBuffer` frames directly from ReplayKit's `RPBroadcastSampleHandler`, configures `VideoToolbox` H.264 encoding, manages MPEG-TS segmenting, and hosts the HTTP endpoint serving `playlist.m3u8` and TS segments.
  - `MockStreamEngine` (available on all platforms, including Linux in Podman): implements the same `LiveStreamingEngine` protocol, serving synthetic test pattern playlists and segments to satisfy automated unit and integration tests without Apple frameworks.

### 2. Video Encoding & Memory Budget (50 MB Ceiling)
- Target video settings:
  - Resolution: 1280x720 (downscaled if input buffer exceeds this dimension to minimize memory and bandwidth).
  - Framerate: 30 fps.
  - Video Codec: H.264 Main Profile, Level 3.1.
  - Keyframe interval (GOP): 1.0 second (30 frames).
  - Bitrate: 2,500 kbps (High quality) and 1,500 kbps (Low-bandwidth mode).
  - B-frames: Disabled (`kVTCompressionPropertyKey_AllowFrameReordering = false`).
- Segmenter configuration:
  - Segment target duration: 1.0 second (aligned with 1-second keyframe boundaries).
  - Playlist window size: 4 segments (rolling window). Older segments are purged immediately from memory to prevent memory accumulation.
  - Estimated memory footprint: < 18 MB dirty resident memory, safely beneath the 50 MB hard termination ceiling.

### 3. HTTP Server & Receiver Compatibility
- HaishinKit's `HLSService` or underlying HTTP responder must provide:
  - `Access-Control-Allow-Origin: *` CORS header on all responses (mandatory for Chromecast web receiver Shaka Player).
  - `Content-Type: application/vnd.apple.mpegurl` or `application/x-mpegURL` for `.m3u8` playlists.
  - `Content-Type: video/mp2t` for `.ts` segments.
  - `Cache-Control: no-cache, no-store, must-revalidate` on playlists.
- Stream URL published to the TV:
  - Formatted as `http://<phone-wifi-ipv4>:<bound-port>/<stream-name>/playlist.m3u8`.
  - Resolved dynamically using `NetworkInterfaceHelper` checking `en0`. Fails immediately if only loopback (`127.0.0.1`) is available.

### 4. Cast V2 Signaling Coordination
- Keep in-repo `CastV2Client` and `CastSessionCoordinator` as the Cast signaling channel:
  - Connects over TLS to Port 8009 on the target Android TV.
  - Launches Default Media Receiver (`CC1AD845`).
  - Sends `LOAD` payload with `streamType: "LIVE"`, `contentType: "application/x-mpegURL"`, and `hlsVideoSegmentFormat: "mpeg2_ts"`.
  - Dispatches `LOAD` only after the first complete `.ts` segment has been indexed in `playlist.m3u8`, preventing receiver cold-start race conditions.

### 5. Process Topology & App Group Handoff
- The entire live pipeline (sample ingestion, HaishinKit encoding, HLS HTTP server, and Cast V2 session) runs inside the `BroadcastUploadExtension` process, which iOS keeps alive during an active screen recording.
- The Main App performs Bonjour discovery, device selection, permission guidance, and writes selected target information to shared `UserDefaults` (App Group).
- Sideloading support: Reads App Group identifier from `ALTAppGroups` in `Info.plist` (AltStore/SideStore compatibility), falling back to standard suite identifier.

### 6. Code Deletion & Maximum Library Reuse
- **Direct Replacement, Zero Duplication:** Completely replace custom `MPEGTSPacketizer`, custom `HLSSegmenter`, custom Annex-B splitter, and custom extension VideoToolbox session with HaishinKit's built-in `HTTPStream` and `HLSService`.
- **Delete Hand-Rolled Muxer:** Remove obsolete hand-crafted TS packetizer and segmenter logic from the live path rather than maintaining parallel legacy code.
- **Reuse Built-In HTTP Streaming:** Rely directly on HaishinKit's native HTTP server (`HLSService`) to host `/playlist.m3u8` and TS segments, eliminating intermediate loopback IPC and redundant HTTP server wrappers.

### 7. Network Transport, Discovery & Connection Resilience
- **Fix NWConnection `.waiting` Abort Bug:** In `NWConnectionCastTransport`, remove the immediate failure on `.waiting`. Allow `NWConnection` to transition from `.waiting` to `.ready` during initial route/ARP resolution on home Wi-Fi networks. The existing 8-second connection timeout acts as the sole watchdog for unresponsive targets.
- **Local Network Privacy Entitlements:** Explicitly configure `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_googlecast._tcp`) in `Info.plist` for both the main app and broadcast extension targets. Trigger the local network permission dialog on initial app launch.
- **Modernized Discovery:** Update mDNS discovery to use `NWBrowser` from `Network.framework` with peer-to-peer options instead of deprecated `NetService.resolve()`, ensuring reliable IP resolution on iOS 14+.
- **Typed Error Handling for Non-Cast Devices:** If port 8009 connection is rejected (e.g. non-Chromecast TVs), surface a clear, typed user-facing error (`deviceDoesNotSupportCast`) explaining that the selected device does not have Chromecast built-in enabled.

---

## Testing Decisions

### What Makes a Good Test
Tests must verify externally observable protocol behavior rather than private implementation details. Streaming tests must verify:
- Valid HTTP status codes (200 OK, 404 Not Found).
- Valid HLS manifest structure (`#EXTM3U`, `#EXT-X-VERSION`, `#EXT-X-TARGETDURATION`, `#EXT-X-MEDIA-SEQUENCE`).
- Valid MPEG-TS segment byte structures (sync byte `0x47`, PAT PID 0, PMT).
- Correct Cast V2 protocol state transitions (connecting $\to$ launching $\to$ loading $\to$ playing).
- Strict verification that failures (network unreachable, TV load rejected) surface typed, actionable error models.

### Modules Under Test
1. **`MirrorSession` Integration Tests (Primary Seam)**:
   - Verifies end-to-end orchestration: starting session with mock engine generates accessible stream URL, coordinates Cast V2 mock transport, and reports active playing status.
2. **`CastSessionCoordinator` Tests**:
   - Asserts Cast V2 message framing, receiver launch, `LOAD` payload generation, `MEDIA_STATUS` event handling, and remote disconnect handling.
3. **`LiveStreamingEngine` Compliance Tests**:
   - Asserts playlist generation, rolling segment window pruning, and HTTP route handling.
4. **Linux Podman Harness**:
   - Runs `swift test` in Podman container to verify that platform-neutral CastCore modules compile and pass on Linux without Darwin dependencies.
   - Runs `scripts/verify-stream.ps1` to validate that generated HLS streams decode cleanly through ffmpeg without slice header or container errors.

---

## Out of Scope
- Direct Camera Roll media casting (deferred to post-v1; code retained but inactive).
- In-app web video sniffing and casting.
- In-app subscription paywalls and StoreKit 2 transaction verification (unlocked for v1).
- Direct audio capture/muxing in v1 (video mirroring prioritized first; audio added in v1.1).
- Wi-Fi Direct / Miracast protocol support (technically blocked by iOS sandbox).
- Android-to-iOS screen reception (focus is purely iPhone to Android TV / Chromecast).

---

## Further Notes
- HaishinKit is actively maintained under BSD-3-Clause license, with first-class Swift Package Manager support and widespread production usage in iOS screen recording apps.
- Memory monitoring during initial device runs should track dirty memory spikes to verify that 720p 30fps stays below 25 MB under real device load.
