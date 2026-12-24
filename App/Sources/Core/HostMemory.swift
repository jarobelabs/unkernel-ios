// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import os

/// The app process's own memory, which is what the iOS watchdog (jetsam) judges.
/// WKWebView's WebContent process is separate and not included.
nonisolated struct HostMemorySnapshot: Equatable, Sendable {
    /// `task_vm_info.phys_footprint`: the number jetsam compares to the app's limit. -1 if unavailable.
    var physFootprintBytes: Int64
    /// `os_proc_available_memory()`: bytes left before the app's limit (0 where unsupported).
    var availableBytes: Int64

    static func current() -> Self {
        Self(physFootprintBytes: physFootprint(), availableBytes: Int64(os_proc_available_memory()))
    }

    private static func physFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : -1
    }
}
