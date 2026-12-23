#!/usr/bin/env python3
"""Compare original and packed Q4_K_M, optionally with the archived IQ3 2.2 CLI."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build-native'
Q4 = BUILD / 'q4'
PROMPT = 'Explain how the internet works in exactly 200 words, using simple English.'


def run(label, trial, cwd, output, args):
    dest = output / f"{label.replace('.', '_')}-{trial}"
    env = os.environ.copy()
    env.pop('QWEN_Q4_UNPACKED', None)
    if label in ('original', 'v2.4', 'adaptive'):
        env['QWEN_Q4_UNPACKED'] = '1'
    binary = './qwen' if label in ('iq3','v2.4') else str(Q4/'qwen')
    cmd = [sys.executable, str(ROOT/'native/guard.py'), sys.executable,
           str(ROOT/'native/measure.py'), '--output', str(dest)+'.json', '--', binary,
           '--seed', '1', '--ctx', '32768', '--tokens', str(args.tokens), '--prompt', args.prompt]
    with dest.with_suffix('.out').open('wb') as out, dest.with_suffix('.log').open('wb') as log:
        result = subprocess.run(cmd, env=env, cwd=cwd, stdout=out, stderr=log)
    info = dest.with_suffix('.log').read_text()
    if result.returncode or (label != 'iq3' and (label == 'packed') != ('packed Q4_K' in info)):
        raise RuntimeError(info[-800:])
    match = re.search(r'input (\d+) in ([0-9.]+) s, generated (\d+) in ([0-9.]+) s, ([0-9.]+) t/s', info)
    if not match:
        raise RuntimeError(info[-800:])
    tokens, prompt_s, count, seconds, rate = match.groups()
    metrics = json.loads(dest.with_suffix('.json').read_text())
    system = metrics['system']
    row = dict(label=label, trial=trial, inputs=int(tokens), prompt_s=float(prompt_s),
               count=int(count), decode_s=float(seconds), rate=float(rate),
               read_GB=metrics['process']['disk_read_bytes']/1e9,
               mac_swapout_MiB=system['delta']['swapouts']*system['page_bytes']/2**20,
               pressure=system['maximum']['pressure_level'],
               sha256=hashlib.sha256(dest.with_suffix('.out').read_bytes()).hexdigest())
    budget = re.search(r'peak combined budget ([0-9.]+) GB, reclaimable hits (\d+)', info)
    if budget:
        row.update(budget_GB=float(budget[1]), reclaimable_hits=int(budget[2]))
    print(f'{label} {trial}   {rate} t/s   {count} tokens   {prompt_s} s prompt   {row["read_GB"]:.1f} GB read', flush=True)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--trials', type=int, choices=range(1, 6), default=2)
    parser.add_argument('--tokens', type=int, default=64)
    parser.add_argument('--prompt', default=PROMPT)
    comparisons = parser.add_mutually_exclusive_group()
    comparisons.add_argument('--iq3', action='store_true', help='Include archived IQ3 2.2 for speed only')
    comparisons.add_argument('--adaptive', action='store_true', help='Compare adaptive Q4 with archived 2.4')
    args = parser.parse_args()
    if not (2 <= args.tokens <= 32768):
        parser.error('Choose 2 to 32768 tokens')
    if not (Q4/'qwen').is_file():
        parser.error('Build the 4-bit engine with ./build-native.sh --q4 first')
    output = Path(tempfile.mkdtemp(prefix='compare-', dir=Q4))
    print('Results in', output, flush=True)
    rows = []
    with tempfile.TemporaryDirectory(dir=output) as folder:
        sandbox = Path(folder)
        modes = ['original']
        if (Q4/'experts.q4k').is_file():
            modes.insert(0, 'packed')
        if args.iq3 or args.adaptive:
            source = Q4/'before-adaptive' if args.adaptive else BUILD/'speed23/before'
            shaders = sandbox/'build-native'
            if args.adaptive:
                shaders = shaders/'q4'
            shaders.mkdir(parents=True)
            (sandbox/'models').symlink_to(ROOT/'models', target_is_directory=True)
            shutil.copy2(source/'qwen', sandbox/'qwen')
            shutil.copy2(source/'qwen.metal', shaders/'qwen.metal')
            if args.adaptive:
                modes = ['v2.4','adaptive']
            else:
                modes.append('iq3')
        for trial in range(1, args.trials+1):
            for mode in modes if trial%2 else reversed(modes):
                rows.append(run(mode, trial, sandbox if mode in ('iq3','v2.4') else ROOT, output, args))
                (output/'results.json').write_text(json.dumps(rows, indent=2)+'\n')
    if len({r['sha256'] for r in rows if r['label'] != 'iq3'}) != 1:
        raise SystemExit('Q4 replies differ. Inspect saved outputs.')
    print('All Q4 replies are byte-identical.')
    for mode in modes:
        rates = [r['rate'] for r in rows if r['label'] == mode]
        print(mode, 'median', round(statistics.median(rates), 2), 'tokens/s')


if __name__ == '__main__':
    main()
