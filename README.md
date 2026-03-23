# Claude Code in Docker: Sandboxed, Subscription-Billed, Zero Prompts

Run Claude Code with `--dangerously-skip-permissions` inside a Docker container — using your existing Claude Max/Pro subscription instead of pay-per-token API billing.

This repo provides a working Dockerfile, entrypoint, and wrapper script, plus a detailed writeup of every gotcha encountered along the way.

## Quick Start

```bash
git clone https://github.com/youruser/claude-code-docker.git
cd claude-code-docker

# Build the image
docker build -t claude-code-docker .

# Authenticate (one-time — opens OAuth in your browser)
./run-claude.sh --login

# Interactive session (sandboxed, no permission prompts)
./run-claude.sh --shell

# Non-interactive with streaming progress
./run-claude.sh "Explain what this codebase does"
```

## Why?

`--dangerously-skip-permissions` makes Claude Code fast — no constant "allow this tool?" prompts. But you're trusting the agent to do whatever it wants on your machine.

**The solution: don't make the model harmless. Make the environment disposable.**

Docker gives you:
- Only your repo is mounted (not your home directory, not your machine)
- Claude can read/write files in the repo but nothing outside it
- If something goes wrong, `docker rm` and you're clean

And with OAuth-based auth, it bills against your existing subscription — no API key, no per-token charges.

## What's in this repo

| File | Purpose |
|------|---------|
| `Dockerfile` | Image: node:22-slim + Claude Code + non-root user |
| `entrypoint.sh` | Writes config (suppresses onboarding), validates auth, launches Claude |
| `run-claude.sh` | Host wrapper: builds image, manages auth, runs container |
| `README.md` | This file — setup guide + findings + gotchas |

## Authentication

Three methods, from recommended to simplest:

### Option 1: OAuth via Docker volume (recommended)

Uses your Max/Pro subscription. No extra cost.

```bash
./run-claude.sh --login
```

Opens an interactive Claude session. Complete the OAuth flow in your browser. Credentials are saved to a Docker volume and persist across runs.

**Verify the banner says `Claude Max`, not `API Usage Billing`.** If wrong, delete the volume and retry:

```bash
docker volume rm claude-credentials
./run-claude.sh --login
```

### Option 2: `CLAUDE_CODE_OAUTH_TOKEN` env var

Same subscription billing, but token is passed explicitly. Useful for CI/CD.

```bash
# Extract from macOS Keychain
export CLAUDE_CODE_OAUTH_TOKEN=$(security find-generic-password -s 'Claude Code-credentials' -w)

./run-claude.sh "Fix the tests"
```

### Option 3: `ANTHROPIC_API_KEY` env var

Pay-per-token. Simplest setup, but costs money per run.

```bash
export ANTHROPIC_API_KEY=sk-ant-api03-...
./run-claude.sh "Fix the tests"
```

### Comparison

| | Volume mount | `CLAUDE_CODE_OAUTH_TOKEN` | `ANTHROPIC_API_KEY` |
|---|---|---|---|
| **Billing** | Subscription | Subscription | Pay-per-token |
| **Token refresh** | Automatic | Only with full JSON | N/A (no expiry) |
| **Re-auth** | Rarely | Every 8-12h (bare token) | Never |
| **Best for** | Dev workflows, interactive | CI/CD, ephemeral envs | CI/CD, simplest setup |
| **Risk** | Volume deletion | Token in env/logs | Key in env/logs |

**Auth precedence gotcha:** If both `ANTHROPIC_API_KEY` and OAuth are present, the API key wins — causing unexpected per-token billing.

---

## Findings and Gotchas

Everything I learned building this, documented so you don't have to reverse-engineer it yourself.

### 1. OAuth works in containers — no API key needed

**The assumption:** `--dangerously-skip-permissions` requires `--print` mode, which requires an API key.

**The reality:** On macOS, Claude Code stores OAuth credentials in the Keychain. Inside a Linux container there's no Keychain, so it falls back to **file-based storage** at `~/.claude/.credentials.json`. Run the OAuth flow once interactively, mount the directory as a Docker volume, and credentials persist.

```bash
docker run --rm -it \
    -v claude-credentials:/home/claude/.claude \
    --entrypoint claude \
    claude-code-docker
```

Log in, `/exit`, done. Subsequent runs use your subscription.

### 2. `--dangerously-skip-permissions` cannot run as root

Claude Code has a hard check — it refuses to run with `--dangerously-skip-permissions` under root/sudo. Even inside a container.

```
--dangerously-skip-permissions cannot be used with root/sudo privileges for security reasons
```

**Fix:** Create a non-root user in the Dockerfile. Pre-create `~/.claude` with correct ownership, or Docker volumes mount as root and auth writes fail silently.

```dockerfile
RUN useradd -m -s /bin/bash claude \
    && mkdir -p /home/claude/.claude \
    && chown claude:claude /home/claude/.claude
USER claude
```

### 3. Five onboarding prompts that appear every run

Even with `--dangerously-skip-permissions`, Claude Code shows interactive prompts on "first run":

1. **Theme picker** — "Choose the text style"
2. **Setup wizard** — "Let's get started"
3. **Workspace trust** — "Is this a project you trust?"
4. **Effort level** — "We recommend medium effort for Opus"
5. **Config warning** — ".claude.json not found"

Each container start is a "first run." Suppressing these was the hardest part — it required reading the minified CLI source (`cli.js`) to find the right config keys.

### 4. Config is read from three file paths

Claude Code doesn't have one canonical config location:

| Path | Notes |
|------|-------|
| `~/.claude.json` | Legacy/fallback |
| `~/.claude/.config.json` | Preferred in newer versions |
| `~/.claude/claude.json` | Alternative |

**Fix:** Write config to all three. The entrypoint does this on every startup because Claude Code overwrites and deletes these files between runs.

### 5. Workspace trust is per-project

The "Do you trust this folder?" prompt isn't a global flag. It's stored **per project path** in the config:

```json
{
  "projects": {
    "/workspace": {
      "hasTrustDialogAccepted": true
    }
  }
}
```

The key must match your mount path exactly. Mount at `/workspace` → key is `"/workspace"`.

**How I found this:** Traced the minified source from the trust dialog text → `aY()` function → reads `P8().projects[fH8()]` → `fH8()` returns the normalized workspace path.

### 6. The effort prompt has an undocumented v2 key

The "We recommend medium effort" prompt is controlled by:

```json
{ "effortCalloutV2Dismissed": true }
```

Not `effortCalloutDismissed` (v1). The v2 key. This is **not documented anywhere** — not in Anthropic docs, GitHub issues, or any blog post I could find. Found it by grepping the minified source.

### 7. `--print` mode shows no progress

Non-interactive `--print` mode outputs nothing until Claude is done. Adding `--verbose` alone doesn't help.

**Fix:** Add `--output-format stream-json` with `--verbose`. Pipe through `jq` for human-readable progress:

```bash
claude --print --verbose --output-format stream-json "prompt" \
    2>&1 | while read -r line; do
        TOOL=$(echo "$line" | jq -r \
            '.message.content[]? | select(.type=="tool_use") | .name' 2>/dev/null)
        [ -n "$TOOL" ] && echo "> $TOOL" >&2
    done
```

You see `> Read: src/auth.ts` as it happens instead of silence.

### 8. `--login` can authenticate against the wrong account

The OAuth flow doesn't distinguish between your Claude subscription and the API console. If you're logged into console.anthropic.com, it might auth there instead.

**How to tell:** The banner shows either:
- `Opus 4.6 (1M context) · Claude Max` — correct
- `Sonnet 4.6 · API Usage Billing` — wrong, pay-per-token

### 9. macOS commands fail in Linux containers

If your Claude Code skills reference macOS-specific commands (`/Applications/Google Chrome.app`, `open file.pdf`), they won't work in the container.

**Fix:** Use `--append-system-prompt` to inject runtime overrides without changing skill files:

```bash
claude --print \
    --append-system-prompt "Use chromium instead of Chrome. Skip the open command." \
    "generate a report"
```

---

## The complete onboarding suppression config

This JSON is written to all three config paths on every container start:

```json
{
  "numStartups": 10,
  "installMethod": "npm",
  "autoUpdates": false,
  "hasCompletedOnboarding": true,
  "hasTrustDialogAccepted": true,
  "hasTrustDialogHooksAccepted": true,
  "hasCompletedProjectOnboarding": true,
  "hasAcknowledgedCostThreshold": true,
  "effortCalloutV2Dismissed": true,
  "theme": "dark",
  "opusProMigrationComplete": true,
  "sonnet1m45MigrationComplete": true,
  "projects": {
    "/workspace": {
      "hasTrustDialogAccepted": true,
      "hasTrustDialogHooksAccepted": true,
      "hasCompletedProjectOnboarding": true
    }
  }
}
```

**None of these keys are officially documented.** All were found by reading the minified Claude Code source. They may change between versions.

| Key | Suppresses |
|-----|-----------|
| `numStartups` > 1 | Setup wizard |
| `hasCompletedOnboarding` | Onboarding flow |
| `projects["/workspace"].hasTrustDialogAccepted` | "Trust this folder?" |
| `effortCalloutV2Dismissed` | Effort level picker |
| `opusProMigrationComplete` | Model migration notice |
| `theme` | Theme picker (pre-selects dark) |

---

## Gotchas Summary

| Gotcha | Impact | Fix |
|--------|--------|-----|
| Can't run as root | `--dangerously-skip-permissions` refuses | Non-root user in Dockerfile |
| OAuth → wrong account | Pay-per-token instead of subscription | Check banner says "Claude Max" |
| Config in 3 paths | Settings don't persist | Write to all three every startup |
| Trust is per-project | "Trust this folder?" every run | Include mount path in projects config |
| Effort prompt v2 key | Prompt reappears | `effortCalloutV2Dismissed` (undocumented) |
| `--print` hides progress | No visibility during runs | `--output-format stream-json` + `jq` |
| Config gets overwritten | Settings lost between runs | Entrypoint recreates them fresh |
| Volume ownership | Non-root can't write auth | Pre-create dir with correct ownership |

---

## Existing Alternatives

I'm not the first to tackle this. Here's the landscape:

### Official

- [**Anthropic devcontainer**](https://github.com/anthropics/claude-code/blob/main/.devcontainer/Dockerfile) — Reference setup with iptables firewall
- [**Docker Sandboxes**](https://docs.docker.com/ai/sandboxes/agents/claude-code/) — `docker sandbox run claude` with microVMs
- [**Anthropic sandboxing blog**](https://www.anthropic.com/engineering/claude-code-sandboxing) — OS-level isolation with bubblewrap/Seatbelt

### Community

| Project | Approach |
|---------|----------|
| [tintinweb/claude-code-container](https://github.com/tintinweb/claude-code-container) | `CLAUDE_CODE_OAUTH_TOKEN`, PID limits, dropped caps |
| [RchGrav/claudebox](https://github.com/RchGrav/claudebox) | Per-project auth, 15+ language profiles |
| [cabinlab/claude-code-sdk-docker](https://github.com/cabinlab/claude-code-sdk-docker) | SDK-focused, detailed auth docs |
| [VishalJ99/claude-docker](https://github.com/VishalJ99/claude-docker) | SMS notifications for long tasks |

### What this repo adds

- **Complete onboarding suppression** — including `effortCalloutV2Dismissed` (undocumented elsewhere)
- **Three config file paths** — most guides assume one location
- **Stream-json progress parsing** for `--print` mode visibility
- **The full narrative** — every wrong turn and how to avoid it

---

## Adapting for Your Project

Copy the three files (`Dockerfile`, `entrypoint.sh`, `run-claude.sh`) into your project and adjust:

1. **Add project-specific tools** to the Dockerfile (e.g., `chromium` for PDF generation, language runtimes)
2. **Narrow the mount** — `-v "$(pwd)/src:/workspace/src"` instead of the full repo
3. **Disable network** — add `--network=none` for tasks that don't need web access
4. **Pin Claude Code** — `npm install -g @anthropic-ai/claude-code@x.y.z` for reproducibility
5. **Add `--append-system-prompt`** for environment-specific overrides

---

## License

MIT

## Contributing

Found a gotcha I missed? Config keys changed in a new Claude Code version? PRs and issues welcome.
