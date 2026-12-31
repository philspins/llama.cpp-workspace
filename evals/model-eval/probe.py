# Shows how the reasoning on one coding task ends, to tell loops from long but useful thinking.
import importlib.util, json, sys, urllib.request
url, task, limit = sys.argv[1], sys.argv[2], int(sys.argv[3])
sp = importlib.util.spec_from_file_location("c", sys.argv[4]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
q = next(t[1] for t in m.CODE if t[0] == task) + "\n\nUse Python 3 and only the standard library. Do not read files or input. Reply with one Python code block that contains the complete code."
r = json.load(urllib.request.urlopen(urllib.request.Request(url + "/v1/chat/completions", json.dumps({"messages": [{"role": "user", "content": q}], "max_tokens": limit, "seed": 1000}).encode(), {"Content-Type": "application/json"}), timeout=1500))
c = r["choices"][0]; t = c["message"].get("reasoning_content") or ""
print(ascii([c["finish_reason"], r["usage"]["completion_tokens"], len(t), len(c["message"].get("content") or "")]))
for f in (0.25, 0.6, 1.0): print("--- at", f); print(ascii(t[max(0, int(len(t) * f) - 700):int(len(t) * f)]).replace("\\n", "\n"))
