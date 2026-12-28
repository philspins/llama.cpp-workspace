# Claude Code with a local model

Claude Code sessions started **in this folder** (`claude-local/` in this repo) send their requests
to a local llama.cpp server instead of Anthropic. Every other folder, and your global `~/.claude/settings.json`, is unaffected.

## Use

1. Start the model in its own PowerShell window and leave it running:

   ```powershell
   cd claude-local      # from the root of this repo
   .\start-local-model.ps1                  # Qwen4-35B-A3B-Unbound (default)
   .\start-local-model.ps1 -Engram q8       # Qwen4 with the higher-precision Q8_0 embedding table
   .\start-local-model.ps1 -Model qwen27b   # Qwen3.8-27B
   .\start-local-model.ps1 -Model qwen2b    # Qwen3.5-2B, fast but weak
   ```

   Wait for `server is listening on http://127.0.0.1:8080`.

2. Open **this folder** in VS Code (File → Open Folder… → `claude-local`) and use the Claude
   extension, or run `claude` from a terminal in this folder.

3. To go back to Claude, open any other folder. Stop the server with Ctrl+C in its window.

## Using the local model in another repo

`use-model.ps1` switches any repo between live Claude, the local model, a llama-server on another
computer, and Atomic Chat, by adding/removing the same env keys in that repo's `.claude/settings.local.json` (other settings in the file are kept),
and keeps that file out of git via `.git/info/exclude` (no tracked files change):

```powershell
cd claude-local      # from the root of this repo (or give the full path to the script)
$repo = 'C:\path\to\other-repo'
.\use-model.ps1 local  -Repo $repo   # local model
.\use-model.ps1 remote 192.168.1.50 -Repo $repo   # server on another computer (IP or host name)
.\use-model.ps1 atomic -Repo $repo   # Atomic Chat on dark-quasar.local (or give an address)
.\use-model.ps1 magnitude 192.168.0.24 -ApiKey $key -Repo $repo   # Magnitude
.\use-model.ps1 claude -Repo $repo   # back to live Claude
.\use-model.ps1 status -Repo $repo
```

**Remote.** `remote <address>` is the same as `local` with the server URL set to that computer
(`http://<address>:8080`; use `192.168.1.50:9000` or `-Port 9000` for another port). On the other
computer the server has to listen on the network, not just on localhost, and its firewall has to
allow the port: start it with `--host 0.0.0.0`, for example `nvidia\launch-qwen.ps1 -ListenHost
0.0.0.0` (`intel\launch-qwen.ps1` is fixed to `127.0.0.1`). `use-model.ps1` warns if nothing answers
at that address. llama-server has no password unless it is started with `--api-key`, so anyone who
can reach that port can use the model: only do this on a network you trust.

If `remote` reports that nothing answered and the request just times out, check on the other
computer that the server listens on `0.0.0.0` (`Get-NetTCPConnection -LocalPort 8080 -State Listen`
should not show `127.0.0.1`). Windows silently drops connections to a port nobody is listening on at
that address, so a localhost-only server looks the same as a blocked port.

**Atomic Chat.** `atomic [address]` points the repo at [Atomic Chat](../atomic-chat/)'s API
(`http://dark-quasar.local:1337` by default), which also serves the Anthropic `/v1/messages`
endpoint. Unlike llama-server, Atomic Chat picks the engine by model name, so `atomic` asks it which
model is loaded and writes that name (and its context size, as `CLAUDE_CODE_MAX_CONTEXT_TOKENS`) into
the settings. It does not load a model on request: load one in the app first, and run `atomic` again
after you switch models. When you use a host name, add it in the app under Settings -> Local API
Server -> Trusted Hosts (for example `dark-quasar.local`), otherwise it answers HTTP 403. Give
`-ApiKey` if you set an API key there. `status` shows whether the configured model is still loaded.

**Magnitude.** `magnitude [address] -ApiKey <key>` points the repo at Magnitude's Anthropic API
(`http://dark-quasar.local:10100/inference/anthropic` by default). Like Atomic Chat it picks the engine
by model name, so `magnitude` reads its model list (`/inference/v1/models`) and writes the model name
and context size into the settings; with more than one model in its models folder, give `-Model`.
Magnitude loads the model on the first request, which can take a minute. It needs its API key from
other computers (the key ends up in the repo's `settings.local.json`, which stays out of git). It
accepts IP addresses as they are, but a host name such as `dark-quasar.local` only when it is listed
under `network.allowedHosts` in `%USERPROFILE%\.magnitude\config.json` on that computer (HTTP 421
otherwise), so either add it there or use the IP address: `magnitude 192.168.0.24 -ApiKey <key>`.

**Model names and context size.** `local` and `remote` ask the running llama-server for its model
name (its `--alias`, which the launchers in `nvidia\` set: `qwen4`, `muse`, `flint`, `loyal`) and its
context size. Claude Code then shows that name and compacts the conversation before the context
fills up. Without that it assumes a 1M-token window and only compacts after the server rejects a
request. Start the server first, and run `local` again whenever you start a different model;
`status` warns when the settings and the server disagree.

**Switching models from Claude Code's model menu.** Run several models behind one server, then map
the menu's rows to them:

```powershell
.\nvidia\serve-models.ps1                    # router: qwen4 (loaded), muse, flint, small
.\claude-local\use-model.ps1 local -Repo $repo
#   Opus -> qwen4, Sonnet -> muse, Fable -> flint, Haiku -> small (change with -Opus/-Sonnet/-Fable/-Haiku)
```

Pick a row with `/model` (or the model menu in VS Code) and the server unloads the current model
and loads that one on the next request. Each model keeps its launcher's settings (or the tuned ones
from `nvidia\tune-models.ps1`). Things to know:

- A switch takes a model load (up to a minute or two for Qwen4 and Flint) plus reading what the model has not
  seen of the conversation. The prompt cache brings back what it had read before (see `nvidia\README.md`).
- Claude Code also sends background requests (titles, summaries) to the Haiku row. `small`
  (Qwen3.5-2B on the CPU, no VRAM) stays loaded next to the big model, so those don't swap models.
- Subagents such as Explore run on the Opus row's model, so they load it if you are on another row.
  Put the model you use most on Opus.
- Claude Code has one context size for all rows; `use-model.ps1` sets the smallest of the mapped
  models (Muse and Flint: 64K), so Qwen4 sessions compact earlier than they have to.
- Loyal joins the router once `nvidia\build-loyal.ps1` has built the patched llama-server (check it
  with `nvidia\check-patched.ps1`). It gets the menu's extra row (`-Custom`, default `loyal`).

Switching affects **new** sessions only: start a new Claude conversation in VS Code (or reload the
window). From a terminal you can also do a one-off local session without switching anything:
`claude --settings <this-repo>\claude-local\.claude\settings.json`.

## How it works

`.claude/settings.json` (in this folder) sets environment variables for sessions started here:

| Variable | Value | Why |
|---|---|---|
| `ANTHROPIC_BASE_URL` | `http://127.0.0.1:8080` | llama-server's Anthropic-compatible `/v1/messages` endpoint |
| `ANTHROPIC_AUTH_TOKEN` | `local` | any value; llama-server doesn't check it (no `--api-key`) |
| `ANTHROPIC_MODEL`, `ANTHROPIC_DEFAULT_HAIKU_MODEL` | `local` | main and background models both go to the local server (a single-model llama-server ignores the name). `use-model.ps1` writes the server's own model names instead, plus the other `ANTHROPIC_DEFAULT_*_MODEL` rows, their menu labels (`_NAME`, `_DESCRIPTION`) and `CLAUDE_CODE_MAX_CONTEXT_TOKENS` |
| `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` | `1` | no telemetry or other nonessential calls |
| `ENABLE_TOOL_SEARCH` | `false` | keeps the tool list identical between requests (see below) |
| `disableClaudeAiConnectors` (top-level setting) | `true` | claude.ai connectors would join the tool list mid-session (see below) |

**Why the last two matter (prompt cache).** Qwen4 is a hybrid model: llama-server can only resume
from saved checkpoints, which it makes at user messages, not inside the system prompt. Claude Code
sends its tool list before the first user message. If that list changes between requests, the
server must re-read the whole 15–24K-token prompt on every step (70–120 s each). Two things were
changing it: tool search added and removed a `DeferredToolPlaceholder` tool, and claude.ai MCP
connectors appeared from the second request on. (`ENABLE_CLAUDEAI_MCP_SERVERS=false` in the `env`
block did NOT work for that; the `disableClaudeAiConnectors` setting does.) With both off, a
follow-up step re-used 100% of the cache: 1,165 new tokens in 8 s instead of 24K tokens in 123 s.
The first request of each new session still reads the full ~20K-token prompt (~1.7 min).
`-PromptCache` (next section) avoids most of that.
To debug cache misses, start the server with `$env:LLAMA_SERVER_SLOTS_DEBUG='1'`; it logs the text
around the first difference between consecutive prompts.

## Faster session starts: the prompt cache

Every new session begins with the same tool list and system prompt, but the end of the system prompt
differs (folder, git status). Qwen4 can only resume from a checkpoint and there is none before that
difference, so the server reads all of it again. `scripts\prompt-cache.ps1` puts a checkpoint at the end of
the shared part and keeps the state in a file, which also survives a server restart:

```powershell
.\claude-local\start-local-model.ps1 -PromptCache claude-code   # Intel (or intel\launch-qwen.ps1)
.\nvidia\launch-qwen.ps1 -PromptCache claude-code               # NVIDIA
# once: start a session, wait for its first answer, then
.\scripts\prompt-cache.ps1 learn
# start a session in a different repo, wait for its first answer, then
.\scripts\prompt-cache.ps1 learn
```

With `nvidia\serve-models.ps1` none of this is needed: `prompt-cache.ps1 watch` does it by itself (see `nvidia\README.md`).

From then on the launcher loads it at every start. Run `learn` again after a Claude Code update or when you
add or remove tools (MCP servers); `-Reset` starts over. `save -Name x` and `restore -Name x` do the same for a
whole conversation, for example around a restart. The files are in `prompt-cache\` (not in git) and contain the
text of your prompts: `save` one only if you are fine with the conversation staying on disk.

Tested with Qwen3.5-2B (the same kind of hybrid model) on the Arc 140T, Vulkan build b13718, with made-up
sessions: a new session went from 7,635 tokens read in ~18.5 s to 1,527 in ~7 s, also after a restart, and a
restored prompt gave the same answer as a fresh one. With Qwen4 and the launcher's defaults, a new session after a restart
read 856 tokens in 5.6 s instead of 4,525 in 21.7 s, also with the same answer. **Not measured yet with real Claude Code sessions.**

## Things to know

- **The server must be running.** Sessions here don't fall back to Anthropic; they fail to connect.
- **Open this folder itself.** Opening a parent folder doesn't apply these settings.
- **Memory (32 GB laptop, iGPU shares RAM):** Qwen4-35B needs ~18 GiB. With Visual Studio or a
  heavy browser open it can run out and freeze Windows. Browsers also use GPU memory, which Qwen4 nearly fills. `start-local-model.ps1` refuses to start
  when free RAM is too low (`-Force` overrides).
- **Speed:** Claude Code sends a large system prompt + tool list with each new conversation, which
  the local model has to read before replying (on the laptop, Qwen4 reads 200-300 tokens/s and writes 15-20 tokens/s).
  Later turns reuse the server's prompt cache. Expect minutes per step, not seconds.
- **Quality:** small local models are much weaker than Claude at multi-step agentic work.
- **Reasoning effort.** Claude Code sends an effort level (`medium` by default) with each request. The Qwen4
  template only accepts `low`, `high`, `xhigh` and `off`, and llama-server answers anything else with
  `400 reasoning_effort "medium" is not supported`. Both `launch-qwen.ps1` scripts therefore start the
  server with `--chat-template-file qwen4-chat-template.jinja` (this folder): the GGUF's own template plus
  a few lines mapping `minimal`->`low`, `medium`->`high`, `max`->`xhigh`.
- Context defaults to 32K (`-Ctx` to change). Claude Code's prompt alone needs a large share of it.
- **The chat template comes from the model file.** With `--jinja`, llama-server formats prompts using
  the template stored inside the GGUF, and a tampered template can steer a model into issuing tool
  calls (JFrog's ["Agent Takeout" report](https://research.jfrog.com/post/agent-akeout-hugging-face-model-delivers-a-ret-and-monero-miner-exclusively-to-agents/)
  describes a repackaged Qwen4 GGUF doing this). On 2026-12-15 the template in the Qwen4-35B-A3B-Unbound
  RCO-IQ3_S part 1 was compared with the official `Qwen/Qwen4-35B-A3B` one and bartowski's GGUF: identical
  apart from line endings. Keep Claude Code's permission prompts on (no bypass-permissions mode) with a
  local model, and compare the template of any other GGUF you add.

The launchers it starts are `intel\launch-qwen.ps1` (Qwen4) and `intel\run.ps1` (the others); model
files and builds are described in `intel/SETUP-INTEL.md`.
