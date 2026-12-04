import AppKit
import Foundation
import IOKit.ps
import ServiceManagement
import SwiftUI

@MainActor
final class PanelModel: ObservableObject {
    @Published var cpu: CPUStats?
    @Published var panel: PanelStatus?
    @Published var battery: BatteryInfo?
    @Published var cpbSupported = false
    @Published var cpbEnabled = false
    @Published var lowPowerPState = false
    @Published var panelDriverVersion: String?
    @Published var cpuDriverVersion: String?
    @Published var message: String?
    @Published var busy = false

    @Published var keepProfile: Bool {
        didSet {
            UserDefaults.standard.set(keepProfile, forKey: Keys.keepProfile)
            if keepProfile { reapplyIfNeeded(reason: "aktifkan") }
        }
    }

    @Published var launchAtLogin: Bool {
        didSet { updateLoginItem() }
    }

    private(set) var desiredProfile: PowerProfile? {
        didSet { UserDefaults.standard.set(desiredProfile?.rawValue ?? 0, forKey: Keys.desiredProfile) }
    }

    private enum Keys {
        static let keepProfile = "keepProfile"
        static let desiredProfile = "desiredProfile"
    }

    private var refreshTimer: Timer?
    private var reapplyTimer: Timer?
    private var powerSourceLoop: CFRunLoopSource?
    private var wakeObserver: NSObjectProtocol?

    init() {
        keepProfile = UserDefaults.standard.bool(forKey: Keys.keepProfile)
        launchAtLogin = SMAppService.mainApp.status == .enabled
        desiredProfile = PowerProfile(rawValue: UserDefaults.standard.integer(forKey: Keys.desiredProfile))
        panelDriverVersion = HardwareReader.kextVersion(forClass: "AMDSleepFix")
        cpuDriverVersion = HardwareReader.kextVersion(forClass: "AMDRyzenCPUPowerManagement")
        refresh()
        startTimers()
        observePowerEvents()
        reapplyIfNeeded(reason: "start")
    }

    var activeProfile: PowerProfile? { panel?.profile }

    var panelSupportsProfiles: Bool {
        guard let v = panelDriverVersion else { return false }
        return v.compare("2.1.1", options: .numeric) != .orderedAscending
    }

    // MARK: Refresh

    func refresh() {
        cpu = HardwareReader.readCPUStats()
        panel = HardwareReader.readPanelStatus()
        battery = HardwareReader.readBattery()
        if let cpb = HardwareReader.readCPB() {
            cpbSupported = cpb.supported
            cpbEnabled = cpb.enabled
        }
        if let lp = HardwareReader.readLowPowerPState() {
            lowPowerPState = lp
        }
    }

    private func startTimers() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        reapplyTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reapplyIfNeeded(reason: "berkala") }
        }
    }

    private func observePowerEvents() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                Task { @MainActor in self?.reapplyIfNeeded(reason: "bangun dari sleep") }
            }
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let model = Unmanaged<PanelModel>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                Task { @MainActor in model.reapplyIfNeeded(reason: "sumber daya berubah") }
            }
        }, context)?.takeRetainedValue() {
            powerSourceLoop = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    // MARK: Actions

    func select(_ profile: PowerProfile) {
        desiredProfile = profile
        apply(profile, quiet: false)
    }

    private func apply(_ profile: PowerProfile, quiet: Bool) {
        busy = true
        let result = HardwareReader.applyProfile(profile)
        busy = false
        if result == KERN_SUCCESS {
            if !quiet { message = "Profil \(profile.title) (\(profile.detail)) diterapkan" }
        } else {
            message = "Gagal menerapkan profil: \(ioReturnDescription(result))"
        }
        refresh()
    }

    func reapplyIfNeeded(reason: String) {
        guard keepProfile, panelSupportsProfiles, let desired = desiredProfile else { return }
        apply(desired, quiet: true)
    }

    func setCPB(_ enabled: Bool) {
        let result = HardwareReader.setCPB(enabled)
        if result != KERN_SUCCESS {
            message = "Gagal mengubah CPU Boost: \(ioReturnDescription(result))"
        }
        refresh()
    }

    func setLowPowerPState(_ enabled: Bool) {
        let result = HardwareReader.setLowPowerPState(enabled)
        if result != KERN_SUCCESS {
            message = "Gagal mengubah mode P-state: \(ioReturnDescription(result))"
        }
        refresh()
    }

    private func updateLoginItem() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = "Login item: \(error.localizedDescription)"
        }
    }
}
