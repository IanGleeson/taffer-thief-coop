"""Build the Taffer's Co-op download: mods-src/_coop/dist/tfcoop-<version>.zip

The zip mirrors the game folder, so players unpack it straight into it:
    dxgi.dll            the co-op proxy (switches itself on when the mod is enabled)
    local/menu/...      the Co-op page (the proxy mounts <game>/local)
    mods/tfcoop.kpf     scripts and data (enable in Extras > Mods)
    mods/tfengine.kpf   Taffer's Engine's menu pages (engine/tfengine, as its own package.py builds it; enable TFENGINE)
    Taffer's Co-op README.txt

Nothing is written to the game folder. Run: python -I mods-src/_coop/package.py
"""
import json
import os
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.dirname(HERE)
sys.path.insert(0, SRC)
import build  # noqa: E402  (mods-src/build.py: payload() and content() expand //@include lines)

PKG = '_coop/tfcoop'
ROOT = os.path.join(HERE, 'tfcoop')
DATE = (2026, 12, 9, 0, 0, 0)


def kpf_bytes():
    """The kpf as build.py dist would write it, but in memory."""
    import io
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w', zipfile.ZIP_STORED) as z:
        for f in ('modinfo.json', 'README.txt', 'modimage.png'):
            p = os.path.join(ROOT, f)
            if os.path.exists(p):
                z.write(p, f)
        for rel, ap in build.payload(PKG):
            z.writestr(zipfile.ZipInfo(rel, date_time=DATE), build.content(ap))
    return buf.getvalue()


def engine_kpf_bytes():
    """tfengine.kpf from the submodule (engine/package.py's kpf_bytes: art_src/ left out, fixed order and date)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location('engine_package', os.path.join(HERE, 'engine', 'package.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.kpf_bytes()


def checked():
    """build.py check for tfcoop (syntax, versions, defaults): nothing is written if it fails."""
    if build.check([PKG]):
        sys.exit('stopped: fix the errors build.py check found in tfcoop first')


def main():
    checked()
    info = json.load(open(os.path.join(ROOT, 'modinfo.json'), encoding='utf-8'))
    dll = os.path.join(HERE, 'dxgi.dll')
    if not os.path.exists(dll):
        sys.exit('dxgi.dll missing: build it first (README.md, Building)')
    out_dir = os.path.join(HERE, 'dist')
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, f"tfcoop-{info['version']}.zip")
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        z.write(dll, 'dxgi.dll')
        local = os.path.join(ROOT, 'local')
        for dirpath, _, files in os.walk(local):
            for f in sorted(files):
                ap = os.path.join(dirpath, f)
                z.write(ap, os.path.relpath(ap, ROOT).replace(os.sep, '/'))
        z.writestr(zipfile.ZipInfo('mods/tfcoop.kpf', date_time=DATE), kpf_bytes())
        z.writestr(zipfile.ZipInfo('mods/tfengine.kpf', date_time=DATE), engine_kpf_bytes())   # v53: Taffer's Engine's pages
        z.write(os.path.join(ROOT, 'README.txt'), "Taffer's Co-op README.txt")
    with zipfile.ZipFile(out) as z:
        assert z.testzip() is None
        names = z.namelist()
    print(f'{out}: {len(names)} files')
    for n in names:
        print('  ' + n)


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--kpf':   # just the kpf, to that path (modtest.ps1: the test copy's mods\)
        checked()
        open(sys.argv[2], 'wb').write(kpf_bytes())
        print(f'{sys.argv[2]}: kpf written')
    else:
        main()
