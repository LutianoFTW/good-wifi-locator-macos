import Foundation
import CoreLocation

/// Uses Core Location — on MacBooks without GPS this is driven primarily by
/// Apple's crowdsourced Wi‑Fi access-point database, which is the most accurate
/// location signal available to third-party apps on macOS.
@MainActor
final class LocationService: NSObject, ObservableObject {
    enum LocationError: LocalizedError {
        case denied
        case restricted
        case unavailable
        case timedOut
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .denied:
                return "Location access denied. Enable it in System Settings → Privacy & Security → Location Services."
            case .restricted:
                return "Location Services are restricted on this Mac."
            case .unavailable:
                return "Location Services are turned off. Enable them in System Settings."
            case .timedOut:
                return "Timed out waiting for a location fix."
            case .failed(let message):
                return message
            }
        }
    }

    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var lastFix: LocationFix?

    private let manager = CLLocationManager()
    private var locationContinuation: CheckedContinuation<CLLocation, Error>?
    private var authContinuation: CheckedContinuation<Void, Never>?
    private let geocoder = CLGeocoder()

    override init() {
        authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
    }

    var isAuthorized: Bool {
        switch authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            return true
        default:
            return false
        }
    }

    func requestAuthorizationIfNeeded() async {
        authorizationStatus = manager.authorizationStatus
        guard authorizationStatus == .notDetermined else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.authContinuation = continuation
            manager.requestWhenInUseAuthorization()
            // Ensure we never hang if the system swallows the prompt.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                if let authContinuation = self.authContinuation {
                    self.authContinuation = nil
                    authContinuation.resume()
                }
            }
        }
        authorizationStatus = manager.authorizationStatus
    }

    func locate(timeout: TimeInterval = 20) async throws -> LocationFix {
        authorizationStatus = manager.authorizationStatus

        if authorizationStatus == .notDetermined {
            await requestAuthorizationIfNeeded()
            let deadline = Date().addingTimeInterval(20)
            while manager.authorizationStatus == .notDetermined, Date() < deadline {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            authorizationStatus = manager.authorizationStatus
        }

        switch authorizationStatus {
        case .denied:
            throw LocationError.denied
        case .restricted:
            throw LocationError.restricted
        case .notDetermined:
            throw LocationError.denied
        default:
            break
        }

        guard CLLocationManager.locationServicesEnabled() else {
            throw LocationError.unavailable
        }

        let location: CLLocation = try await withThrowingTaskGroup(of: CLLocation.self) { group in
            group.addTask { @MainActor in
                try await self.requestLocationOnce()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw LocationError.timedOut
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }

        let place = await reverseGeocode(location)
        let fix = LocationFix(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.verticalAccuracy >= 0 ? location.altitude : nil,
            horizontalAccuracy: location.horizontalAccuracy,
            verticalAccuracy: location.verticalAccuracy >= 0 ? location.verticalAccuracy : nil,
            timestamp: location.timestamp,
            source: "Core Location (Wi‑Fi / Apple location services)",
            placemarkDescription: place
        )
        lastFix = fix
        return fix
    }

    private func requestLocationOnce() async throws -> CLLocation {
        if let existing = locationContinuation {
            locationContinuation = nil
            existing.resume(throwing: LocationError.failed("Location request superseded."))
        }

        return try await withCheckedThrowingContinuation { continuation in
            self.locationContinuation = continuation
            manager.requestLocation()
        }
    }

    private func reverseGeocode(_ location: CLLocation) async -> String? {
        await withCheckedContinuation { continuation in
            geocoder.cancelGeocode()
            geocoder.reverseGeocodeLocation(location) { placemarks, _ in
                guard let p = placemarks?.first else {
                    continuation.resume(returning: nil)
                    return
                }
                var parts: [String] = []
                if let name = p.name { parts.append(name) }
                if let thoroughfare = p.thoroughfare {
                    let number = p.subThoroughfare.map { "\($0) " } ?? ""
                    let street = "\(number)\(thoroughfare)"
                    if !parts.contains(where: { $0.localizedCaseInsensitiveContains(thoroughfare) }) {
                        parts.append(street)
                    }
                }
                if let city = p.locality { parts.append(city) }
                if let region = p.administrativeArea { parts.append(region) }
                if let postal = p.postalCode { parts.append(postal) }
                if let country = p.country { parts.append(country) }
                var seen = Set<String>()
                let unique = parts.filter { seen.insert($0).inserted }
                continuation.resume(returning: unique.joined(separator: ", "))
            }
        }
    }
}

extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.authorizationStatus = manager.authorizationStatus
            if manager.authorizationStatus != .notDetermined, let authContinuation {
                self.authContinuation = nil
                authContinuation.resume()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last else { return }
            if let locationContinuation {
                self.locationContinuation = nil
                locationContinuation.resume(returning: location)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if let locationContinuation {
                self.locationContinuation = nil
                locationContinuation.resume(throwing: LocationError.failed(error.localizedDescription))
            }
        }
    }
}
