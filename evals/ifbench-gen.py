"""Generate IFBench responses from the local llama-server (Qwen4 thinking-mode sampling). Resumes: keys already in the output are skipped."""
import json
import sys
import time
import urllib.request

src, out = sys.argv[1], sys.argv[2]
limit = int(sys.argv[3]) if len(sys.argv) > 3 else None
url = "http://127.0.0.1:8080/v1/chat/completions"

done = set()
try:
    with open(out, encoding="utf-8") as f:
        done = {json.loads(line)["key"] for line in f if line.strip()}
except FileNotFoundError:
    pass

rows = [json.loads(line) for line in open(src, encoding="utf-8")]
if limit:
    rows = rows[:limit]
for i, row in enumerate(rows):
    if row["key"] in done:
        continue
    body = {"model": "local-qwen", "messages": [{"role": "user", "content": row["prompt"]}],
            "temperature": 1.0, "top_p": 0.95, "top_k": 20, "min_p": 0.0,
            "presence_penalty": 0.0, "repeat_penalty": 1.0, "max_tokens": 131072}
    for attempt in range(20):
        try:
            req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=3600) as r:
                resp = json.load(r)
            break
        except Exception as e:  # server restart or timeout: wait and retry
            print(f"key {row['key']} attempt {attempt}: {e}", flush=True)
            time.sleep(30)
    else:
        raise SystemExit(f"key {row['key']} failed")
    msg = resp["choices"][0]["message"]
    with open(out, "a", encoding="utf-8") as f:
        f.write(json.dumps({"prompt": row["prompt"], "response": msg.get("content") or "",
                            "key": row["key"], "finish_reason": resp["choices"][0].get("finish_reason"),
                            "completion_tokens": resp["usage"]["completion_tokens"]}, ensure_ascii=False) + "\n")
    print(f"{i + 1}/{len(rows)} key {row['key']} tokens {resp['usage']['completion_tokens']}", flush=True)
