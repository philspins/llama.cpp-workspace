# usage: add-tokenizer.py <draft.gguf> <target.gguf> <out.gguf>
# Copies the target's tokenizer.* keys into the draft and stores 1-D tensors and *conv_base tensors as F32.
import struct, sys
SZ = {0:1,1:1,2:2,3:2,4:4,5:4,6:4,7:1,10:8,11:8,12:8}
F32, BF16 = 0, 30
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
        skip(t); e = f.tell(); f.seek(s); kvs.append((k, f.read(e - s)))
    tensors = []
    for _ in range(nt):
        n = rs(); nd = rd('I'); dims = [rd('Q') for _ in range(nd)]; ty = rd('I'); off = rd('Q')
        tensors.append([n, dims, ty, off])
    data = (f.tell() + align - 1)//align*align
    return f, ver, kvs, tensors, data, align
d, ver, dkv, tensors, ddata, align = parse(sys.argv[1])
_, _, tkv, _, _, _ = parse(sys.argv[2])
have = {k for k, _ in dkv}
add = [(k, raw) for k, raw in tkv if k.startswith('tokenizer.') and k not in have]
def nel(dims):
    n = 1
    for x in dims: n *= x
    return n
blobs = []
for t in tensors:
    n, dims, ty, off = t
    assert ty in (F32, BF16), (n, ty)
    d.seek(ddata + off); raw = d.read(nel(dims) * (4 if ty == F32 else 2))
    if ty == BF16 and (len(dims) == 1 or n.endswith('conv_base')):
        raw = b''.join(raw[i:i+2] and b'\0\0' + raw[i:i+2] for i in range(0, len(raw), 2)); t[2] = F32
    blobs.append(raw)
off = 0
for t, raw in zip(tensors, blobs):
    t[3] = off; off += (len(raw) + align - 1)//align*align
o = open(sys.argv[3], 'wb')
o.write(b'GGUF' + struct.pack('<IQQ', ver, len(tensors), len(dkv) + len(add)))
for _, raw in dkv + add: o.write(raw)
for n, dims, ty, toff in tensors:
    nb = n.encode(); o.write(struct.pack('<Q', len(nb)) + nb + struct.pack('<I', len(dims)) + b''.join(struct.pack('<Q', x) for x in dims) + struct.pack('<IQ', ty, toff))
o.write(b'\0' * ((-o.tell()) % align))
for raw in blobs:
    o.write(raw); o.write(b'\0' * ((-len(raw)) % align))
print('added', len(add), 'keys,', sum(t[2] == F32 for t in tensors), 'tensors F32, wrote', o.tell(), 'bytes')
