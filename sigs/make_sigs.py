#!/usr/bin/env python3
"""Byte patterns for the co-op proxy's game addresses.

    python -I make_sigs.py <old build dir> <new build dir> [--write]

Each build dir holds Thief1Remastered.exe and miss05-windows-x86_64.dll (C:\\Users\\Ian_G\\tools\\t1r_builds\\<stamp>).
For every address in sigs.txt (as it was in the OLD build) this builds a byte pattern that occurs exactly once
in the old build's code, looks for it in the new build, and reports where it landed. Code addresses get a pattern
at (or near) the address itself; data addresses get a pattern on the instructions that read or write them
(RIP-relative), and the address is computed from that instruction's displacement. Call/jump targets and
RIP-relative displacements are wildcards, so a pattern survives code moving around it.

Structure offsets (v41): an entry with @<rva> sites is a field offset, not an address. Each site is an instruction
(in the OLD build) whose disp8/disp32 (or imm32) is that offset, e.g. mov eax,[rcx+1CCh]; the pattern runs over it
with those bytes as wildcards and the proxy reads the offset out of the game's own code. A second site, where there
is one, has to agree. So a game update that changes a structure the proxy reads either moves the value with it or
breaks the pattern (reported like a missing address), instead of the proxy using a stale offset.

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
MIN_LEN, MAX_LEN = 16, 96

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
        self._bounds = {}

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

    def bounds(self, f):
        """Instruction starts of function f (linear decode from its .pdata start; cached)."""
        if f not in self._bounds:
            b, e = f
            self._bounds[f] = {i.address for i in self.decode(b, e - b) if i.address < e}
        return self._bounds[f]

    def aligned(self, addr):
        f = self.func_of(addr)
        return f is None or addr in self.bounds(f)

    def xrefs(self, targets, absolute=False):
        """References to targets: {target: [insn rva, ...]}, one instruction per displacement (the decode that
        lines up with its function's own decode). absolute=False: RIP-relative operands (address = next insn +
        disp32). absolute=True: [reg(+reg*s)+disp32] operands whose disp32 IS the rva (image-base-relative tables)."""
        want = {}
        for T in targets:
            for tail in ((0,) if absolute else (0, 1, 2, 4)):
                want.setdefault(T - tail, []).append(T)
        hits = {}
        t, tva = self.text, self.tva
        for a in range(4):
            mv = memoryview(t[a:len(t) - ((len(t) - a) % 4)]).cast('i')
            base = 0 if absolute else tva + a + 4
            step = 0 if absolute else 4
            for idx, d in enumerate(mv):
                key = base + step * idx + d
                if key in want:
                    hits.setdefault(a + 4 * idx, set()).update(want[key])
        out = {T: [] for T in targets}
        for p, Ts in sorted(hits.items()):
            decs = []
            for k in range(2, 8):
                if p - k < 0: continue
                for ins in md.disasm(t[p - k:p - k + 16], tva + p - k, 1):
                    if ins.disp_offset != k or ins.disp_size != 4: continue
                    mem = [o for o in ins.operands if o.type == x86.X86_OP_MEM]
                    if not mem: continue
                    m = mem[0].mem
                    if absolute:
                        if m.base == x86.X86_REG_RIP or (m.base == 0 and m.index == 0): continue
                        tgt = m.disp & 0xFFFFFFFF
                    else:
                        if m.base != x86.X86_REG_RIP: continue
                        tgt = ins.address + ins.size + m.disp
                    if tgt in Ts: decs.append((tgt, ins.address))
            good = [d for d in decs if self.aligned(d[1])]
            if good:
                tgt, at = good[0]
                out[tgt].append(at)
        return out


def masked(ins):
    b = list(ins.bytes)
    for o in ins.operands:
        if o.type == x86.X86_OP_MEM and o.mem.base == x86.X86_REG_RIP and ins.disp_size:
            for q in range(ins.disp_offset, ins.disp_offset + ins.disp_size): b[q] = None
    if (ins.group(CS_GRP_JUMP) or ins.group(CS_GRP_CALL)) and ins.imm_size == 4:
        for q in range(ins.imm_offset, ins.imm_offset + 4): b[q] = None
    return b


def pattern_at(img, anchor, must_cover=None, stop=None, wild=None):
    """Shortest pattern from anchor that is unique in img (None if none within MAX_LEN). wild = address of an
    instruction whose disp32 is an address itself (image-base-relative table): it is a wildcard too."""
    pat = []
    for ins in img.decode(anchor, MAX_LEN):
        if stop and ins.address >= stop: break
        mb = masked(ins)
        if ins.address == wild:
            for q in range(ins.disp_offset, ins.disp_offset + 4): mb[q] = None
        pat += mb
        if len(pat) > MAX_LEN: break
        if len(pat) < MIN_LEN: continue
        if must_cover and anchor + len(pat) < must_cover: continue
        if len(img.find(pat, 2)) == 1: return pat
        if ins.mnemonic in ('ret', 'int3', 'jmp') and stop is None: break
    return None


def boundaries(img, site):
    """Instruction starts to try as anchors: the site, then the ones before it (nearest first). The pattern always
    runs on to cover the site, so code inserted between an anchor and the site can't go unnoticed."""
    f = img.func_of(site)
    before = []
    if f:
        before = sorted(a for a in img.bounds(f) if a < site)[::-1][:24]
    return [site] + before, (f[1] if f else None)


def code_sig(old, new, rva):
    tried = 0
    anchors, fend = boundaries(old, rva)
    for a in anchors:
        pat = pattern_at(old, a, must_cover=rva + 1, stop=fend)
        if not pat: continue
        tried += 1
        hits = new.find(pat, 2)
        if len(hits) == 1:
            return dict(kind=0, pat=pat, off=rva - a, new=hits[0] + (rva - a), at=hits[0])
        if tried >= 12: break
    return dict(fail=f'code: {tried} unique old patterns, none unique in the new build')


def data_sig(old, new, refs, add=0, kind=1):
    """Pattern on instructions that use the address (refs, one per instruction); up to three that agree in the new
    build, the second from another function where possible. kind 1: RIP-relative, kind 2: disp32 is the rva."""
    if not refs: return None
    byfunc, order = {}, []
    for x in refs:   # one reference per function first, then the rest
        f = old.func_of(x)
        (order.append(x) if f not in byfunc else None)
        byfunc.setdefault(f, []).append(x)
    order += [x for x in refs if x not in order]
    found = []
    for x in order:
        ins = old.decode(x, 16)[0]
        anchors, fend = boundaries(old, x)
        for a in anchors[:10]:
            pat = pattern_at(old, a, must_cover=x + ins.size, stop=fend, wild=x if kind == 2 else None)
            if not pat: continue
            hits = new.find(pat, 2)
            if len(hits) != 1: continue
            dpos = (x - a) + ins.disp_offset
            end = (x - a) + ins.size
            m = hits[0] - new.tva
            nd = struct.unpack_from('<i', new.text, m + dpos)[0]
            val = (nd & 0xFFFFFFFF) + add if kind == 2 else hits[0] + end + nd + add
            found.append(dict(pat=pat, dispOff=dpos, end=end, new=val, addend=add, at=hits[0], func=old.func_of(x)))
            break
        if len(found) >= 3: break
    if not found: return dict(fail=f'data: {len(refs)} references, no pattern unique in both builds')
    news = {f['new'] for f in found}
    if len(news) != 1: return dict(fail='data: references disagree in the new build: ' + ', '.join(hex(v) for v in sorted(news)))
    r = dict(kind=kind, **{k: v for k, v in found[0].items() if k != 'func'})
    if len(found) > 1:
        r.update(pat2=found[1]['pat'], dispOff2=found[1]['dispOff'], end2=found[1]['end'], at2=found[1]['at'])
    r['refs'] = len(found)
    r['funcs'] = len({f['func'] for f in found})
    return r


def leaf_anchors(img, site):
    """Instruction starts before site in a function without .pdata (a leaf): decoded from the end of the int3
    padding before it (at most 64 bytes back), nearest first; [] when the decode doesn't land on site."""
    off = site - img.tva
    for back in range(1, 65):
        if off - back < 1 or img.text[off - back - 1] != 0xCC: continue
        start = site - back
        if start % 16: continue
        starts = [i.address for i in img.decode(start, back + 16) if i.address <= site]
        return sorted(a for a in starts if a < site)[::-1] if site in starts else []
    return []


def off_field(ins, val):
    """(position in the instruction, size) of the disp8/disp32 or imm32 that holds val, or None."""
    for o in ins.operands:
        if o.type == x86.X86_OP_MEM and o.mem.base not in (0, x86.X86_REG_RIP) and ins.disp_size in (1, 4) \
                and (o.mem.disp & 0xFFFFFFFF) == val:
            return ins.disp_offset, ins.disp_size
    for o in ins.operands:
        if o.type == x86.X86_OP_IMM and ins.imm_size == 4 and (o.imm & 0xFFFFFFFF) == val:
            return ins.imm_offset, 4
    return None


def off_sig(old, new, val, sites):
    """Kind 3: a structure offset read from the code. Pattern on each site (the instruction that holds val) with
    val's bytes as wildcards; unique in both builds; all sites found have to agree in the new build."""
    found = []
    for x in sites:
        ins = old.decode(x, 16)[0]
        fld = off_field(ins, val) if ins.address == x else None
        if not fld: return dict(fail=f'offset: the instruction at 0x{x:07X} ({ins.mnemonic} {ins.op_str}) does not hold 0x{val:X}')
        pos, size = fld
        f = old.func_of(x)
        if f: anchors, fend = boundaries(old, x)
        else: anchors, fend = [x] + leaf_anchors(old, x), None
        for a in anchors[:12]:
            wild = (x - a) + pos
            pat = []
            for i2 in old.decode(a, MAX_LEN):
                if fend and i2.address >= fend: break
                pat += masked(i2)
                if a + len(pat) >= x + ins.size:
                    for q in range(wild, wild + size): pat[q] = None
                if len(pat) > MAX_LEN: break
                if a + len(pat) < x + ins.size: continue
                if len(pat) >= MIN_LEN and len(old.find(pat, 2)) == 1: break
                # a leaf (no .pdata) ends at its ret: the pattern doesn't run on into the padding or the next function
                if i2.mnemonic in ('ret', 'int3', 'jmp') and fend is None: pat = None; break
            else:
                pat = None
            if not pat or not MIN_LEN <= len(pat) <= MAX_LEN or a + len(pat) < x + ins.size or len(old.find(pat, 2)) != 1: continue
            hits = new.find(pat, 2)
            if len(hits) != 1: continue
            raw = new.text[hits[0] - new.tva + wild:hits[0] - new.tva + wild + size]
            nv = int.from_bytes(raw, 'little', signed=True)
            found.append(dict(pat=pat, dispOff=wild, end=size, new=nv & 0xFFFFFFFF, at=hits[0]))
            break
        else:
            return dict(fail=f'offset: no pattern on 0x{x:07X} unique in both builds')
    news = {f['new'] for f in found}
    if len(news) != 1: return dict(fail='offset: sites disagree in the new build: ' + ', '.join(hex(v) for v in sorted(news)))
    r = dict(kind=3, **found[0])
    if len(found) > 1:
        r.update(pat2=found[1]['pat'], dispOff2=found[1]['dispOff'], end2=found[1]['end'], at2=found[1]['at'])
    r['refs'] = len(found)
    return r


def patstr(pat):
    return ' '.join('??' if b is None else f'{b:02X}' for b in pat)


def main():
    if len(sys.argv) < 3: print(__doc__); return 2
    oldd, newd, write = sys.argv[1], sys.argv[2], '--write' in sys.argv
    entries, offsites = [], {}
    for line in open(os.path.join(HERE, 'sigs.txt'), encoding='utf-8'):
        line = line.split('#', 1)[0].strip()
        if not line: continue
        parts = line.split()
        sites = [int(p[1:], 16) for p in parts[2:] if p.startswith('@')]   # v41: a structure offset's sites
        rest = [p for p in parts[2:] if not p.startswith('@')]
        entries.append((parts[0], int(parts[1], 16), rest[0] if rest else 'exe'))
        offsites[parts[0]] = sites
    imgs = {}
    for mod in {e[2] for e in entries}:
        imgs[mod] = (Img(os.path.join(oldd, FILES[mod])), Img(os.path.join(newd, FILES[mod])))
    oxr = {}   # name -> (refs, addend, kind)
    for mod, (o, n) in imgs.items():
        targets = [r for (nm, r, m) in entries if m == mod and o.sec(r) != '.text' and not offsites[nm]]
        direct = o.xrefs(targets)
        for T in targets:
            if direct[T]: oxr[(mod, T)] = (direct[T], 0, 1)
        missing = [T for T in targets if (mod, T) not in oxr]
        if missing:   # a table read image-base-relative ([reg+reg*4+rva]), at or a little below the address
            near = o.xrefs([T - d for T in missing for d in range(0, 0x41)], absolute=True)
            for T in missing:
                for d in range(0, 0x41):
                    if near.get(T - d): oxr[(mod, T)] = (near[T - d], d, 2); break
        missing = [T for T in targets if (mod, T) not in oxr]
        if missing:   # last resort: the nearest RIP-relative use below it (fields of a structure)
            near = o.xrefs([T - d for T in missing for d in range(1, 0x81)])
            for T in missing:
                for d in range(1, 0x81):
                    if near.get(T - d): oxr[(mod, T)] = (near[T - d], d, 1); break
    res, fails = [], 0
    for name, rva, mod in entries:
        o, n = imgs[mod]
        sec = o.sec(rva)
        if offsites[name]:
            r, sec = off_sig(o, n, rva, offsites[name]), 'offset'
        elif sec == '.text':
            r = code_sig(o, n, rva)
        else:
            if (mod, rva) in oxr:
                refs, d, kind = oxr[(mod, rva)]
                r = data_sig(o, n, refs, d, kind)
            else:
                r = dict(fail='data: nothing in the code uses it (or anything within 0x80 below it)')
        r = r or dict(fail='?')
        r.update(name=name, old=rva, mod=mod, sec=sec)
        res.append(r)
        if 'fail' in r:
            fails += 1
            print(f'FAIL {name:26} {mod} {sec:7} 0x{rva:07X}  {r["fail"]}')
        else:
            if r['kind'] == 3:
                print(f'ok   {name:26} {mod} offset  0x{rva:07X} -> 0x{r["new"]:07X}  ({r["new"] - rva:+#x}) sites={r["refs"]}  len {len(r["pat"])}')
                continue
            extra = (' +%#x' % r['addend']) if r.get('addend') else ''
            refs = f" refs={r.get('refs', '')}/{r.get('funcs', '')}fn" + (' table' if r['kind'] == 2 else '') if r['kind'] else ''
            print(f'ok   {name:26} {mod} {sec:7} 0x{rva:07X} -> 0x{r["new"]:07X}  ({r["new"] - rva:+#x}){extra}{refs}  len {len(r["pat"])}')
    print(f'{len(res) - fails} of {len(res)} found' + (f', {fails} FAILED' if fails else ''))
    if write and not fails:
        o, n = imgs['exe']
        out = [f'// tfc_sigs.h - written by sigs/make_sigs.py: do not edit. Patterns made from Thief1Remastered.exe {o.stamp:08X},',
               f'// checked against {n.stamp:08X} (hints = the addresses in that build, tried first).',
               '// kind 0: code, address = match + off. kind 1: data, address = match + end + disp32 at match + dispOff (+ addend);',
               '// kind 2: data read image-base-relative ([reg+reg*4+disp32]), address = disp32 at match + dispOff (+ addend);',
               '// kind 3: a structure offset, the signed disp8/disp32/imm32 at match + dispOff (end = its size, 1 or 4), hint =',
               '// its value in the checked build; the proxy uses the value read from the code;',
               '// pat2 (when present) is a second reference that has to agree. at/at2 = where the pattern starts and hint =',
               '// the address, both in the checked build: tried first, the code is scanned only when they do not match.', '',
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
            elif r['kind'] == 3:
                p2 = f'"{patstr(r["pat2"])}", {r["dispOff2"]}, {r["end2"]}, 0x{r["at"]:X}u, 0x{r["at2"]:X}u' if 'pat2' in r else f'0, 0, 0, 0x{r["at"]:X}u, 0'
                out.append(f'    {{ "{r["name"]}", {mod}, 3, 0, "{patstr(r["pat"])}", {r["dispOff"]}, {r["end"]}, 0, {p2}, 0x{r["new"]:X}u }},')
            else:
                p2 = f'"{patstr(r["pat2"])}", {r["dispOff2"]}, {r["end2"]}, 0x{r["at"]:X}u, 0x{r["at2"]:X}u' if 'pat2' in r else f'0, 0, 0, 0x{r["at"]:X}u, 0'
                out.append(f'    {{ "{r["name"]}", {mod}, {r["kind"]}, 0, "{patstr(r["pat"])}", {r["dispOff"]}, {r["end"]}, {r.get("addend", 0)}, {p2}, 0x{r["new"]:X}u }},')
        out += ['};', '', 'static unsigned g_rva[SIG_COUNT];', '']
        for r in res: out.append(f'#define {r["name"]} (g_rva[SIG_{r["name"]}])')
        with open(os.path.join(HERE, '..', 'tfc_sigs.h'), 'w', newline='\n') as f: f.write('\n'.join(out) + '\n')
        print('wrote tfc_sigs.h')
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
