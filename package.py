"""Build the Taffer's Co-op download: mods-src/_coop/dist/tfcoop-<version>.zip

The zip mirrors the game folder, so players unpack it straight into it:
    dxgi.dll            Taffer's Engine (built from engine/, the submodule; v54)
    tfengine/plugins/tfcoop.dll   Taffer's Co-op, a plugin of the engine (switches itself on when the mod is enabled)
    mods/tfcoop.kpf     scripts, data and the Co-op page (menu/: Taffer's Engine serves it; enable in Extras > Mods)
    mods/tfengine.kpf   Taffer's Engine's menu pages (engine/tfengine, as its own package.py builds it; enable TFENGINE)
    Taffer's Co-op README.txt, Taffer's Engine README.txt

Nothing is written to the game folder. Run: python -I mods-src/_coop/package.py
"""
import json
import os
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
# mods-src (build.py): this folder's parent, or TFCOOP_MODS_SRC for a checkout elsewhere (a git worktree); the package is
# then this checkout's own tfcoop folder
SRC = os.environ.get('TFCOOP_MODS_SRC') or os.path.dirname(HERE)
sys.path.insert(0, SRC)
import build  # noqa: E402  (mods-src/build.py: payload() and content() expand //@include lines)

ROOT = os.path.join(HERE, 'tfcoop')
PKG = ROOT if os.environ.get('TFCOOP_MODS_SRC') else '_coop/tfcoop'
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
    plugin = os.path.join(HERE, 'tfcoop.dll')
    for f in (dll, plugin):
        if not os.path.exists(f):
            sys.exit(f'{os.path.basename(f)} missing: build it first (README.md, Building)')
    # v54: the version tfcoop.dll reports (COOP_VERSION_TEXT) has to be modinfo.json's
    src = open(os.path.join(HERE, 'tfcoop.c'), encoding='utf-8').read()
    import re
    m = re.search(r'#define COOP_VERSION_TEXT "([^"]+)"', src)
    if not m or m.group(1) != info['version']:
        sys.exit(f"tfcoop.c COOP_VERSION_TEXT {m.group(1) if m else '?'} != modinfo.json {info['version']}")
    if os.path.getmtime(plugin) < os.path.getmtime(os.path.join(HERE, 'tfcoop.c')):
        sys.exit('tfcoop.dll is older than tfcoop.c: build it again')
    out_dir = os.path.join(HERE, 'dist')
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, f"tfcoop-{info['version']}.zip")
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        z.write(dll, 'dxgi.dll')
        z.write(plugin, 'tfengine/plugins/tfcoop.dll')
        z.writestr(zipfile.ZipInfo('mods/tfcoop.kpf', date_time=DATE), kpf_bytes())
        z.writestr(zipfile.ZipInfo('mods/tfengine.kpf', date_time=DATE), engine_kpf_bytes())   # v53: Taffer's Engine's pages
        z.write(os.path.join(ROOT, 'README.txt'), "Taffer's Co-op README.txt")
        z.write(os.path.join(HERE, 'engine', 'tfengine', 'README.txt'), "Taffer's Engine README.txt")
    with zipfile.ZipFile(out) as z:
        assert z.testzip() is None
        names = z.namelist()
    print(f'{out}: {len(names)} files')
    for n in names:
        print('  ' + n)


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--kpf':   # just the kpf, to that path (modtest.ps1: the test copy's mods\)
        checked()
        tmp = sys.argv[2] + '.new'   # v55: written beside it and moved over it: an existing file (a test copy's may be a hardlink) is replaced, never written into
        open(tmp, 'wb').write(kpf_bytes())
        os.replace(tmp, sys.argv[2])
        print(f'{sys.argv[2]}: kpf written')
    else:
        main()
