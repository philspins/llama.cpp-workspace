#!/usr/bin/env bash
# Run one tau2 domain against the local llama-server, with Claude Opus 5.5 as the user simulator.
# Usage: run-tau2.sh <v0.2.0|v1.0.1> <domain> <save-name> [extra tau2 run args...]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ver="$1"; domain="$2"; name="$3"; shift 3
set -a; . "$here/../.env"; set +a
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1
cd "$here/work/tau2-$ver"
resume=()
[ "$ver" = v1.0.1 ] && resume=(--auto-resume)
exec .venv/Scripts/tau2.exe run --domain "$domain" \
  --agent-llm openai/local-qwen \
  --agent-llm-args '{"api_base":"http://127.0.0.1:8080/v1","api_key":"sk-local","temperature":1.0,"top_p":0.95,"presence_penalty":0.0,"extra_body":{"top_k":20,"min_p":0.0},"timeout":3600}' \
  --user-llm anthropic/claude-opus-5-5 --user-llm-args '{}' \
  --num-trials 1 --max-concurrency 1 --save-to "$name" "${resume[@]}" "$@"
