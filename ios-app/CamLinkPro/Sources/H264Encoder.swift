import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Hardware-accelerated VideoToolbox H.264 Annex-B encoder supporting up to 4K @ 60fps.
final class H264Encoder {
    private var session: VTCompressionSession?
    private let queue = DispatchQueue(label: "com.camlinkpro.h264encoder", qos: .userInteractive)
    private var onEncodedFrame: ((Data) -> Void)?
    private var width: Int32 = 1920
    private var height: Int32 = 1080
    private var fps: Int32 = 30

    private static let startCode = Data([0x00, 0x00, 0x00, 0x01])

    func configure(width: Int32, height: Int32, fps: Int32, bitrateMbps: Int = 14, onFrame: @escaping (Data) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.teardownLocked()
            self.width = width
            self.height = height
            self.fps = fps
            self.onEncodedFrame = onFrame

            var compressionSession: VTCompressionSession?
            let status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: width,
                height: height,
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: nil,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &compressionSession
            )

            guard status == noErr, let s = compressionSession else {
                print("[H264Encoder] Failed to create VTCompressionSession: \(status)")
                return
            }

            let bitrate = bitrateMbps * 1_000_000
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps))
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))

            let limitBytesPerSec = (bitrate / 8) * 2
            let dataRateLimits: [NSNumber] = [NSNumber(value: limitBytesPerSec), NSNumber(value: 1)]
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits as CFArray)

            VTCompressionSessionPrepareToEncodeFrames(s)
            self.session = s
        }
    }

    func encode(sampleBuffer: CMSampleBuffer) {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)

        queue.async { [weak self] in
            guard let self = self, let s = self.session else { return }
            VTCompressionSessionEncodeFrame(
                s,
                imageBuffer: imageBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: nil,
                infoFlagsOut: nil
            ) { [weak self] status, _, encodedSample in
                guard status == noErr, let encodedSample = encodedSample else { return }
                self?.emitAnnexB(from: encodedSample)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.teardownLocked()
        }
    }

    private func teardownLocked() {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
            session = nil
        }
    }

    private func emitAnnexB(from sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return }

        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyFrame = !notSync

        var annexB = Data()

        // Prepend SPS + PPS before every IDR keyframe so Windows FFmpeg can join immediately
        if isKeyFrame, let fmt = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var spsPtr: UnsafePointer<UInt8>?
            var spsSize = 0
            var ppsPtr: UnsafePointer<UInt8>?
            var ppsSize = 0

            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr, parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
               let sps = spsPtr {
                annexB.append(Self.startCode)
                annexB.append(sps, count: spsSize)
            }
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr, parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
               let pps = ppsPtr {
                annexB.append(Self.startCode)
                annexB.append(pps, count: ppsSize)
            }
        }

        // Convert AVCC length-prefixed NAL units to Annex-B start-code NAL units
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
              let ptr = dataPtr else { return }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLength: UInt32 = 0
            memcpy(&nalLength, ptr.advanced(by: offset), 4)
            nalLength = nalLength.bigEndian
            offset += 4

            guard offset + Int(nalLength) <= totalLength else { break }
            annexB.append(Self.startCode)
            annexB.append(UnsafeRawPointer(ptr.advanced(by: offset)).assumingMemoryBound(to: UInt8.self), count: Int(nalLength))
            offset += Int(nalLength)
        }

        if !annexB.isEmpty {
            onEncodedFrame?(annexB)
        }
    }
}
