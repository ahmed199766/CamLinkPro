import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Hardware-accelerated VideoToolbox H.264 Annex-B encoder supporting up to 4K @ 60fps.
final class H264Encoder {
    private var session: VTCompressionSession?
    private let queue = DispatchQueue(label: "com.camlinkpro.h264encoder", qos: .userInteractive)
    private var onEncodedFrame: ((Data) -> Void)?
    private var width: Int32 = 0
    private var height: Int32 = 0
    private var fps: Int32 = 30
    private var bitrateMbps: Int = 12
    private var forceNextKeyFrame: Bool = true

    private static let startCode = Data([0x00, 0x00, 0x00, 0x01])

    func configure(width: Int32, height: Int32, fps: Int32, bitrateMbps: Int = 12, onFrame: @escaping (Data) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.fps = max(15, fps)
            self.bitrateMbps = max(4, bitrateMbps)
            self.onEncodedFrame = onFrame
            self.createSessionLocked(width: width, height: height)
        }
    }

    func forceKeyFrame() {
        queue.async { [weak self] in
            self?.forceNextKeyFrame = true
        }
    }

    private func createSessionLocked(width: Int32, height: Int32) {
        teardownLocked()
        guard width > 0 && height > 0 else { return }
        self.width = width
        self.height = height
        self.forceNextKeyFrame = true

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
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 1.0))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))

        let limitBytesPerSec = (bitrate / 8) * 2
        let dataRateLimits: [NSNumber] = [NSNumber(value: limitBytesPerSec), NSNumber(value: 1)]
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits as CFArray)

        VTCompressionSessionPrepareToEncodeFrames(s)
        self.session = s
    }

    func encode(sampleBuffer: CMSampleBuffer) {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let actualW = Int32(CVPixelBufferGetWidth(imageBuffer))
        let actualH = Int32(CVPixelBufferGetHeight(imageBuffer))
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)

        queue.async { [weak self] in
            guard let self = self else { return }

            // Auto-match actual pixel buffer dimensions (prevents mismatch when switching lenses/orientations)
            if self.session == nil || self.width != actualW || self.height != actualH {
                self.createSessionLocked(width: actualW, height: actualH)
            }
            guard let s = self.session else { return }

            var frameProps: CFDictionary? = nil
            if self.forceNextKeyFrame {
                self.forceNextKeyFrame = false
                frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
            }

            VTCompressionSessionEncodeFrame(
                s,
                imageBuffer: imageBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: frameProps,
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
        // Safe CFArray/CFDictionary keyframe check — NEVER drops frames when attachments is nil!
        var isKeyFrame = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
            let key = Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque()
            if let val = CFDictionaryGetValue(dict, key) {
                let notSync = unsafeBitCast(val, to: CFBoolean.self)
                isKeyFrame = !CFBooleanGetValue(notSync)
            }
        }

        var annexB = Data()

        // Prepend SPS + PPS before every IDR keyframe so Windows FFmpeg decodes immediately
        if isKeyFrame, let fmt = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var spsPtr: UnsafePointer<UInt8>?
            var spsSize = 0
            var ppsPtr: UnsafePointer<UInt8>?
            var ppsSize = 0

            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr, parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
               let sps = spsPtr, spsSize > 0 {
                annexB.append(Self.startCode)
                annexB.append(sps, count: spsSize)
            }
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr, parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
               let pps = ppsPtr, ppsSize > 0 {
                annexB.append(Self.startCode)
                annexB.append(pps, count: ppsSize)
            }
        }

        // Convert AVCC length-prefixed NAL units to Annex-B start-code NAL units
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
              let ptr = dataPtr, totalLength > 4 else { return }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLength: UInt32 = 0
            memcpy(&nalLength, ptr.advanced(by: offset), 4)
            nalLength = nalLength.bigEndian
            offset += 4

            guard nalLength > 0, offset + Int(nalLength) <= totalLength else { break }
            annexB.append(Self.startCode)
            annexB.append(UnsafeRawPointer(ptr.advanced(by: offset)).assumingMemoryBound(to: UInt8.self), count: Int(nalLength))
            offset += Int(nalLength)
        }

        if !annexB.isEmpty {
            onEncodedFrame?(annexB)
        }
    }
}
