"""Fetch only the pinned public model for the optional macOS Core ML smoke test."""
import concurrent.futures, hashlib, os, re, shutil, sys, time, urllib.request
from pathlib import Path
swift = Path("Sources/VSWeights.swift").read_text(encoding="utf-8")
def field(name):
    return re.search(r'static let '+name+r' = "([^"]+)"', swift)[1]
table = swift.split('static let files = """\n', 1)[1].split('\n"""', 1)[0]
assert hashlib.sha256(table.encode("ascii")).hexdigest() == field("fingerprint")
assert field("repository") == "tinytrashlabs/Qwen3-TTS-0.6B-Base-ANE"
assert re.fullmatch('[a-f0-9]{40}', field('revision'))
base = 'https://huggingface.co/'+field('repository')+'/resolve/'+field("revision")+'/'
items = [r.split(' ') for r in table.splitlines()]
out = Path(sys.argv[1])
stage = out.parent / 'sources'
stage.mkdir(parents=True, exist_ok=True)
def fetch(item):
    sha, size, path = item
    assert re.fullmatch(r'[A-Za-z0-9_.\-/]+', path) and '..' not in path and not path.startswith('/')
    f = stage / sha
    if f.is_file() and f.stat().st_size == int(size):
        h = hashlib.sha256()
        with f.open('rb') as src:
            for b in iter(lambda:src.read(1<<20), b''): h.update(b)
        if h.hexdigest() == sha:
            return
    for retry in range(6):
        tmp = f.with_suffix('.'+str(hash(path))+'.part')
        try:
            h = hashlib.sha256()
            with urllib.request.urlopen(base+path+'?download=true', timeout=90) as src, tmp.open('wb') as dst:
                n = 0
                while True:
                    b = src.read(1<<20)
                    if not b: break
                    n += len(b)
                    if n > int(size): raise ValueError('oversize')
                    dst.write(b)
                    h.update(b)
            if h.hexdigest() != sha or n != int(size): raise ValueError('model digest')
            os.replace(tmp, f)
            return
        except Exception as ex:
            print('Retry', retry, path, type(ex).__name__, getattr(ex, 'code', ''), flush=True)
            if retry == 5: raise SystemExit('public fixture unavailable: '+path)
            time.sleep(2**retry)
with concurrent.futures.ThreadPoolExecutor(5) as pool:
    list(pool.map(fetch, list({r[0]: r for r in items}.values())))
with out.open('wb') as stream:
    stream.write(('FFMODEL1 '+field('fingerprint')+'\n').encode('ascii'))
    for sha, size, path in items:
        with (stage/sha).open('rb') as f:
            shutil.copyfileobj(f, stream, 1<<20)
print('Verified fixture',len(items),'pinned files,',out.stat().st_size,'bytes')

