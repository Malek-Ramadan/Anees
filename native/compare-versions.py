#!/usr/bin/env python3
"""Compare archived Qwen CLI releases with their matching Metal kernels."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build-native'
ARCHIVES = {
    '1.0': 'before-streaming', '1.1': 'before-speed', '1.3': 'before-answer',
    '1.4': 'before-dynamic', '1.5': 'before-history', '1.6': 'before-web',
    '1.7': 'speed18/before', '2.1': 'speed22/before', '2.2': 'speed23/before',
}
PROMPT = 'Explain how the internet works in exactly 200 words, using simple English.'
TIMING = re.compile(r'input (\d+) in ([0-9.]+) s, generated (\d+) in ([0-9.]+) s, ([0-9.]+) t/s')

def stage(version, where):
    src = BUILD / ARCHIVES[version]
    shader = src/'qwen.metal'
    if version == '1.0':
        shader = src/'original.bundle/Contents/Resources/qwen.metal'
    (where/'build-native').mkdir(parents=True)
    (where/'models').symlink_to(ROOT/'models', target_is_directory=True)
    shutil.copy2(src/'qwen', where/'qwen')
    shutil.copy2(shader, where/'build-native/qwen.metal')
    subprocess.run(['./qwen', '--check'], cwd=where, check=True, capture_output=True)

def run_one(result, where, ver, index, opts):
    base = result/f'v{ver}-round{index}'
    prefix = str(base)
    with open(prefix+'.out','wb') as out, open(prefix+'.log','wb') as log:
        proc = subprocess.run([sys.executable, str(ROOT/'native/measure.py'),
                     '--output',prefix+'.json','--interval','0.2','--','./qwen',
                     '--seed',str(opts.seed),'--tokens',str(opts.tokens),'--ctx','32768',
                     '--prompt',opts.prompt], cwd=where, stdout=out,stderr=log)
    message=Path(prefix+'.log').read_text()
    match=TIMING.search(message)
    if proc.returncode or not match:
        raise RuntimeError(message[-600:])
    n_input,prompt_time,n,seconds,rate=match.groups()
    info=json.loads(Path(prefix+'.json').read_text())
    sysinfo=info['system']
    return dict(version=ver,trial=index,inputs=int(n_input),count=int(n),decode_s=float(seconds),
                rate=float(rate),prompt_s=float(prompt_time),wall_s=info['elapsed_seconds'],
                disk_GB=info['process']['disk_read_bytes']/1e9,
                swapout_MiB=sysinfo['delta']['swapouts']*sysinfo['page_bytes']/2**20,
                pressure=sysinfo['maximum']['pressure_level'],
                sha256=hashlib.sha256(Path(prefix+'.out').read_bytes()).hexdigest())

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('versions',nargs='*',help='CLI builds available: '+', '.join(ARCHIVES))
    ap.add_argument('--trials',type=int,choices=range(1,6),default=3)
    ap.add_argument('--tokens',type=int,default=64)
    ap.add_argument('--seed',type=int,default=1)
    ap.add_argument('--prompt',default=PROMPT)
    ap.add_argument('--check',action='store_true',help='Compile shaders only, no model weights')
    args=ap.parse_args()
    versions=args.versions or ['2.2','1.1','1.3','1.7']
    if not set(versions)<=ARCHIVES.keys() or len(set(versions))!=len(versions):
        ap.error('Choose distinct versions from '+', '.join(ARCHIVES))
    if not 2<=args.tokens<=32768:ap.error('Choose 2 to 32768 tokens')
    if '1.0' in versions and not args.check:
        print('High-memory 1.0 binds about 15 GiB during generation. Other apps may stall.', flush=True)
    parent=BUILD/'versions'
    parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=parent) as folder:
        for ver in versions:
            stage(ver,Path(folder)/ver)
        if args.check:
            print('Matching kernels compiled for', ', '.join(versions))
            return
        result=Path(tempfile.mkdtemp(prefix=datetime.datetime.now().strftime('%Y%m%d-%H%M%S-'),dir=parent))
        print('Output folder',result,flush=True)
        print(f'{args.trials} trial(s) per version, up to {args.tokens} tokens, seed {args.seed}.')
        print(args.prompt,flush=True)
        rows=[]
        for index in range(args.trials):
            order=versions[index:]+versions[:index]
            if index%2:order=order[::-1]
            for ver in order:
                print(f'Round {index+1}   v{ver}   ',end='',flush=True)
                row=run_one(result,Path(folder)/ver,ver,index+1,args)
                rows.append(row)
                print(f"{row['rate']:5.2f} tokens/s   {row['count']} tokens   {row['wall_s']:.1f}s total",flush=True)
                (result/'summary.json').write_text(json.dumps(rows,indent=2)+'\n')
        print('\nPooled generation rates excluding the first token')
        for ver in versions:
            subset=[r for r in rows if r['version']==ver]
            rate=sum(r['count']-1 for r in subset)/sum(r['decode_s'] for r in subset)
            avg=sum(r['wall_s'] for r in subset)/len(subset)
            print(f'v{ver}   {rate:5.2f} tokens/s   {avg:.1f}s mean total')
        print('All outputs matched byte for byte.' if len({r['sha256'] for r in rows})==1
              else 'Outputs differ. Check the .out files in the output folder.')
if __name__=='__main__':
    try:main()
    except KeyboardInterrupt:sys.exit('Test stopped.')
    except subprocess.CalledProcessError as e:sys.exit(e.stderr or str(e))
    except (OSError,RuntimeError) as e:sys.exit(str(e))
