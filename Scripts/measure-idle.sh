#!/bin/bash
# Sample an already running, installed app. Never posts input or requests access.
set -euo pipefail
samples="${1:-60}"
[[ "$samples" =~ ^[1-9][0-9]*$ ]] || { echo "Usage: $0 [seconds]" >&2; exit 2; }
pid="$(ps -axo pid=,comm= | awk '$2 == "/Applications/WindowIsle.app/Contents/MacOS/WindowIsle" { print $1 }')"
[[ "$pid" =~ ^[0-9]+$ ]] || { echo "需要一个正在运行的正式安装版本。" >&2; exit 1; }
# top's default IDLEW is an absolute counter. Count deltas instead of averaging it.
swift - "$pid" "$samples" <<'SWIFT'
import Darwin
import Foundation

let pid = pid_t(CommandLine.arguments[1])!
guard let samples = Int(CommandLine.arguments[2]), samples > 0 else { exit(2) }
func readStats() -> rusage_info_v0 {
    var info = rusage_info_v0()
    let rc = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
        }
    }
    guard rc == 0 else { perror("proc_pid_rusage"); exit(1) }
    return info
}
let start = readStats()
let begin = ProcessInfo.processInfo.systemUptime
var last = start
var peak = start.ri_phys_footprint
for _ in 0..<samples {
    Thread.sleep(forTimeInterval: 1)
    last = readStats()
    guard start.ri_proc_start_abstime == last.ri_proc_start_abstime else { exit(1) }
    peak = max(peak, last.ri_phys_footprint)
}
let duration = ProcessInfo.processInfo.systemUptime - begin
let idle = last.ri_pkg_idle_wkups - start.ri_pkg_idle_wkups
let interrupts = last.ri_interrupt_wkups - start.ri_interrupt_wkups
let mib = 1024.0 * 1024.0
var timebase = mach_timebase_info_data_t()
guard mach_timebase_info(&timebase) == KERN_SUCCESS else { exit(1) }
let ticks = (last.ri_user_time - start.ri_user_time) + (last.ri_system_time - start.ri_system_time)
let cpu = Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
print(String(format: "PID %d   %.2f s   %d samples", pid, duration, samples))
print(String(format: "cpu  %.3f%% of one core   %.4f s", cpu / duration * 100, cpu))
print(String(format: "phys_footprint  start %.2f   end %.2f   sampled peak %.2f MiB",
             Double(start.ri_phys_footprint) / mib, Double(last.ri_phys_footprint) / mib, Double(peak) / mib))
print(String(format: "pkg_idle_wkups  +%llu (%.3f/s)   interrupt_wkups  +%llu (%.3f/s)",
             idle, Double(idle) / duration, interrupts, Double(interrupts) / duration))
SWIFT
