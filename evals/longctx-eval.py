"""Long-context check for a llama-server: does the model still use exact details deep in a long prompt?

Use it to compare server settings that can lose details (KV cache type, context length, quantization,
embedding table) on the same model. Standard library only.

It generates a Python file of the wanted length with many near-identical functions, and asks about a few:
  value   a random 16-digit key, exact match
  flip    '>' or '>=' in one function. Asked on two copies of the file that differ only in that
          character; it counts only when both answers are right, so guessing one way scores 0
  absent  a key that is not in the file; the right answer is NONE
Every value and flip question is also asked without the file. That control should score near 0;
if it does not, the question can be answered without reading and the main score means little.

Each length reads the file twice (two copies), so allow 2 x tokens / prompt speed.

  python evals/longctx-eval.py --url http://127.0.0.1:8080 --tokens 16000,64000 --out evals/work/longctx/q8.json
"""
import argparse
import json
import random
import re
import time
import urllib.request
from pathlib import Path

SYSTEM = "Answer questions about the Python file below. Reply with the answer only, no explanation."
NAMES = "order user invoice token session cache report batch device route quota ledger ticket asset policy".split()
VERBS = "check allow verify accept filter limit".split()


def post(args, path, body, timeout=7200):
    if args.model:
        body["model"] = args.model
    req = urllib.request.Request(args.url.rstrip("/") + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def function(i, rng, op):
    name = f"{VERBS[i % len(VERBS)]}_{NAMES[i % len(NAMES)]}_{i}"
    key = "".join(rng.choice("0123456789abcdef") for _ in range(16))
    text = (f"def {name}(score, items):\n    key = \"{key}\"\n    if score {op} {rng.randint(10, 99)}:\n"
            f"        return lookup(key, items[{rng.randint(0, 9)}:])\n    return None\n\n\n")
    return name, key, text


def build(n_funcs, seed, probes, flipped):
    """The file as text, plus {probe index: (name, key, op)}. `flipped` swaps the operator of the probes only."""
    rng = random.Random(seed)
    parts, facts = [], {}
    for i in range(n_funcs):
        op = rng.choice([">", ">="])
        if i in probes and flipped:
            op = ">=" if op == ">" else ">"
        name, key, text = function(i, rng, op)
        parts.append(text)
        if i in probes:
            facts[i] = (name, key, op)
    return "".join(parts), facts


def ask(args, document, question):
    messages = [{"role": "system", "content": SYSTEM + ("\n\n" + document if document else "")},
                {"role": "user", "content": question}]
    body = {"messages": messages, "temperature": 0, "seed": 1, "max_tokens": args.max_tokens}
    if not args.think:
        body["chat_template_kwargs"] = {"enable_thinking": False}
    r = post(args, "/v1/chat/completions", body)
    choice = r["choices"][0]
    return (choice["message"].get("content") or "").strip(), r.get("timings") or {}


def get_op(answer):
    m = re.findall(r">=|>", answer)
    return m[-1] if m else None


def run_length(args, tokens):
    sample, _ = build(100, args.seed, {}, False)
    per_func = len(post(args, "/tokenize", {"content": sample})["tokens"]) / 100
    n = max(20, int(tokens / per_func))
    # Evenly spaced from 5% to 95% of the file
    probes = sorted({int(n * (0.05 + 0.9 * k / max(1, args.probes - 1))) for k in range(args.probes)})
    q_value = "What is the value of key in the function {}? If the file has no such function, answer NONE."
    q_flip = "Which comparison operator does the function {} use on score: > or >= ? Answer with the operator only."

    rows = {i: {"depth_pct": round(100 * i / n)} for i in probes}
    speeds, t0, n_prompt = [], time.time(), 0
    absent = []
    for flipped in (False, True):
        document, facts = build(n, args.seed, probes, flipped)
        for i, (name, key, op) in facts.items():
            answer, t = ask(args, document, q_flip.format(name))
            rows[i][f"flip_{int(flipped)}"] = get_op(answer) == op
            n_prompt = max(n_prompt, t.get("cache_n", 0) + t.get("prompt_n", 0))
            if t.get("prompt_n", 0) > 1000:
                speeds.append(t["prompt_per_second"])
            if not flipped:
                answer, _ = ask(args, document, q_value.format(name))
                rows[i]["value"] = key in answer
        if not flipped:
            for k in range(3):
                answer, _ = ask(args, document, q_value.format(f"check_order_{n + 7 * (k + 1)}"))
                absent.append("NONE" in answer.upper() and not re.search(r"[0-9a-f]{16}", answer))

    control_value, control_flip = [], []
    _, facts0 = build(n, args.seed, probes, False)
    for i, (name, key, op) in facts0.items():
        control_value.append(key in ask(args, "", q_value.format(name))[0])
        # Without the file both copies are the same question, so one answer can't be right for both.
        control_flip.append(get_op(ask(args, "", q_flip.format(name))[0]) == op)

    flips = [r["flip_0"] and r["flip_1"] for r in rows.values()]
    return {
        "prompt_tokens": n_prompt,
        "value": f"{sum(r['value'] for r in rows.values())}/{len(rows)}",
        "flip_pairs": f"{sum(flips)}/{len(rows)}",
        "absent": f"{sum(absent)}/{len(absent)}",
        "no_file_value": f"{sum(control_value)}/{len(rows)}",
        "no_file_flip_one_copy": f"{sum(control_flip)}/{len(rows)}",
        "prompt_tps": round(sum(speeds) / len(speeds)) if speeds else None,
        "seconds": round(time.time() - t0),
        "missed_depths_pct": sorted({r["depth_pct"] for r, f in zip(rows.values(), flips) if not (f and r["value"])}),
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default="http://127.0.0.1:8080")
    ap.add_argument("--model", default="", help="model name, only needed for a router")
    ap.add_argument("--tokens", default="8000", help="file lengths, comma separated")
    ap.add_argument("--probes", type=int, default=10, help="functions asked about per length")
    ap.add_argument("--think", action="store_true", help="leave thinking on (slower; for models without an off mode)")
    ap.add_argument("--max-tokens", type=int, default=0, help="default: 48, or 4096 with --think")
    ap.add_argument("--seed", type=int, default=1234)
    ap.add_argument("--out", default="", help="also write the results to this JSON file")
    args = ap.parse_args()
    args.max_tokens = args.max_tokens or (4096 if args.think else 48)

    results = []
    for tokens in (int(t) for t in args.tokens.split(",")):
        results.append(run_length(args, tokens))
        print(json.dumps(results[-1]), flush=True)
    if args.out:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(results, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
