"""Generate fixed offsets only from the exact, validated local model headers."""
from pathlib import Path
from hashlib import sha256
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.make_ple_only import parse

IQ2 = [
    ('iq2', 'Qwen4-35B-A3B-experts-IQ2XS-IQ3XXS-core.gguf', 13576174848, 11004672,
     '6087e986bd707f906bca15c1e06941dde5780aa87f0fa95561811c22ddab31f8'),
]
IQ3 = [
    ('iq3', 'Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf', 16092757248, 11004672,
     'ffdf12cf6a94f0881a6c4195b16ea595893c416fdfaad2ec7f3d63bfa7be161e'),
]
Q4 = [
    ('q4', 'Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf', 10948032, 10948032,
     '3541f3a49fa532033534566924d059f408365636fb0bb7e43743e3a1868e972c'),
    ('part2', 'Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf', 27989660224, 8768,
     '8997b125ab7eebbbb664f99274176314c90dca06279f2e851c4c6a39edb38eb4'),
    ('part3', 'Qwen4-35B-A3B-Q4_K_M-00003-of-00003.gguf', 4897230240, 48032,
     '728d32bd36b902bee3faf72e39c0a6eedaa6566372dd6336dde6015ed840395b'),
]
MTP = [
    ('mtp', 'mtp-Qwen4-35B-A3B-Q8_0.gguf', 2006805984, 10949088,
     '19c912e3a4732bf021394b43967f01ed36b0d19b0bf4c568d012ec5a084e57c3'),
]

def validated(path, size, header, digest):
    source = Path('models') / path
    if source.stat().st_size != size:
        raise ValueError('Unexpected model size: ' + path)
    with source.open('rb') as f:
        if sha256(f.read(header)).hexdigest() != digest:
            raise ValueError('Incompatible GGUF header: ' + path)
    _, _, tensors, _, offset = parse(source)
    if offset != header:
        raise ValueError('Unexpected tensor offset: ' + path)
    return tensors

def generate(label, files, required):
    # Publish offsets only for a complete set of verified shards. The app can
    # still be built with just its default quantization and the shared draft.
    try:
        layouts = {name: validated(*spec) for name, *spec in files}
    except (OSError, ValueError) as exc:
        if required:
            raise SystemExit(str(exc)) from exc
        print(f'Skipping optional {label} layout: {exc}', file=sys.stderr)
        layouts = {}
    if label:
        print(f'constexpr bool has{label}Layout = {str(bool(layouts)).lower()};')
    for name, path, size, header, digest in files:
        print(f'constexpr FileInfo {name}Info = {{"models/{path}",{size},{header},"{digest}"}};')
        if name == 'q4':  # Shard 1 contains only the tokenizer and metadata.
            continue
        print('constexpr TensorInfo '+name+'Tensors[] = {')
        if not layouts:  # C++ requires a nonempty array even for a disabled layout.
            print('    {"", 0, 0, 0, 0},')
        for key, dims, dtype, start in layouts.get(name, ()):
            if name == 'mtp' and not key.startswith("blk."):
                continue  # the two large embedding/output tensors duplicate the core
            print('    {"%s", %d, %d, %d, %d},' % (key,header+start,dtype,dims[0],dims[1] if len(dims)>1 else 1))
        print('};')

if sys.argv[1:] not in ([], ['--q4']):
    raise SystemExit('usage: layout.py [--q4]')
q4_default = sys.argv[1:] == ['--q4']
if q4_default:
    print('#define QWEN_Q4 1')
generate('IQ2', IQ2, required=False)
generate('IQ3', IQ3, required=not q4_default)
generate('Q4', Q4, required=q4_default)
generate(None, MTP, required=True)
