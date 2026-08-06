import Foundation
import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var phase: AppPhase = .idle
    @Published var networks: [WiFiNetwork] = []
    @Published var location: LocationFix?
    @Published var notes: [String] = []
    @Published var selectedNetworkID: String?
    @Published var lastScanDate: Date?
    @Published var statusMessage: String = "Ready to scan nearby Wi‑Fi and estimate your location."

    let locationService = LocationService()
    private let scanner = WiFiScanner()

    var strongestNetwork: WiFiNetwork? {
        networks.first
    }

    var bandCounts: [(String, Int)] {
        let grouped = Dictionary(grouping: networks, by: \.band)
        return ["2.4 GHz", "5 GHz", "6 GHz", "Unknown"].compactMap { band in
            guard let count = grouped[band]?.count, count > 0 else { return nil }
            return (band, count)
        }
    }

    func scanAndLocate() async {
        notes = []
        phase = .requestingPermission
        statusMessage = "Requesting Location Services permission…"

        await locationService.requestAuthorizationIfNeeded()
        try? await Task.sleep(nanoseconds: 350_000_000)

        phase = .scanning
        statusMessage = "Scanning nearby Wi‑Fi access points…"

        do {
            // CoreWLAN must run in an app GUI context; keep on main actor.
            let scanned = try scanner.scan()
            networks = scanned
            lastScanDate = Date()

            if scanned.isEmpty {
                notes.append("No networks returned. Ensure Wi‑Fi is on and Location Services are allowed for WiFi Locator.")
            } else {
                let withBSSID = scanned.filter { $0.bssid != nil }.count
                if withBSSID == 0 {
                    notes.append("BSSID values may be unavailable to third‑party apps on this macOS version. Location still uses Apple’s Wi‑Fi database via Core Location.")
                } else {
                    notes.append("Captured \(withBSSID) BSSID(s) for fingerprinting context.")
                }
                notes.append("Found \(scanned.count) access point(s). Strongest: \(scanned[0].ssid) at \(scanned[0].rssi) dBm.")
            }
        } catch {
            networks = []
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
            notes.append(error.localizedDescription)
            return
        }

        phase = .locating
        statusMessage = "Estimating location from Wi‑Fi environment…"

        do {
            let fix = try await locationService.locate()
            location = fix
            phase = .ready
            statusMessage = "Location estimated to \(fix.accuracyLabel.lowercased())."
            notes.append("Location source: \(fix.source). Accuracy ±\(Int(max(fix.horizontalAccuracy, 0))) m.")
            if let place = fix.placemarkDescription {
                notes.append("Address: \(place)")
            }
        } catch {
            location = nil
            phase = .ready
            statusMessage = "Wi‑Fi scan complete. Location unavailable: \(error.localizedDescription)"
            notes.append(error.localizedDescription)
        }
    }

    func exportReport() {
        let report = ScanReport(
            scannedAt: lastScanDate ?? Date(),
            networks: networks,
            location: location,
            notes: notes
        )

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "wifi-location-report.json"
        panel.canCreateDirectories = true
        panel.title = "Export Scan Report"

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(report)
            try data.write(to: url, options: .atomic)
            statusMessage = "Report saved to \(url.lastPathComponent)."
        } catch {
            statusMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    func copyCoordinates() {
        guard let location else { return }
        let text = String(format: "%.6f, %.6f", location.latitude, location.longitude)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusMessage = "Copied coordinates: \(text)"
    }

    func openInMaps() {
        guard let location else { return }
        let urlString = String(
            format: "https://maps.apple.com/?ll=%.6f,%.6f&q=Estimated%%20Location",
            location.latitude,
            location.longitude
        )
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
