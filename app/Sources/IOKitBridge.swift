import Foundation
import IOKit

/// Thin wrapper around an IOKit user client connection.
final class IOUserClientConnection {
    let serviceClass: String
    private var connect: io_connect_t = 0

    init(serviceClass: String) {
        self.serviceClass = serviceClass
    }

    deinit {
        close()
    }

    var isOpen: Bool { connect != 0 }

    var serviceExists: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(serviceClass))
        guard service != 0 else { return false }
        IOObjectRelease(service)
        return true
    }

    @discardableResult
    func open() -> kern_return_t {
        if connect != 0 { return KERN_SUCCESS }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(serviceClass))
        guard service != 0 else { return kIOReturnNotFound }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &handle)
        if kr == KERN_SUCCESS {
            connect = handle
        }
        return kr
    }

    func close() {
        if connect != 0 {
            IOServiceClose(connect)
            connect = 0
        }
    }

    /// Calls an external method with scalar inputs and an optional output structure.
    func call(_ selector: UInt32,
              scalarInput: [UInt64] = [],
              structOutput: UnsafeMutableRawPointer? = nil,
              structOutputSize: Int = 0,
              scalarOutputCount: Int = 0) -> (kern_return_t, [UInt64], Int) {
        let openResult = open()
        guard openResult == KERN_SUCCESS else { return (openResult, [], 0) }

        var scalarOut = [UInt64](repeating: 0, count: max(scalarOutputCount, 1))
        var scalarOutCount = UInt32(scalarOutputCount)
        var outSize = structOutput != nil ? structOutputSize : 0

        let kr: kern_return_t = scalarInput.withUnsafeBufferPointer { inBuf in
            scalarOut.withUnsafeMutableBufferPointer { outBuf in
                IOConnectCallMethod(connect, selector,
                                    inBuf.baseAddress, UInt32(scalarInput.count),
                                    nil, 0,
                                    outBuf.baseAddress, &scalarOutCount,
                                    structOutput, &outSize)
            }
        }

        if kr == MACH_SEND_INVALID_DEST || kr == kIOReturnNotAttached {
            // Service was restarted; reconnect on next call.
            close()
        }
        return (kr, Array(scalarOut.prefix(Int(scalarOutCount))), outSize)
    }
}

/// Reads IORegistry properties of the first service matching a class name.
func registryProperties(forClass className: String) -> [String: Any]? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let dict = props?.takeRetainedValue() as? [String: Any] else {
        return nil
    }
    return dict
}

func ioReturnDescription(_ code: kern_return_t) -> String {
    switch code {
    case KERN_SUCCESS: return "OK"
    case kIOReturnNotPrivileged: return "Butuh sesi user lokal (atau update AMDSleepFix.kext 2.1.1)"
    case kIOReturnNoDevice: return "Embedded Controller tidak ditemukan"
    case kIOReturnNotFound: return "Driver tidak ditemukan"
    case kIOReturnBadArgument: return "Argumen tidak valid"
    case kIOReturnUnsupported: return "Fitur tidak didukung driver"
    default: return String(format: "IOReturn 0x%08x", UInt32(bitPattern: code))
    }
}
