import Foundation
import AVFoundation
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
    @Published var micMuted: Bool = false

    var onVideoJPEG: ((Data) -> Void)?
    var onVideoH264: ((Data) -> Void)?
    var onAudioPCM: ((Data) -> Void)?
    var onDeviceInfoChanged: (([String: Any]) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.camlinkpro.camera", qos: .userInteractive)
    private let videoOutputQueue = DispatchQueue(label: "com.camlinkpro.videoout", qos: .userInteractive)
    private let audioOutputQueue = DispatchQueue(label: "com.camlinkpro.audioout", qos: .userInteractive)

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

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
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard granted, let self = self else { return }
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            self.discoverAllLenses()
            self.sessionQueue.async {
                self.configureAudioSession()
                self.configureCameraLocked(lensId: self.activeLensId, targetW: self.width, targetH: self.height, targetFps: self.fps)
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func selectLens(idOrKey: String) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let target = self.availableLenses.first { $0.id == idOrKey || $0.key.lowercased() == idOrKey.lowercased() }
            guard let lens = target else { return }
            self.configureCameraLocked(lensId: lens.id, targetW: self.width, targetH: self.height, targetFps: self.fps)
        }
    }

    func setResolution(width: Int, height: Int) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.configureCameraLocked(lensId: self.activeLensId, targetW: width, targetH: height, targetFps: self.fps)
        }
    }

    func setFps(_ newFps: Int) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.configureCameraLocked(lensId: self.activeLensId, targetW: self.width, targetH: self.height, targetFps: newFps)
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
        DispatchQueue.main.async { self.micMuted = muted }
    }

    private func configureAudioSession() {
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playAndRecord, mode: .videoRecording, options: [.mixWithOthers, .defaultToSpeaker])
        try? audioSession.setPreferredSampleRate(48000)
        try? audioSession.setActive(true)
    }

    private func configureCameraLocked(lensId: String, targetW: Int, targetH: Int, targetFps: Int) {
        let device = AVCaptureDevice(uniqueID: lensId) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let dev = device else { return }

        session.beginConfiguration()

        if let existing = currentVideoInput {
            session.removeInput(existing)
        }

        guard let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        currentVideoInput = input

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
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
        }

        if let conn = videoOutput.connection(with: .video) {
            if conn.isVideoOrientationSupported {
                conn.videoOrientation = .landscapeRight
            }
            if conn.isVideoStabilizationSupported {
                conn.preferredVideoStabilizationMode = .standard
            }
        }

        if currentAudioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
            currentAudioInput = micInput
        }
        if !session.outputs.contains(audioOutput) {
            audioOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
            if session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
            }
        }

        session.commitConfiguration()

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

            let supportsFps = fmt.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) - 0.5 }
            let actualFps = supportsFps ? fps : Int(fmt.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)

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
        return [
            "type": "device-info",
            "appVersion": CamLinkVersion.current,
            "videoMode": "jpeg",
            "platform": "iOS Native (\(UIDevice.current.model))",
            "activeCameraId": activeLensId,
            "width": width,
            "height": height,
            "fps": fps,
            "cameras": availableLenses.map { ["id": $0.id, "key": $0.key, "label": $0.label] }
        ]
    }

    func notifyDeviceInfo() {
        onDeviceInfoChanged?(buildDeviceInfoPayload())
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            guard let cb = onVideoJPEG,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            autoreleasepool {
                let ciImg = CIImage(cvPixelBuffer: pixelBuffer)
                let quality: CGFloat = width >= 3840 ? 0.62 : 0.72
                let optKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                if let jpeg = ciContext.jpegRepresentation(
                    of: ciImg,
                    colorSpace: colorSpace,
                    options: [optKey: quality]
                ) {
                    cb(jpeg)
                }
            }
        } else if output === audioOutput && !micMuted {
            emitAudioPCM(from: sampleBuffer)
        }
    }

    private func emitAudioPCM(from sampleBuffer: CMSampleBuffer) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var length = 0
        var ptr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr) == kCMBlockBufferNoErr,
              let dataPtr = ptr, length > 0 else { return }

        let pcm = Data(bytes: dataPtr, count: length)
        onAudioPCM?(pcm)
    }
}
