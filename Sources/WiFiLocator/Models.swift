import Foundation
import CoreLocation

struct WiFiNetwork: Identifiable, Hashable, Codable {
    var id: String { bssid ?? "\(ssid)-\(channel)-\(rssi)" }
    let ssid: String
    let bssid: String?
    let rssi: Int
    let channel: Int
    let band: String
    let channelWidth: String
    let security: String
    let isIBSS: Bool
    let noise: Int?

    var signalQuality: Double {
        // Map typical RSSI (-100...-30) to 0...1
        let clamped = min(max(Double(rssi), -100), -30)
        return (clamped + 100) / 70
    }

    var signalLabel: String {
        switch rssi {
        case -50...0: return "Excellent"
        case -60 ..< -50: return "Good"
        case -70 ..< -60: return "Fair"
        case -80 ..< -70: return "Weak"
        default: return "Poor"
        }
    }
}

struct LocationFix: Codable {
    let latitude: Double
    let longitude: Double
    let altitude: Double?
    let horizontalAccuracy: Double
    let verticalAccuracy: Double?
    let timestamp: Date
    let source: String
    let placemarkDescription: String?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var accuracyLabel: String {
        if horizontalAccuracy < 0 {
            return "Unknown"
        }
        if horizontalAccuracy <= 10 {
            return "High (±\(Int(horizontalAccuracy)) m)"
        }
        if horizontalAccuracy <= 50 {
            return "Medium (±\(Int(horizontalAccuracy)) m)"
        }
        return "Low (±\(Int(horizontalAccuracy)) m)"
    }
}

struct ScanReport: Codable {
    let scannedAt: Date
    let networks: [WiFiNetwork]
    let location: LocationFix?
    let notes: [String]
}

enum AppPhase: Equatable {
    case idle
    case requestingPermission
    case scanning
    case locating
    case ready
    case failed(String)
}
