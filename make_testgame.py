"""Make or refresh the test copy of the game that co-op test runs use (D:\\ThiefTest by default).

Every game file is a hardlink to the real install (same drive, no extra space), except the co-op files the test
runs stage themselves (dxgi.dll, local\\, res\\, steam_appid.txt, mods\\tfcoop.kpf). Test runs then never touch the
real game folder: set TFCOOP_GAME=D:\\ThiefTest for coop_run.ps1 / modtest.ps1 (both copies start from the exe).

Refresh after a game update: Steam replaces changed files, so their links in the test copy still hold the old
contents; this script relinks every file that is no longer the same file and drops files the game no longer has.
Shared even so: Saved Games (cam_mod.ini, saves, settings, logs) - Windows keeps one per user.

A hardlink shares contents: never write INTO a linked file in the test copy (delete it first). Nothing in the
harness does.

Run: python -I mods-src/_coop/make_testgame.py [target folder]
"""
import os
import sys

GAME = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TEST = sys.argv[1] if len(sys.argv) > 1 else r'D:\ThiefTest'
SKIP_DIRS = {'mods-src', '_dromed', '.claude', '.git', 'local', 'res'}
SKIP_FILES = {'dxgi.dll', 'steam_appid.txt', os.path.join('mods', 'tfcoop.kpf')}


def wanted():
    for root, dirs, files in os.walk(GAME):
        rel = os.path.relpath(root, GAME)
        if rel == '.':
            dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for f in files:
            r = os.path.normpath(os.path.join(rel, f))
            if r not in SKIP_FILES and not (rel == '.' and (f.startswith('assert_') or f.endswith('.dmp') or f == 'crashlog.tar')):
                yield r


def main():
    if os.path.splitdrive(TEST)[0].lower() != os.path.splitdrive(GAME)[0].lower():
        sys.exit('the test copy must be on the same drive as the game (hardlinks)')
    linked = relinked = kept = 0
    want = set(wanted())
    for r in sorted(want):
        src, dst = os.path.join(GAME, r), os.path.join(TEST, r)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.exists(dst):
            if os.path.samefile(src, dst):
                kept += 1
                continue
            os.remove(dst)   # an old link (the game was updated) or a stray file
            relinked += 1
        else:
            linked += 1
        os.link(src, dst)
    dropped = 0
    for root, dirs, files in os.walk(TEST):
        rel = os.path.relpath(root, TEST)
        if rel == '.':
            dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for f in files:
            r = os.path.normpath(os.path.join(rel, f))
            if r in want or r in SKIP_FILES:
                continue
            if rel == '.' and (f.startswith('assert_') or f.endswith('.dmp') or f == 'crashlog.tar'):
                continue   # a test run's crash files: left for a look
            os.remove(os.path.join(TEST, r))   # the game no longer has it
            dropped += 1
    print(f'{TEST}: {kept} unchanged, {linked} new, {relinked} relinked, {dropped} dropped')
    if not os.path.exists(os.path.join(TEST, 'mods', 'tfcoop.kpf')):
        print('note: no mods\\tfcoop.kpf in the test copy yet - modtest.ps1 writes one (coop_run stages res\\ over it)')


if __name__ == '__main__':
    main()
