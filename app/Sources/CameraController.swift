import AppKit
import CoreMediaIO
import Foundation

enum CameraPreset: String, CaseIterable, Identifiable {
    case bawaan = "bawaan"
    case terang = "terang"
    case manual = "manual"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bawaan: return "Bawaan"
        case .terang: return "Terang"
        case .manual: return "Manual"
        }
    }

    var symbol: String {
        switch self {
        case .bawaan: return "camera"
        case .terang: return "sun.max.fill"
        case .manual: return "slider.horizontal.3"
        }
    }
}

struct CameraSettings: Codable, Equatable {
    var autoExposure: Bool = true
    var lowLight: Bool = true
    var exposure: Int = 312
    var backlight: Int = 8
    var brightness: Int = 30
    var gamma: Int = 135
    var gain: Int = 6
    var powerLine50Hz: Bool = true

    static let bawaan = CameraSettings(
        autoExposure: true,
        lowLight: false,
        exposure: 123,
        backlight: 3,
        brightness: 0,
        gamma: 120,
        gain: 4,
        powerLine50Hz: true
    )

    static let terang = CameraSettings(
        autoExposure: true,
        lowLight: true,
        exposure: 312,
        backlight: 8,
        brightness: 30,
        gamma: 135,
        gain: 6,
        powerLine50Hz: true
    )

    static let manual = CameraSettings(
        autoExposure: false,
        lowLight: true,
        exposure: 400,
        backlight: 6,
        brightness: 20,
        gamma: 130,
        gain: 6,
        powerLine50Hz: true
    )
}

@MainActor
final class CameraController: ObservableObject {
    @Published var found = false
    @Published var isRunning = false
    @Published var liveExposure: Int = 0
    @Published var statusMessage: String?

    // Hardware ranges discovered from UVC descriptors
    @Published var exposureRange: ClosedRange<Int> = 9...2500
    @Published var backlightRange: ClosedRange<Int> = 0...12
    @Published var brightnessRange: ClosedRange<Int> = -127...127
    @Published var gammaRange: ClosedRange<Int> = 90...150
    @Published var gainRange: ClosedRange<Int> = 4...8

    @Published var settings: CameraSettings {
        didSet { saveSettings() }
    }

    @Published var autoApply: Bool {
        didSet {
            UserDefaults.standard.set(autoApply, forKey: Keys.autoApply)
            if autoApply { applySaved(reason: "aktifkan") }
        }
    }

    private enum Keys {
        static let settings = "cameraSettingsV1"
        static let autoApply = "cameraAutoApplyV1"
        static let initialized = "cameraInitializedV1"
    }

    private var observedDevices: [CMIODeviceID] = []
    private var wakeObserver: NSObjectProtocol?
    private var lastRunningState = false

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Keys.settings),
           let decoded = try? JSONDecoder().decode(CameraSettings.self, from: data) {
            settings = decoded
        } else {
            settings = .terang
        }

        if defaults.object(forKey: Keys.autoApply) != nil {
            autoApply = defaults.bool(forKey: Keys.autoApply)
        } else {
            // Enable automatic low-light fix on first launch so dark webcam is fixed out of the box.
            autoApply = true
            defaults.set(true, forKey: Keys.autoApply)
        }

        refreshHardware(syncSettingsFromHardware: !defaults.bool(forKey: Keys.initialized))
        defaults.set(true, forKey: Keys.initialized)

        startObservingCMIO()
        observeWake()
        if autoApply && found {
            applySaved(reason: "start")
        }
    }

    var activePreset: CameraPreset? {
        if settings == .bawaan { return .bawaan }
        if settings == .terang { return .terang }
        if settings == .manual { return .manual }
        return nil
    }

    var summaryBadge: String {
        if !found { return "Tidak ada" }
        if isRunning { return "Aktif" }
        if !settings.autoExposure { return "Manual" }
        return settings.lowLight ? "Terang" : "Bawaan"
    }

    // MARK: Hardware read / write

    func refreshHardware(syncSettingsFromHardware: Bool = false) {
        var st = UVCCameraState()
        let ok = uvc_read_state(&st)
        found = ok && st.found
        guard found else { return }

        if st.hasExposure && st.exposureMax > st.exposureMin {
            exposureRange = Int(st.exposureMin)...Int(st.exposureMax)
            liveExposure = Int(st.exposure)
        }
        if st.hasBacklight && st.backlightMax > st.backlightMin {
            backlightRange = Int(st.backlightMin)...Int(st.backlightMax)
        }
        if st.hasBrightness && st.brightnessMax > st.brightnessMin {
            brightnessRange = Int(st.brightnessMin)...Int(st.brightnessMax)
        }
        if st.hasGamma && st.gammaMax > st.gammaMin {
            gammaRange = Int(st.gammaMin)...Int(st.gammaMax)
        }
        if st.hasGain && st.gainMax > st.gainMin {
            gainRange = Int(st.gainMin)...Int(st.gainMax)
        }

        if syncSettingsFromHardware && !autoApply {
            settings = CameraSettings(
                autoExposure: st.aeMode != 1,
                lowLight: st.aePriority != 0,
                exposure: clamp(Int(st.exposure), exposureRange),
                backlight: clamp(Int(st.backlight), backlightRange),
                brightness: clamp(Int(st.brightness), brightnessRange),
                gamma: clamp(Int(st.gamma), gammaRange),
                gain: clamp(Int(st.gain), gainRange),
                powerLine50Hz: st.powerLineFreq != 2
            )
        }

        updateRunningState()
    }

    func applyPreset(_ preset: CameraPreset) {
        switch preset {
        case .bawaan: settings = .bawaan
        case .terang: settings = .terang
        case .manual: settings = .manual
        }
        applySaved(reason: preset.title)
    }

    func setAutoExposure(_ enabled: Bool) {
        settings.autoExposure = enabled
        let kr = uvc_set_ae_mode(enabled ? 8 : 1)
        if !enabled {
            let v = clamp(settings.exposure, exposureRange)
            _ = uvc_set_exposure(UInt32(max(0, v)))
        } else {
            _ = uvc_set_ae_priority(settings.lowLight ? 1 : 0)
        }
        reportResult(kr)
        refreshHardware()
    }

    func setLowLight(_ enabled: Bool) {
        settings.lowLight = enabled
        let kr = uvc_set_ae_priority(enabled ? 1 : 0)
        reportResult(kr)
    }

    func setExposure(_ value: Int) {
        let v = clamp(value, exposureRange)
        settings.exposure = v
        if settings.autoExposure {
            settings.autoExposure = false
            _ = uvc_set_ae_mode(1)
        }
        let kr = uvc_set_exposure(UInt32(max(0, v)))
        liveExposure = v
        reportResult(kr)
    }

    func setBacklight(_ value: Int) {
        let v = clamp(value, backlightRange)
        settings.backlight = v
        reportResult(uvc_set_backlight(UInt16(max(0, v))))
    }

    func setBrightness(_ value: Int) {
        let v = clamp(value, brightnessRange)
        settings.brightness = v
        reportResult(uvc_set_brightness(Int16(clamping: v)))
    }

    func setGamma(_ value: Int) {
        let v = clamp(value, gammaRange)
        settings.gamma = v
        reportResult(uvc_set_gamma(UInt16(max(0, v))))
    }

    func setGain(_ value: Int) {
        let v = clamp(value, gainRange)
        settings.gain = v
        reportResult(uvc_set_gain(UInt16(max(0, v))))
    }

    func applySaved(reason: String) {
        let s = settings
        var lastErr: Int32 = 0

        func apply(_ kr: Int32) {
            if kr != 0 { lastErr = kr }
        }

        apply(uvc_set_ae_mode(s.autoExposure ? 8 : 1))
        apply(uvc_set_ae_priority(s.lowLight ? 1 : 0))
        if !s.autoExposure {
            let exp = clamp(s.exposure, exposureRange)
            apply(uvc_set_exposure(UInt32(max(0, exp))))
        }
        apply(uvc_set_backlight(UInt16(max(0, clamp(s.backlight, backlightRange)))))
        apply(uvc_set_brightness(Int16(clamping: clamp(s.brightness, brightnessRange))))
        apply(uvc_set_gamma(UInt16(max(0, clamp(s.gamma, gammaRange)))))
        apply(uvc_set_gain(UInt16(max(0, clamp(s.gain, gainRange)))))
        apply(uvc_set_power_line_freq(s.powerLine50Hz ? 1 : 2))

        if lastErr == 0 {
            statusMessage = nil
        } else {
            statusMessage = String(format: "UVC error 0x%08x", UInt32(bitPattern: lastErr))
        }
        refreshHardware()
    }

    private func reportResult(_ kr: Int32) {
        if kr == 0 {
            statusMessage = nil
        } else {
            statusMessage = String(format: "UVC error 0x%08x", UInt32(bitPattern: kr))
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Keys.settings)
        }
    }

    private func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }

    // MARK: CoreMediaIO camera-active observer (no Camera permission prompt)

    private func listCMIODevices() -> [CMIODeviceID] {
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<CMIODeviceID>.size
        var ids = [CMIODeviceID](repeating: 0, count: count)
        var used: UInt32 = 0
        let status = CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, size, &used, &ids)
        guard status == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIODeviceID>.size))
    }

    private func isAnyCameraRunning() -> Bool {
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        for dev in listCMIODevices() {
            var running: UInt32 = 0
            var used: UInt32 = 0
            if CMIOObjectGetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }

    private func updateRunningState() {
        let nowRunning = isAnyCameraRunning()
        let started = nowRunning && !lastRunningState
        lastRunningState = nowRunning
        isRunning = nowRunning

        if started && autoApply {
            // Re-apply shortly after stream initialization, as SunplusIT UVC firmware
            // often resets AE priority / PU registers when a video stream begins.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.applySaved(reason: "stream-start-1")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.applySaved(reason: "stream-start-2")
            }
        }
    }

    private func startObservingCMIO() {
        var devicesAddr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devicesAddr, DispatchQueue.main) { [weak self] _, _ in
            Task { @MainActor in
                self?.attachRunningListeners()
                self?.refreshHardware()
            }
        }
        attachRunningListeners()
    }

    private func attachRunningListeners() {
        var runAddr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        for dev in listCMIODevices() where !observedDevices.contains(dev) {
            observedDevices.append(dev)
            CMIOObjectAddPropertyListenerBlock(dev, &runAddr, DispatchQueue.main) { [weak self] _, _ in
                Task { @MainActor in
                    self?.updateRunningState()
                }
            }
        }
    }

    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                Task { @MainActor in
                    guard let self, self.autoApply else { return }
                    self.applySaved(reason: "wake")
                }
            }
        }
    }
}
