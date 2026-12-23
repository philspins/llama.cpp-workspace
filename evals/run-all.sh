#!/usr/bin/env bash
# Run all quality evals in sequence against the local llama-server (evals/serve-eval.ps1).
# Sampling: Qwen4 thinking mode (temp 1.0, top-p 0.95, top-k 20, min-p 0) from the model card.
# A finished step writes work/logs/<step>.done; run again to continue after a stop.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
w="$here/work"; logs="$w/logs"; res="$w/results"
mkdir -p "$logs" "$res"
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1

step() {  # step <name> <command...>
    local name="$1"; shift
    [ -f "$logs/$name.done" ] && { echo "skip $name"; return; }
    echo "=== $(date -Is) $name"
    if "$@" >> "$logs/$name.log" 2>&1; then
        date -Is > "$logs/$name.done"; echo "=== $(date -Is) $name done"
    else
        echo "=== $(date -Is) $name FAILED (see $logs/$name.log)"
    fi
}

ifeval() {
    "$w/lmeval-venv/Scripts/lm_eval.exe" --model local-chat-completions \
        --model_args model=local-qwen,base_url=http://127.0.0.1:8080/v1/chat/completions,num_concurrent=1,max_retries=10,timeout=3600,tokenized_requests=False \
        --tasks ifeval --apply_chat_template --gen_kwargs temperature=1.0,top_p=0.95,top_k=20,min_p=0.0,presence_penalty=0.0,max_gen_toks=131072 \
        --output_path "$res/ifeval" --log_samples
}
ifbench() {
    cd "$w/IFBench"
    .venv/Scripts/python.exe "$here/ifbench-gen.py" data/IFBench_test.jsonl "$res/ifbench-responses.jsonl" &&
    mkdir -p "$res/ifbench-eval" &&
    .venv/Scripts/python.exe -m run_eval --input_data=data/IFBench_test.jsonl \
        --input_response_data="$res/ifbench-responses.jsonl" --output_dir="$res/ifbench-eval"
}

step ifeval ifeval
step ifbench ifbench
for d in airline retail telecom; do
    step "tau2-v0.2.0-$d" bash "$here/run-tau2.sh" v0.2.0 "$d" "qwen-$d"
done
for d in airline retail telecom; do
    step "tau2-v1.0.1-$d" bash "$here/run-tau2.sh" v1.0.1 "$d" "qwen-$d"
done
step tau2-v1.0.1-banking_knowledge bash "$here/run-tau2.sh" v1.0.1 banking_knowledge qwen-banking_knowledge --retrieval-config bm25
step bfcl-generate bash "$here/run-bfcl.sh" generate --model local-qwen-FC --test-category all_scoring --num-threads 1 --temperature 1.0
step bfcl-evaluate bash "$here/run-bfcl.sh" evaluate --model local-qwen-FC --test-category all_scoring
echo "=== $(date -Is) all steps finished"
