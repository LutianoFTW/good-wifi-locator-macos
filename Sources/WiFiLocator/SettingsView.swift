import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Settings")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            GroupBox("Location method") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(LocateMode.allCases) { mode in
                        Button {
                            model.locateMode = mode
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: model.locateMode == mode ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(mode.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("Optional Google Geolocation API key") {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("AIza…", text: $model.googleAPIKey)
                        .textFieldStyle(.roundedBorder)
                    Text("Used only in Internet Wi‑Fi mode. Leave empty to use Apple’s public Wi‑Fi positioning database over the internet. Reverse geocoding uses OpenStreetMap Nominatim.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            GroupBox("Notes") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Internet mode does not call Core Location for the position fix.")
                    Text("• macOS may still ask for Location permission so CoreWLAN can reveal SSID/BSSID values.")
                    Text("• Accurate online lookup requires BSSID (MAC) addresses from the scan.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 520, height: 460)
    }
}
