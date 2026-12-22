import Darwin
import Foundation

/// Temperature readings extracted from Apple Silicon IOHID thermal sensors.
public struct HIDTemperatureReading: Sendable, Equatable {
    public let cpuCelsius: Double?
    public let gpuCelsius: Double?

    public init(cpuCelsius: Double?, gpuCelsius: Double?) {
        self.cpuCelsius = cpuCelsius
        self.gpuCelsius = gpuCelsius
    }
}

/// Non-root Apple Silicon temperature reader backed by IOKit's private IOHIDEventSystemClient API.
public final class HIDTempReader: @unchecked Sendable {
    private static let kIOHIDEventTypeTemperature: Int32 = 15
    private static let kIOHIDEventFieldTemperatureLevel: Int32 = 15 << 16

    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (UnsafeRawPointer, Int32, UnsafeRawPointer?, UInt32) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatValueFn = @convention(c) (UnsafeRawPointer, Int32) -> Double

    private let lock = NSLock()
    private var iokitHandle: UnsafeMutableRawPointer?
    private var client: CFTypeRef?

    private var copyServicesFn: CopyServicesFn?
    private var copyPropertyFn: CopyPropertyFn?
    private var copyEventFn: CopyEventFn?
    private var getFloatValueFn: GetFloatValueFn?

    public init() {
        setupHIDClient()
    }

    deinit {
        lock.lock()
        // Release the CoreFoundation client object before closing the IOKit dynamic library handle.
        self.client = nil
        if let iokitHandle {
            dlclose(iokitHandle)
            self.iokitHandle = nil
        }
        lock.unlock()
    }

    /// Reads CPU and GPU temperatures in Celsius from available IOHID thermal sensors.
    public func readTemperatures() -> HIDTemperatureReading {
        lock.lock()
        defer { lock.unlock() }

        guard
            let client,
            let copyServicesFn,
            let copyPropertyFn,
            let copyEventFn,
            let getFloatValueFn
        else {
            return HIDTemperatureReading(cpuCelsius: nil, gpuCelsius: nil)
        }

        let clientPtr = Unmanaged.passUnretained(client).toOpaque()
        guard let servicesUnmanaged = copyServicesFn(clientPtr) else {
            return HIDTemperatureReading(cpuCelsius: nil, gpuCelsius: nil)
        }
        let services = servicesUnmanaged.takeRetainedValue()
        let count = CFArrayGetCount(services)

        var cpuTemps: [Double] = []
        var gpuTemps: [Double] = []

        let productKey = "Product" as CFString

        for index in 0..<count {
            guard let servicePtr = CFArrayGetValueAtIndex(services, index) else { continue }

            guard let nameUnmanaged = copyPropertyFn(servicePtr, productKey) else { continue }
            let nameObject = nameUnmanaged.takeRetainedValue()
            guard let productName = nameObject as? String else { continue }

            let category = Self.classifySensor(productName)
            guard category != .other else { continue }

            guard let eventUnmanaged = copyEventFn(servicePtr, Self.kIOHIDEventTypeTemperature, nil, 0) else {
                continue
            }
            let event = eventUnmanaged.takeRetainedValue()
            let temp = withExtendedLifetime(event) {
                getFloatValueFn(Unmanaged.passUnretained($0).toOpaque(), Self.kIOHIDEventFieldTemperatureLevel)
            }

            guard temp.isFinite, temp >= 15.0, temp <= 125.0 else { continue }

            switch category {
            case .cpu:
                cpuTemps.append(temp)
            case .gpu:
                gpuTemps.append(temp)
            case .other:
                break
            }
        }

        let avgCPU: Double? = cpuTemps.isEmpty ? nil : cpuTemps.reduce(0, +) / Double(cpuTemps.count)
        let avgGPU: Double? = gpuTemps.isEmpty ? nil : gpuTemps.reduce(0, +) / Double(gpuTemps.count)

        return HIDTemperatureReading(cpuCelsius: avgCPU, gpuCelsius: avgGPU)
    }

    enum SensorCategory: Equatable {
        case cpu
        case gpu
        case other
    }

    static func classifySensor(_ productName: String) -> SensorCategory {
        // Check GPU patterns first so names containing both GPU and SOC/MTR map to GPU.
        if productName.contains("GPU MTR Temp")
            || productName.contains("PMU2 tdie")
            || productName.localizedCaseInsensitiveContains("gACC")
            || productName.localizedCaseInsensitiveContains("GPU")
        {
            return .gpu
        }

        if productName.contains("PMU tdie")
            || productName.contains("eACC MTR Temp")
            || productName.contains("pACC MTR Temp")
            || productName.contains("SOC MTR Temp")
            || productName.localizedCaseInsensitiveContains("CPU")
        {
            return .cpu
        }

        return .other
    }

    private func setupHIDClient() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            return
        }

        guard
            let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
            let setMatchingSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
            let copyServicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
            let copyPropertySym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
            let copyEventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
            let getFloatSym = dlsym(handle, "IOHIDEventGetFloatValue")
        else {
            dlclose(handle)
            return
        }

        let createFn = unsafeBitCast(createSym, to: CreateClientFn.self)
        let setMatchingFn = unsafeBitCast(setMatchingSym, to: SetMatchingFn.self)
        let copyServicesFn = unsafeBitCast(copyServicesSym, to: CopyServicesFn.self)
        let copyPropertyFn = unsafeBitCast(copyPropertySym, to: CopyPropertyFn.self)
        let copyEventFn = unsafeBitCast(copyEventSym, to: CopyEventFn.self)
        let getFloatValueFn = unsafeBitCast(getFloatSym, to: GetFloatValueFn.self)

        guard let hidClient = createFn(kCFAllocatorDefault)?.takeRetainedValue() else {
            dlclose(handle)
            return
        }

        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xFF00,
            "PrimaryUsage": 5
        ]
        setMatchingFn(Unmanaged.passUnretained(hidClient).toOpaque(), matching as CFDictionary)

        self.iokitHandle = handle
        self.client = hidClient
        self.copyServicesFn = copyServicesFn
        self.copyPropertyFn = copyPropertyFn
        self.copyEventFn = copyEventFn
        self.getFloatValueFn = getFloatValueFn
    }
}
