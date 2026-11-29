import Foundation
import Network

/// Dual Transport Manager for CamLink Pro iOS:
/// 1. USB Mode: Runs an NWListener on local port 8844 so Windows usbmuxd connects over Lightning/USB-C with zero lag.
/// 2. Wi-Fi Mode: Connects as an NWConnection TCP client to the Windows laptop's IP:8844.
final class TransportManager: ObservableObject {
    @Published var connectionState: String = "بانتظار الاتصال (USB / Wi-Fi)"
    @Published var isConnected: Bool = false
    @Published var transportMode: String = "Idle"
    @Published var savedHost: String = UserDefaults.standard.string(forKey: "camlink_host") ?? "192.168.1.10"
    @Published var savedPort: UInt16 = UInt16(UserDefaults.standard.integer(forKey: "camlink_port") == 0 ? 8844 : UserDefaults.standard.integer(forKey: "camlink_port"))

    var onCommand: (([String: Any]) -> Void)?
    var onClientReady: (() -> Void)?

    private let queue = DispatchQueue(label: "com.camlinkpro.transport", qos: .userInteractive)
    private var usbListener: NWListener?
    private var activeConnection: NWConnection?
    private let parser = CamLinkFrameParser()
    private var isSending = false

    func startUsbListener(port: UInt16 = 8844) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.usbListener?.cancel()

            let params = NWParameters.tcp
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.noDelay = true
            }

            guard let nwPort = NWEndpoint.Port(rawValue: port),
                  let listener = try? NWListener(using: params, on: nwPort) else { return }

            listener.newConnectionHandler = { [weak self] newConn in
                self?.attachConnection(newConn, modeLabel: "USB Cable")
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
            self.attachConnection(conn, modeLabel: "Wi-Fi (\(host))")
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            self?.activeConnection?.cancel()
            self?.activeConnection = nil
            self?.parser.reset()
            DispatchQueue.main.async {
                self?.isConnected = false
                self?.transportMode = "Idle"
                self?.connectionState = "بانتظار الاتصال (USB / Wi-Fi)"
            }
        }
    }

    private func attachConnection(_ conn: NWConnection, modeLabel: String) {
        activeConnection?.cancel()
        parser.reset()
        activeConnection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.transportMode = modeLabel
                    self.connectionState = "متصل عبر \(modeLabel) ✓"
                }
                self.onClientReady?()
                self.receiveLoop(conn)
            case .failed(let err):
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.connectionState = "انقطع الاتصال: \(err.localizedDescription)"
                }
            case .cancelled:
                DispatchQueue.main.async {
                    self.isConnected = false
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
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.parser.push(data) { type, payload, _ in
                    if type == .control {
                        if let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] {
                            self.onCommand?(json)
                        }
                    } else if type == .heartbeat {
                        // Echo heartbeat immediately for accurate latency measurement
                        self.sendRaw(CamLinkProtocol.encode(type: .heartbeat, payload: payload))
                    }
                }
            }
            if error == nil && !isComplete && conn === self.activeConnection {
                self.receiveLoop(conn)
            }
        }
    }

    func sendControl(_ dict: [String: Any]) {
        guard let pkt = CamLinkProtocol.encodeControl(dict) else { return }
        sendRaw(pkt)
    }

    func sendVideoH264(_ h264: Data) {
        guard isConnected else { return }
        sendRaw(CamLinkProtocol.encode(type: .videoH264, payload: h264))
    }

    func sendAudioPCM(_ pcm: Data) {
        guard isConnected else { return }
        sendRaw(CamLinkProtocol.encode(type: .audioPCM, payload: pcm))
    }

    private func sendRaw(_ data: Data) {
        queue.async { [weak self] in
            guard let conn = self?.activeConnection, conn.state == .ready else { return }
            conn.send(content: data, completion: .idempotent)
        }
    }
}
