#!/bin/bash
set -e

# --- Auth check ---
# Support two modes:
# 1. OAuth (subscription) — credentials stored in /home/claude/.claude volume
# 2. API key — passed as ANTHROPIC_API_KEY env var
# 3. OAuth token — passed as CLAUDE_CODE_OAUTH_TOKEN env var
if [ -z "$ANTHROPIC_API_KEY" ] && [ -z "$CLAUDE_CODE_OAUTH_TOKEN" ] && [ ! -f /home/claude/.claude/.credentials.json ]; then
    echo "ERROR: No authentication found."
    echo ""
    echo "Options:"
    echo "  1. Run './run-claude.sh --login' to authenticate via OAuth (uses your subscription)"
    echo "  2. Set ANTHROPIC_API_KEY env var (pay-per-token)"
    echo "  3. Set CLAUDE_CODE_OAUTH_TOKEN env var (subscription via token)"
    exit 1
fi

# --- Suppress all onboarding prompts ---
# Claude Code checks multiple config file locations and has per-project trust state.
# Without these, you get: theme picker, setup wizard, trust dialog, effort picker.
# Write to ALL known locations on every startup — Claude overwrites them unpredictably.
#
# These are internal state flags found by reading the minified CLI source.
# They are NOT officially documented and may change between versions.
CONFIG='{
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
}'
echo "$CONFIG" > /home/claude/.claude.json
echo "$CONFIG" > /home/claude/.claude/.config.json
echo "$CONFIG" > /home/claude/.claude/claude.json

# --- Interactive shell mode ---
if [ "$1" = "--interactive" ]; then
    exec claude --dangerously-skip-permissions --effort medium
fi

# --- Non-interactive (print) mode with streaming progress ---
exec claude \
    --print \
    --verbose \
    --output-format stream-json \
    --dangerously-skip-permissions \
    "$@" \
    2>&1 | while IFS= read -r line; do
        # Parse stream-json events into human-readable progress
        TYPE=$(echo "$line" | jq -r '.type // empty' 2>/dev/null)
        case "$TYPE" in
            assistant)
                # Tool use events (file reads, writes, bash commands)
                TOOL=$(echo "$line" | jq -r '.message.content[]? | select(.type=="tool_use") | "\(.name): \(.input.command // .input.file_path // .input.pattern // .input.url // .input.content[:80] // "")"' 2>/dev/null)
                if [ -n "$TOOL" ]; then
                    echo -e "\033[1;33m> $TOOL\033[0m" >&2
                fi
                # Text output
                TEXT=$(echo "$line" | jq -r '.message.content[]? | select(.type=="text") | .text' 2>/dev/null)
                if [ -n "$TEXT" ]; then
                    echo "$TEXT"
                fi
                ;;
            result)
                # Final result
                RESULT=$(echo "$line" | jq -r '.result // empty' 2>/dev/null)
                if [ -n "$RESULT" ]; then
                    echo ""
                    echo "$RESULT"
                fi
                ;;
        esac
    done
