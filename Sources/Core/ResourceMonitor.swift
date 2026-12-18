import Darwin
import Foundation
import IOKit.ps

final class ResourceMonitor {
    private var lastWallTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var lastCpuTimeSeconds: Double = 0.0
    private var samples: [TelemetrySample] = []
    private let maxSamples = 60

    init() {
        lastCpuTimeSeconds = readProcessCpuSeconds()
    }

    func memoryFootprintMB() -> (physFootprintMB: Double, residentMB: Double) {
        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let kr1 = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
            }
        }
        let physMB = kr1 == KERN_SUCCESS ? Double(vmInfo.phys_footprint) / (1024.0 * 1024.0) : 0.0

        var basicInfo = mach_task_basic_info_data_t()
        var basicCount = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let kr2 = withUnsafeMutablePointer(to: &basicInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &basicCount)
            }
        }
        let rssMB = kr2 == KERN_SUCCESS ? Double(basicInfo.resident_size) / (1024.0 * 1024.0) : physMB
        return (physMB > 0.0 ? physMB : rssMB, rssMB)
    }

    func sampleCpuPercent() -> Double {
        let now = CFAbsoluteTimeGetCurrent()
        let currentCpu = readProcessCpuSeconds()
        let wallDelta = max(0.05, now - lastWallTime)
        let cpuDelta = max(0.0, currentCpu - lastCpuTimeSeconds)
        lastWallTime = now
        lastCpuTimeSeconds = currentCpu
        return min(800.0, (cpuDelta / wallDelta) * 100.0)
    }

    func powerSourceStatus() -> (onBattery: Bool, lowPowerMode: Bool) {
        var onBattery = false
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                   let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                    if state == (kIOPSBatteryPowerValue as String) {
                        onBattery = true
                        break
                    }
                }
            }
        }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return (onBattery, lowPower)
    }

    func recordSample(memoryMB: Double, cpuPercent: Double) {
        samples.append(TelemetrySample(timestamp: Date(), memoryMB: memoryMB, cpuPercent: cpuPercent))
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
    }

    func historySamples() -> [TelemetrySample] {
        samples
    }

    private func readProcessCpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            return 0.0
        }
        let userSec = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
        let sysSec = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
        return userSec + sysSec
    }
}
