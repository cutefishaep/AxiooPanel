import SwiftUI

/// Compact popover shown from the menu bar icon.
struct PopoverView: View {
    @EnvironmentObject var model: PanelModel
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            stats
            Divider()
            profiles
            if let message = model.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            DisclosureGroup("Detail", isExpanded: $showDetails) {
                details.padding(.top, 6)
            }
            .font(.callout)
            footer
        }
        .padding(14)
        .frame(width: 300)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Axioo Panel").font(.headline)
            Spacer()
            if let profile = model.activeProfile {
                Label(profile.title, systemImage: profile.symbol)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.tint.opacity(0.15), in: Capsule())
            }
        }
    }

    // MARK: Stats

    private var stats: some View {
        HStack(spacing: 8) {
            Stat(symbol: "thermometer.medium",
                 value: model.cpu.map { String(format: "%.0f°C", $0.temperature) }
                    ?? model.panel?.cpuTempEC.map { "\($0)°C" } ?? "-")
            Stat(symbol: "bolt",
                 value: model.cpu.map { String(format: "%.1f W", $0.packagePower) } ?? "-")
            Stat(symbol: "waveform.path.ecg",
                 value: model.cpu.map { String(format: "%.1f GHz", $0.averageFrequencyGHz) } ?? "-")
            Stat(symbol: batterySymbol,
                 value: model.battery.map { "\($0.percent)%" } ?? "-")
        }
    }

    private var batterySymbol: String {
        guard let b = model.battery else { return "battery.0" }
        if b.isCharging || b.externalConnected { return "battery.100.bolt" }
        switch b.percent {
        case 76...: return "battery.100"
        case 51...75: return "battery.75"
        case 26...50: return "battery.50"
        case 11...25: return "battery.25"
        default: return "battery.0"
        }
    }

    // MARK: Profiles

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Profil Daya").font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(PowerProfile.allCases) { profile in
                    ProfileButton(profile: profile,
                                  selected: model.activeProfile == profile,
                                  enabled: model.panelSupportsProfiles && !model.busy) {
                        model.select(profile)
                    }
                }
            }
            if !model.panelSupportsProfiles {
                Text("Butuh AMDSleepFix.kext 2.1.1 di EFI, lalu reboot.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Toggle("Pertahankan profil", isOn: $model.keepProfile)
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!model.panelSupportsProfiles)
        }
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            Row(key: "Charger", value: chargerText)
            if let health = model.battery?.healthPercent { Row(key: "Kesehatan baterai", value: "\(health)%") }
            if let temp = model.battery?.temperature { Row(key: "Suhu baterai", value: String(format: "%.1f°C", temp)) }
            if let watts = model.battery?.powerWatts { Row(key: "Daya baterai", value: String(format: "%.1f W", watts)) }
            Row(key: "Firmware EC", value: model.panel?.ecVersion ?? "-")
            Row(key: "Fn Lock", value: model.panel?.fnLock.map { $0 ? "Aktif" : "Mati" } ?? "-")
            Row(key: "AMDSleepFix", value: model.panelDriverVersion ?? "tidak ada")
            Toggle("P-state otomatis (PPM)", isOn: Binding(
                get: { model.lowPowerPState },
                set: { model.setLowPowerPState($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(model.cpuDriverVersion == nil)
            if model.cpbSupported {
                Toggle("CPU Boost", isOn: Binding(
                    get: { model.cpbEnabled },
                    set: { model.setCPB($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Toggle("Buka saat login", isOn: $model.launchAtLogin)
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .font(.caption)
    }

    private var chargerText: String {
        if let b = model.battery {
            if b.isCharging { return "Mengisi" }
            return b.externalConnected ? "Terhubung" : "Tidak"
        }
        if let ac = model.panel?.acOnline { return ac ? "Terhubung" : "Tidak" }
        return "-"
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Text("Nilai daya dari tabel OEM (DSDT)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Keluar") { NSApp.terminate(nil) }
                .controlSize(.small)
        }
    }
}

// MARK: - Components

private struct Stat: View {
    let symbol: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ProfileButton: View {
    let profile: PowerProfile
    let selected: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: profile.symbol).font(.body)
                Text(profile.title).font(.caption2.weight(.semibold))
                Text(profile.shortDetail).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(selected ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .help("\(profile.title): \(profile.detail)")
    }
}

private struct Row: View {
    let key: String
    let value: String

    var body: some View {
        HStack {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
    }
}
