import SwiftUI
import AVFoundation

struct CameraPreviewLayerView: UIViewRepresentable {
    let session: AVCaptureSession
    let orientation: AVCaptureVideoOrientation
    let onOrientationChanged: (AVCaptureVideoOrientation) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        view.onOrientationChanged = onOrientationChanged
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.onOrientationChanged = onOrientationChanged
        uiView.applyOrientation(orientation)
    }

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onOrientationChanged: ((AVCaptureVideoOrientation) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            let orientation: AVCaptureVideoOrientation
            switch window?.windowScene?.interfaceOrientation {
            case .portrait: orientation = .portrait
            case .portraitUpsideDown: orientation = .portraitUpsideDown
            case .landscapeLeft: orientation = .landscapeLeft
            case .landscapeRight: orientation = .landscapeRight
            default: return
            }
            applyOrientation(orientation)
            DispatchQueue.main.async { [weak self] in self?.onOrientationChanged?(orientation) }
        }

        func applyOrientation(_ orientation: AVCaptureVideoOrientation) {
            guard let connection = previewLayer.connection else { return }
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = orientation
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = CameraManager()
    @StateObject private var transport = TransportManager()

    @State private var showConnectSheet = false
    @State private var showQRScanner = false
    @State private var isDimmed = false
    @State private var sharing = false
    @State private var showPrivacy = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.previewEnabled {
                CameraPreviewLayerView(session: camera.session, orientation: camera.orientation, onOrientationChanged: camera.updateOrientation)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Text("CamLink Pro").font(.title.bold())
                    Text("عاين الكاميرا على الآيفون أولاً. مشاركة الفيديو أو الميكروفون تحتاج اختيارك.")
                        .multilineTextAlignment(.center)
                    Button("فتح معاينة الكاميرا") { camera.startSession() }
                        .buttonStyle(.borderedProminent)
                    Button("سياسة الخصوصية") { showPrivacy = true }
                }
                .padding()
            }

            if camera.previewEnabled {
            VStack {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(transport.isConnected ? Color.red : Color.orange)
                            .frame(width: 9, height: 9)
                        Text(transport.connectionState)
                            .font(.caption.bold())
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())

                    Spacer()

                    Text("v\(CamLinkVersion.current)")
                        .font(.caption2.bold())
                        .foregroundColor(.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())

                    Text("\(camera.width)×\(camera.height) • \(transport.txFps > 0 ? "\(transport.txFps) TX" : "\(camera.fps)fps")")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())

                    Button {
                        isDimmed = true
                    } label: {
                        Image(systemName: "moon.fill")
                            .foregroundColor(.white)
                            .padding(9)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("تعتيم الشاشة")
                    .disabled(!transport.isConnected)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                Spacer()

                // Bottom Pro Controls
                VStack(spacing: 12) {
                    if sharing {
                        Button("إيقاف المشاركة", role: .destructive) { stopSharing() }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                    } else {
                        Button("مشاركة الفيديو عبر USB") {
                            sharing = true
                            transport.startUsbListener()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    // All Physical Lenses Switcher
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(camera.availableLenses) { lens in
                                Button {
                                    camera.selectLens(idOrKey: lens.id)
                                } label: {
                                    Text(lens.label)
                                        .font(.caption.bold())
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            camera.activeLensId == lens.id
                                            ? Color.blue
                                            : Color.black.opacity(0.6),
                                            in: Capsule()
                                        )
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }

                    // Action Row
                    HStack(spacing: 10) {
                        Button {
                            stopSharing()
                            camera.stopSession {
                                if UIApplication.shared.applicationState == .active { showQRScanner = true }
                            }
                        } label: {
                            Label("مسح QR", systemImage: "qrcode.viewfinder")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundColor(.white)
                        }

                        Button {
                            showConnectSheet = true
                        } label: {
                            Label("الإعدادات", systemImage: "slider.horizontal.3")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundColor(.white)
                        }

                        Button {
                            if !camera.micMuted { transport.setAudioAllowed(false) }
                            camera.setMicMuted(!camera.micMuted)
                        } label: {
                            Image(systemName: camera.micMuted ? "mic.slash.fill" : "mic.fill")
                                .padding(12)
                                .background(camera.micMuted ? Color.red : Color.black.opacity(0.6), in: Circle())
                                .foregroundColor(.white)
                        }
                        .accessibilityLabel(camera.micMuted ? "تشغيل إرسال الميكروفون" : "إيقاف إرسال الميكروفون")
                        .disabled(!transport.isConnected)

                        Button {
                            camera.setTorch(!camera.torchEnabled)
                        } label: {
                            Image(systemName: camera.torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                                .padding(12)
                                .background(camera.torchEnabled ? Color.yellow : Color.black.opacity(0.6), in: Circle())
                                .foregroundColor(camera.torchEnabled ? .black : .white)
                        }
                        .accessibilityLabel(camera.torchEnabled ? "إطفاء المصباح" : "تشغيل المصباح")
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.bottom, 16)
            }
            }

            // OLED Battery Saver Overlay
            if isDimmed {
                Color.black
                    .ignoresSafeArea()
                    .overlay(
                        VStack(spacing: 8) {
                            Text(camera.micMuted ? "● بث فيديو مباشر" : "● بث فيديو وصوت مباشر")
                                .foregroundColor(.red)
                                .font(.footnote.bold())
                            Text("اضغط في أي مكان لإضاءة الشاشة")
                                .foregroundColor(.gray.opacity(0.3))
                                .font(.caption2)
                        }
                    )
                    .onTapGesture { isDimmed = false }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                stopSharing()
                showQRScanner = false
                camera.stopSession()
            }
        }
        .onAppear {
            wireCallbacks()
        }
        .onDisappear {
            stopSharing()
            camera.stopSession()
        }
        .onChange(of: camera.micMuted) { muted in
            transport.setAudioAllowed(!muted && sharing && transport.isConnected)
        }
        .onChange(of: transport.isConnected) { connected in
            UIApplication.shared.isIdleTimerDisabled = connected && sharing
            if !connected {
                transport.setAudioAllowed(false)
                camera.setMicMuted(true)
                isDimmed = false
            }
        }
        .alert("CamLink Pro", isPresented: Binding(
            get: { camera.permissionMessage != nil },
            set: { if !$0 { camera.permissionMessage = nil } }
        )) {
            Button("فتح إعدادات iPhone") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text(camera.permissionMessage ?? "")
        }
        .sheet(isPresented: $showQRScanner, onDismiss: {
            if scenePhase == .active { camera.startSession() }
        }) {
            QRPairingSheet { pairing in
                sharing = true
                transport.connectWiFi(pairing)
            }
        }
        .sheet(isPresented: $showPrivacy) { PrivacyPolicyView() }
        .sheet(isPresented: $showConnectSheet) {
            NavigationStack {
                Form {
                    Section("الاتصال عبر Wi-Fi باللابتوب") {
                        Text("امسح رمز CamLink Pro المعروض على اللابتوب. بعد ما تتأكد من عنوانه وتوافق، يبدأ بث الفيديو عبر اتصال مشفّر.")
                    }

                    Section("دقة البث ومعدل الإطارات") {
                        Button("4K UHD (3840×2160)") { camera.setResolution(width: 3840, height: 2160) }
                        Button("2K QHD (2560×1440)") { camera.setResolution(width: 2560, height: 1440) }
                        Button("1080p Full HD") { camera.setResolution(width: 1920, height: 1080) }
                        Button("720p HD") { camera.setResolution(width: 1280, height: 720) }
                        Picker("FPS", selection: Binding(
                            get: { camera.fps },
                            set: { camera.setFps($0) }
                        )) {
                            Text("60 FPS").tag(60)
                            Text("30 FPS").tag(30)
                            Text("24 FPS").tag(24)
                        }
                        .pickerStyle(.segmented)
                    }

                    Section("كابل USB") {
                        Text("وصّل الآيفون بلابتوب تثق به واضغط «مشاركة الفيديو عبر USB» على الآيفون. يبقى الميكروفون مطفياً إلى أن تشغّله.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Section("الخصوصية") {
                        NavigationLink("سياسة الخصوصية") { PrivacyPolicyContent() }
                        Button("إغلاق الكاميرا", role: .destructive) {
                            stopSharing()
                            camera.stopSession()
                            showConnectSheet = false
                        }
                    }
                }
                .navigationTitle("إعدادات CamLink Pro")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("تم") { showConnectSheet = false }
                    }
                }
            }
        }
    }

    private func stopSharing() {
        sharing = false
        isDimmed = false
        UIApplication.shared.isIdleTimerDisabled = false
        transport.disconnect()
        camera.setMicMuted(true)
    }

    private func wireCallbacks() {
        camera.shouldEncodeVideo = { [weak transport] in transport?.canEncodeVideo == true }
        camera.shouldSendAudio = { [weak transport] in transport?.canSendAudio == true }
        camera.onVideoJPEG = { [weak transport] jpeg in
            transport?.sendVideoJPEG(jpeg)
        }
        camera.onAudioPCM = { [weak transport] pcm in
            transport?.sendAudioPCM(pcm)
        }
        camera.onDeviceInfoChanged = { [weak transport] info in
            transport?.sendControl(info)
        }
        transport.onClientReady = { [weak camera, weak transport] in
            camera?.forceKeyFrame()
            if let info = camera?.buildDeviceInfoPayload() {
                transport?.sendControl(info)
            }
        }
        transport.onCommand = { [weak camera, weak transport] cmd in
            guard let action = cmd["action"] as? String else { return }
            switch action {
            case "forceKeyFrame":
                camera?.forceKeyFrame()
            case "setCamera":
                if let id = cmd["cameraId"] as? String { camera?.selectLens(idOrKey: id) }
            case "setResolution":
                if let w = cmd["width"] as? Int, let h = cmd["height"] as? Int {
                    camera?.setResolution(width: w, height: h)
                }
            case "setFps":
                if let fps = cmd["fps"] as? Int { camera?.setFps(fps) }
            case "setZoom":
                if let z = cmd["zoom"] as? Double { camera?.setZoom(CGFloat(z)) }
            case "setTorch":
                if let on = cmd["enabled"] as? Bool { camera?.setTorch(on) }
            case "setExposure":
                if let exp = cmd["exposure"] as? Double { camera?.setExposureBias(Float(exp)) }
            case "autoFocus":
                camera?.triggerAutoFocus()
            case "setAudio":
                // Only the person holding the iPhone can enable its microphone.
                if cmd["muted"] as? Bool == true {
                    transport?.setAudioAllowed(false)
                    camera?.setMicMuted(true)
                }
            default:
                break
            }
        }
    }
}
