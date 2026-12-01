import Combine
import CryptoKit
import Foundation
import Network
import Security

struct StudioPairing: Decodable {
    let app: String
    let version: Int
    let host: String
    let tcpPort: UInt16
    let fingerprint: String
    let token: String

    var isValid: Bool {
        app == "CamLinkPro" && version == 2 && tcpPort > 0 &&
        !host.isEmpty && host.utf8.count <= 253 &&
        host.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || [45, 46, 58].contains($0) } &&
        Self.isHex(fingerprint, length: 64) && Self.isHex(token, length: 48)
    }

    private static func isHex(_ text: String, length: Int) -> Bool {
        text.utf8.count == length && text.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }
}

final class TransportManager: ObservableObject {
    @Published private(set) var connectionState = "المشاركة متوقفة"
    @Published private(set) var isConnected = false
    @Published private(set) var txFps = 0

    var onCommand: (([String: Any]) -> Void)?
    var onClientReady: (() -> Void)?

    private let queue = DispatchQueue(label: "com.camlinkpro.transport", qos: .userInitiated)
    private let mediaLock = NSLock()
    private var mediaEpoch: UInt64 = 0
    private var mediaReady = false
    private var videoBusy = false
    private var audioAllowed = false
    private var audioPending = 0

    private var usbListener: NWListener?
    private var activeConnection: NWConnection?
    private var connectionReady = false
    private var sentFramesThisSec = 0
    private var lastStatTime = DispatchTime.now()
    private let parser = CamLinkFrameParser(maxPayloadSize: 64 * 1024)

    var canEncodeVideo: Bool {
        mediaLock.lock()
        defer { mediaLock.unlock() }
        return mediaReady && !videoBusy
    }

    var canSendAudio: Bool {
        mediaLock.lock()
        defer { mediaLock.unlock() }
        return mediaReady && audioAllowed && audioPending < 2
    }

    func setAudioAllowed(_ allowed: Bool) {
        mediaLock.lock()
        audioAllowed = allowed
        mediaLock.unlock()
    }

    private func setMediaReady(_ ready: Bool) {
        mediaLock.lock()
        mediaEpoch &+= 1
        mediaReady = ready
        videoBusy = false
        audioPending = 0
        mediaLock.unlock()
    }

    func startUsbListener(port: UInt16 = 8844) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.stopLocked()
            self.publish(false, "بانتظار لابتوب USB")
            let params = Self.parameters()
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
            // The USB tunnel reaches the phone's loopback. Never listen on the Wi-Fi interface.
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
            guard let listener = try? NWListener(using: params) else {
                self.publish(false, "تعذّر تشغيل اتصال USB")
                return
            }
            self.usbListener = listener
            listener.newConnectionHandler = { [weak self, weak listener] conn in
                guard let self = self, let listener = listener, self.usbListener === listener,
                      self.activeConnection == nil else {
                    conn.cancel()
                    return
                }
                self.attach(conn, pairing: nil)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self = self, let listener = listener, self.usbListener === listener else { return }
                if case .failed = state {
                    self.stopLocked()
                    self.publish(false, "تعذّر تشغيل اتصال USB. أوقف المشاركة وحاول مجدداً.")
                }
            }
            listener.start(queue: self.queue)
        }
    }

    func connectWiFi(_ pairing: StudioPairing) {
        guard pairing.isValid else { return }
        queue.async { [weak self] in
            guard let self = self, let port = NWEndpoint.Port(rawValue: pairing.tcpPort) else { return }
            self.stopLocked()
            self.publish(false, "جاري الاقتران عبر Wi-Fi")
            let tls = NWProtocolTLS.Options()
            let options = tls.securityProtocolOptions
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_set_verify_block(options, { _, trust, complete in
                let reference = sec_trust_copy_ref(trust).takeRetainedValue()
                guard let certificate = (SecTrustCopyCertificateChain(reference) as? [SecCertificate])?.first else {
                    complete(false)
                    return
                }
                let hash = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
                complete(hash.map { String(format: "%02x", $0) }.joined() == pairing.fingerprint)
            }, self.queue)
            let connection = NWConnection(host: NWEndpoint.Host(pairing.host), port: port, using: Self.parameters(tls))
            self.attach(connection, pairing: pairing)
        }
    }

    func disconnect() {
        setMediaReady(false)
        setAudioAllowed(false)
        queue.async { [weak self] in
            self?.stopLocked()
            self?.publish(false, "المشاركة متوقفة")
        }
    }

    private static func parameters(_ tls: NWProtocolTLS.Options? = nil) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    private func stopLocked() {
        usbListener?.cancel()
        usbListener = nil
        closeConnection()
    }

    private func closeConnection() {
        let old = activeConnection
        activeConnection = nil
        old?.cancel()
        connectionReady = false
        setMediaReady(false)
        parser.reset()
    }

    private func publish(_ connected: Bool, _ message: String) {
        DispatchQueue.main.async {
            self.isConnected = connected
            self.connectionState = message
            if !connected { self.txFps = 0 }
        }
    }

    private func attach(_ conn: NWConnection, pairing: StudioPairing?) {
        activeConnection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let conn = conn, self.activeConnection === conn else { return }
            switch state {
            case .ready:
                if let pairing = pairing, let packet = CamLinkProtocol.encodeControl(["type": "pair", "token": pairing.token]) {
                    conn.send(content: packet, completion: .contentProcessed { _ in })
                } else {
                    self.markReady("USB")
                }
                self.receiveLoop(conn)
            case .waiting:
                if conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    self.publish(false, "فعّل إذن الشبكة المحلية من إعدادات iPhone.")
                }
            case .failed, .cancelled:
                self.connectionEnded()
            default:
                break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 12) { [weak self, weak conn] in
            guard let self = self, let conn = conn, self.activeConnection === conn, !self.connectionReady else { return }
            self.connectionEnded()
        }
    }

    private func markReady(_ mode: String) {
        connectionReady = true
        sentFramesThisSec = 0
        lastStatTime = .now()
        setMediaReady(true)
        publish(true, "بث مباشر عبر \(mode)")
        DispatchQueue.main.async { [weak self] in self?.onClientReady?() }
    }

    private func connectionEnded() {
        closeConnection()
        publish(false, usbListener == nil ? "انقطع الاتصال. امسح رمز Wi-Fi الحالي وحاول مجدداً." : "بانتظار لابتوب USB")
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak conn] data, _, isComplete, error in
            guard let self = self, let conn = conn, self.activeConnection === conn else { return }
            if let data = data {
                self.parser.push(data) { type, payload, _ in
                    if type == .control,
                       let message = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] {
                        if !self.connectionReady && message["type"] as? String == "pair-accepted" {
                            self.markReady("Wi-Fi")
                        } else if self.connectionReady {
                            DispatchQueue.main.async { [weak self] in self?.onCommand?(message) }
                        }
                    } else if type == .heartbeat && self.connectionReady && payload.count == 8 {
                        conn.send(content: CamLinkProtocol.encode(type: .heartbeat, payload: payload), completion: .contentProcessed { _ in })
                    }
                }
            }
            if error == nil && !isComplete {
                self.receiveLoop(conn)
            } else {
                self.connectionEnded()
            }
        }
    }

    func sendControl(_ dict: [String: Any]) {
        guard let packet = CamLinkProtocol.encodeControl(dict) else { return }
        queue.async { [weak self] in
            guard let self = self, self.connectionReady else { return }
            self.activeConnection?.send(content: packet, completion: .contentProcessed { _ in })
        }
    }

    func sendVideoJPEG(_ jpeg: Data) { sendMedia(.videoJPEG, jpeg, video: true) }
    func sendAudioPCM(_ pcm: Data) { sendMedia(.audioPCM, pcm, video: false) }

    private func sendMedia(_ type: CamLinkFrameType, _ payload: Data, video: Bool) {
        mediaLock.lock()
        guard mediaReady && (video ? !videoBusy : audioAllowed && audioPending < 2) else {
            mediaLock.unlock()
            return
        }
        let epoch = mediaEpoch
        if video { videoBusy = true } else { audioPending += 1 }
        mediaLock.unlock()

        queue.async { [weak self] in
            guard let self = self, let conn = self.activeConnection else { return }
            self.mediaLock.lock()
            let allowed = self.mediaReady && self.mediaEpoch == epoch && (video || self.audioAllowed)
            self.mediaLock.unlock()
            guard allowed else {
                self.finishMedia(epoch, video: video)
                return
            }
            conn.send(content: CamLinkProtocol.encode(type: type, payload: payload), completion: .contentProcessed { [weak self, weak conn] error in
                guard let self = self, let conn = conn, self.activeConnection === conn else { return }
                self.finishMedia(epoch, video: video)
                guard video, error == nil else { return }
                self.sentFramesThisSec += 1
                let now = DispatchTime.now()
                if now.uptimeNanoseconds - self.lastStatTime.uptimeNanoseconds >= 1_000_000_000 {
                    let fps = self.sentFramesThisSec
                    self.sentFramesThisSec = 0
                    self.lastStatTime = now
                    DispatchQueue.main.async { self.txFps = fps }
                }
            })
        }
    }

    private func finishMedia(_ epoch: UInt64, video: Bool) {
        mediaLock.lock()
        defer { mediaLock.unlock() }
        guard mediaEpoch == epoch else { return }
        if video { videoBusy = false } else { audioPending -= 1 }
    }
}
