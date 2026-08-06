import SwiftUI
import MapKit
import CoreLocation

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var cameraPosition: MapCameraPosition = .automatic

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 420)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("Mode", selection: $model.locateMode) {
                    ForEach(LocateMode.allCases) { mode in
                        Text(mode == .internetWiFi ? "Internet Wi‑Fi" : "Location Services").tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minWidth: 260)

                Button {
                    Task { await model.scanAndLocate() }
                } label: {
                    Label("Scan & Locate", systemImage: "wifi")
                }
                .disabled(isBusy)
                .keyboardShortcut("r", modifiers: [.command])

                Button {
                    model.exportReport()
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(model.networks.isEmpty && model.location == nil)

                Button {
                    model.copyCoordinates()
                } label: {
                    Label("Copy Coordinates", systemImage: "doc.on.doc")
                }
                .disabled(model.location == nil)

                Button {
                    model.openInMaps()
                } label: {
                    Label("Open in Maps", systemImage: "map")
                }
                .disabled(model.location == nil)

                Button {
                    model.showSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
                .environmentObject(model)
        }
        .onChange(of: model.location?.latitude) { _, _ in
            updateCamera()
        }
        .onAppear {
            updateCamera()
        }
    }

    private var isBusy: Bool {
        switch model.phase {
        case .requestingPermission, .scanning, .locating:
            return true
        default:
            return false
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerCard
                .padding(16)

            Divider()

            if model.networks.isEmpty {
                emptyNetworks
            } else {
                List(selection: $model.selectedNetworkID) {
                    Section("Nearby Networks (\(model.networks.count))") {
                        ForEach(model.networks) { network in
                            NetworkRow(network: network)
                                .tag(network.id)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("WiFi Locator")
                        .font(.title3.weight(.semibold))
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if !model.bandCounts.isEmpty {
                HStack(spacing: 8) {
                    ForEach(model.bandCounts, id: \.0) { band, count in
                        Label("\(count) · \(band)", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
            }

            if let location = model.location {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: "%.6f, %.6f", location.latitude, location.longitude))
                        .font(.system(.body, design: .monospaced).weight(.medium))
                    Text(location.accuracyLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let place = location.placemarkDescription {
                        Text(place)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var emptyNetworks: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("No networks scanned yet")
                .font(.headline)
            Text("Press Scan & Locate to capture nearby access points. Default mode looks up BSSIDs in online Wi‑Fi databases (no Core Location fix).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("Scan & Locate") {
                Task { await model.scanAndLocate() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var detail: some View {
        ZStack(alignment: .bottom) {
            mapLayer
            notesBar
        }
    }

    @ViewBuilder
    private var mapLayer: some View {
        if let location = model.location {
            Map(position: $cameraPosition) {
                Annotation("Estimated Location", coordinate: location.coordinate) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.18))
                            .frame(
                                width: accuracyDiameter(for: location),
                                height: accuracyDiameter(for: location)
                            )
                        Image(systemName: "mappin.circle.fill")
                            .font(.title)
                            .foregroundStyle(Color.accentColor)
                            .shadow(radius: 2, y: 1)
                    }
                }
                MapCircle(center: location.coordinate, radius: max(location.horizontalAccuracy, 15))
                    .foregroundStyle(Color.accentColor.opacity(0.12))
                    .stroke(Color.accentColor.opacity(0.45), lineWidth: 1)
            }
            .mapStyle(.standard(elevation: .realistic))
        } else {
            ZStack {
                Map(initialPosition: .region(
                    MKCoordinateRegion(
                        center: CLLocationCoordinate2D(latitude: 20, longitude: 0),
                        span: MKCoordinateSpan(latitudeDelta: 80, longitudeDelta: 80)
                    )
                ))
                .disabled(true)
                .opacity(0.35)

                VStack(spacing: 10) {
                    Image(systemName: "location.magnifyingglass")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.accentColor)
                    Text(isBusy ? busyTitle : "Waiting for a location fix")
                        .font(.title2.weight(.semibold))
                    Text(model.statusMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var notesBar: some View {
        Group {
            if !model.notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Scan notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(model.notes.enumerated()), id: \.offset) { _, note in
                        Text("• \(note)")
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
            }
        }
    }

    private var statusLine: String {
        if let date = model.lastScanDate {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            return "Last scan \(formatter.localizedString(for: date, relativeTo: Date())) · \(model.statusMessage)"
        }
        return model.statusMessage
    }

    private var busyTitle: String {
        switch model.phase {
        case .requestingPermission: return "Requesting permission…"
        case .scanning: return "Scanning Wi‑Fi…"
        case .locating: return "Estimating location…"
        default: return "Working…"
        }
    }

    private func updateCamera() {
        guard let location = model.location else { return }
        let meters = max(location.horizontalAccuracy * 4, 250)
        cameraPosition = .region(
            MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: meters,
                longitudinalMeters: meters
            )
        )
    }

    private func accuracyDiameter(for location: LocationFix) -> CGFloat {
        let meters = max(location.horizontalAccuracy, 10)
        return CGFloat(min(max(meters / 2, 28), 120))
    }
}

struct NetworkRow: View {
    let network: WiFiNetwork

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SignalBars(quality: network.signalQuality)
                .frame(width: 18, height: 14)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 3) {
                Text(network.ssid)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(network.rssi) dBm")
                    Text("·")
                    Text("Ch \(network.channel)")
                    Text("·")
                    Text(network.band)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(network.security)
                    if let bssid = network.bssid {
                        Text("·")
                        Text(bssid)
                            .font(.system(.caption2, design: .monospaced))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Text(network.signalLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(signalColor)
        }
        .padding(.vertical, 2)
    }

    private var signalColor: Color {
        switch network.rssi {
        case -50...0: return .green
        case -60 ..< -50: return .mint
        case -70 ..< -60: return .orange
        default: return .red
        }
    }
}

struct SignalBars: View {
    let quality: Double

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(barColor(for: index))
                    .frame(width: 3, height: CGFloat(4 + index * 3))
            }
        }
    }

    private func barColor(for index: Int) -> Color {
        let threshold = Double(index + 1) / 4.0
        return quality >= threshold - 0.05 ? Color.accentColor : Color.secondary.opacity(0.25)
    }
}
