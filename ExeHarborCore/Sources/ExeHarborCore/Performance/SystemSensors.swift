import Darwin
import Foundation
import IOKit

/// One reading of the Mac for the performance overlay.
public struct SystemSample: Sendable, Equatable {
    /// All cores, 0...1.
    public var cpu: Double
    /// 0...1, nil when no accelerator reports it.
    public var gpu: Double?
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    /// °C of the hottest die sensor, nil when the Mac has none.
    public var chipTemperature: Double?
    /// Revolutions per minute, one per fan; empty on a Mac without fans.
    public var fans: [Double]
}

/// Reads the processor, graphics, memory, temperature and fans as a user,
/// without root and without a helper:
/// - CPU from the kernel's per-core tick counters, between two readings;
/// - GPU from the accelerator's `PerformanceStatistics` in the I/O Registry;
/// - memory as Activity Monitor's "Memory Used": app, wired and compressed;
/// - temperature from the `PMU tdie` sensors of the HID event system, whose
///   functions are private and looked up at run time, so a Mac without them
///   only loses the temperature;
/// - fans from the SMC keys `FNum` and `F<n>Ac`.
public final class SystemSensors {
    private var lastTicks: CPUTicks?
    private let thermal = DieSensors()
    private let smc = SMC()

    public init() {}

    public func sample() -> SystemSample {
        let ticks = CPUTicks.now()
        let cpu = lastTicks.map { CPUTicks.usage(from: $0, to: ticks) } ?? 0
        lastTicks = ticks
        let fanCount = smc?.read("FNum").map { Int($0.first ?? 0) } ?? 0
        return SystemSample(cpu: cpu, gpu: Self.gpuUtilization(), memoryUsed: Self.memoryUsed(),
                            memoryTotal: ProcessInfo.processInfo.physicalMemory,
                            chipTemperature: thermal?.hottest(),
                            fans: (0..<fanCount).compactMap { smc?.readFloat("F\($0)Ac") })
    }

    static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            if let percent = stats?["Device Utilization %"] as? Int { best = max(best ?? 0, Double(percent) / 100) }
        }
        return best
    }

    static func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let app = UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count)
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * UInt64(getpagesize())
    }
}

/// The kernel's processor ticks summed over every core.
struct CPUTicks: Equatable {
    var busy: UInt64
    var total: UInt64

    static func usage(from old: CPUTicks, to new: CPUTicks) -> Double {
        guard new.total > old.total, new.busy >= old.busy else { return 0 }
        return min(1, Double(new.busy - old.busy) / Double(new.total - old.total))
    }

    static func now() -> CPUTicks {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return CPUTicks(busy: 0, total: 0) }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var ticks = CPUTicks(busy: 0, total: 0)
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            ticks.busy += user + system + nice
            ticks.total += user + system + nice + idle
        }
        return ticks
    }
}

/// The die temperature sensors of Apple silicon, through the HID event
/// system's private client API.
private final class DieSensors {
    private typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias FloatValue = @convention(c) (AnyObject, Int32) -> Double
    private static let temperatureEvent: Int64 = 15   // kIOHIDEventTypeTemperature

    /// Kept: the services read through it.
    private let client: AnyObject
    private let services: [AnyObject]
    private let copyEvent: CopyEvent
    private let floatValue: FloatValue

    init?() {
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
        typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Void
        typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
        guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let create = dlsym(iokit, "IOHIDEventSystemClientCreate"),
              let setMatching = dlsym(iokit, "IOHIDEventSystemClientSetMatching"),
              let copyServices = dlsym(iokit, "IOHIDEventSystemClientCopyServices"),
              let copyProperty = dlsym(iokit, "IOHIDServiceClientCopyProperty"),
              let copyEvent = dlsym(iokit, "IOHIDServiceClientCopyEvent"),
              let floatValue = dlsym(iokit, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        // The vendor page and usage of temperature sensors.
        unsafeBitCast(setMatching, to: SetMatching.self)(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let all = (unsafeBitCast(copyServices, to: CopyServices.self)(client)?.takeRetainedValue() as? [AnyObject]) ?? []
        let name = unsafeBitCast(copyProperty, to: CopyProperty.self)
        services = all.filter { (name($0, "Product" as CFString)?.takeRetainedValue() as? String)?.hasPrefix("PMU tdie") == true }
        guard !services.isEmpty else { return nil }
        self.client = client
        self.copyEvent = unsafeBitCast(copyEvent, to: CopyEvent.self)
        self.floatValue = unsafeBitCast(floatValue, to: FloatValue.self)
    }

    func hottest() -> Double? {
        services.compactMap { service -> Double? in
            guard let event = copyEvent(service, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let value = floatValue(event, Int32(Self.temperatureEvent << 16))
            return value > 0 && value < 150 ? value : nil
        }.max()
    }
}

/// Reads keys of the System Management Controller, as `smc` tools do.
private final class SMC {
    /// `SMCKeyData_t` of the kernel extension, 80 bytes.
    private struct KeyData {
        var key: UInt32 = 0
        var version = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt16(0))
        var limits = (UInt16(0), UInt16(0), UInt32(0), UInt32(0), UInt32(0))
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var attributes: UInt8 = 0
        var padding = (UInt8(0), UInt8(0), UInt8(0))
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes = (UInt64(0), UInt64(0), UInt64(0), UInt64(0))
    }

    private let connection: io_connect_t

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    func read(_ key: String) -> [UInt8]? {
        var input = KeyData()
        input.key = key.utf8.reduce(0) { $0 << 8 | UInt32($1) }
        input.command = 9   // kSMCGetKeyInfo
        guard let info = call(input) else { return nil }
        input.dataSize = info.dataSize
        input.command = 5   // kSMCReadKey
        guard let output = call(input) else { return nil }
        return withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(min(info.dataSize, 32)))) }
    }

    func readFloat(_ key: String) -> Double? {
        guard let bytes = read(key), bytes.count == 4 else { return nil }
        return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
    }

    private func call(_ input: KeyData) -> KeyData? {
        var input = input
        var output = KeyData()
        var size = MemoryLayout<KeyData>.stride
        guard IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<KeyData>.stride, &output, &size) == KERN_SUCCESS,
              output.result == 0 else { return nil }
        return output
    }
}
