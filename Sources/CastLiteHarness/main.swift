import Foundation
import CastCore

// Usage: CastLiteHarness <stream.h264> <fps> <port> <lingerSeconds>
// Serves live stream via MirrorSession (browser-only), then keeps serving.
let args = CommandLine.arguments
guard args.count >= 4, let port = UInt16(args[3]), let linger = Double(args.count > 4 ? args[4] : "10") else {
    FileHandle.standardError.write(Data("usage: CastLiteHarness <stream.h264> <fps> <port> <lingerSeconds>\n".utf8))
    exit(2)
}

let session = MirrorSession(port: port, hostResolver: { "127.0.0.1" })

Task {
    do {
        let url = try await session.start(handoff: nil)
        print("harness: serving \(url)")
        print("harness: lingering \(linger)s")
        try await Task.sleep(nanoseconds: UInt64(linger * 1_000_000_000))
        await session.stop()
        print("harness: done")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("harness: failed: \(error)\n".utf8))
        exit(1)
    }
}

RunLoop.main.run()
