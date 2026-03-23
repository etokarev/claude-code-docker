#!/bin/bash
set -e

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
IMAGE_NAME="claude-code-docker"
VOLUME_NAME="claude-credentials"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# --- Help ---
if [ $# -lt 1 ] || [ "$1" = "--help" ] || [ "$1" = "-h" ]; then
    echo "Usage: ./run-claude.sh [options] [prompt]"
    echo ""
    echo "Modes:"
    echo "  ./run-claude.sh --shell                  Interactive Claude session (sandboxed)"
    echo "  ./run-claude.sh \"Fix the bug in auth.ts\"  Non-interactive, streams progress"
    echo ""
    echo "Setup:"
    echo "  ./run-claude.sh --login                  Authenticate via OAuth (one-time)"
    echo "  ./run-claude.sh --rebuild                Force rebuild Docker image"
    echo ""
    echo "Options:"
    echo "  --open       Auto-open generated files when done (macOS)"
    echo "  -h, --help   Show this help"
    exit 0
fi

# --- Ensure image exists ---
ensure_image() {
    if ! docker image inspect "$IMAGE_NAME" > /dev/null 2>&1; then
        echo -e "${YELLOW}Building Docker image '${IMAGE_NAME}'...${NC}"
        docker build -t "$IMAGE_NAME" "$REPO_DIR"
    fi
}

# --- Helper: find new/modified files ---
find_new_files() {
    local since=$1
    find "$REPO_DIR" -maxdepth 3 \( -name "*.html" -o -name "*.pdf" \) -newer "$REPO_DIR" 2>/dev/null | while read -r file; do
        FILE_MTIME=$(stat -f "%m" "$file" 2>/dev/null || stat -c "%Y" "$file" 2>/dev/null || echo 0)
        if [ "$FILE_MTIME" -gt "$since" ]; then
            echo "$file"
        fi
    done
}

# --- Parse global flags ---
AUTO_OPEN=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --open)
            AUTO_OPEN=true
            shift
            ;;
        --rebuild)
            echo -e "${YELLOW}Rebuilding Docker image...${NC}"
            docker build --no-cache -t "$IMAGE_NAME" "$REPO_DIR"
            shift
            if [ $# -lt 1 ]; then
                echo -e "${GREEN}Image rebuilt successfully.${NC}"
                exit 0
            fi
            ;;
        *)
            break
            ;;
    esac
done

# --- Handle --shell ---
if [ "$1" = "--shell" ]; then
    ensure_image
    echo -e "${YELLOW}Starting interactive Claude session in container...${NC}"
    echo -e "Type ${GREEN}/exit${NC} to quit."
    echo ""
    docker run --rm -it \
        -v "$REPO_DIR:/workspace" \
        -v "$VOLUME_NAME:/home/claude/.claude" \
        "$IMAGE_NAME" \
        --interactive
    exit 0
fi

# --- Handle --login ---
if [ "$1" = "--login" ]; then
    ensure_image
    echo -e "${YELLOW}Starting interactive Claude session for OAuth login...${NC}"
    echo -e "Complete the OAuth flow in your browser, then type ${GREEN}/exit${NC} to quit."
    echo ""
    docker run --rm -it \
        -v "$REPO_DIR:/workspace" \
        -v "$VOLUME_NAME:/home/claude/.claude" \
        --entrypoint claude \
        "$IMAGE_NAME"
    echo ""
    echo -e "${GREEN}Login complete. Credentials saved to Docker volume '${VOLUME_NAME}'.${NC}"
    exit 0
fi

# --- Ensure image ---
ensure_image

# --- Check auth ---
HAS_CREDS=$(docker run --rm -v "$VOLUME_NAME:/home/claude/.claude" --entrypoint test "$IMAGE_NAME" -f /home/claude/.claude/.credentials.json 2>/dev/null && echo "yes" || echo "no")

if [ "$HAS_CREDS" = "no" ] && [ -z "$ANTHROPIC_API_KEY" ] && [ -z "$CLAUDE_CODE_OAUTH_TOKEN" ]; then
    echo -e "${RED}No authentication found.${NC}"
    echo ""
    echo "Run one of:"
    echo "  ./run-claude.sh --login                       # OAuth (uses your Max/Pro subscription)"
    echo "  export ANTHROPIC_API_KEY=sk-ant-...            # API key (pay-per-token)"
    echo "  export CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-.. # OAuth token (subscription)"
    exit 1
fi

# --- Snapshot ---
BEFORE_TIME=$(date +%s)

# --- Run container ---
echo -e "${YELLOW}Running: $*${NC}"
echo ""

DOCKER_ARGS=(
    --rm
    -v "$REPO_DIR:/workspace"
    -v "$VOLUME_NAME:/home/claude/.claude"
)

[ -n "$ANTHROPIC_API_KEY" ] && DOCKER_ARGS+=(-e ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY")
[ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] && DOCKER_ARGS+=(-e CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN")

docker run "${DOCKER_ARGS[@]}" "$IMAGE_NAME" "$@"

EXIT_CODE=$?

if [ $EXIT_CODE -eq 0 ]; then
    echo ""
    echo -e "${GREEN}Done.${NC}"
else
    echo -e "${RED}Container exited with code $EXIT_CODE${NC}"
fi

exit $EXIT_CODE
