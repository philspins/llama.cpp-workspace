# 20 background-style requests (titles, summaries, small extractions) for a small CPU model. Prints answers, checks and speed.
import json, re, sys, time, urllib.request
url, out = sys.argv[1:3]
def post(b):
    q = urllib.request.Request(url + "/v1/chat/completions", json.dumps(b).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(q, timeout=300) as r: return json.load(r)
T = "Write a short title (3 to 7 words) for this conversation. Reply with the title only, no quotes.\n\nUser: "
S = "Summarize in one sentence of at most 25 words. Reply with the sentence only.\n\n"
J = 'Reply with JSON only, no code fence: '
log = "12:01 build started\n12:03 compiled 212 files\n12:04 ERROR test_login failed: expected 200, got 401\n12:04 211 tests passed, 1 failed\n12:05 build stopped"
mail = "Hi team, the release moves from Tuesday to Thursday because the payment tests are flaky. Dana will fix them by Wednesday noon. Please do not merge to main until then."
diff = "-    for i in range(len(items) + 1):\n+    for i in range(len(items)):\n         total += items[i].price"
def title(*w): return lambda a: "\n" not in a and 2 <= len(a.split()) <= 9 and any(x in a.lower() for x in w)
def summ(*w): return lambda a: "\n" not in a and len(a.split()) <= 30 and all(re.search(x, a, re.I) for x in w)
def js(**kv):
    def f(a):
        try: d = json.loads(a)
        except Exception: return False
        return isinstance(d, dict) and all(str(d.get(k)).lower() == str(v).lower() for k, v in kv.items())
    return f
def eq(x): return lambda a: a.strip().strip(".`\"'").lower() == x.lower()
R = [
 (T + "My React app re-renders the whole table when I type in the search box. How do I stop that?", title("react", "render", "table")),
 (T + "Can you add dark mode to the settings page and remember the choice?", title("dark")),
 (T + "pytest says fixture 'db' not found, but it is in conftest.py", title("fixture", "pytest", "conftest")),
 (T + "Please write a PowerShell script that deletes log files older than 30 days.", title("log", "powershell")),
 (T + "Why does my docker container exit right after it starts?", title("docker", "container")),
 (T + "Compare Postgres and SQLite for a small web shop with 50 orders a day.", title("postgres", "sqlite")),
 (S + mail, summ("thursday", "release|payment|test")),
 (S + "Build log:\n" + log, summ("login|401|fail")),
 (S + "Code change:\n" + diff, summ("loop|range|index|off-by-one|bound|iterat")),
 (S + "The cache keeps the last 100 answers in memory. When it is full, the answer that was not used for the longest time is removed. Restarting the server clears it.", summ("cache", "100|least|longest|remov|full")),
 (J + 'keys "day" (new release day) and "owner" (who fixes the tests).\n\n' + mail, js(day="Thursday", owner="Dana")),
 (J + 'keys "failed" (number) and "test" (name of the failed test).\n\n' + log, js(failed=1, test="test_login")),
 (J + 'keys "city" and "nights" (number).\n\nI need a hotel in Lisbon from May 3 to May 6.', js(city="Lisbon", nights=3)),
 ("Is this a new topic compared with the previous message? Reply yes or no only.\nPrevious: How do I sort a list in Python?\nNew: What is a good pasta recipe?", eq("yes")),
 ("Is this a new topic compared with the previous message? Reply yes or no only.\nPrevious: How do I sort a list in Python?\nNew: And in descending order?", eq("no")),
 ("Classify as bug, feature or question. Reply with one word.\n\nThe export button crashes the app when the list is empty.", eq("bug")),
 ("Classify as bug, feature or question. Reply with one word.\n\nIt would be nice if I could export the list as CSV.", eq("feature")),
 ("Which command does this shell line run first? Reply with the command name only.\n\ngit status && npm test", lambda a: a.strip("`. ").lower() in ("git", "git status")),
 ("Write a git commit message in one line, at most 60 characters, for this change. Reply with the message only.\n\n" + diff, lambda a: "\n" not in a and len(a) <= 72 and bool(re.search("loop|range|index|off-by|bound|iterat", a, re.I))),
 ("List the file paths in this text, one per line, nothing else.\n\nI changed src/app.ts and tests/app.test.ts, but README.md is still old.", lambda a: [x.strip("-* `") for x in a.splitlines() if x.strip()] == ["src/app.ts", "tests/app.test.ts", "README.md"]),
]
rows = []; t0 = time.time()
for i, (p, ok) in enumerate(R):
    t = time.time(); r = post({"messages": [{"role": "user", "content": p}], "max_tokens": 200, "temperature": 0, "chat_template_kwargs": {"enable_thinking": False}})
    a = (r["choices"][0]["message"].get("content") or "").strip(); m = r["timings"]
    rows.append({"i": i, "ok": bool(ok(a)), "answer": a, "s": time.time() - t, "tps": m["predicted_per_second"], "pp": m["prompt_per_second"], "n": m["predicted_n"], "think": bool(r["choices"][0]["message"].get("reasoning_content"))})
    print(i, "ok   " if rows[-1]["ok"] else "WRONG", f'{rows[-1]["s"]:.1f}s', repr(a[:230]))
# One longer input: reading speed and gist.
doc = open(sys.argv[3], encoding="utf-8").read()[:16000]
t = time.time(); r = post({"messages": [{"role": "user", "content": S + doc}], "max_tokens": 200, "temperature": 0, "chat_template_kwargs": {"enable_thinking": False}}); m = r["timings"]
print("LONG", m["prompt_n"], "tokens", f'{time.time()-t:.1f}s read {m["prompt_per_second"]:.0f} t/s', repr(r["choices"][0]["message"]["content"][:400]))
print("SCORE", sum(x["ok"] for x in rows), "/", len(rows), f'mean {sum(x["s"] for x in rows)/len(rows):.2f}s write {sum(x["tps"] for x in rows)/len(rows):.1f} t/s read {sum(x["pp"] for x in rows)/len(rows):.0f} t/s, thinking seen: {any(x["think"] for x in rows)}')
json.dump(rows, open(out, "w"), indent=1)
