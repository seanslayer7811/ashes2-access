r"""Static analysis helpers for Ashes2.exe (x64).

python -I tools\pe64.py str <regex>          ASCII strings matching regex, with code that references them (LEA rip)
python -I tools\pe64.py wstr <regex>         same for UTF-16 strings
python -I tools\pe64.py xref <va hex>        code that references va (rip-relative LEA/MOV/CALL/JMP)
python -I tools\pe64.py dis <va hex> [n]     disassemble n instructions
python -I tools\pe64.py func <va hex>        find the function start containing va (via .pdata) and disassemble it
"""
import re
import struct
import sys
import pickle
import os

import capstone

EXE = r"C:\Program Files (x86)\Steam\steamapps\common\Ashes II\bin\Ashes2.exe"


class PE:
    def __init__(self, path=EXE):
        self.data = open(path, "rb").read()
        d = self.data
        pe = struct.unpack_from("<I", d, 0x3C)[0]
        nsec = struct.unpack_from("<H", d, pe + 6)[0]
        optsz = struct.unpack_from("<H", d, pe + 20)[0]
        opt = pe + 24
        self.base = struct.unpack_from("<Q", d, opt + 24)[0]
        self.dirs = [struct.unpack_from("<II", d, opt + 112 + i * 8) for i in range(16)]
        self.secs = []
        off = opt + optsz
        for i in range(nsec):
            name = d[off:off + 8].rstrip(b"\0").decode()
            vsz, va, rsz, raw = struct.unpack_from("<IIII", d, off + 8)
            self.secs.append((name, self.base + va, vsz, raw, rsz))
            off += 40
        self.md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)

    def sec(self, name):
        return [s for s in self.secs if s[0] == name][0]

    def off(self, va):
        for name, sva, vsz, raw, rsz in self.secs:
            if sva <= va < sva + max(vsz, rsz):
                return va - sva + raw
        return None

    def va(self, off):
        for name, sva, vsz, raw, rsz in self.secs:
            if raw <= off < raw + rsz:
                return off - raw + sva
        return None

    def read(self, va, n):
        o = self.off(va)
        return self.data[o:o + n]

    def code_refs(self, targets):
        """Every rip-relative LEA/MOV/CALL/JMP in .text whose target is in targets (a set)."""
        name, sva, vsz, raw, rsz = self.sec(".text")
        d = self.data
        out = []
        pat = re.compile(rb"(?:[\x48\x4c]\x8d|[\x48\x4c]\x8b|\x8b|\x8d|\x48\x89|\x4c\x89)[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", re.S)
        end = raw + rsz
        for m in pat.finditer(d, raw, end):
            p = m.end()
            disp = struct.unpack_from("<i", d, p)[0]
            ins_end = p + 4
            t = sva + (ins_end - raw) + disp
            if t in targets:
                out.append((sva + (m.start() - raw), t))
        # calls and jumps (E8/E9 rel32)
        for m in re.finditer(rb"[\xe8\xe9]", d[raw:end]) if False else []:
            pass
        return out

    def calls_to(self, target):
        name, sva, vsz, raw, rsz = self.sec(".text")
        d = self.data
        out = []
        for m in re.finditer(rb"\xe8", d[raw:raw + rsz]):
            p = raw + m.start()
            disp = struct.unpack_from("<i", d, p + 1)[0]
            if sva + (p + 5 - raw) + disp == target:
                out.append(sva + (p - raw))
        return out

    def dis(self, va, n=40):
        code = self.read(va, n * 15)
        res = []
        for i, ins in enumerate(self.md.disasm(code, va)):
            if i >= n:
                break
            note = ""
            m = re.search(r"\[rip ([+-]) 0x([0-9a-f]+)\]", ins.op_str)
            if m:
                t = ins.address + ins.size + (int(m.group(2), 16) * (1 if m.group(1) == "+" else -1))
                s = self.cstr(t)
                note = f"   ; -> {t:#x}" + (f' "{s}"' if s else "")
            res.append(f"{ins.address:#x}: {ins.mnemonic} {ins.op_str}{note}")
        return res

    def cstr(self, va):
        o = self.off(va)
        if o is None:
            return None
        e = self.data.find(b"\0", o, o + 200)
        if e <= o:
            return None
        s = self.data[o:e]
        if all(32 <= c < 127 for c in s) and len(s) >= 3:
            return s.decode()
        return None

    def func_start(self, va):
        rva_dir, size = self.dirs[3]
        o = self.off(self.base + rva_dir)
        rva = va - self.base
        lo, hi = 0, size // 12 - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            b, e, u = struct.unpack_from("<III", self.data, o + mid * 12)
            if rva < b:
                hi = mid - 1
            elif rva >= e:
                lo = mid + 1
            else:
                return self.base + b, self.base + e
        return None


def main():
    pe = PE()
    cmd = sys.argv[1]
    if cmd in ("str", "wstr"):
        rx = re.compile(sys.argv[2].encode() if cmd == "str" else sys.argv[2])
        hits = {}
        if cmd == "str":
            for m in re.finditer(rb"[\x20-\x7e]{3,}\x00", pe.data):
                s = m.group()[:-1]
                if rx.search(s):
                    v = pe.va(m.start())
                    if v:
                        hits[v] = s.decode()
        else:
            for m in re.finditer(rb"(?:[\x20-\x7e]\x00){3,}\x00\x00", pe.data):
                s = m.group()[:-2].decode("utf-16le")
                if rx.search(s):
                    v = pe.va(m.start())
                    if v:
                        hits[v] = s
        refs = pe.code_refs(set(hits))
        for v, s in hits.items():
            print(f"{v:#x} {s!r}")
            for at, t in refs:
                if t == v:
                    f = pe.func_start(at)
                    print(f"    ref {at:#x}" + (f" in func {f[0]:#x}" if f else ""))
    elif cmd == "xref":
        t = int(sys.argv[2], 16)
        for at, _ in pe.code_refs({t}):
            f = pe.func_start(at)
            print(f"ref {at:#x}" + (f" in func {f[0]:#x}" if f else ""))
        for at in pe.calls_to(t):
            f = pe.func_start(at)
            print(f"call {at:#x}" + (f" in func {f[0]:#x}" if f else ""))
    elif cmd == "dis":
        va = int(sys.argv[2], 16)
        n = int(sys.argv[3]) if len(sys.argv) > 3 else 40
        print("\n".join(pe.dis(va, n)))
    elif cmd == "func":
        va = int(sys.argv[2], 16)
        f = pe.func_start(va)
        print(f"function {f[0]:#x}-{f[1]:#x}")
        code = pe.read(f[0], f[1] - f[0])
        for line in pe.dis(f[0], 100000):
            addr = int(line.split(":")[0], 16)
            if addr >= f[1]:
                break
            print(line)


if __name__ == "__main__":
    main()
