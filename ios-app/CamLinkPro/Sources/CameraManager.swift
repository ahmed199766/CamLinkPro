import Foundation
import AVFoundation
import Combine
import CoreImage
import ImageIO
import UIKit

struct CameraLensInfo: Identifiable, Hashable {
    let id: String       // AVCaptureDevice.uniqueID
    let key: String      // ultraWide | wide | telephoto | front | triple | dualWide
    let label: String
    let position: AVCaptureDevice.Position
    let deviceType: AVCaptureDevice.DeviceType
}

final class CameraManager: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published var availableLenses: [CameraLensInfo] = []
    @Published var activeLensId: String = ""
    @Published var width: Int = 1920
    @Published var height: Int = 1080
    @Published var fps: Int = 30
    @Published var zoomFactor: CGFloat = 1.0
    @Published var torchEnabled: Bool = false
    @Published private(set) var micMuted = true
    @Published private(set) var previewEnabled = false
    @Published var permissionMessage: String?
    @Published private(set) var orientation: AVCaptureVideoOrientation = .portrait

    var shouldEncodeVideo: (() -> Bool)?
    var shouldSendAudio: (() -> Bool)?
    var onVideoJPEG: ((Data) -> Void)?
    var onAudioPCM: ((Data) -> Void)?
    var onDeviceInfoChanged: (([String: Any]) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.camlinkpro.camera", qos: .userInteractive)
    private let videoOutputQueue = DispatchQueue(label: "com.camlinkpro.videoout", qos: .userInteractive)
    private let audioOutputQueue = DispatchQueue(label: "com.camlinkpro.audioout", qos: .userInteractive)

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var requestedOrientation: AVCaptureVideoOrientation = .portrait
    private var sessionGeneration = 0
    private var audioGeneration = 0
    private var configuredWidth = 1920
    private var configuredHeight = 1080
    private var configuredFps = 30
    private let audioConverter = PCMConverter()

    // Hardware Metal/GPU CIContext for instant, zero-fail JPEG encoding directly from CVPixelBuffer
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    override init() {
        super.init()
        discoverAllLenses()
    }

    func discoverAllLenses() {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInUltraWideCamera,
            .builtInWideAngleCamera,
            .builtInTelephotoCamera,
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInTrueDepthCamera,
        ]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        )

        var list: [CameraLensInfo] = []
        for dev in discovery.devices {
            let (key, label) = describe(device: dev)
            list.append(CameraLensInfo(
                id: dev.uniqueID,
                key: key,
                label: label,
                position: dev.position,
                deviceType: dev.deviceType
            ))
        }

        let order = ["ultraWide": 0, "wide": 1, "telephoto": 2, "triple": 3, "dualWide": 4, "frontTrueDepth": 5, "front": 6]
        list.sort { (order[$0.key] ?? 9) < (order[$1.key] ?? 9) }

        DispatchQueue.main.async {
            self.availableLenses = list
            if self.activeLensId.isEmpty {
                self.activeLensId = (list.first { $0.key == "wide" } ?? list.first)?.id ?? ""
            }
        }
    }

    private func describe(device: AVCaptureDevice) -> (String, String) {
        if device.position == .front {
            return device.deviceType == .builtInTrueDepthCamera ? ("frontTrueDepth", "أمامية TrueDepth") : ("front", "أمامية Front")
        }
        switch device.deviceType {
        case .builtInUltraWideCamera: return ("ultraWide", "واسعة 0.5x")
        case .builtInWideAngleCamera: return ("wide", "الرئيسية 1x")
        case .builtInTelephotoCamera: return ("telephoto", "زووم Telephoto")
        case .builtInTripleCamera: return ("triple", "ثلاثية تلقائي")
        case .builtInDualWideCamera: return ("dualWide", "مزدوجة تلقائي")
        default: return ("wide", device.localizedName)
        }
    }

    func forceKeyFrame() {
        // Direct GPU JPEG frames are all independent keyframes — nothing to wait for!
    }

    func startSession() {
        guard !previewEnabled else { return }
        sessionGeneration += 1
        let generation = sessionGeneration
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self, self.sessionGeneration == generation else { return }
                guard granted else {
                    self.permissionMessage = "فعّل إذن الكاميرا من إعدادات iPhone لفتح المعاينة أو مسح رمز الاقتران."
                    return
                }
                let lensId = self.activeLensId
                self.previewEnabled = true
                self.sessionQueue.async {
                    self.configureCameraLocked(lensId: lensId, targetW: self.configuredWidth, targetH: self.configuredHeight, targetFps: self.configuredFps)
                    if !self.session.isRunning {
                        self.session.startRunning()
                    }
                }
            }
        }
    }

    func stopSession(completion: (() -> Void)? = nil) {
        sessionGeneration += 1
        previewEnabled = false
        setMicMuted(true)
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            if let completion = completion {
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    func updateOrientation(_ orientation: AVCaptureVideoOrientation) {
        guard self.orientation != orientation else { return }
        self.orientation = orientation
        notifyDeviceInfo()
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.requestedOrientation = orientation
            self.configureVideoConnection()
        }
    }

    func selectLens(idOrKey: String) {
        guard previewEnabled,
              let lens = availableLenses.first(where: { $0.id == idOrKey || $0.key.lowercased() == idOrKey.lowercased() }) else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.configureCameraLocked(lensId: lens.id, targetW: self.configuredWidth, targetH: self.configuredHeight, targetFps: self.configuredFps)
        }
    }

    func setResolution(width: Int, height: Int) {
        guard previewEnabled, (640...3840).contains(width), (480...2160).contains(height) else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.configureCameraLocked(lensId: self.currentVideoInput?.device.uniqueID ?? "", targetW: width, targetH: height, targetFps: self.configuredFps)
        }
    }

    func setFps(_ newFps: Int) {
        guard previewEnabled, [24, 30, 60].contains(newFps) else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.configureCameraLocked(lensId: self.currentVideoInput?.device.uniqueID ?? "", targetW: self.configuredWidth, targetH: self.configuredHeight, targetFps: newFps)
        }
    }

    func setZoom(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let dev = self?.currentVideoInput?.device else { return }
            let clamped = max(dev.minAvailableVideoZoomFactor, min(factor, min(dev.activeFormat.videoMaxZoomFactor, 10.0)))
            do {
                try dev.lockForConfiguration()
                dev.videoZoomFactor = clamped
                dev.unlockForConfiguration()
                DispatchQueue.main.async { self?.zoomFactor = clamped }
            } catch {}
        }
    }

    func setTorch(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let dev = self?.currentVideoInput?.device, dev.hasTorch else { return }
            do {
                try dev.lockForConfiguration()
                dev.torchMode = enabled ? .on : .off
                dev.unlockForConfiguration()
                DispatchQueue.main.async { self?.torchEnabled = enabled }
            } catch {}
        }
    }

    func setExposureBias(_ bias: Float) {
        sessionQueue.async { [weak self] in
            guard let dev = self?.currentVideoInput?.device else { return }
            let clamped = max(dev.minExposureTargetBias, min(bias, dev.maxExposureTargetBias))
            do {
                try dev.lockForConfiguration()
                dev.setExposureTargetBias(clamped, completionHandler: nil)
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    func triggerAutoFocus() {
        sessionQueue.async { [weak self] in
            guard let dev = self?.currentVideoInput?.device else { return }
            do {
                try dev.lockForConfiguration()
                if dev.isFocusModeSupported(.continuousAutoFocus) {
                    dev.focusMode = .continuousAutoFocus
                }
                if dev.isExposureModeSupported(.continuousAutoExposure) {
                    dev.exposureMode = .continuousAutoExposure
                }
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    func setMicMuted(_ muted: Bool) {
        audioGeneration += 1
        let generation = audioGeneration
        if muted {
            micMuted = true
            sessionQueue.async { [weak self] in self?.removeMicrophone() }
            return
        }
        guard previewEnabled else { return }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self, self.audioGeneration == generation else { return }
                guard granted else {
                    self.permissionMessage = "فعّل إذن الميكروفون من إعدادات iPhone إذا تريد إرسال الصوت للابتوب."
                    return
                }
                self.sessionQueue.async {
                    let enabled = self.addMicrophone()
                    DispatchQueue.main.async {
                        guard self.audioGeneration == generation else { return }
                        self.micMuted = !enabled
                        if !enabled { self.permissionMessage = "تعذّر تشغيل الميكروفون." }
                    }
                }
            }
        }
    }

    private func addMicrophone() -> Bool {
        guard currentAudioInput == nil else { return true }
        guard let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        guard session.canAddOutput(audioOutput) else {
            session.removeInput(input)
            return false
        }
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playAndRecord, mode: .videoRecording, options: [.mixWithOthers, .defaultToSpeaker])
        try? audioSession.setPreferredSampleRate(48000)
        try? audioSession.setActive(true)
        audioOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
        session.addOutput(audioOutput)
        currentAudioInput = input
        return true
    }

    private func removeMicrophone() {
        guard let input = currentAudioInput else { return }
        session.beginConfiguration()
        session.removeOutput(audioOutput)
        session.removeInput(input)
        session.commitConfiguration()
        currentAudioInput = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func configureVideoConnection() {
        guard let conn = videoOutput.connection(with: .video) else { return }
        if conn.isVideoOrientationSupported {
            conn.videoOrientation = requestedOrientation
        }
        if conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = false
        }
        if conn.isVideoStabilizationSupported {
            conn.preferredVideoStabilizationMode = .off
        }
    }

    private func configureCameraLocked(lensId: String, targetW: Int, targetH: Int, targetFps: Int) {
        let device = AVCaptureDevice(uniqueID: lensId) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let dev = device else { return }

        session.beginConfiguration()

        if currentVideoInput?.device.uniqueID != dev.uniqueID {
            let previous = currentVideoInput
            if let previous = previous { session.removeInput(previous) }
            guard let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else {
                currentVideoInput = nil
                if let previous = previous, session.canAddInput(previous) {
                    session.addInput(previous)
                    currentVideoInput = previous
                }
                session.commitConfiguration()
                return
            }
            session.addInput(input)
            currentVideoInput = input
        }

        var chosenW = targetW
        var chosenH = targetH
        var chosenFps = targetFps

        if let best = selectBestFormat(for: dev, width: targetW, height: targetH, fps: targetFps) {
            do {
                try dev.lockForConfiguration()
                dev.activeFormat = best.format
                let frameDuration = CMTime(value: 1, timescale: CMTimeScale(best.fps))
                dev.activeVideoMinFrameDuration = frameDuration
                dev.activeVideoMaxFrameDuration = frameDuration
                dev.unlockForConfiguration()
                chosenW = best.width
                chosenH = best.height
                chosenFps = best.fps
            } catch {}
        }

        if !session.outputs.contains(videoOutput) {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
        }
        if let format = [
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_32BGRA
        ].first(where: videoOutput.availableVideoPixelFormatTypes.contains) {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        }

        configureVideoConnection()
        session.commitConfiguration()

        configuredWidth = chosenW
        configuredHeight = chosenH
        configuredFps = chosenFps
        DispatchQueue.main.async {
            self.activeLensId = dev.uniqueID
            self.width = chosenW
            self.height = chosenH
            self.fps = chosenFps
            self.notifyDeviceInfo()
        }
    }

    private func selectBestFormat(for device: AVCaptureDevice, width: Int, height: Int, fps: Int) -> (format: AVCaptureDevice.Format, width: Int, height: Int, fps: Int)? {
        var best: (AVCaptureDevice.Format, Int, Int, Int, Int)? = nil
        for fmt in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            let w = Int(dims.width)
            let h = Int(dims.height)
            guard w >= 640 && h >= 480 else { continue }

            let candidates = fmt.videoSupportedFrameRateRanges.compactMap { range -> Int? in
                let lowest = Int(ceil(range.minFrameRate))
                let highest = Int(floor(range.maxFrameRate))
                guard lowest <= highest else { return nil }
                return min(highest, max(lowest, fps))
            }
            guard let actualFps = candidates.min(by: { abs($0 - fps) < abs($1 - fps) }) else { continue }
            let supportsFps = actualFps == fps

            let score = abs(w - width) + abs(h - height) + (supportsFps ? 0 : 1500)
            if best == nil || score < best!.4 {
                best = (fmt, w, h, actualFps, score)
            }
        }
        if let b = best {
            return (b.0, b.1, b.2, b.3)
        }
        return nil
    }

    func buildDeviceInfoPayload() -> [String: Any] {
        let portrait = orientation == .portrait || orientation == .portraitUpsideDown
        let activeKey = availableLenses.first { $0.id == activeLensId }?.key ?? ""
        return [
            "type": "device-info",
            "appVersion": CamLinkVersion.current,
            "videoMode": "jpeg",
            "platform": "iOS Native (\(UIDevice.current.model))",
            "activeCameraId": activeKey,
            "width": portrait ? height : width,
            "height": portrait ? width : height,
            "fps": fps,
            "cameras": availableLenses.map { ["id": $0.key, "key": $0.key, "label": $0.label] }
        ]
    }

    func notifyDeviceInfo() {
        onDeviceInfoChanged?(buildDeviceInfoPayload())
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            guard shouldEncodeVideo?() == true, let cb = onVideoJPEG,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            autoreleasepool {
                let ciImg = CIImage(cvPixelBuffer: pixelBuffer)
                let largestSide = max(CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer))
                let quality: CGFloat = largestSide >= 3840 ? 0.62 : 0.72
                let optKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                if let jpeg = ciContext.jpegRepresentation(
                    of: ciImg,
                    colorSpace: colorSpace,
                    options: [optKey: quality]
                ) {
                    cb(jpeg)
                }
            }
        } else if output === audioOutput, shouldSendAudio?() == true,
                  let pcm = audioConverter.convert(sampleBuffer) {
            onAudioPCM?(pcm)
        }
    }

}

// AVCapture can deliver different sample rates, channel counts and sample formats.
// The Windows receiver expects interleaved mono Int16 at 48 kHz.
private final class PCMConverter {
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?

    func convert(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let settings = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: settings),
              format.sampleRate > 0 else { return nil }
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        input.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count), into: input.mutableAudioBufferList) == noErr else { return nil }

        if format == outputFormat {
            return bytes(from: input)
        }
        if converter?.inputFormat != format {
            converter = AVAudioConverter(from: format, to: outputFormat)
        }
        let capacity = AVAudioFrameCount(ceil(Double(count) * outputFormat.sampleRate / format.sampleRate)) + 16
        guard let converter = converter,
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return result == .error ? nil : bytes(from: output)
    }

    private func bytes(from buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.frameLength > 0, let samples = buffer.int16ChannelData?[0] else { return nil }
        return Data(bytes: samples, count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
    }
}
