import Foundation

enum CamLinkVersion {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
}

enum CamLinkFrameType: UInt8 {
    case control   = 0x01
    case videoH264 = 0x02
    case audioPCM  = 0x03
    case heartbeat = 0x04
    case videoJPEG = 0x05
}

struct CamLinkProtocol {
    static let headerSize = 9
    static let maxFrameSize = 16 * 1024 * 1024

    static func encode(type: CamLinkFrameType, payload: Data, timestampMs: UInt32 = UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000))) -> Data {
        var data = Data(capacity: headerSize + payload.count)
        data.append(type.rawValue)

        var lenBE = UInt32(payload.count).bigEndian
        var tsBE = timestampMs.bigEndian
        withUnsafeBytes(of: &lenBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &tsBE) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    static func encodeControl(_ dict: [String: Any]) -> Data? {
        guard let json = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return encode(type: .control, payload: json)
    }
}

final class CamLinkFrameParser {
    private var buffer = Data()
    private let maxPayloadSize: Int

    init(maxPayloadSize: Int = CamLinkProtocol.maxFrameSize) {
        self.maxPayloadSize = maxPayloadSize
    }

    func push(_ chunk: Data, onFrame: (CamLinkFrameType, Data, UInt32) -> Void) {
        buffer.append(chunk)
        while buffer.count >= CamLinkProtocol.headerSize {
            let start = buffer.startIndex
            let rawType = buffer[start]
            let length = buffer.withUnsafeBytes { ptr -> UInt32 in
                ptr.loadUnaligned(fromByteOffset: 1, as: UInt32.self).bigEndian
            }
            let tsMs = buffer.withUnsafeBytes { ptr -> UInt32 in
                ptr.loadUnaligned(fromByteOffset: 5, as: UInt32.self).bigEndian
            }

            guard Int(length) <= maxPayloadSize else {
                buffer.removeAll()
                return
            }

            let total = CamLinkProtocol.headerSize + Int(length)
            guard buffer.count >= total else { break }

            let payload = Data(buffer[(start + CamLinkProtocol.headerSize)..<(start + total)])
            buffer = Data(buffer.dropFirst(total))

            if let type = CamLinkFrameType(rawValue: rawType) {
                onFrame(type, payload, tsMs)
            }
        }
    }

    func reset() {
        buffer.removeAll()
    }
}
