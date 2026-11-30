import SwiftUI
import AVFoundation

struct CameraPreviewLayerView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = CameraManager()
    @StateObject private var transport = TransportManager()

    @State private var showConnectSheet = false
    @State private var showQRScanner = false
    @State private var isDimmed = false
    @State private var hostInput = ""
    @State private var portInput = "8844"

    var body: some View {
        ZStack {
            CameraPreviewLayerView(session: camera.session)
                .ignoresSafeArea()

            // Top HUD
            VStack {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(transport.isConnected ? Color.green : Color.orange)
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
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                Spacer()

                // Bottom Pro Controls
                VStack(spacing: 12) {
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
                            camera.stopSession()
                            showQRScanner = true
                        } label: {
                            Label("مسح QR", systemImage: "qrcode.viewfinder")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundColor(.white)
                        }

                        Button {
                            hostInput = transport.savedHost
                            portInput = String(transport.savedPort)
                            showConnectSheet = true
                        } label: {
                            Label("Wi-Fi / دقة", systemImage: "slider.horizontal.3")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundColor(.white)
                        }

                        Button {
                            camera.setMicMuted(!camera.micMuted)
                        } label: {
                            Image(systemName: camera.micMuted ? "mic.slash.fill" : "mic.fill")
                                .padding(12)
                                .background(camera.micMuted ? Color.red : Color.black.opacity(0.6), in: Circle())
                                .foregroundColor(.white)
                        }

                        Button {
                            camera.setTorch(!camera.torchEnabled)
                        } label: {
                            Image(systemName: camera.torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                                .padding(12)
                                .background(camera.torchEnabled ? Color.yellow : Color.black.opacity(0.6), in: Circle())
                                .foregroundColor(camera.torchEnabled ? .black : .white)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.bottom, 16)
            }

            // OLED Battery Saver Overlay
            if isDimmed {
                Color.black
                    .ignoresSafeArea()
                    .overlay(
                        VStack(spacing: 8) {
                            Text("● البث مستمر للابتوب")
                                .foregroundColor(.gray.opacity(0.45))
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
            if phase == .active {
                transport.startUsbListener(port: 8844)
                camera.startSession()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            wireCallbacks()
            transport.startUsbListener(port: 8844)
            camera.startSession()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            camera.stopSession()
        }
        .sheet(isPresented: $showQRScanner, onDismiss: {
            camera.startSession()
        }) {
            QRScannerView { host, port in
                transport.connectWiFi(host: host, port: port)
            }
        }
        .sheet(isPresented: $showConnectSheet) {
            NavigationStack {
                Form {
                    Section("الاتصال عبر Wi-Fi باللابتوب") {
                        TextField("IP اللابتوب (مثال 192.168.1.5)", text: $hostInput)
                            .keyboardType(.decimalPad)
                        TextField("المنفذ (8844)", text: $portInput)
                            .keyboardType(.numberPad)
                        Button("اتصال عبر Wi-Fi") {
                            transport.connectWiFi(host: hostInput.trimmingCharacters(in: .whitespaces), port: UInt16(portInput) ?? 8844)
                            showConnectSheet = false
                        }
                        if transport.isConnected {
                            Button("قطع الاتصال", role: .destructive) {
                                transport.disconnect()
                            }
                        }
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
                        Text("التطبيق جاهز تلقائياً للاتصال بكابل USB على المنفذ 8844. فقط صل الآيفون باللابتوب واضغط اتصال USB في تطبيق الويندوز.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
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

    private func wireCallbacks() {
        camera.onVideoJPEG = { [weak transport] jpeg in
            transport?.sendVideoJPEG(jpeg)
        }
        camera.onVideoH264 = { [weak transport] data in
            transport?.sendVideoH264(data)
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
        transport.onCommand = { [weak camera] cmd in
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
                if let muted = cmd["muted"] as? Bool { camera?.setMicMuted(muted) }
            default:
                break
            }
        }
    }
}
