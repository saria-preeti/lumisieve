import Foundation
import os

// Tools for debug builds only, used while testing on a real device. None of this is in the
// App Store build. The -autostart launch argument, which starts a scan without a tap, is in
// FlowView.

#if DEBUG
/// Debug builds only: what the items marked as screenshots are made of, as counts.
func logScreenshotMix(all: [MediaItem], kept: [MediaItem]) {
    var types: [String: Int] = [:]
    var names: [String: Int] = [:]
    for item in all.prefix(5000) {
        types[item.originalType() ?? "unknown", default: 0] += 1
        let name = item.filename() ?? ""
        let pattern = name.range(of: #"^IMG_\d{4}\."#, options: .regularExpression) != nil ? "IMG_1234"
            : name.range(of: #"^[0-9A-F]{8}-"#, options: [.regularExpression, .caseInsensitive]) != nil ? "UUID"
            : name.lowercased().contains("screenshot") ? "Screenshot…" : "other"
        names[pattern, default: 0] += 1
    }
    print("LumiSieve screenshots: \(all.count) marked by Photos, \(kept.count) left for the Screenshots step")
    print("LumiSieve screenshots by type: \(types.sorted { $0.value > $1.value })")
    print("LumiSieve screenshots by name: \(names.sorted { $0.value > $1.value })")
}

private let memoryLog = Logger(subsystem: "com.spinningstarlabs.lumisieve", category: "memory")

/// Debug builds only: prints how much memory the app is using, the figure iOS judges it by,
/// so if the system ends the app, the last line in Xcode's console says where and how big.
func logMemory(_ label: String) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return }
    let used = Int64(info.phys_footprint).formatted(.byteCount(style: .memory))
    #if os(iOS)
    let left = Int64(os_proc_available_memory()).formatted(.byteCount(style: .memory))
    memoryLog.notice("LumiSieve memory: \(used, privacy: .public) used, \(left, privacy: .public) left · \(label, privacy: .public)")
    print("LumiSieve memory: \(used) used, \(left) left · \(label)")
    #else
    memoryLog.notice("LumiSieve memory: \(used, privacy: .public) used · \(label, privacy: .public)")
    print("LumiSieve memory: \(used) used · \(label)")
    #endif
}
#endif
