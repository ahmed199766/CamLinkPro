import SwiftUI
import AVFoundation

struct QRPairingSheet: View {
    var onPair: (StudioPairing) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pairing: StudioPairing?
    @State private var invalidCode = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let pairing = pairing {
                    Text("مشاركة الفيديو مع اللابتوب؟").font(.headline)
                    Text("\(pairing.host):\(pairing.tcpPort)")
                        .font(.body.monospaced())
                        .environment(\.layoutDirection, .leftToRight)
                    Text("وافق فقط إذا كان هذا رمز برنامج CamLink Pro على لابتوبك. الميكروفون يبقى مطفياً.")
                        .multilineTextAlignment(.center)
                    Button("اتصال ومشاركة الفيديو") {
                        onPair(pairing)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("مسح رمز آخر") {
                        self.pairing = nil
                    }
                } else {
                    QRScannerView { raw in
                        guard let decoded = try? JSONDecoder().decode(StudioPairing.self, from: Data(raw.utf8)),
                              decoded.isValid else {
                            invalidCode = true
                            return
                        }
                        invalidCode = false
                        pairing = decoded
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text(invalidCode ? "الرمز غير صالح. امسح رمز التطبيق الأصلي من آخر نسخة ويندوز." : "وجّه الكاميرا نحو رمز الاقتران في تطبيق ويندوز.")
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
            .navigationTitle("اقتران Wi-Fi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onScanned: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onCode = onScanned
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {
        uiViewController.onCode = onScanned
    }

    static func dismantleUIViewController(_ uiViewController: ScannerVC, coordinator: ()) {
        uiViewController.stop()
    }

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.camlinkpro.qr")
        private var preview: AVCaptureVideoPreviewLayer?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let dev = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: dev),
                  session.canAddInput(input) else { return }
            session.addInput(input)

            let out = AVCaptureMetadataOutput()
            if session.canAddOutput(out) {
                session.addOutput(out)
                out.setMetadataObjectsDelegate(self, queue: .main)
                out.metadataObjectTypes = [.qr]
            }

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer

        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            sessionQueue.async { [session] in session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            stop()
        }

        func stop() {
            sessionQueue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let str = obj.stringValue else { return }
            onCode?(str)
        }
    }
}
