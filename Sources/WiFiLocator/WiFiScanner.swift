import Foundation
import CoreWLAN

/// Scans nearby Wi‑Fi access points via CoreWLAN.
/// On macOS Sonoma+, Location TCC authorization is often required for SSID/BSSID.
final class WiFiScanner {
    enum ScanError: LocalizedError {
        case noInterface
        case scanFailed(String)
        case locationRequired

        var errorDescription: String? {
            switch self {
            case .noInterface:
                return "No Wi‑Fi interface found on this Mac."
            case .scanFailed(let message):
                return "Wi‑Fi scan failed: \(message)"
            case .locationRequired:
                return "Location Services must be allowed to read Wi‑Fi network names."
            }
        }
    }

    func scan() throws -> [WiFiNetwork] {
        let client = CWWiFiClient.shared()
        guard let interface = client.interface() else {
            throw ScanError.noInterface
        }

        let networks: Set<CWNetwork>
        do {
            networks = try interface.scanForNetworks(withSSID: nil)
        } catch {
            throw ScanError.scanFailed(error.localizedDescription)
        }

        let mapped = networks.compactMap { network -> WiFiNetwork? in
            let ssid = network.ssid ?? ""
            let bssid = network.bssid
            // Skip completely empty entries (can happen before location auth)
            if ssid.isEmpty && (bssid == nil || bssid?.isEmpty == true) {
                return nil
            }

            let channelNumber = Int(network.wlanChannel?.channelNumber ?? 0)
            let band = Self.bandLabel(for: channelNumber, channel: network.wlanChannel)
            let width = Self.widthLabel(for: network.wlanChannel)
            let security = Self.securityLabel(for: network)
            let noise = network.noiseMeasurement == 0 ? nil : Int(network.noiseMeasurement)

            return WiFiNetwork(
                ssid: ssid.isEmpty ? "(Hidden Network)" : ssid,
                bssid: bssid,
                rssi: Int(network.rssiValue),
                channel: channelNumber,
                band: band,
                channelWidth: width,
                security: security,
                isIBSS: network.ibss,
                noise: noise
            )
        }

        return mapped.sorted { lhs, rhs in
            if lhs.rssi != rhs.rssi { return lhs.rssi > rhs.rssi }
            return lhs.ssid.localizedCaseInsensitiveCompare(rhs.ssid) == .orderedAscending
        }
    }

    private static func bandLabel(for channel: Int, channel wlanChannel: CWChannel?) -> String {
        if let band = wlanChannel?.channelBand {
            switch band {
            case .band2GHz: return "2.4 GHz"
            case .band5GHz: return "5 GHz"
            case .band6GHz: return "6 GHz"
            case .bandUnknown: break
            @unknown default: break
            }
        }
        switch channel {
        case 1...14: return "2.4 GHz"
        case 15...199: return "5 GHz"
        case 200...233: return "6 GHz"
        default: return "Unknown"
        }
    }

    private static func widthLabel(for channel: CWChannel?) -> String {
        guard let width = channel?.channelWidth else { return "—" }
        switch width {
        case .width20MHz: return "20 MHz"
        case .width40MHz: return "40 MHz"
        case .width80MHz: return "80 MHz"
        case .width160MHz: return "160 MHz"
        case .widthUnknown: return "—"
        @unknown default: return "—"
        }
    }

    private static func securityLabel(for network: CWNetwork) -> String {
        // supportsSecurity is the public API; probe common modes.
        if network.supportsSecurity(.wpa3Personal) || network.supportsSecurity(.wpa3Enterprise) {
            return "WPA3"
        }
        if network.supportsSecurity(.wpa2Personal) || network.supportsSecurity(.wpa2Enterprise) {
            return "WPA2"
        }
        if network.supportsSecurity(.wpaPersonal) || network.supportsSecurity(.wpaEnterprise) {
            return "WPA"
        }
        if network.supportsSecurity(.dynamicWEP) || network.supportsSecurity(CWSecurity(rawValue: 1)!) {
            return "WEP"
        }
        if network.supportsSecurity(.none) {
            return "Open"
        }
        return "Unknown"
    }
}
