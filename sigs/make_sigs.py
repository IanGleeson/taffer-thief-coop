#!/usr/bin/env python3
"""Byte patterns for the co-op proxy's game addresses.

    python -I make_sigs.py <old build dir> <new build dir> [--write]

Each build dir holds Thief1Remastered.exe and miss05-windows-x86_64.dll (C:\\Users\\Ian_G\\tools\\t1r_builds\\<stamp>).
For every address in sigs.txt (as it was in the OLD build) this builds a byte pattern that occurs exactly once
in the old build's code, looks for it in the new build, and reports where it landed. Code addresses get a pattern
at (or near) the address itself; data addresses get a pattern on the instructions that read or write them
(RIP-relative), and the address is computed from that instruction's displacement. Call/jump targets and
RIP-relative displacements are wildcards, so a pattern survives code moving around it.

--write writes ../tfc_sigs.h (the proxy resolves the patterns at start-up; each entry also carries the address
it had in the new build as a hint, checked first). Run it again after every game update: anything not found is
listed with what was tried, for a look in Ghidra.
"""
import os, re, struct, sys
import pefile
from capstone import Cs, CS_ARCH_X86, CS_MODE_64, CS_GRP_JUMP, CS_GRP_CALL
from capstone import x86

HERE = os.path.dirname(os.path.abspath(__file__))
FILES = {'exe': 'Thief1Remastered.exe', 'm05': 'miss05-windows-x86_64.dll'}
MIN_LEN, MAX_LEN = 10, 96

md = Cs(CS_ARCH_X86, CS_MODE_64)
md.detail = True


class Img:
    def __init__(self, path):
        pe = pefile.PE(path, fast_load=True)
        self.stamp = pe.FILE_HEADER.TimeDateStamp
        self.size = pe.OPTIONAL_HEADER.SizeOfImage
        self.secs = []
        for s in pe.sections:
            name = s.Name.rstrip(b'\0').decode('latin1')
            self.secs.append((name, s.VirtualAddress, s.Misc_VirtualSize, s.get_data()))
            if name == '.text':
                self.tva, data = s.VirtualAddress, s.get_data()
                self.text = data[:s.Misc_VirtualSize]
        self.funcs = []
        for name, va, vs, data in self.secs:
            if name == '.pdata':
                for i in range(0, min(vs, len(data)) - 11, 12):
                    b, e, u = struct.unpack_from('<III', data, i)
                    if b: self.funcs.append((b, e))
        self.funcs.sort()
        self._xref = None

    def sec(self, rva):
        for name, va, vs, data in self.secs:
            if va <= rva < va + max(vs, len(data)): return name
        return '?'

    def func_of(self, rva):
        lo, hi = 0, len(self.funcs) - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            b, e = self.funcs[mid]
            if rva < b: hi = mid - 1
            elif rva >= e: lo = mid + 1
            else: return b, e
        return None

    def decode(self, rva, nbytes):
        off = rva - self.tva
        return list(md.disasm(self.text[off:off + nbytes + 16], rva))

    def find(self, pat, limit=3):
        """All places (rva) where the masked pattern matches, at most limit."""
        best, bs = b'', 0
        i = 0
        while i < len(pat):
            if pat[i] is None: i += 1; continue
            j = i
            while j < len(pat) and pat[j] is not None: j += 1
            if j - i > len(best): best, bs = bytes(pat[i:j]), i
            i = j
        out, t, n = [], self.text, len(pat)
        k = t.find(best)
        while k != -1:
            base = k - bs
            if 0 <= base and base + n <= len(t) and all(p is None or t[base + q] == p for q, p in enumerate(pat)):
                out.append(base + self.tva)
                if len(out) >= limit: break
            k = t.find(best, k + 1)
        return out

    def xrefs(self, targets):
        """rva of every RIP-relative instruction whose operand address is one of targets: {target: [insn rva]}"""
        want = {}
        for T in targets:
            for tail in (0, 1, 2, 4):
                want.setdefault(T - tail, []).append(T)
        hits = {}
        t, tva = self.text, self.tva
        for a in range(4):
            mv = memoryview(t[a:len(t) - ((len(t) - a) % 4)]).cast('i')
            base = tva + a + 4
            for idx, d in enumerate(mv):
                key = base + 4 * idx + d
                if key in want:
                    hits.setdefault(a + 4 * idx, set()).update(want[key])
        out = {T: [] for T in targets}
        for p, Ts in hits.items():
            for k in range(2, 8):
                if p - k < 0: continue
                for ins in md.disasm(t[p - k:p - k + 16], tva + p - k, 1):
                    if ins.disp_offset != k or ins.disp_size != 4: continue
                    mem = [o for o in ins.operands if o.type == x86.X86_OP_MEM and o.mem.base == x86.X86_REG_RIP]
                    if not mem: continue
                    tgt = ins.address + ins.size + mem[0].mem.disp
                    if tgt in Ts and ins.address not in out[tgt]: out[tgt].append(ins.address)
        return out


def masked(ins):
    b = list(ins.bytes)
    for o in ins.operands:
        if o.type == x86.X86_OP_MEM and o.mem.base == x86.X86_REG_RIP and ins.disp_size:
            for q in range(ins.disp_offset, ins.disp_offset + ins.disp_size): b[q] = None
    if (ins.group(CS_GRP_JUMP) or ins.group(CS_GRP_CALL)) and ins.imm_size == 4:
        for q in range(ins.imm_offset, ins.imm_offset + 4): b[q] = None
    return b


def pattern_at(img, anchor, must_cover=None, stop=None):
    """Shortest pattern from anchor that is unique in img (None if none within MAX_LEN)."""
    pat = []
    for ins in img.decode(anchor, MAX_LEN):
        if stop and ins.address >= stop: break
        pat += masked(ins)
        if len(pat) > MAX_LEN: break
        if len(pat) < MIN_LEN: continue
        if must_cover and anchor + len(pat) < must_cover: continue
        if len(img.find(pat, 2)) == 1: return pat
        if ins.mnemonic in ('ret', 'int3', 'jmp') and stop is None: break
    return None


def boundaries(img, site):
    """Instruction starts to try as anchors for a code site: the site, then nearby ones (nearest first)."""
    f = img.func_of(site)
    before, after = [], []
    if f:
        b, e = f
        for ins in img.decode(b, min(e - b, 0x4000)):
            if ins.address >= e: break
            if ins.address < site: before.append(ins.address)
            elif ins.address > site: after.append(ins.address)
            if ins.address > site + 0x60: break
    else:
        for ins in img.decode(site, 0x60):
            if ins.address > site: after.append(ins.address)
    before = before[::-1][:24]
    out = [site]
    for i in range(max(len(before), len(after))):
        if i < len(before): out.append(before[i])
        if i < len(after): out.append(after[i])
    return out, (f[1] if f else None)


def code_sig(old, new, rva):
    tried = 0
    anchors, fend = boundaries(old, rva)
    for a in anchors:
        pat = pattern_at(old, a, stop=fend)
        if not pat: continue
        tried += 1
        hits = new.find(pat, 2)
        if len(hits) == 1:
            return dict(kind=0, pat=pat, off=rva - a, new=hits[0] + (rva - a), at=hits[0])
        if tried >= 12: break
    return dict(fail=f'code: {tried} unique old patterns, none unique in the new build')


def data_sig(old, new, rva, oxr, nimg_cache):
    """Pattern on instructions that use the address; up to two that agree in the new build."""
    found, cand = [], []
    for T, add in ([(rva, 0)] if oxr.get(rva) else []):
        cand += [(x, add) for x in oxr[T]]
    if not cand:
        return None
    for x, add in cand:
        ins = old.decode(x, 16)[0]
        anchors, fend = boundaries(old, x)
        for a in anchors[:10]:
            if a > x: continue                # the pattern has to include the instruction
            pat = pattern_at(old, a, must_cover=x + ins.size, stop=fend)
            if not pat: continue
            hits = new.find(pat, 2)
            if len(hits) != 1: continue
            dpos = (x - a) + ins.disp_offset
            end = (x - a) + ins.size
            m = hits[0] - new.tva
            nd = struct.unpack_from('<i', new.text, m + dpos)[0]
            found.append(dict(pat=pat, dispOff=dpos, end=end, new=hits[0] + end + nd + add, addend=add, at=hits[0]))
            break
        if len(found) >= 3: break
    if not found: return dict(fail=f'data: {len(cand)} references, no pattern unique in both builds')
    news = {f['new'] for f in found}
    if len(news) != 1: return dict(fail='data: references disagree in the new build: ' + ', '.join(hex(v) for v in sorted(news)))
    r = dict(kind=1, **found[0])
    if len(found) > 1:
        r.update(pat2=found[1]['pat'], dispOff2=found[1]['dispOff'], end2=found[1]['end'], at2=found[1]['at'])
    r['refs'] = len(found)
    return r


def patstr(pat):
    return ' '.join('??' if b is None else f'{b:02X}' for b in pat)


def main():
    if len(sys.argv) < 3: print(__doc__); return 2
    oldd, newd, write = sys.argv[1], sys.argv[2], '--write' in sys.argv
    entries = []
    for line in open(os.path.join(HERE, 'sigs.txt'), encoding='utf-8'):
        line = line.split('#', 1)[0].strip()
        if not line: continue
        parts = line.split()
        entries.append((parts[0], int(parts[1], 16), parts[2] if len(parts) > 2 else 'exe'))
    imgs = {}
    for mod in {e[2] for e in entries}:
        imgs[mod] = (Img(os.path.join(oldd, FILES[mod])), Img(os.path.join(newd, FILES[mod])))
    oxr = {}
    for mod, (o, n) in imgs.items():
        targets = [r for (nm, r, m) in entries if m == mod and o.sec(r) != '.text']
        # a data address nothing uses directly is reached through the nearest used address below it
        oxr[mod] = o.xrefs(targets)
        missing = [T for T in targets if not oxr[mod][T]]
        if missing:
            near = o.xrefs([T - d for T in missing for d in range(1, 0x81)])
            for T in missing:
                for d in range(1, 0x81):
                    if near.get(T - d):
                        oxr[mod][T] = None   # marker: via a base
                        oxr[mod][('base', T)] = (T - d, d, near[T - d])
                        break
    res, fails = [], 0
    for name, rva, mod in entries:
        o, n = imgs[mod]
        sec = o.sec(rva)
        if sec == '.text':
            r = code_sig(o, n, rva)
        else:
            xr = oxr[mod]
            if xr.get(rva):
                r = data_sig(o, n, rva, xr, None)
            elif ('base', rva) in xr:
                B, d, refs = xr[('base', rva)]
                r = data_sig(o, n, B, {B: refs}, None)
                if r and 'fail' not in r: r['new'] += d; r['addend'] = d
            else:
                r = dict(fail='data: nothing in the code uses it (or anything within 0x80 below it)')
        r = r or dict(fail='?')
        r.update(name=name, old=rva, mod=mod, sec=sec)
        res.append(r)
        if 'fail' in r:
            fails += 1
            print(f'FAIL {name:26} {mod} {sec:7} 0x{rva:07X}  {r["fail"]}')
        else:
            extra = (' +%#x' % r['addend']) if r.get('addend') else ''
            refs = f" refs={r.get('refs', '')}" if r['kind'] else ''
            print(f'ok   {name:26} {mod} {sec:7} 0x{rva:07X} -> 0x{r["new"]:07X}  ({r["new"] - rva:+#x}){extra}{refs}  len {len(r["pat"])}')
    print(f'{len(res) - fails} of {len(res)} found' + (f', {fails} FAILED' if fails else ''))
    if write and not fails:
        o, n = imgs['exe']
        out = [f'// tfc_sigs.h - written by sigs/make_sigs.py: do not edit. Patterns made from Thief1Remastered.exe {o.stamp:08X},',
               f'// checked against {n.stamp:08X} (hints = the addresses in that build, tried first).',
               '// kind 0: code, address = match + off. kind 1: data, address = match + end + disp32 at match + dispOff (+ addend);',
               '// pat2 (when present) is a second reference that has to agree. at/at2 = where the pattern starts and hint =',
               '// the address, both in the checked build: tried first, the code is scanned only when they do not match.', '',
               f'#define TFC_SIG_BUILD_STAMP 0x{n.stamp:08X}u', f'#define TFC_SIG_BUILD_SIZE  0x{n.size:08X}u', '',
               'enum {']
        for r in res: out.append(f'    SIG_{r["name"]},')
        out += ['    SIG_COUNT', '};', '',
                'typedef struct { const char *name; unsigned char mod, kind; int off; const char *pat;',
                '                 int dispOff, end, addend; const char *pat2; int dispOff2, end2; unsigned at, at2, hint; } TfcSig;', '',
                'static const TfcSig g_sigDefs[SIG_COUNT] = {']
        for r in res:
            mod = 1 if r['mod'] == 'm05' else 0
            if r['kind'] == 0:
                out.append(f'    {{ "{r["name"]}", {mod}, 0, {r["off"]}, "{patstr(r["pat"])}", 0, 0, 0, 0, 0, 0, 0x{r["at"]:X}u, 0, 0x{r["new"]:X}u }},')
            else:
                p2 = f'"{patstr(r["pat2"])}", {r["dispOff2"]}, {r["end2"]}, 0x{r["at"]:X}u, 0x{r["at2"]:X}u' if 'pat2' in r else f'0, 0, 0, 0x{r["at"]:X}u, 0'
                out.append(f'    {{ "{r["name"]}", {mod}, 1, 0, "{patstr(r["pat"])}", {r["dispOff"]}, {r["end"]}, {r.get("addend", 0)}, {p2}, 0x{r["new"]:X}u }},')
        out += ['};', '', 'static unsigned g_rva[SIG_COUNT];', '']
        for r in res: out.append(f'#define {r["name"]} (g_rva[SIG_{r["name"]}])')
        with open(os.path.join(HERE, '..', 'tfc_sigs.h'), 'w', newline='\n') as f: f.write('\n'.join(out) + '\n')
        print('wrote tfc_sigs.h')
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
