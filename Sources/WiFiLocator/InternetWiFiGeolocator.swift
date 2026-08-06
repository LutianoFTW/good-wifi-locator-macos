import Foundation

enum LocateMode: String, CaseIterable, Identifiable {
    case internetWiFi = "internet"
    case appleCoreLocation = "corelocation"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .internetWiFi: return "Internet Wi‑Fi databases"
        case .appleCoreLocation: return "Apple Location Services"
        }
    }

    var subtitle: String {
        switch self {
        case .internetWiFi:
            return "Uses scanned BSSIDs + public online Wi‑Fi location data (no Core Location fix)."
        case .appleCoreLocation:
            return "Uses macOS Location Services (Apple’s local Wi‑Fi / location stack)."
        }
    }
}

enum InternetGeolocationError: LocalizedError {
    case noBSSIDs
    case noMatches
    case googleHTTP(Int)
    case googleDecode

    var errorDescription: String? {
        switch self {
        case .noBSSIDs:
            return "No BSSID (MAC) values were captured. Online lookup needs BSSIDs from the Wi‑Fi scan."
        case .noMatches:
            return "Online Wi‑Fi databases did not return a position for these access points."
        case .googleHTTP(let code):
            return "Google Geolocation API error (\(code))."
        case .googleDecode:
            return "Could not decode Google Geolocation API response."
        }
    }
}

/// Estimates device position from scanned Wi‑Fi fingerprints using internet databases only.
actor InternetWiFiGeolocator {
    private let apple = AppleWiFiPositioning()

    func locate(networks: [WiFiNetwork], googleAPIKey: String?) async throws -> LocationFix {
        let withBSSID = networks.filter { $0.bssid != nil }
        guard !withBSSID.isEmpty else { throw InternetGeolocationError.noBSSIDs }

        // Prefer Google when a key is configured (JSON multilateration API).
        if let key = googleAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            if let fix = try? await locateWithGoogle(networks: withBSSID, apiKey: key) {
                return fix
            }
        }

        let resolved = try await apple.lookup(networks: withBSSID, includeNearby: true)
        let fix = try triangulate(resolved: resolved, requested: withBSSID)
        let place = await reverseGeocodeNominatim(latitude: fix.latitude, longitude: fix.longitude)
        return LocationFix(
            latitude: fix.latitude,
            longitude: fix.longitude,
            altitude: nil,
            horizontalAccuracy: fix.accuracy,
            verticalAccuracy: nil,
            timestamp: Date(),
            source: fix.source,
            placemarkDescription: place
        )
    }

    private struct Triangulation {
        let latitude: Double
        let longitude: Double
        let accuracy: Double
        let source: String
    }

    private func triangulate(resolved: [ResolvedAccessPoint], requested: [WiFiNetwork]) throws -> Triangulation {
        let requestedBSSIDs = Set(requested.compactMap { $0.bssid.flatMap(AppleWiFiPositioning.normalizeBSSID) })
        let rssiByBSSID: [String: Int] = Dictionary(
            uniqueKeysWithValues: requested.compactMap { net in
                guard let b = net.bssid.flatMap(AppleWiFiPositioning.normalizeBSSID) else { return nil }
                return (b, net.rssi)
            }
        )

        // Prefer APs we actually see; fall back to all resolved nearby APs.
        let primary = resolved.filter { requestedBSSIDs.contains($0.bssid) }
        let points = (primary.isEmpty ? resolved : primary).map { ap -> (lat: Double, lon: Double, weight: Double) in
            let rssi = rssiByBSSID[ap.bssid] ?? ap.rssi ?? -80
            return (ap.latitude, ap.longitude, weight(from: rssi))
        }.filter { $0.weight > 0 }

        guard !points.isEmpty else { throw InternetGeolocationError.noMatches }

        if points.count == 1 {
            return Triangulation(
                latitude: points[0].lat,
                longitude: points[0].lon,
                accuracy: 150,
                source: "Internet Wi‑Fi DB (Apple WPS · single AP)"
            )
        }

        // Weighted centroid on a unit sphere
        var x = 0.0, y = 0.0, z = 0.0, total = 0.0
        for p in points {
            let lat = p.lat * .pi / 180
            let lon = p.lon * .pi / 180
            let cosLat = cos(lat)
            x += cosLat * cos(lon) * p.weight
            y += cosLat * sin(lon) * p.weight
            z += sin(lat) * p.weight
            total += p.weight
        }
        x /= total; y /= total; z /= total
        let hyp = sqrt(x * x + y * y)
        let latitude = atan2(z, hyp) * 180 / .pi
        let longitude = atan2(y, x) * 180 / .pi

        // Rough accuracy from spread of contributing APs
        let distances = points.map { haversineMeters(lat1: latitude, lon1: longitude, lat2: $0.lat, lon2: $0.lon) }
        let mean = distances.reduce(0, +) / Double(distances.count)
        let accuracy = min(max(mean * 1.2, 25), 2000)

        return Triangulation(
            latitude: latitude,
            longitude: longitude,
            accuracy: accuracy,
            source: "Internet Wi‑Fi DB (Apple WPS · \(points.count) APs, RSSI-weighted)"
        )
    }

    private func weight(from rssi: Int) -> Double {
        let clamped = min(max(Double(rssi), -120), -5)
        return pow(10.0, clamped / 10.0)
    }

    private func haversineMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6_371_000.0
        let p1 = lat1 * .pi / 180
        let p2 = lat2 * .pi / 180
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(p1) * cos(p2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    // MARK: - Optional Google Geolocation API

    private struct GoogleRequest: Encodable {
        struct AP: Encodable {
            let macAddress: String
            let signalStrength: Int
            let channel: Int?
        }
        let considerIp: Bool
        let wifiAccessPoints: [AP]
    }

    private struct GoogleResponse: Decodable {
        struct Location: Decodable {
            let lat: Double
            let lng: Double
        }
        let location: Location
        let accuracy: Double
    }

    private func locateWithGoogle(networks: [WiFiNetwork], apiKey: String) async throws -> LocationFix {
        let aps: [GoogleRequest.AP] = networks.compactMap { net in
            guard let bssid = net.bssid.flatMap(AppleWiFiPositioning.normalizeBSSID) else { return nil }
            return .init(macAddress: bssid, signalStrength: net.rssi, channel: net.channel > 0 ? net.channel : nil)
        }
        guard aps.count >= 2 else { throw InternetGeolocationError.noBSSIDs }

        var components = URLComponents(string: "https://www.googleapis.com/geolocation/v1/geolocate")!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components.url else { throw InternetGeolocationError.googleDecode }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(GoogleRequest(considerIp: false, wifiAccessPoints: aps))

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw InternetGeolocationError.googleHTTP(-1) }
        guard (200..<300).contains(http.statusCode) else { throw InternetGeolocationError.googleHTTP(http.statusCode) }

        let decoded = try JSONDecoder().decode(GoogleResponse.self, from: data)
        let place = await reverseGeocodeNominatim(latitude: decoded.location.lat, longitude: decoded.location.lng)
        return LocationFix(
            latitude: decoded.location.lat,
            longitude: decoded.location.lng,
            altitude: nil,
            horizontalAccuracy: decoded.accuracy,
            verticalAccuracy: nil,
            timestamp: Date(),
            source: "Internet Wi‑Fi DB (Google Geolocation API · \(aps.count) APs)",
            placemarkDescription: place
        )
    }

    // MARK: - Nominatim (OpenStreetMap) reverse geocode — no API key

    private func reverseGeocodeNominatim(latitude: Double, longitude: Double) async -> String? {
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/reverse")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lon", value: String(longitude)),
            URLQueryItem(name: "zoom", value: "18"),
            URLQueryItem(name: "addressdetails", value: "1"),
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("WiFiLocator/1.0 (macOS; offline-friendly geolocation app)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            struct Nominatim: Decodable { let display_name: String? }
            return try JSONDecoder().decode(Nominatim.self, from: data).display_name
        } catch {
            return nil
        }
    }
}
