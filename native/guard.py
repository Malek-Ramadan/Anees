#!/usr/bin/env python3
"""Monitor a single local test and stop on sustained critical pressure or low disk."""
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

def resources():
    free = shutil.disk_usage(Path.cwd()).free / 2**30
    pressure = subprocess.check_output(['memory_pressure', '-Q'], text=True)
    pct = int(re.search(r'(\d+)%', pressure)[1])
    level = int(subprocess.check_output(['sysctl', '-n', 'kern.memorystatus_vm_pressure_level']))
    return free, pct, level

if __name__ == '__main__':
    free, pct, level = resources()
    if free < 5 or pct <= 3 or level >= 4:
        sys.exit('Insufficient free resources for a benchmark.')
    p = subprocess.Popen(sys.argv[1:])
    try:
        while p.poll() is None:
            try:
                p.wait(2)
            except subprocess.TimeoutExpired:
                free, pct, level = resources()
                if level >= 4 and free >= 5 and pct > 3 and p.poll() is None:
                    # Pause just our benchmark while macOS reclaims pages on first load.
                    print('Critical memory pressure. Pausing local test.', file=sys.stderr)
                    p.send_signal(signal.SIGSTOP)
                    try:
                        for _ in range(6):
                            time.sleep(.5)
                            free, pct, level = resources()
                            if level < 4 or free < 5 or pct <= 3:
                                break
                    finally:
                        p.send_signal(signal.SIGCONT)
                if free < 5 or pct <= 3 or level >= 4:
                    print(f'Stopping test ({free:.1f} GiB disk, {pct}% memory, pressure level {level}).', file=sys.stderr)
                    break
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(10)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
    sys.exit(p.returncode)
