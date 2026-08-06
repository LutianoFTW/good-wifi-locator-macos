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
    @Published var statusMessage: String = "Ready to scan Wi‑Fi and estimate location from online databases."
    @Published var locateMode: LocateMode {
        didSet { UserDefaults.standard.set(locateMode.rawValue, forKey: "locateMode") }
    }
    @Published var googleAPIKey: String {
        didSet { UserDefaults.standard.set(googleAPIKey, forKey: "googleAPIKey") }
    }
    @Published var showSettings = false

    let locationService = LocationService()
    private let scanner = WiFiScanner()
    private let internetGeolocator = InternetWiFiGeolocator()

    init() {
        let storedMode = UserDefaults.standard.string(forKey: "locateMode") ?? LocateMode.internetWiFi.rawValue
        locateMode = LocateMode(rawValue: storedMode) ?? .internetWiFi
        googleAPIKey = UserDefaults.standard.string(forKey: "googleAPIKey") ?? ""
    }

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
        location = nil

        // Only request macOS Location Services when needed:
        // - Core Location locate mode, or
        // - macOS may require it to reveal SSID/BSSID in the scan (TCC), not for our internet fix.
        let needsLocationPrompt = locateMode == .appleCoreLocation
        if needsLocationPrompt {
            phase = .requestingPermission
            statusMessage = "Requesting Location Services permission…"
            await locationService.requestAuthorizationIfNeeded()
            try? await Task.sleep(nanoseconds: 350_000_000)
        }

        phase = .scanning
        statusMessage = "Scanning nearby Wi‑Fi access points…"

        do {
            var scanned = try scanner.scan()
            // If SSIDs/BSSIDs are redacted, ask for Location TCC once so CoreWLAN can return identifiers.
            // This still does not use Core Location for the internet-mode position fix.
            let missingIdentifiers = scanned.isEmpty || scanned.allSatisfy { $0.bssid == nil }
            if missingIdentifiers, locateMode == .internetWiFi {
                notes.append("Wi‑Fi identifiers look empty. macOS often requires Location permission only to reveal SSID/BSSID — not for the online location estimate.")
                phase = .requestingPermission
                statusMessage = "Requesting permission to read Wi‑Fi identifiers…"
                await locationService.requestAuthorizationIfNeeded()
                try? await Task.sleep(nanoseconds: 400_000_000)
                scanned = (try? scanner.scan()) ?? scanned
            }

            networks = scanned
            lastScanDate = Date()

            if scanned.isEmpty {
                notes.append("No networks returned. Ensure Wi‑Fi is on. On macOS Sonoma+, allow Location access so CoreWLAN can return network names/BSSIDs.")
            } else {
                let withBSSID = scanned.filter { $0.bssid != nil }.count
                if withBSSID == 0 {
                    notes.append("No BSSIDs available. Online Wi‑Fi geolocation needs BSSID (MAC) values; third‑party apps sometimes receive nil BSSIDs on newer macOS.")
                } else {
                    notes.append("Captured \(withBSSID) BSSID(s) for online fingerprint lookup.")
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
        switch locateMode {
        case .internetWiFi:
            statusMessage = "Looking up BSSIDs in online Wi‑Fi location databases…"
            await locateViaInternet()
        case .appleCoreLocation:
            statusMessage = "Estimating location via Apple Location Services…"
            await locateViaCoreLocation()
        }
    }

    private func locateViaInternet() async {
        do {
            let key = googleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let fix = try await internetGeolocator.locate(
                networks: networks,
                googleAPIKey: key.isEmpty ? nil : key
            )
            location = fix
            phase = .ready
            statusMessage = "Location estimated to \(fix.accuracyLabel.lowercased()) via internet Wi‑Fi data."
            notes.append("Location source: \(fix.source). Accuracy ±\(Int(max(fix.horizontalAccuracy, 0))) m.")
            if let place = fix.placemarkDescription {
                notes.append("Address: \(place)")
            }
        } catch {
            location = nil
            phase = .ready
            statusMessage = "Wi‑Fi scan complete. Online location unavailable: \(error.localizedDescription)"
            notes.append(error.localizedDescription)
            if googleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notes.append("Tip: add an optional Google Geolocation API key in Settings for another online provider.")
            }
        }
    }

    private func locateViaCoreLocation() async {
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
