r"""Minimal minidump reader: exception, modules, and which modules' code addresses sit on the crashing
thread's stack.  python -I tools\dump.py <file.dmp>"""
import struct
import sys

d = open(sys.argv[1], "rb").read()
assert d[:4] == b"MDMP"
nstreams, dirrva = struct.unpack_from("<II", d, 8)
streams = {}
for i in range(nstreams):
    t, size, rva = struct.unpack_from("<III", d, dirrva + i * 12)
    streams[t] = (size, rva)


def mdstring(rva):
    n = struct.unpack_from("<I", d, rva)[0]
    return d[rva + 4:rva + 4 + n].decode("utf-16le")


modules = []
size, rva = streams[4]
n = struct.unpack_from("<I", d, rva)[0]
for i in range(n):
    o = rva + 4 + i * 108
    base, msize = struct.unpack_from("<QI", d, o)
    name_rva = struct.unpack_from("<I", d, o + 20)[0]
    modules.append((base, msize, mdstring(name_rva).split("\\")[-1]))


def modof(a):
    for b, s, nm in modules:
        if b <= a < b + s:
            return nm, a - b
    return None, None


# exception
size, rva = streams[6]
tid = struct.unpack_from("<I", d, rva)[0]
code, flags, rec, addr = struct.unpack_from("<IIQQ", d, rva + 8)
print("exception thread %d code %08X at %s+%X" % ((tid, code) + modof(addr)))

# memory ranges
mem = []
if 5 in streams:
    size, rva = streams[5]
    n = struct.unpack_from("<I", d, rva)[0]
    for i in range(n):
        start, dsize, drva = struct.unpack_from("<QII", d, rva + 4 + i * 16)
        mem.append((start, dsize, drva))
if 9 in streams:
    size, rva = streams[9]
    n, baserva = struct.unpack_from("<QQ", d, rva)
    cur = baserva
    for i in range(n):
        start, dsize = struct.unpack_from("<QQ", d, rva + 16 + i * 16)
        mem.append((start, dsize, cur))
        cur += dsize

# threads
size, rva = streams[3]
n = struct.unpack_from("<I", d, rva)[0]
print("%d threads" % n)
for i in range(n):
    o = rva + 4 + i * 48
    t = struct.unpack_from("<I", d, o)[0]
    stack_start, stack_size, stack_rva = struct.unpack_from("<QII", d, o + 24)
    if t != tid and "-all" not in sys.argv:
        continue
    hits = {}
    for j in range(0, stack_size - 7, 8):
        v = struct.unpack_from("<Q", d, stack_rva + j)[0]
        nm, off = modof(v)
        if nm and not nm.lower().startswith("ashes2"):
            hits.setdefault(nm, []).append(off)
    own = sum(1 for j in range(0, stack_size - 7, 8) if modof(struct.unpack_from("<Q", d, stack_rva + j)[0])[0] == "Ashes2.exe")
    print("thread %d stack %d bytes: Ashes2 values %d, other modules %s" % (t, stack_size, own, {k: len(v) for k, v in hits.items()}))
print("modules of interest:", [(nm, hex(b)) for b, s, nm in modules if "xinput" in nm.lower() or "nvda" in nm.lower()])
