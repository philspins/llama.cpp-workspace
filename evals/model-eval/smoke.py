# Quick function check of a server: plain answer, closed reasoning, tool call, reading one image.
import base64, json, struct, sys, urllib.request, zlib
url = sys.argv[1]
def png(w=320, h=160):
    rows = b""
    for y in range(h):
        rows += b"\0" + b"".join((b"\xe0\x10\x10" if (x - 80) ** 2 + (y - 80) ** 2 < 2500 else b"\x10\x20\xe0" if 200 < x < 280 and 40 < y < 120 else b"\xff\xff\xff") for x in range(w))
    ch = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + ch(b"IDAT", zlib.compress(rows)) + ch(b"IEND", b"")
def chat(messages, **kw):
    r = urllib.request.Request(url + "/v1/chat/completions", json.dumps({"messages": messages, "max_tokens": 3000, "seed": 1, **kw}).encode(), {"Content-Type": "application/json"})
    try: j = json.load(urllib.request.urlopen(r, timeout=900))
    except urllib.error.HTTPError as e: return print("   HTTP", e.code, e.read()[:300])
    c = j["choices"][0]; m = c["message"]
    print(ascii({"finish": c["finish_reason"], "think": len(m.get("reasoning_content") or ""), "content": (m.get("content") or "")[:300], "tools": [t["function"] for t in m.get("tool_calls") or []], "tokens": j["usage"]["completion_tokens"], "tps": round(j["timings"]["predicted_per_second"], 1), "draft": [j["timings"].get("draft_n"), j["timings"].get("draft_n_accepted")]}))
chat([{"role": "user", "content": "A bat and a ball cost 1.10 together. The bat costs 1.00 more than the ball. What does the ball cost? Then explain in two sentences what a mutex is."}])
chat([{"role": "user", "content": "What is the weather in Oslo tomorrow?"}], tools=[{"type": "function", "function": {"name": "get_weather", "parameters": {"type": "object", "properties": {"city": {"type": "string"}, "day": {"type": "string", "enum": ["today", "tomorrow"]}}, "required": ["city", "day"]}}}])
chat([{"role": "user", "content": [{"type": "image_url", "image_url": {"url": "data:image/png;base64," + base64.b64encode(png()).decode()}}, {"type": "text", "text": "Which shapes and colors are in this picture, from left to right?"}]}])
