import Foundation
import Network

/// Bulletproof Dual Transport Manager for CamLink Pro iOS:
/// 1. USB Mode: NWListener on local port 8844 (Windows usbmuxd connects over Lightning/USB-C).
/// 2. Wi-Fi Mode: NWConnection TCP client to Windows laptop's IP:8844.
/// Fixes connection-cancel race conditions and uses proper backpressure so frames never stall.
final class TransportManager: ObservableObject {
    @Published var connectionState: String = "بانتظار الاتصال (USB / Wi-Fi)"
    @Published var isConnected: Bool = false
    @Published var transportMode: String = "Idle"
    @Published var txFps: Int = 0
    @Published var savedHost: String = UserDefaults.standard.string(forKey: "camlink_host") ?? "192.168.1.10"
    @Published var savedPort: UInt16 = UInt16(UserDefaults.standard.integer(forKey: "camlink_port") == 0 ? 8844 : UserDefaults.standard.integer(forKey: "camlink_port"))

    var onCommand: (([String: Any]) -> Void)?
    var onClientReady: (() -> Void)?

    private let queue = DispatchQueue(label: "com.camlinkpro.transport", qos: .userInteractive)
    private var usbListener: NWListener?
    private var activeConnection: NWConnection?
    private var connectionReady = false
    private var inFlightVideoSends = 0
    private var sentFramesThisSec = 0
    private var lastStatTime = CFAbsoluteTimeGetCurrent()
    private let parser = CamLinkFrameParser()

    func startUsbListener(port: UInt16 = 8844) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if let existing = self.usbListener, existing.state == .ready {
                return
            }
            self.usbListener?.cancel()

            let params = NWParameters.tcp
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.noDelay = true
            }

            guard let nwPort = NWEndpoint.Port(rawValue: port),
                  let listener = try? NWListener(using: params, on: nwPort) else { return }

            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(_) = state {
                    self?.queue.asyncAfter(deadline: .now() + 1.0) {
                        self?.startUsbListener(port: port)
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] newConn in
                self?.attachConnectionLocked(newConn, modeLabel: "USB Cable")
            }

            listener.start(queue: self.queue)
            self.usbListener = listener
        }
    }

    func connectWiFi(host: String, port: UInt16 = 8844) {
        UserDefaults.standard.set(host, forKey: "camlink_host")
        UserDefaults.standard.set(Int(port), forKey: "camlink_port")
        DispatchQueue.main.async {
            self.savedHost = host
            self.savedPort = port
            self.connectionState = "جاري الاتصال بـ \(host)..."
        }

        queue.async { [weak self] in
            guard let self = self else { return }
            let params = NWParameters.tcp
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.noDelay = true
            }
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.attachConnectionLocked(conn, modeLabel: "Wi-Fi (\(host))")
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let old = self.activeConnection
            self.activeConnection = nil
            self.connectionReady = false
            self.inFlightVideoSends = 0
            old?.cancel()
            self.parser.reset()
            DispatchQueue.main.async {
                self.isConnected = false
                self.txFps = 0
                self.transportMode = "Idle"
                self.connectionState = "بانتظار الاتصال (USB / Wi-Fi)"
            }
        }
    }

    private func attachConnectionLocked(_ conn: NWConnection, modeLabel: String) {
        let old = activeConnection
        activeConnection = conn
        connectionReady = false
        inFlightVideoSends = 0
        parser.reset()
        old?.cancel()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            // CRITICAL: Ignore state events from old cancelled connections!
            guard self.activeConnection === conn else { return }

            switch state {
            case .ready:
                self.connectionReady = true
                self.inFlightVideoSends = 0
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.transportMode = modeLabel
                    self.connectionState = "متصل عبر \(modeLabel) ✓"
                }
                self.onClientReady?()
                self.receiveLoop(conn)
            case .failed(let err):
                self.connectionReady = false
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.txFps = 0
                    self.connectionState = "انقطع الاتصال: \(err.localizedDescription)"
                }
            case .cancelled:
                self.connectionReady = false
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.txFps = 0
                    self.connectionState = "بانتظار الاتصال (USB / Wi-Fi)"
                }
            default:
                break
            }
        }

        conn.start(queue: queue)
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, self.activeConnection === conn else { return }
            if let data = data, !data.isEmpty {
                self.parser.push(data) { type, payload, _ in
                    if type == .control {
                        if let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] {
                            self.onCommand?(json)
                        }
                    } else if type == .heartbeat {
                        self.sendControlRaw(CamLinkProtocol.encode(type: .heartbeat, payload: payload))
                    }
                }
            }
            if error == nil && !isComplete && self.activeConnection === conn {
                self.receiveLoop(conn)
            }
        }
    }

    func sendControl(_ dict: [String: Any]) {
        guard let pkt = CamLinkProtocol.encodeControl(dict) else { return }
        sendControlRaw(pkt)
    }

    func sendVideoJPEG(_ jpeg: Data) {
        sendVideoFrame(type: .videoJPEG, payload: jpeg)
    }

    func sendVideoH264(_ h264: Data) {
        sendVideoFrame(type: .videoH264, payload: h264)
    }

    func sendAudioPCM(_ pcm: Data) {
        let pkt = CamLinkProtocol.encode(type: .audioPCM, payload: pcm)
        queue.async { [weak self] in
            guard let self = self, self.connectionReady, let conn = self.activeConnection else { return }
            if self.inFlightVideoSends > 6 { return }
            conn.send(content: pkt, completion: .idempotent)
        }
    }

    private func sendVideoFrame(type: CamLinkFrameType, payload: Data) {
        queue.async { [weak self] in
            guard let self = self, self.connectionReady, let conn = self.activeConnection else { return }
            // Drop frame if TCP queue already has 3 in-flight frames to keep zero lag!
            if self.inFlightVideoSends >= 3 { return }

            self.inFlightVideoSends += 1
            let pkt = CamLinkProtocol.encode(type: type, payload: payload)
            conn.send(content: pkt, completion: .contentProcessed { [weak self] _ in
                guard let self = self else { return }
                self.inFlightVideoSends = max(0, self.inFlightVideoSends - 1)
                self.sentFramesThisSec += 1
                let now = CFAbsoluteTimeGetCurrent()
                if now - self.lastStatTime >= 1.0 {
                    let fpsVal = self.sentFramesThisSec
                    self.sentFramesThisSec = 0
                    self.lastStatTime = now
                    DispatchQueue.main.async { self.txFps = fpsVal }
                }
            })
        }
    }

    private func sendControlRaw(_ data: Data) {
        queue.async { [weak self] in
            guard let self = self, self.connectionReady, let conn = self.activeConnection else { return }
            conn.send(content: data, completion: .idempotent)
        }
    }
}
