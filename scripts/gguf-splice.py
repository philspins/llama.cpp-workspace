# usage: gguf-splice.py <base.gguf> <donor.gguf> <out.gguf> [name-prefix]
# Writes base's metadata and tensors, with every tensor the donor also has taken from the donor.
import struct, sys
SZ = {0:1,1:1,2:2,3:2,4:4,5:4,6:4,7:1,10:8,11:8,12:8}
def parse(path):
    f = open(path, 'rb')
    def rd(t): return struct.unpack('<'+t, f.read(struct.calcsize(t)))[0]
    def rs(): return f.read(rd('Q')).decode()
    def skip(t):
        if t == 8: f.seek(rd('Q'), 1)
        elif t == 9:
            et = rd('I'); n = rd('Q')
            if et in SZ: f.seek(SZ[et]*n, 1)
            else: [skip(et) for _ in range(n)]
        else: f.seek(SZ[t], 1)
    assert f.read(4) == b'GGUF'; ver = rd('I'); nt = rd('Q'); nkv = rd('Q')
    kvs = []; align = 32
    for _ in range(nkv):
        s = f.tell(); k = rs(); t = rd('I')
        if k == 'general.alignment': align = rd('I'); f.seek(-4, 1)
        skip(t); e = f.tell(); f.seek(s); kvs.append(f.read(e - s))
    ts = []
    for _ in range(nt):
        n = rs(); nd = rd('I'); dims = [rd('Q') for _ in range(nd)]; ty = rd('I'); off = rd('Q'); ts.append([n, dims, ty, off])
    data = (f.tell() + align - 1)//align*align
    end = f.seek(0, 2)
    offs = sorted(t[3] for t in ts) + [end - data]
    for t in ts:  # size = gap to the next tensor (includes padding; trimmed below)
        t.append(offs[offs.index(t[3]) + 1] - t[3])
    return f, ver, kvs, ts, data, align
fa, ver, kvs, ta, da, align = parse(sys.argv[1])
fb, _, _, tb, db, _ = parse(sys.argv[2])
prefix = sys.argv[4] if len(sys.argv) > 4 else ''
donor = {t[0]: t for t in tb if t[0].startswith(prefix)}
out = []
for t in ta:
    if t[0] in donor:
        d = donor[t[0]]
        strip = lambda dims: list(dims[:max(i + 1 for i, x in enumerate(dims) if x != 1)]) if any(x != 1 for x in dims) else [1]
        assert strip(d[1]) == strip(t[1]), t[0]
        out.append(([t[0], t[1], d[2], d[3], d[4]], fb, db))
    else:
        out.append((t, fa, da))
off = 0; layout = []
for t, f, d in out:
    layout.append(off); off += (t[4] + align - 1)//align*align
o = open(sys.argv[3], 'wb')
o.write(b'GGUF' + struct.pack('<IQQ', ver, len(out), len(kvs)))
for raw in kvs: o.write(raw)
for (t, _, _), toff in zip(out, layout):
    nb = t[0].encode(); o.write(struct.pack('<Q', len(nb)) + nb + struct.pack('<I', len(t[1])) + b''.join(struct.pack('<Q', x) for x in t[1]) + struct.pack('<IQ', t[2], toff))
o.write(b'\0' * ((-o.tell()) % align)); base = o.tell()
for (t, f, d), toff in zip(out, layout):
    o.seek(base + toff); f.seek(d + t[3]); o.write(f.read(t[4]))
o.truncate()
print('wrote', len(out), 'tensors,', sum(1 for t in ta if t[0] in donor), 'from donor,', o.tell(), 'bytes')
