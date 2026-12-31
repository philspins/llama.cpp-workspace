# Recall test for a model that always thinks: normal sampling, every answer saved at once, finished questions skipped.
# usage: recall.py <url> <longctx-eval.py> <out.jsonl> <lengths, comma separated>
import importlib.util, json, os, re, sys, time, urllib.request
url, src, out, lengths = sys.argv[1:5]
spec = importlib.util.spec_from_file_location("lc", src); lc = importlib.util.module_from_spec(spec); spec.loader.exec_module(lc)
def post(path, body):
    q = urllib.request.Request(url + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(q, timeout=1800) as r: return json.load(r)
done = set()
if os.path.exists(out):
    done = {json.loads(l)["id"] for l in open(out, encoding="utf-8")}
Q = "What is the value of key in the function {}? If the file has no such function, answer NONE."
sample, _ = lc.build(100, 1234, {}, False)
per = len(post("/tokenize", {"content": sample})["tokens"]) / 100
def run(tokens, temp, limit):
    n = max(20, int(tokens / per)); probes = sorted({int(n * (0.05 + 0.1 * k)) for k in range(10)})
    doc, facts = lc.build(n, 1234, probes, False)
    qs = [(f"{round(100 * i / n)}%", name, key) for i, (name, key, op) in facts.items()]
    qs += [(f"absent{k}", f"check_order_{n + 7 * k}", None) for k in (1, 2, 3)]
    for label, name, key in qs[:limit]:
        qid = f"{tokens}-t{temp}-{label}"
        if qid in done: continue
        t0 = time.time()
        r = post("/v1/chat/completions", {"messages": [{"role": "system", "content": lc.SYSTEM + "\n\n" + doc}, {"role": "user", "content": Q.format(name)}],
                 "temperature": temp, "seed": 1, "max_tokens": 8192})
        c = r["choices"][0]; a = (c["message"].get("content") or "").strip(); th = c["message"].get("reasoning_content") or ""; t = r["timings"]
        ok = key in a if key else "NONE" in a.upper() and not re.search(r"[0-9a-f]{16}", a)
        row = {"id": qid, "ok": ok, "finish": c["finish_reason"], "tokens": t["predicted_n"], "prompt": t.get("cache_n", 0) + t["prompt_n"], "tps": round(t["predicted_per_second"], 1),
               "seconds": round(time.time() - t0), "key": key, "key_in_thinking": bool(key and key in th), "answer": a[-600:], "think_head": th[:600], "think_tail": th[-1500:]}
        with open(out, "a", encoding="utf-8") as f: f.write(json.dumps(row) + "\n")
        print(qid, "ok" if ok else "WRONG", row["finish"], row["tokens"], "tokens", row["seconds"], "s", flush=True)
for n in lengths.split(","): run(int(n), 1.0, 13)
run(16000, 0, 3)   # does temperature 0 cause the endless thinking?