import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(CoreVideo)
import CoreVideo
#endif
#if canImport(ReplayKit)
import ReplayKit
#endif

/// Display orientation states for ReplayKit screen capture.
public enum DisplayOrientation: Sendable, Equatable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    public var isPortrait: Bool {
        self == .portrait || self == .portraitUpsideDown
    }

    public var isLandscape: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }
}

/// Calculated rendering dimensions when scaling an input frame into the 1280x720 video canvas.
public struct FittedDimensions: Sendable, Equatable {
    public let renderWidth: Int
    public let renderHeight: Int
    public let offsetX: Int
    public let offsetY: Int
    public let isPillarboxed: Bool

    public init(
        renderWidth: Int,
        renderHeight: Int,
        offsetX: Int,
        offsetY: Int,
        isPillarboxed: Bool
    ) {
        self.renderWidth = renderWidth
        self.renderHeight = renderHeight
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.isPillarboxed = isPillarboxed
    }
}

/// Adapts video frame orientation between portrait pillarbox and widescreen landscape,
/// ensuring standard 1280x720 output on Android TVs and web browsers without mid-stream discontinuities.
public struct OrientationAdapter: Sendable {
    public let targetWidth: Int
    public let targetHeight: Int

    public init(targetWidth: Int = 1280, targetHeight: Int = 720) {
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
    }

    /// Determines orientation based on frame pixel dimensions.
    public func orientation(width: Int, height: Int) -> DisplayOrientation {
        if height > width {
            return .portrait
        } else {
            return .landscapeRight
        }
    }

    /// Determines display orientation from ReplayKit CGImagePropertyOrientation raw value.
    public func orientation(fromReplayKitOrientation rawValue: Int) -> DisplayOrientation {
        switch rawValue {
        case 1:
            return .portrait
        case 3:
            return .portraitUpsideDown
        case 6:
            return .landscapeLeft
        case 8:
            return .landscapeRight
        default:
            return .portrait
        }
    }

    /// Computes scaling and pillarbox/letterbox offsets to fit input frame into target canvas (1280x720).
    public func calculateFittedDimensions(inputWidth: Int, inputHeight: Int) -> FittedDimensions {
        guard inputWidth > 0, inputHeight > 0 else {
            return FittedDimensions(
                renderWidth: targetWidth,
                renderHeight: targetHeight,
                offsetX: 0,
                offsetY: 0,
                isPillarboxed: false
            )
        }

        let isPortrait = inputHeight > inputWidth

        if isPortrait {
            // Scale to match targetHeight, pillarbox on left/right
            let scale = Double(targetHeight) / Double(inputHeight)
            let scaledWidth = Int(Double(inputWidth) * scale)
            let offsetX = max(0, (targetWidth - scaledWidth) / 2)

            return FittedDimensions(
                renderWidth: scaledWidth,
                renderHeight: targetHeight,
                offsetX: offsetX,
                offsetY: 0,
                isPillarboxed: true
            )
        } else {
            // Landscape widescreen: scale to fit within targetWidth x targetHeight
            let scaleX = Double(targetWidth) / Double(inputWidth)
            let scaleY = Double(targetHeight) / Double(inputHeight)
            let scale = min(scaleX, scaleY)

            let scaledWidth = Int(Double(inputWidth) * scale)
            let scaledHeight = Int(Double(inputHeight) * scale)
            let offsetX = max(0, (targetWidth - scaledWidth) / 2)
            let offsetY = max(0, (targetHeight - scaledHeight) / 2)

            return FittedDimensions(
                renderWidth: scaledWidth,
                renderHeight: scaledHeight,
                offsetX: offsetX,
                offsetY: offsetY,
                isPillarboxed: offsetX > 0
            )
        }
    }

    #if canImport(CoreMedia)
    /// Determines display orientation for a CMSampleBuffer frame.
    public func orientation(for sampleBuffer: CMSampleBuffer) -> DisplayOrientation {
        #if canImport(ReplayKit)
        if let orientationAttachment = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber {
            return orientation(fromReplayKitOrientation: orientationAttachment.intValue)
        }
        #endif

        #if canImport(CoreVideo)
        if let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let width = CVPixelBufferGetWidth(imageBuffer)
            let height = CVPixelBufferGetHeight(imageBuffer)
            return orientation(width: width, height: height)
        }
        #endif

        return .portrait
    }

    /// Computes scaling and fitted dimensions for a CMSampleBuffer frame into target canvas.
    public func calculateFittedDimensions(for sampleBuffer: CMSampleBuffer) -> FittedDimensions {
        #if canImport(CoreVideo)
        if let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let width = CVPixelBufferGetWidth(imageBuffer)
            let height = CVPixelBufferGetHeight(imageBuffer)
            return calculateFittedDimensions(inputWidth: width, inputHeight: height)
        }
        #endif

        return calculateFittedDimensions(inputWidth: targetWidth, inputHeight: targetHeight)
    }
    #endif
}
