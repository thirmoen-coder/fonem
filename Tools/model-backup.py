"""Stage the exact models in a dedicated draft release. No arguments = validate only."""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import shutil
import sys
import tempfile
import time

REPO = 'thirmoen-coder/fonem'
TAG = 'models-v1'
ROOT = Path(__file__).resolve().parents[1]
LICENSES = {
    'OpenAI-MIT.txt': ('https://raw.githubusercontent.com/openai/whisper/main/LICENSE',
                       'b5d65a59060e68c4ff940e1eddfa6f94b2d68fdf58ed7f4dd57721c997e35e9d'),
    'Apache-2.0.txt': ('https://www.apache.org/licenses/LICENSE-2.0.txt',
                       'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30'),
}

def catalog():
    source = (ROOT/'Sources/SpeechEngine.swift').read_text()
    integrity = (ROOT/'Sources/ModelIntegrity.swift').read_text()
    files = re.findall(r'id: "([\w-]+)", name: .*?fileName: "([\w.-]+)",\s+address: "(https://huggingface.co/[^"]+)"', source, re.S)
    pins = {key: (int(size), digest) for key, size, digest in
            re.findall(r'case "([\w-]+)": return \(([0-9_]+), "([0-9a-f]{64})"\)', integrity)}
    if len(files) != 7 or len(set(f[1] for f in files)) != 7 or set(f[0] for f in files) != set(pins):
        raise RuntimeError("Catalogue and embedded integrity checks disagree")
    for key, name, url in files:
        if not re.fullmatch(r'[\w.-]+\.bin', name) or not re.search(r'/resolve/[a-f0-9]{40}/', url):
            raise RuntimeError('Missing pinned URL or unsafe filename')
        size, digest = pins[key]
        if (size >= 2**31) != (key == 'nb-large') or size >= 2**32:
            raise RuntimeError('Check the split-file layout in ModelDownloader.swift')
        yield name, url, size, digest

def sha256(path):
    hasher = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(2**20), b''):
            hasher.update(chunk)
    return hasher.hexdigest()

def download(path, url, digest):
    subprocess.run(['curl','--proto','=https','--proto-redir','=https','-fsSL','--retry','4',
                    '--connect-timeout','25','--max-time','900','-o',str(path),url],check=True)
    if sha256(path) != digest:
        raise RuntimeError(f'Unexpected SHA-256 for {path.name}')

def gh(*args):
    return subprocess.check_output(['gh', *args, '--repo', REPO],text=True)

def draft():
    data = json.loads(gh('release','view',TAG,'--json','isDraft,isPrerelease,assets,tagName'))
    if not data['isDraft'] or not data['isPrerelease'] or data['tagName'] != TAG:
        raise RuntimeError('Expected a separate, unpublished models-v1 pre-release')
    return {a['name']:a.get('digest') for a in data['assets']}

def put(path):
    digest = 'sha256:'+sha256(path)
    for attempt in range(4):
        assets = draft()
        if path.name in assets:
            if assets[path.name] != digest:
                raise RuntimeError(f'Refusing to overwrite {path.name}')
            print('Verified',path.name,digest,flush=True)
            return
        if attempt < 3:
            try:
                gh('release','upload',TAG,str(path))
            except subprocess.CalledProcessError:
                time.sleep(4)
    raise RuntimeError(f"No verified asset for {path.name}")

def split_model(file, first_bytes=1_600_000_000):
    # Use identical byte boundaries on macOS and on Linux.
    if not 0 < first_bytes < file.stat().st_size:
        raise ValueError('Expected two nonempty parts')
    first, second = (file.with_name(file.name+suffix) for suffix in ('.part1', '.part2'))
    with file.open('rb') as source:
        with first.open('wb') as part:
            left = first_bytes
            while left:
                chunk = source.read(min(left, 2**20))
                if not chunk:
                    raise EOFError(file.name)
                part.write(chunk)
                left -= len(chunk)
        with second.open('wb') as part:
            shutil.copyfileobj(source,part,2**20)
    return first,second

def stage(models, folder):
    draft()
    for name,(url,digest) in LICENSES.items():
        download(folder/name,url,digest)
        put(folder/name)
    put(ROOT/'NOTICE.md')
    sums = []
    for name,url,size,digest in models:
        file = folder/name
        print('Checking',name,flush=True)
        download(file,url,digest)
        if file.stat().st_size != size:
            raise RuntimeError(f'Unexpected length for {name}')
        sums.append(f'{digest}  {name}\n')
        if size >= 2**31:
            # Reassembly is byte-for-byte. Check the complete digest in the app.
            for part in split_model(file):
                put(part)
                part.unlink()
        else:
            put(file)
        file.unlink()
    manifest = folder/'SHA256SUMS.txt'
    manifest.write_text(''.join(sums))
    put(manifest)

if __name__ == '__main__':
    models = list(catalog())
    print(len(models),'models,',sum(x[2] for x in models),'bytes')
    if sys.argv[1:] == ['--stage']:
        with tempfile.TemporaryDirectory() as temp:
            stage(models,Path(temp))
    elif sys.argv[1:]:
        sys.exit('Usage: python3 Tools/model-backup.py [--stage]')
