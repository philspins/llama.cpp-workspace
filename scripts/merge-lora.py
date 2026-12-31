# Bakes a LoRA into a quantized GGUF, each edited tensor staying in its own type.
# merge-lora.py <gguf-py> <ggml-base.dll> <base> <lora> <imatrix> <out> selftest|merge|verify <rounds> <source>
# source = the file to read the weights from: the base itself, or a more precise GGUF of the same model.
# Rank 1 adapters only. scripts\make-models.ps1 calls it.
import ctypes, hashlib, os, shutil, sys, time
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, sys.argv[1])
import numpy as np
from gguf import GGUFReader, GGMLQuantizationType as T
dll, base_p, lora_p, imat_p, out_p, mode = sys.argv[2:8]
ITERS = int(sys.argv[8])
src_p = sys.argv[9]  # more precise GGUF of the same model, the weights are read from it
os.add_dll_directory(os.path.dirname(os.path.abspath(dll)))
g = ctypes.CDLL(dll)
g.ggml_quantize_init.argtypes = [ctypes.c_int]; g.ggml_quantize_init.restype = None
g.ggml_quantize_chunk.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int64, ctypes.c_int64, ctypes.c_int64, ctypes.c_void_p]
g.ggml_quantize_chunk.restype = ctypes.c_size_t
DEQ = {}
for t, n in ((T.Q2_K, "q2_K"), (T.Q3_K, "q3_K"), (T.Q4_K, "q4_K"), (T.Q5_K, "q5_K"), (T.Q6_K, "q6_K"), (T.Q8_0, "q8_0"), (T.IQ3_S, "iq3_s"), (T.IQ4_XS, "iq4_xs")):
    f = getattr(g, "dequantize_row_" + n); f.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int64]; f.restype = None; DEQ[t] = f

base = GGUFReader(base_p)
lora = {t.name: np.array(t.data, dtype=np.float32) for t in GGUFReader(lora_p).tensors}
imat = {t.name: np.array(t.data, dtype=np.float32) for t in GGUFReader(imat_p).tensors}
src = {t.name: t for t in GGUFReader(src_p).tensors}
names = sorted({n.rsplit(".lora_", 1)[0] for n in lora})
tensors = {t.name: t for t in base.tensors}
assert all(list(src[n].shape) == list(tensors[n].shape) for n in names)
assert all(n in tensors for n in names) and len(lora) == 2 * len(names)
f = GGUFReader(lora_p).fields.get("adapter.lora.alpha")
alpha = float(f.contents()) if f else 0.0

def quant(ty, x, imv, nbytes):
    out = np.empty(nbytes, np.uint8)
    n = g.ggml_quantize_chunk(int(ty), x.ctypes.data, out.ctypes.data, 0, x.shape[0], x.shape[1], imv.ctypes.data if imv is not None else None)
    assert n == nbytes, (n, nbytes)
    return out

def work(name, e, raw, hraw):
    t = tensors[name]; ty = t.tensor_type
    ni, no = int(t.shape[0]), int(t.shape[1])
    a, b = lora[name + ".lora_a"], lora[name + ".lora_b"]
    if len(t.shape) == 3: a, b = a[e], b[e]
    if name == "token_embd.weight": delta = a.reshape(no, -1) @ b.reshape(ni, -1).T
    else: delta = b.reshape(no, -1) @ a.reshape(-1, ni)
    assert a.size + b.size == ni + no, "rank 1 only"
    if alpha: delta = delta * np.float32(alpha)
    w = np.empty((no, ni), np.float32); DEQ[src[name].tensor_type](hraw.ctypes.data, w.ctypes.data, no * ni)
    target = np.ascontiguousarray(w + delta, dtype=np.float32)
    s = imat.get(name + ".in_sum2"); imv = None
    if s is not None:
        c = imat[name + ".counts"].reshape(-1); s = s.reshape(len(c), -1)[e if len(c) > 1 else 0]; c = c[e if len(c) > 1 else 0]
        imv = np.ascontiguousarray(s / c if c > 0 else np.ones_like(s), dtype=np.float32); assert imv.size == ni
    # rounding pulls the weights back to the old grid points: feed the part lost along the edit direction back in
    emb = name == "token_embd.weight"
    u = b.reshape(-1).astype(np.float32); u = u / max(float(np.linalg.norm(u)), 1e-12)
    r = np.empty_like(w); aim = target.copy(); best = None
    for it in range(ITERS + 1):
        qi = quant(ty, aim, imv, raw.nbytes); DEQ[ty](qi.ctypes.data, r.ctypes.data, no * ni)
        res = (target - r) @ u if emb else u @ (target - r)
        n2 = float((res.astype(np.float64) ** 2).sum())
        if best is None or n2 < best[0]: best = (n2, qi)
        if it < ITERS: aim += np.outer(res, u) if emb else np.outer(u, res)
    lost, q = best; DEQ[ty](q.ctypes.data, r.ctypes.data, no * ni)
    dd = float((delta.astype(np.float64) ** 2).sum())
    st = (float((target.astype(np.float64) ** 2).sum()), float(((r - target).astype(np.float64) ** 2).sum()), dd, float(((r - w).astype(np.float64) * delta).sum()))
    st += (lost,)
    if mode == "selftest":
        q0 = quant(ty, w, imv, raw.nbytes); r0 = np.empty_like(w); DEQ[ty](q0.ctypes.data, r0.ctypes.data, no * ni)
        st += (float(((r0 - w).astype(np.float64) ** 2).sum()),)
    return q, st

def tensor(name, pool, experts=None):
    t = tensors[name]; n_e = int(t.shape[2]) if len(t.shape) == 3 else 1
    raw = np.ascontiguousarray(np.array(t.data)).reshape(-1).view(np.uint8); per = raw.nbytes // n_e
    hr = np.ascontiguousarray(np.array(src[name].data)).reshape(-1).view(np.uint8); hp = hr.nbytes // n_e
    res = list(pool.map(lambda e: work(name, e, raw[e * per:(e + 1) * per], hr[e * hp:(e + 1) * hp]), experts or range(n_e)))
    return np.concatenate([q for q, _ in res]), np.sum([s for _, s in res], axis=0)

for ty in DEQ: g.ggml_quantize_init(int(ty))
def show(name, s):
    x = "" if len(s) < 6 else "  requant without edit %.3f%%" % (100 * (s[5] / s[0]) ** .5)
    print("%-34s %-5s edit %.3f%%  requant error %.3f%%  edit kept %.3f  lost along edit %.1f%%%s" % (name, tensors[name].tensor_type.name, 100 * (s[2] / s[0]) ** .5, 100 * (s[1] / s[0]) ** .5, s[3] / s[2] if s[2] else 1, 100 * (s[4] / s[2]) ** .5, x), flush=True)

with ThreadPoolExecutor(4 if mode == "selftest" else 24) as pool:
    print("alpha", alpha, "tensors", len(names), "with imatrix", sum(n + ".in_sum2" in imat for n in names))
    if mode == "selftest":
        for n in ("token_embd.weight", "blk.0.ffn_down.weight", "blk.10.attn_output.weight", "blk.10.ffn_down_shexp.weight", "blk.5.ffn_down_exps.weight", "blk.25.ffn_down_exps.weight", "blk.45.ffn_down_exps.weight"):
            show(n, tensor(n, pool, [0, 77, 200] if "exps" in n else None)[1])
        sys.exit()
    if mode == "merge":
        assert not os.path.exists(out_p), "output exists"
        print("copying"); shutil.copyfile(base_p, out_p)
        assert os.path.getsize(out_p) == os.path.getsize(base_p)
    t0 = time.time(); bad = []
    with open(out_p, "r+b" if mode == "merge" else "rb") as fo:
        for i, n in enumerate(names):
            q, s = tensor(n, pool); t = tensors[n]; assert q.nbytes == t.n_bytes
            fo.seek(int(t.data_offset))
            if mode == "merge": fo.write(q.data)
            elif hashlib.sha256(fo.read(q.nbytes)).digest() != hashlib.sha256(q.data).digest(): bad.append(n)
            if i % 12 == 0: show(n, s)
        if mode == "merge": fo.flush(); os.fsync(fo.fileno())
    print("%s: %d tensors in %.0f s" % (mode, len(names), time.time() - t0))
    if mode == "verify":
        # everything outside the edited tensors must equal the base file
        skip = sorted((int(tensors[n].data_offset), int(tensors[n].data_offset) + int(tensors[n].n_bytes)) for n in names)
        pos, other = 0, 0; ho, hb = hashlib.sha256(), hashlib.sha256()
        with open(base_p, "rb") as fb, open(out_p, "rb") as fo:
            for lo, hi in skip + [(os.path.getsize(base_p),) * 2]:
                fb.seek(pos); fo.seek(pos)
                while pos < lo:
                    k = min(1 << 24, lo - pos); x, y = fb.read(k), fo.read(k)
                    if x != y: bad.append("bytes at %d" % pos)
                    pos += k; other += k
                pos = hi
        h = hashlib.sha256()
        with open(out_p, "rb") as fo:
            for c in iter(lambda: fo.read(1 << 24), b""): h.update(c)
        print("unedited bytes compared:", other); print("mismatches:", bad); print("sha256", h.hexdigest())
        sys.exit(1 if bad else 0)
