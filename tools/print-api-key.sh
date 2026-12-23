#!/bin/bash
# apiKeyHelper for Claude Code: prints ONLY the local llama-server key (no banner, no newline).
set -eu
printf '%s' "$(cat "$(dirname "$0")/../server-api-key")"
