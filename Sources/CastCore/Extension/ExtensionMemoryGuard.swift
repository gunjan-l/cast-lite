import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// Monitors process memory usage and enforces the 45 MB dirty resident memory ceiling
/// in the ReplayKit Broadcast Extension to prevent termination under Apple's 50 MB limit.
public final class ExtensionMemoryGuard: @unchecked Sendable {
    /// 45 MB memory ceiling (in bytes).
    public static let ceilingBytes: Int = 45 * 1024 * 1024

    public let maxLimitBytes: Int
    private let memoryProvider: @Sendable () -> Int

    public init(
        maxLimitBytes: Int = ExtensionMemoryGuard.ceilingBytes,
        memoryProvider: (@Sendable () -> Int)? = nil
    ) {
        self.maxLimitBytes = maxLimitBytes
        self.memoryProvider = memoryProvider ?? {
            Self.currentResidentMemoryBytes()
        }
    }

    /// The current resident memory footprint in bytes.
    public var currentResidentMemoryBytes: Int {
        memoryProvider()
    }

    /// True if the current resident memory is strictly greater than the ceiling.
    public var isExceedingCeiling: Bool {
        currentResidentMemoryBytes > maxLimitBytes
    }

    /// Evaluates whether the current frame should be dropped due to memory pressure.
    public func shouldDropFrame() -> Bool {
        currentResidentMemoryBytes > maxLimitBytes
    }

    /// Reads resident_size from `mach_task_basic_info` on Darwin platforms.
    public static func currentResidentMemoryBytes() -> Int {
        #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        return kerr == KERN_SUCCESS ? Int(info.resident_size) : 0
        #else
        return 0
        #endif
    }
}
