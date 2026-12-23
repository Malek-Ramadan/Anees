#!/usr/bin/env python3
"""Run one macOS command with its terminal streams intact and record memory in bytes.

python3 native/measure.py --output run.json --interval 0.2 -- executable [args...]
Measure the engine directly, or use a launcher that execs it. Descendants are not polled.
"""
import argparse
import ctypes as c
import json
import math
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time


# Darwin SDK sys/resource.h, mach/vm_statistics.h, sys/sysctl.h.
u32, u64 = c.c_uint32, c.c_uint64


class Usage(c.Structure):
    """rusage_info_v4, including the lifetime high-water mark."""
    _fields_ = [
        ("uuid", c.c_ubyte * 16), ("times_wakeups", u64 * 4), ("pageins", u64),
        ("wired", u64), ("rss", u64), ("footprint", u64), ("start", u64), ("exit", u64),
        ("children", u64 * 6), ("read", u64), ("written", u64), ("qos", u64 * 7),
        ("billing_writes", u64 * 3), ("peak_footprint", u64), ("other", u64 * 6),
    ]


class Vm(c.Structure):
    """Prefix of vm_statistics64 through the swapfile page count."""
    _fields_ = [
        ("free", u32), ("active", u32), ("inactive", u32), ("wired", u32),
        ("activity", u64 * 2), ("pageins", u64), ("pageouts", u64), ("faults_cache", u64 * 5),
        ("purgeable", u32), ("speculative", u32), ("decompressions", u64), ("compressions", u64),
        ("swapins", u64), ("swapouts", u64), ("compressor", u32), ("throttled", u32),
        ("file_backed", u32), ("anonymous", u32), ("uncompressed", u64),
        ("swapped", u64), ("tag_statistics", u64 * 11), ("prefetch", u64 * 2), ("swap_pages", u64),
    ]


class Swap(c.Structure):
    _fields_ = [("total", u64), ("available", u64), ("used", u64), ("page", u32), ("encrypted", u32)]


class Metrics:
    def __init__(self):
        self.lib = c.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        self.host = u32(self.lib.mach_host_self())
        self.me = u32.in_dll(self.lib, "mach_task_self_")
        self.task = u32()
        self.page = os.sysconf("SC_PAGE_SIZE")
        self.peaks = {}
        self.samples = 0
        self.graphics_samples = 0

    def sysctl(self, name, value):
        size = c.c_size_t(c.sizeof(value))
        return self.lib.sysctlbyname(name, c.byref(value), c.byref(size), None, 0) == 0

    def system(self):
        pressure, swap, ram = u32(), Swap(), u64()
        data = {
            "disk_free_bytes": shutil.disk_usage(".").free,
            "ram_bytes": ram.value if self.sysctl(b"hw.memsize", ram) else None,
            "pressure_level": pressure.value if self.sysctl(b"kern.memorystatus_vm_pressure_level", pressure) else None,
            "swap_used_bytes": swap.used if self.sysctl(b"vm.swapusage", swap) else None,
        }
        vm = Vm()
        count = u32(c.sizeof(vm) // 4)
        if self.lib.host_statistics64(self.host, 4, c.byref(vm), c.byref(count)) == 0 and count.value >= 38:
            for field in ("free", "wired", "compressor", "file_backed", "anonymous"):
                data[field + "_bytes"] = getattr(vm, field) * self.page
            for field in ("pageins", "pageouts", "swapins", "swapouts", "compressions", "decompressions"):
                data[field] = getattr(vm, field)
            if count.value >= 68:
                data["swapfile_populated_bytes"] = vm.swap_pages * self.page
        return data

    def peak(self, key, value):
        self.peaks[key] = max(self.peaks.get(key, 0), value)

    def sample(self, pid):
        info = Usage()
        if self.lib.proc_pid_rusage(pid, 4, c.byref(info)) == 0:
            self.samples += 1
            self.peak("peak_phys_footprint_bytes", info.peak_footprint)
            self.peak("sampled_phys_footprint_bytes", info.footprint)
            self.peak("sampled_rss_bytes", info.rss)
            self.peak("sampled_wired_bytes", info.wired)
            self.peak("disk_read_bytes", info.read)
            self.peak("disk_written_bytes", info.written)
            self.peak("pageins", info.pageins)
        # Read-only task name rights may be unavailable. Graphics ledger entries
        # can overlap RSS and footprint. They do not measure dedicated GPU RAM.
        if self.task.value:
            vm = (u64 * 64)()
            count = u32(c.sizeof(vm) // 4)
            if self.lib.task_info(self.task, 22, vm, c.byref(count)) == 0 and count.value >= 76:
                # mach/task_info.h, TASK_VM_INFO. Entries 34..37 are the four graphics ledgers.
                self.graphics_samples += 1
                self.peak("sampled_graphics_footprint_bytes", vm[34] + vm[35])
                self.peak("sampled_graphics_nofootprint_bytes", vm[36] + vm[37])
                self.peak("peak_device_bytes", vm[5])
                self.peak("peak_compressed_bytes", vm[16])

    def close(self):
        if self.task.value:
            self.lib.mach_port_deallocate(self.me, self.task)
        self.lib.mach_port_deallocate(self.me, self.host)


def measure(command, interval):
    metrics = Metrics()
    initial = metrics.system()
    high = {}
    min_disk = initial["disk_free_bytes"]
    start = time.monotonic()
    proc = subprocess.Popen(command)

    def forward(sig, _frame):
        if proc.returncode is None:
            try:
                os.kill(proc.pid, sig)
            except ProcessLookupError:
                pass

    handlers = {s: signal.signal(s, forward) for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)}
    try:
        metrics.lib.task_name_for_pid(metrics.me, proc.pid, c.byref(metrics.task))
        while True:
            metrics.sample(proc.pid)
            done, status, usage = os.wait4(proc.pid, os.WNOHANG)
            if done:
                proc.returncode = os.waitstatus_to_exitcode(status)
            current = metrics.system()
            min_disk = min(min_disk, current["disk_free_bytes"])
            for key in ("swap_used_bytes", "swapfile_populated_bytes", "pressure_level", "compressor_bytes", "wired_bytes"):
                for snap in (initial, current):
                    if snap.get(key) is not None:
                        high[key] = max(high.get(key, 0), snap[key])
            if done:
                break
            time.sleep(interval)
    finally:
        for sig, handler in handlers.items():
            signal.signal(sig, handler)
        metrics.close()
        if proc.returncode is None:
            proc.terminate()
            proc.wait()

    counters = ("pageins", "pageouts", "swapins", "swapouts", "compressions", "decompressions",
                "swap_used_bytes", "swapfile_populated_bytes")
    return {
        "executable": command[0], "pid": proc.pid, "returncode": proc.returncode,
        "elapsed_seconds": round(time.monotonic() - start, 4), "sample_interval_seconds": interval,
        "process": {
            "samples": metrics.samples, "graphics_samples": metrics.graphics_samples,
            "peak_rss_bytes": usage.ru_maxrss, "peak_phys_footprint_bytes": None,
            "sampled_graphics_footprint_bytes": None, **metrics.peaks,
        },
        "system": {
            "page_bytes": metrics.page, "before": initial, "after": current,
            "minimum_disk_free_bytes": min_disk, "maximum": high,
            "delta": {k: current[k] - initial[k] for k in counters
                      if current.get(k) is not None and initial.get(k) is not None},
        },
        "notes": [
            "Darwin wait4 peak RSS and proc_pid_rusage lifetime footprint overlap. Do not sum them.",
            "TASK_VM_INFO graphics charges overlap unified memory and may omit shared Metal buffers.",
            "System counters include other applications. Null means unavailable. VM event counts are in pages.",
            "Pressure levels are 1 normal, 2 warning, 4 critical. Free pages include speculative pages.",
            "Populated swapfile bytes count occupied VM pages. The separate swap usage comes from vm.swapusage.",
        ],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New JSON file, never overwritten")
    parser.add_argument("--interval", type=float, default=0.2, help="Sample every N seconds")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if sys.platform != "darwin" or not command or not math.isfinite(args.interval) or args.interval < 0.01:
        parser.error("Expected macOS, a command, and a sampling interval of at least 0.01 seconds")
    with args.output.open("x") as output:
        report = measure(command, args.interval)
        json.dump(report, output, indent=2)
        output.write("\n")
    code = report["returncode"]
    sys.exit(code if code >= 0 else 128 - code)
