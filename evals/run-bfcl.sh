#!/usr/bin/env bash
# Run bfcl (generate/evaluate/scores) against the local llama-server.
# Usage: run-bfcl.sh generate --test-category all_scoring ...
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
set -a; . "$here/../.env"; set +a
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1
export OPENAI_BASE_URL=http://127.0.0.1:8080/v1 OPENAI_API_KEY=sk-local OPENAI_TIMEOUT=3600
export BFCL_PROJECT_ROOT="$here/work/gorilla/berkeley-function-call-leaderboard"
cd "$BFCL_PROJECT_ROOT"
exec .venv/Scripts/bfcl.exe "$@"
