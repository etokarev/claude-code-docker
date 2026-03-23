FROM node:22-slim

# System dependencies
#   git             - required by Claude Code
#   ca-certificates - HTTPS for API calls
#   jq              - JSON parsing for stream progress display
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    ca-certificates \
    jq \
    && rm -rf /var/lib/apt/lists/*

# Install Claude Code (always latest)
# Pin a version for reproducibility: npm install -g @anthropic-ai/claude-code@2.1.81
RUN npm install -g @anthropic-ai/claude-code

# Non-root user — required because --dangerously-skip-permissions refuses to run as root
RUN useradd -m -s /bin/bash claude \
    && mkdir -p /home/claude/.claude \
    && chown claude:claude /home/claude/.claude

# Git safe directory for mounted volumes (ownership differs from container user)
RUN git config --global --add safe.directory /workspace
RUN su claude -c "git config --global --add safe.directory /workspace"

WORKDIR /workspace

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

USER claude

ENTRYPOINT ["/entrypoint.sh"]
