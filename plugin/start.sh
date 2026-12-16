#!/bin/sh
# Starts Claude Code for Glide and nothing else: none of your other connectors, skills or settings are loaded.
# That is what keeps a request cheap (measured: about 8,000 tokens for a task, against about 110,000 in a full setup),
# and it leaves this session with no shell and no file tools, so nothing read from the screen can make it touch your files.
# The four Glide tools are allowed without a prompt each time; Glide itself still stops and asks before anything risky.
here="$(cd "$(dirname "$0")" && pwd)"
exec claude --plugin-dir "$here" --strict-mcp-config --mcp-config "$here/.mcp.json" \
    --setting-sources project --disable-slash-commands --tools Task \
    --allowedTools "mcp__glide__get_screen mcp__glide__execute_plan mcp__glide__save_recipe mcp__glide__say" \
    --dangerously-load-development-channels server:glide "$@"
