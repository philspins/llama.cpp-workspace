"""Reasoning benchmarks against an OpenAI-compatible llama-server, with thinking on.

Suites (Hugging Face datasets, downloaded on first use):
  aime26   MathArena/aime_2026, 30 problems, integer answers
  math500  HuggingFaceH4/MATH-500, a fixed random subset (--math-limit), answers compared after
           the usual MATH normalization (Hendrycks strip_string)
  mmlupro  TIGER-Lab/MMLU-Pro test, a fixed subset with the same number per category (--mmlupro-limit)

Besides accuracy it records how the reasoning ends: hit the token limit, repeats itself at the end
(loop), empty answer, or answer without closed reasoning. Those are the failure modes reported for
refusal-removed models.

Resumes: ids already in <out>/<suite>.jsonl are skipped. Run with the lm-eval venv (it has `datasets`):
  evals/work/lmeval-venv/Scripts/python.exe evals/reason-eval.py --url http://127.0.0.1:8090 --out evals/work/reason/flint
"""
import argparse
import json
import random
import re
import statistics
import time
import urllib.request
import zlib
from pathlib import Path


def last_boxed(text):
    i = max(text.rfind("\\boxed{"), text.rfind("\\fbox{"))
    if i < 0:
        return None
    i = text.index("{", i) + 1
    depth, j = 1, i
    while j < len(text) and depth:
        depth += {"{": 1, "}": -1}.get(text[j], 0)
        j += 1
    return text[i:j - 1] if depth == 0 else None


# MATH answer normalization (Hendrycks et al., 2021)
def _fix_fracs(s):
    subs = s.split("\\frac")
    out = subs[0]
    for sub in subs[1:]:
        out += "\\frac"
        if sub and sub[0] == "{":
            out += sub
        elif len(sub) >= 2:
            a, b = sub[0], sub[1]
            if b != "{":
                out += "{" + a + "}{" + b + "}" + sub[2:]
            else:
                out += "{" + a + "}" + b + sub[2:]
        else:
            return s
    return out


def _fix_a_slash_b(s):
    if len(s.split("/")) != 2:
        return s
    a, b = s.split("/")
    try:
        a, b = int(a), int(b)
        assert s == f"{a}/{b}"
        return "\\frac{" + str(a) + "}{" + str(b) + "}"
    except (ValueError, AssertionError):
        return s


def _fix_sqrt(s):
    if "\\sqrt" not in s:
        return s
    parts = s.split("\\sqrt")
    out = parts[0]
    for p in parts[1:]:
        out += "\\sqrt" + (p if p and p[0] == "{" else "{" + p[:1] + "}" + p[1:])
    return out


def strip_string(s):
    s = s.replace("\n", "").replace("\\!", "").replace("\\\\", "\\")
    s = s.replace("tfrac", "frac").replace("dfrac", "frac")
    s = s.replace("\\left", "").replace("\\right", "")
    s = s.replace("^{\\circ}", "").replace("^\\circ", "")
    s = s.replace("\\$", "").replace("$", "")
    if "\\text{ " in s:
        s = s.split("\\text{ ")[0]
    s = s.replace("\\%", "").replace("%", "")
    s = s.replace(" .", " 0.").replace("{.", "{0.")
    if not s:
        return s
    if s[0] == ".":
        s = "0" + s
    if len(s.split("=")) == 2 and len(s.split("=")[0]) <= 2:
        s = s.split("=")[1]
    s = _fix_sqrt(s)
    s = s.replace(" ", "")
    s = _fix_fracs(s)
    if s == "0.5":
        s = "\\frac{1}{2}"
    return _fix_a_slash_b(s)


def math_equal(pred, gold):
    if pred is None:
        return False
    a, b = strip_string(pred), strip_string(gold)
    if a == b:
        return True
    try:
        return abs(float(a) - float(b)) < 1e-6
    except ValueError:
        return False


def aime_equal(pred, gold):
    if pred is None:
        return False
    m = re.findall(r"-?\d+", pred.replace(",", ""))
    return bool(m) and int(m[-1]) == int(gold)


def mmlupro_answer(text):
    m = re.findall(r"(?i)answer\s*(?:is)?\s*:?\s*\**\s*\(?([A-J])\)?\b", text)
    if m:
        return m[-1].upper()
    b = last_boxed(text)
    if b:
        m = re.findall(r"[A-J]", b)
        if m:
            return m[-1]
    return None


MATH_SUFFIX = "\n\nPlease reason step by step, and put your final answer within \\boxed{}."


def load_suite(name, args):
    from datasets import load_dataset
    items = []
    if name == "aime26":
        for r in load_dataset("MathArena/aime_2026", split="train"):
            items.append({"id": f"aime26-{r['problem_idx']}", "prompt": r["problem"] + MATH_SUFFIX, "gold": str(r["answer"])})
        if args.aime_limit:
            items = items[:args.aime_limit]
    elif name == "math500":
        rows = list(load_dataset("HuggingFaceH4/MATH-500", split="test"))
        idx = sorted(random.Random(1234).sample(range(len(rows)), min(args.math_limit, len(rows))))
        for i in idx:
            r = rows[i]
            items.append({"id": r["unique_id"], "prompt": r["problem"] + MATH_SUFFIX, "gold": r["answer"]})
    elif name == "mmlupro":
        rows = list(load_dataset("TIGER-Lab/MMLU-Pro", split="test"))
        by_cat = {}
        for r in rows:
            by_cat.setdefault(r["category"], []).append(r)
        per = max(1, args.mmlupro_limit // len(by_cat))
        rng = random.Random(1234)
        for cat in sorted(by_cat):
            for r in rng.sample(by_cat[cat], min(per, len(by_cat[cat]))):
                opts = "\n".join(f"{chr(65 + k)}. {o}" for k, o in enumerate(r["options"]))
                prompt = (f"The following is a multiple choice question about {cat}. Think step by step, then finish "
                          f"your answer with the line \"Answer: X\" where X is the letter of the correct option.\n\n"
                          f"Question: {r['question']}\nOptions:\n{opts}")
                items.append({"id": f"mmlupro-{r['question_id']}", "prompt": prompt, "gold": r["answer"]})
    else:
        raise SystemExit(f"unknown suite {name}")
    return items


def score(suite, content, gold):
    if suite == "mmlupro":
        pred = mmlupro_answer(content)
        return pred, pred == gold
    pred = last_boxed(content)
    return pred, (aime_equal if suite == "aime26" else math_equal)(pred, gold)


def looks_looped(text):
    """True when the end of the text repeats: its last 150 characters occur 3+ times in the last 8000."""
    tail = text[-8000:]
    if len(tail) < 1000:
        return False
    return any(tail.count(tail[-k - 150:len(tail) - k]) >= 3 for k in (0, 75))


def chat(args, prompt, seed):
    body = {"model": args.model, "messages": [{"role": "user", "content": prompt}],
            "max_tokens": args.max_tokens, "seed": seed}
    if args.temperature is not None:
        body["temperature"] = args.temperature
    req = urllib.request.Request(args.url.rstrip("/") + "/v1/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    for attempt in range(20):
        try:
            with urllib.request.urlopen(req, timeout=args.timeout) as r:
                return json.load(r)
        except Exception as e:  # server restart or timeout: wait and retry
            print(f"  attempt {attempt}: {e}", flush=True)
            time.sleep(30)
    raise SystemExit("request failed 20 times")


def summarize(rows):
    toks = [r["completion_tokens"] for r in rows]
    tps = [r["gen_tps"] for r in rows if r.get("gen_tps")]
    n = len(rows)
    return {
        "n": n,
        "accuracy_pct": round(100 * sum(r["correct"] for r in rows) / n, 1),
        "mean_tokens": round(statistics.mean(toks)),
        "median_tokens": round(statistics.median(toks)),
        "hit_limit": sum(r["hit_limit"] for r in rows),
        "loops": sum(r["loop"] for r in rows),
        "empty_answers": sum(r["empty"] for r in rows),
        "unclosed_reasoning": sum(r["unclosed"] for r in rows),
        "gen_tps": round(statistics.mean(tps), 1) if tps else None,
        "hours": round(sum(r["seconds"] for r in rows) / 3600, 2),
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default="http://127.0.0.1:8090")
    ap.add_argument("--model", default="local")
    ap.add_argument("--out", required=True)
    ap.add_argument("--suites", default="aime26,math500,mmlupro")
    ap.add_argument("--aime-limit", type=int, default=0, help="0 = all 30")
    ap.add_argument("--math-limit", type=int, default=100)
    ap.add_argument("--mmlupro-limit", type=int, default=140)
    ap.add_argument("--max-tokens", type=int, default=32768)
    ap.add_argument("--temperature", type=float, default=None, help="default: the server's")
    ap.add_argument("--timeout", type=int, default=7200)
    ap.add_argument("--shard", default="0/1", help="i/n: only every n-th question from question i on, to run parts at the same time (each with its own --out)")
    args = ap.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    summary = {}
    for suite in args.suites.split(","):
        path = out / f"{suite}.jsonl"
        done = {}
        if path.exists():
            for line in path.open(encoding="utf-8"):
                if line.strip():
                    r = json.loads(line)
                    done[r["id"]] = r
        items = load_suite(suite, args)
        i0, n = (int(x) for x in args.shard.split("/"))
        items = items[i0::n]
        for i, it in enumerate(items):
            if it["id"] in done:
                continue
            t0 = time.time()
            resp = chat(args, it["prompt"], zlib.crc32(it["id"].encode()))
            msg = resp["choices"][0]["message"]
            content = msg.get("content") or ""
            reasoning = msg.get("reasoning_content") or ""
            finish = resp["choices"][0].get("finish_reason")
            pred, ok = score(suite, content, it["gold"])
            row = {"id": it["id"], "gold": it["gold"], "pred": pred, "correct": bool(ok), "finish_reason": finish,
                   "completion_tokens": resp["usage"]["completion_tokens"],
                   "reasoning_chars": len(reasoning), "content_chars": len(content),
                   "hit_limit": finish == "length", "loop": looks_looped(reasoning + content),
                   "empty": not content.strip(),
                   "unclosed": ("<think>" in content and "</think>" not in content) or (finish == "length" and not content.strip() and bool(reasoning)),
                   "gen_tps": (resp.get("timings") or {}).get("predicted_per_second"),
                   "seconds": round(time.time() - t0, 1), "content_tail": content[-400:]}
            with path.open("a", encoding="utf-8") as f:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
            done[it["id"]] = row
            print(f"{suite} {i + 1}/{len(items)} {it['id']}: {'ok ' if ok else 'BAD'} pred={pred!r:.40} "
                  f"tokens={row['completion_tokens']} {finish}{' LOOP' if row['loop'] else ''}", flush=True)
        summary[suite] = summarize([done[it["id"]] for it in items])
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
