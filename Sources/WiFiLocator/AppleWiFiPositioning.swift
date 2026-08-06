import Foundation

/// Minimal protobuf helpers for Apple's undocumented Wi‑Fi Positioning (WLOC) API.
enum ProtobufWire {
    static func encodeVarint(_ value: UInt64) -> [UInt8] {
        var n = value
        var bytes: [UInt8] = []
        while n >= 0x80 {
            bytes.append(UInt8((n & 0x7F) | 0x80))
            n >>= 7
        }
        bytes.append(UInt8(n))
        return bytes
    }

    static func readVarint(_ buffer: [UInt8], offset: Int) throws -> (UInt64, Int) {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var position = offset
        while position < buffer.count {
            let byte = buffer[position]
            position += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return (result, position)
            }
            shift += 7
            if shift > 63 {
                throw AppleWiFiPositioningError.truncatedProtobuf
            }
        }
        throw AppleWiFiPositioningError.truncatedProtobuf
    }

    static func skipField(_ buffer: [UInt8], offset: Int, wireType: Int) throws -> Int {
        switch wireType {
        case 0:
            let (_, next) = try readVarint(buffer, offset: offset)
            return next
        case 1:
            return offset + 8
        case 2:
            let (length, next) = try readVarint(buffer, offset: offset)
            return next + Int(length)
        case 5:
            return offset + 4
        default:
            throw AppleWiFiPositioningError.truncatedProtobuf
        }
    }

    static func decodeSignedInt64(_ value: UInt64) -> Int64 {
        if value > 0x7FFF_FFFF_FFFF_FFFF {
            return Int64(bitPattern: value)
        }
        return Int64(value)
    }
}

enum AppleWiFiPositioningError: LocalizedError {
    case noBSSIDs
    case httpError(Int)
    case emptyResponse
    case truncatedProtobuf
    case noMatches

    var errorDescription: String? {
        switch self {
        case .noBSSIDs:
            return "No BSSID values available to look up online."
        case .httpError(let code):
            return "Apple Wi‑Fi positioning HTTP error (\(code))."
        case .emptyResponse:
            return "Apple Wi‑Fi positioning returned an empty response."
        case .truncatedProtobuf:
            return "Failed to parse Apple Wi‑Fi positioning response."
        case .noMatches:
            return "No matching access points found in online Wi‑Fi location databases."
        }
    }
}

struct ResolvedAccessPoint: Hashable {
    let bssid: String
    let latitude: Double
    let longitude: Double
    let rssi: Int?
}

/// Queries Apple's public crowdsourced Wi‑Fi AP database over the internet
/// (`gs-loc.apple.com`). This does **not** use macOS Location Services / Core Location.
actor AppleWiFiPositioning {
    private let endpoint = URL(string: "https://gs-loc.apple.com/clls/wloc")!
    private let userAgent = "locationd/1753.17 CFNetwork/889.9 Darwin/17.2.0"

    func lookup(networks: [WiFiNetwork], includeNearby: Bool = true) async throws -> [ResolvedAccessPoint] {
        let observations = networks.compactMap { network -> (bssid: String, rssi: Int?)? in
            guard let raw = network.bssid, let normalized = Self.normalizeBSSID(raw) else { return nil }
            return (normalized, network.rssi)
        }
        guard !observations.isEmpty else { throw AppleWiFiPositioningError.noBSSIDs }

        // Deduplicate keeping strongest RSSI
        var bestRSSI: [String: Int] = [:]
        for item in observations {
            if let existing = bestRSSI[item.bssid] {
                if let newRSSI = item.rssi, newRSSI > existing {
                    bestRSSI[item.bssid] = newRSSI
                }
            } else {
                bestRSSI[item.bssid] = item.rssi ?? -90
            }
        }

        var seen = Set<String>()
        var results: [ResolvedAccessPoint] = []

        // Query in small batches (Apple responds with nearby APs for each seed BSSID)
        let keys = Array(bestRSSI.keys)
        for chunkStart in stride(from: 0, to: keys.count, by: 8) {
            let chunk = Array(keys[chunkStart..<min(chunkStart + 8, keys.count)])
            let devices = try await requestDevices(
                bssids: chunk,
                returnSingleOnly: !includeNearby && chunk.count == 1
            )
            for device in devices {
                guard let bssid = device.bssid.flatMap(Self.normalizeBSSID),
                      let location = device.location,
                      !seen.contains(bssid) else { continue }
                // Apple uses -180,-180 for "not found"
                if abs(location.latitude + 180) < 0.000_001, abs(location.longitude + 180) < 0.000_001 {
                    continue
                }
                seen.insert(bssid)
                results.append(
                    ResolvedAccessPoint(
                        bssid: bssid,
                        latitude: location.latitude,
                        longitude: location.longitude,
                        rssi: bestRSSI[bssid]
                    )
                )
            }
        }

        if results.isEmpty {
            throw AppleWiFiPositioningError.noMatches
        }
        return results
    }

    private struct DeviceParse {
        var bssid: String?
        var location: (latitude: Double, longitude: Double)?
    }

    private func requestDevices(bssids: [String], returnSingleOnly: Bool) async throws -> [DeviceParse] {
        let protobuf = encodeAppleWLocRequest(bssids: bssids, returnSingleOnly: returnSingleOnly)
        let body = buildEnvelope(message: protobuf)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppleWiFiPositioningError.httpError(-1)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppleWiFiPositioningError.httpError(http.statusCode)
        }
        guard data.count > 10 else {
            throw AppleWiFiPositioningError.emptyResponse
        }

        let bytes = [UInt8](data)
        return try parseAppleWLoc(Array(bytes.dropFirst(10)))
    }

    private func encodeAppleWLocRequest(bssids: [String], returnSingleOnly: Bool) -> [UInt8] {
        var message: [UInt8] = []
        for bssid in bssids {
            let bssidBytes = Array(bssid.utf8)
            var wifiDevice: [UInt8] = [0x0A]
            wifiDevice.append(contentsOf: ProtobufWire.encodeVarint(UInt64(bssidBytes.count)))
            wifiDevice.append(contentsOf: bssidBytes)

            message.append(0x12)
            message.append(contentsOf: ProtobufWire.encodeVarint(UInt64(wifiDevice.count)))
            message.append(contentsOf: wifiDevice)
        }
        // num_cell_results = 0
        message.append(0x18)
        message.append(contentsOf: ProtobufWire.encodeVarint(0))
        // num_wifi_results: 1 = only requested, 0 = include nearby
        message.append(0x20)
        message.append(contentsOf: ProtobufWire.encodeVarint(returnSingleOnly ? 1 : 0))
        return message
    }

    private func buildEnvelope(message: [UInt8]) -> [UInt8] {
        var envelope: [UInt8] = []
        envelope.append(contentsOf: [0x00, 0x01, 0x00, 0x05])
        envelope.append(contentsOf: Array("en_US".utf8))
        envelope.append(contentsOf: [0x00, 0x13])
        envelope.append(contentsOf: Array("com.apple.locationd".utf8))
        envelope.append(contentsOf: [0x00, 0x0A])
        envelope.append(contentsOf: Array("8.1.12B411".utf8))
        envelope.append(contentsOf: [0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00])
        // Message length as single byte (requests are small)
        precondition(message.count < 256, "WLOC request too large")
        envelope.append(UInt8(message.count))
        envelope.append(contentsOf: message)
        return envelope
    }

    private func parseAppleWLoc(_ buffer: [UInt8]) throws -> [DeviceParse] {
        var devices: [DeviceParse] = []
        var offset = 0
        while offset < buffer.count {
            let (tag, newOffset) = try ProtobufWire.readVarint(buffer, offset: offset)
            offset = newOffset
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)

            if fieldNumber == 2, wireType == 2 {
                let (length, lengthOffset) = try ProtobufWire.readVarint(buffer, offset: offset)
                offset = lengthOffset
                let end = offset + Int(length)
                guard end <= buffer.count else { throw AppleWiFiPositioningError.truncatedProtobuf }
                devices.append(try parseWifiDevice(Array(buffer[offset..<end])))
                offset = end
            } else {
                offset = try ProtobufWire.skipField(buffer, offset: offset, wireType: wireType)
            }
        }
        return devices
    }

    private func parseWifiDevice(_ buffer: [UInt8]) throws -> DeviceParse {
        var offset = 0
        var device = DeviceParse()
        while offset < buffer.count {
            let (tag, newOffset) = try ProtobufWire.readVarint(buffer, offset: offset)
            offset = newOffset
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)

            if fieldNumber == 1, wireType == 2 {
                let (length, lengthOffset) = try ProtobufWire.readVarint(buffer, offset: offset)
                offset = lengthOffset
                let end = offset + Int(length)
                guard end <= buffer.count else { throw AppleWiFiPositioningError.truncatedProtobuf }
                device.bssid = String(bytes: buffer[offset..<end], encoding: .utf8)
                offset = end
            } else if fieldNumber == 2, wireType == 2 {
                let (length, lengthOffset) = try ProtobufWire.readVarint(buffer, offset: offset)
                offset = lengthOffset
                let end = offset + Int(length)
                guard end <= buffer.count else { throw AppleWiFiPositioningError.truncatedProtobuf }
                device.location = try parseLocation(Array(buffer[offset..<end]))
                offset = end
            } else {
                offset = try ProtobufWire.skipField(buffer, offset: offset, wireType: wireType)
            }
        }
        return device
    }

    private func parseLocation(_ buffer: [UInt8]) throws -> (latitude: Double, longitude: Double)? {
        var offset = 0
        var latitude: Int64?
        var longitude: Int64?

        while offset < buffer.count {
            let (tag, newOffset) = try ProtobufWire.readVarint(buffer, offset: offset)
            offset = newOffset
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)

            if wireType == 0 {
                let (value, next) = try ProtobufWire.readVarint(buffer, offset: offset)
                offset = next
                let signed = ProtobufWire.decodeSignedInt64(value)
                if fieldNumber == 1 { latitude = signed }
                if fieldNumber == 2 { longitude = signed }
            } else {
                offset = try ProtobufWire.skipField(buffer, offset: offset, wireType: wireType)
            }
        }

        guard let latitude, let longitude else { return nil }
        return (Double(latitude) / 1e8, Double(longitude) / 1e8)
    }

    static func normalizeBSSID(_ input: String) -> String? {
        let hex = input.lowercased().filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var parts: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            parts.append(String(hex[index..<next]))
            index = next
        }
        return parts.joined(separator: ":")
    }
}
