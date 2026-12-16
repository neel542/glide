# Glide plugin for Claude Code

Lets Claude Code drive this Mac through the Glide app, on your own Claude subscription. Requests Glide's local model cannot handle are handed to the running Claude Code session.

## Before you load it

1. The Glide app must be running (it listens on `~/Library/Application Support/Glide/glide.sock`).
2. In `.mcp.json`, `__GLIDE_BINARY__` must be the absolute path to the Glide binary. The build script fills this in; if you set it by hand, use the full path, for example `/Applications/Glide.app/Contents/MacOS/Glide`. Claude Code starts it as `Glide mcp channel` (the word `channel` is what lets spoken requests through; other apps start it as plain `Glide mcp`).

## Load it

The cheap way, with Glide and nothing else loaded:

```bash
/path/to/glide/build/plugin/start.sh
```

Or into your usual Claude Code setup, from any folder:

```bash
claude --plugin-dir /path/to/glide/build/plugin --dangerously-load-development-channels plugin:glide@inline
```

`--plugin-dir` loads the plugin for this session only. The second flag lets Glide push spoken requests into the session; custom channels need it during the channels research preview. Claude Code shows a warning about development channels: choose "I am using this for local development".

Without the second flag the tools still work, but spoken requests do not arrive.

A usual setup costs far more per request than `start.sh`, because every connector and skill you have is read along with it. On the Mac this was measured on, that was about 110,000 tokens against about 7,100.

## What is in it

- `agents/glide-operator.md`: the helper that does one task with a fresh start and answers in one line. Its rules for working cheaply and safely are in that file.
- `skills/operate-my-mac`: hands a task to that helper.
- `.mcp.json`: starts `Glide mcp channel`, which gives Claude four tools: `get_screen`, `execute_plan`, `save_recipe`, `say`.

## Check it

- Run `/mcp` in the session: `plugin:glide:glide` (or `glide` under `start.sh`) should be connected.
- Ask Glide something its local model hands over: it should appear in the session as a channel message and Claude should act on it.

If the channel does not register, start Claude Code with `MCP_PROTOCOL_NEGOTIATION=legacy` in front of the command.
