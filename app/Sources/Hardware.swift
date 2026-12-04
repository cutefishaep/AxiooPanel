import Foundation
import IOKit

/// OEM power profiles taken from the Axioo HYPE 5 AMD X3 DSDT table EC0.ITS0.
enum PowerProfile: Int, CaseIterable, Identifiable {
    case hemat = 1
    case seimbang = 2
    case performa = 3
    case turbo = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .hemat: return "Hemat"
        case .seimbang: return "Seimbang"
        case .performa: return "Performa"
        case .turbo: return "Turbo"
        }
    }

    var detail: String {
        switch self {
        case .hemat: return "10 W"
        case .seimbang: return "12 W"
        case .performa: return "15 W"
        case .turbo: return "15 W, boost 25-30 W"
        }
    }

    var shortDetail: String {
        switch self {
        case .hemat: return "10 W"
        case .seimbang: return "12 W"
        case .performa: return "15 W"
        case .turbo: return "30 W"
        }
    }

    var symbol: String {
        switch self {
        case .hemat: return "leaf.fill"
        case .seimbang: return "scalemass.fill"
        case .performa: return "speedometer"
        case .turbo: return "bolt.fill"
        }
    }
}

/// Mirrors `struct AxiooPanelStatus` in AMDSleepFix.kext (16 x UInt32).
struct PanelStatus {
    var ecFound: Bool
    var profile: PowerProfile?
    var acOnline: Bool?
    var cpuTempEC: Int?
    var fnLock: Bool?
    var touchpadLockRaw: UInt32?
    var ecVersion: String
    var lastResult: kern_return_t
    var applyCount: UInt32

    init?(words w: [UInt32]) {
        guard w.count >= 13, w[0] == 1 else { return nil }
        func valid(_ v: UInt32) -> UInt32? { v == 0xFFFF_FFFF ? nil : v }
        ecFound = w[1] == 1
        profile = PowerProfile(rawValue: Int(w[2]))
        acOnline = valid(w[3]).map { $0 & 1 == 1 }
        cpuTempEC = valid(w[4]).map { Int($0) }
        fnLock = valid(w[5]).map { $0 == 1 }
        touchpadLockRaw = valid(w[6])
        let parts = [w[7], w[8], w[9], w[10]].map { valid($0).map { String(format: "%02X", $0) } ?? "--" }
        ecVersion = parts.joined(separator: ".")
        lastResult = kern_return_t(bitPattern: w[11])
        applyCount = w[12]
    }
}

struct CPUStats {
    var packagePower: Double
    var temperature: Double
    var averageFrequencyGHz: Double
    var maxFrequencyGHz: Double
    var physicalCores: Int
}

struct BatteryInfo {
    var percent: Int
    var isCharging: Bool
    var externalConnected: Bool
    var cycleCount: Int?
    var healthPercent: Int?
    var temperature: Double?
    var designCapacity: Int?
    var maxCapacity: Int?
    var powerWatts: Double?
}

enum HardwareReader {
    static let panel = IOUserClientConnection(serviceClass: "AMDSleepFix")
    static let cpu = IOUserClientConnection(serviceClass: "AMDRyzenCPUPowerManagement")

    // MARK: AMDSleepFix (Axioo Panel user client)

    static func readPanelStatus() -> PanelStatus? {
        var words = [UInt32](repeating: 0, count: 16)
        let (kr, _, _) = words.withUnsafeMutableBytes { buf in
            panel.call(0, structOutput: buf.baseAddress, structOutputSize: buf.count)
        }
        guard kr == KERN_SUCCESS else { return nil }
        return PanelStatus(words: words)
    }

    static func applyProfile(_ profile: PowerProfile) -> kern_return_t {
        panel.call(1, scalarInput: [UInt64(profile.rawValue)]).0
    }

    // MARK: AMDRyzenCPUPowerManagement user client

    static func readCPUStats() -> CPUStats? {
        var floats = [Float](repeating: 0, count: 64)
        let (kr, scalars, size) = floats.withUnsafeMutableBytes { buf in
            cpu.call(4, structOutput: buf.baseAddress, structOutputSize: buf.count, scalarOutputCount: 1)
        }
        guard kr == KERN_SUCCESS, let cores = scalars.first, cores > 0 else { return nil }
        let count = min(Int(cores), (size / MemoryLayout<Float>.size) - 3, 61)
        guard count > 0 else { return nil }
        let freqs = floats[3..<(3 + count)].map { Double($0) }.filter { $0 > 0 }
        let avg = freqs.isEmpty ? 0 : freqs.reduce(0, +) / Double(freqs.count)
        return CPUStats(packagePower: Double(floats[0]),
                        temperature: Double(floats[1]),
                        averageFrequencyGHz: avg / 1000.0,
                        maxFrequencyGHz: (freqs.max() ?? 0) / 1000.0,
                        physicalCores: count)
    }

    static func readCPB() -> (supported: Bool, enabled: Bool)? {
        var values = [UInt64](repeating: 0, count: 2)
        let (kr, _, _) = values.withUnsafeMutableBytes { buf in
            cpu.call(11, structOutput: buf.baseAddress, structOutputSize: buf.count)
        }
        guard kr == KERN_SUCCESS else { return nil }
        return (values[0] != 0, values[1] != 0)
    }

    static func setCPB(_ enabled: Bool) -> kern_return_t {
        cpu.call(12, scalarInput: [enabled ? 1 : 0]).0
    }

    static func readLowPowerPState() -> Bool? {
        var value: UInt64 = 0
        let (kr, _, _) = withUnsafeMutableBytes(of: &value) { buf in
            cpu.call(13, structOutput: buf.baseAddress, structOutputSize: buf.count)
        }
        guard kr == KERN_SUCCESS else { return nil }
        return value != 0
    }

    static func setLowPowerPState(_ enabled: Bool) -> kern_return_t {
        cpu.call(14, scalarInput: [enabled ? 1 : 0]).0
    }

    // MARK: Battery (AppleSmartBattery via SMCBatteryManager)

    static func readBattery() -> BatteryInfo? {
        guard let p = registryProperties(forClass: "AppleSmartBattery") else { return nil }
        func int(_ key: String) -> Int? { (p[key] as? NSNumber)?.intValue }
        let batteryData = p["BatteryData"] as? [String: Any]
        let current = int("AppleRawCurrentCapacity") ?? int("CurrentCapacity") ?? 0
        let maxCap = int("AppleRawMaxCapacity") ?? int("MaxCapacity") ?? 0
        var percent: Int
        if let soc = (batteryData?["StateOfCharge"] as? NSNumber)?.intValue, (0...100).contains(soc) {
            percent = soc
        } else if maxCap > 100 {
            percent = Int((Double(current) / Double(maxCap) * 100).rounded())
        } else {
            percent = current
        }
        percent = min(100, max(0, percent))
        let design = int("DesignCapacity")
        let rawMax = maxCap > 100 ? maxCap : nil
        var health: Int?
        if let d = design, d > 0, let m = rawMax {
            health = min(100, Int((Double(m) / Double(d) * 100).rounded()))
        }
        var temp: Double?
        if let t = int("Temperature"), t > 0 { temp = Double(t) / 100.0 }
        var watts: Double?
        if let mv = int("Voltage"), let ma = int("InstantAmperage") ?? int("Amperage") {
            var signedMA = ma
            if signedMA > 0x7FFF_FFFF { signedMA -= 0x1_0000_0000 }
            if signedMA > 0x7FFF { signedMA -= 0x1_0000 }
            // Values above 10 A are EC placeholders, not real current.
            if abs(signedMA) > 0 && abs(signedMA) <= 10_000 {
                watts = abs(Double(mv) * Double(signedMA)) / 1_000_000.0
            }
        }
        let cycles = int("CycleCount")
        return BatteryInfo(percent: percent,
                           isCharging: (p["IsCharging"] as? Bool) ?? false,
                           externalConnected: (p["ExternalConnected"] as? Bool) ?? false,
                           cycleCount: (cycles ?? 0) > 0 ? cycles : nil,
                           healthPercent: health,
                           temperature: temp,
                           designCapacity: design,
                           maxCapacity: rawMax,
                           powerWatts: watts)
    }

    static func kextVersion(forClass className: String) -> String? {
        guard let p = registryProperties(forClass: className) else { return nil }
        if let v = p["Version"] as? String { return v }
        if let v = p["CFBundleVersion"] as? String { return v }
        return "terpasang"
    }
}
