#!/usr/bin/env python3
"""Exercise an interactive chat across two actual idle periods on a Mac."""
import ctypes as c
import json
import subprocess
import sys
import time
from pathlib import Path
from measure import Metrics, Usage

ROOT = Path(__file__).resolve().parents[1]
if sys.argv[1:] not in ([], ['--q4']):
    raise SystemExit('usage: test-memory.py [--q4]')
BUILD = ROOT / ('build-native/q4' if '--q4' in sys.argv else 'build-native')
metrics = Metrics()
start = metrics.system()
records = []

def snapshot(stage):
    usage = Usage()
    if metrics.lib.proc_pid_rusage(p.pid, 4, c.byref(usage)):
        raise RuntimeError("Cannot read child process usage")
    system = metrics.system()
    row = dict(stage=stage, footprint_MiB=round(usage.footprint / 2**20, 1),
               peak_MiB=round(usage.peak_footprint / 2**20, 1),
               wired_MiB=round(usage.wired / 2**20, 1),
               system_wired_delta_MiB=round((system['wired_bytes']-start['wired_bytes']) / 2**20, 1),
               pressure=system['pressure_level'], swapouts=system['swapouts']-start['swapouts'])
    print(row, flush=True)
    records.append(row)

def wait_prompt():
    msg = bytearray()
    while not msg.endswith(b'\n> '):
        byte = p.stderr.read(1)
        if not byte:
            raise RuntimeError(msg.decode(errors='replace'))
        msg.extend(byte)
    return msg.decode()

with subprocess.Popen([str(BUILD/'qwen'), '--greedy', '--tokens', '24'],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=ROOT) as p:
    try:
        print(wait_prompt())
        snapshot('before')
        for i, text in enumerate(['Remember the word apricot. Reply only with that word.',
                                  'What was the word I asked you to remember? Reply with just that word.']):
            p.stdin.write((text+'\n').encode())
            p.stdin.flush()
            msg = wait_prompt()
            print(msg, flush=True)
            for pause in [0.1,0.5,1.5]:
                time.sleep(pause)
                snapshot('after reply '+str(i+1))
            # The kernel may still charge the old Metal buffers at 100 ms.
            # Keep that sample visible. Require a sustained drop at 600 ms
            # and 2.1 s, including an absolute limit for the new larger cache.
            if '--q4' in sys.argv:
                initial,early,idle=records[-3:]
                if initial['footprint_MiB']>initial['peak_MiB']*.5:
                    print('Metal memory still charged at 100 ms', flush=True)
                if any(r['footprint_MiB']>min(320,r['peak_MiB']*.5) or r['wired_MiB']>256
                       for r in (early,idle)):
                    raise RuntimeError('Q4 model memory failed to settle after reply')
        p.stdin.write(b'/exit\n')
        p.stdin.flush()
        output=p.stdout.read().decode()
        if p.wait()!=0 or output.lower().count('apricot')<2 or '<|im_end|>' in output:
            raise RuntimeError('Conversation was not preserved: '+output)
        if '--q4' not in sys.argv and any(row['footprint_MiB'] > row['peak_MiB'] * .5 for row in records[1:]):
            raise RuntimeError('Weights still resident after reply')
        print('Conversation resumed. Weights released after both replies.')
        (BUILD/'idle.json').write_text(json.dumps(records,indent=2)+'\n')
    finally:
        metrics.close()
        if p.poll() is None:
            p.terminate()
