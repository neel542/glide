#!/bin/sh
# End-to-end check of the built app through its local socket, with its own settings folder so the real one is untouched.
# Needs LM Studio running with the planner model loaded. Opens Calculator and TextEdit, and closes them again if it opened them.
# Does not need any macOS permission, so it also shows what works before Accessibility is granted.
cd "$(dirname "$0")/.."
BIN="$PWD/build/Glide.app/Contents/MacOS/Glide"
export GLIDE_HOME="${TMPDIR:-/tmp}/glide-e2e-$$"
mkdir -p "$GLIDE_HOME"
echo '{"speak": false}' > "$GLIDE_HOME/config.json"
fail=0
check() {  # name, output, text it must contain
    case "$2" in *"$3"*) echo "ok    $1" ;; *) echo "FAIL  $1: wanted $3, got $2"; fail=1 ;; esac
}
calc=$(pgrep -x Calculator); edit=$(pgrep -x TextEdit)

"$BIN" & APP=$!
for i in 1 2 3 4 5 6 7 8 9 10; do "$BIN" send '{"cmd":"status"}' | grep -q '"status":"ok"' && break; sleep 0.5; done
check "app answers on its socket" "$("$BIN" send '{"cmd":"status"}')" '"brain":"auto"'
check "socket is private to this user" "$(stat -f %Lp "$GLIDE_HOME/glide.sock")" "600"
check "a second copy refuses to start" "$("$BIN")" "already running"

open -a Finder; sleep 0.5  # with Calculator already in front the planner rightly does nothing, and there would be no route to save
out=$("$BIN" send '{"cmd":"ask","text":"Open the Calculator app"}')
check "a plain request opens an app" "$out" '"status":"done"'
check "and no model was asked for it" "$(grep -c '"do":"instant"' "$GLIDE_HOME"/log/*.jsonl)" "1"
check "the request is in the Activity list" "$(cat "$GLIDE_HOME/history.jsonl")" '"asked":"Open the Calculator app"'
sleep 1; check "Calculator is running" "$(pgrep -x Calculator >/dev/null && echo yes)" "yes"
check "saving the route with a slot" "$("$BIN" send '{"cmd":"save_recipe","name":"open app","trigger":"open the {name} app"}')" '"status":"ok"'
plans=$(grep -c '"do":"plan"' "$GLIDE_HOME"/log/*.jsonl)
out=$("$BIN" send '{"cmd":"ask","text":"Open the TextEdit app."}')
check "the route replays for a new app" "$out" '"status":"done"'
check "replay used no model call" "$(grep -c '"do":"plan"' "$GLIDE_HOME"/log/*.jsonl)" "$plans"
sleep 1; check "TextEdit is running" "$(pgrep -x TextEdit >/dev/null && echo yes)" "yes"

check "a file link is refused" "$("$BIN" send '{"cmd":"run","actions":[{"do":"open_url","url":"file:///etc/passwd"}]}')" '"status":"denied"'
check "an app path is refused" "$("$BIN" send '{"cmd":"run","actions":[{"do":"open_app","name":"/tmp/x.app"}]}')" '"status":"error"'
check "a blocked app cannot be read" "$("$BIN" send '{"cmd":"screen","app":"Terminal"}')" 'kept on this Mac'
check "bad input gets an error, not a crash" "$("$BIN" send '{"cmd":"nope"}')" 'unknown cmd'
check "the menu builds, and offers the API key" "$("$BIN" send '{"cmd":"menu"}')" 'Claude API key: not set'
check "no work waiting for Claude" "$("$BIN" send '{"cmd":"next_request"}')" '"status":"none"'

# rough handling: junk, a huge line, a caller that says nothing, and many callers at once
check "junk gets an error" "$(printf 'not json\n' | nc -U "$GLIDE_HOME/glide.sock")" 'error'
python3 -c "import json; print(json.dumps({'cmd': 'ask', 'text': 'x' * 3000000}))" 2>/dev/null | nc -U "$GLIDE_HOME/glide.sock" >/dev/null 2>&1
check "a 3 MB request is dropped and the app keeps answering" "$("$BIN" send '{"cmd":"status"}')" '"status":"ok"'
( sleep 7 | nc -U "$GLIDE_HOME/glide.sock" >/dev/null ) &
# in a subshell, so the wait is for the 60 callers only and not for the app, which never exits
( for i in $(seq 1 60); do "$BIN" send '{"cmd":"status"}' >/dev/null & done; wait )
check "still answering after 60 callers at once and a silent one" "$("$BIN" send '{"cmd":"status"}')" '"status":"ok"'
before=$(ps -o rss= -p $APP)
for i in $(seq 1 300); do "$BIN" send '{"cmd":"status"}' >/dev/null; done
after=$(ps -o rss= -p $APP)
check "memory steady over 300 calls ($((before / 1024)) to $((after / 1024)) MB)" "$([ $((after - before)) -lt 20000 ] && echo steady)" "steady"

# Claude's side: the plugin's tool server, talking to this same app
mcp=$( (printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"e2e","version":"0"}}}' '{"jsonrpc":"2.0","method":"notifications/initialized"}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"execute_plan","arguments":{"actions":[{"do":"open_url","url":"javascript:alert(1)"}],"request":"x"}}}'; sleep 2) | "$BIN" mcp)
check "tool server lists its tools" "$mcp" 'execute_plan'
case "$mcp" in *claude/channel*) echo "FAIL  a plain tool server must not claim the Claude channel"; fail=1 ;; *) echo "ok    a plain tool server does not claim the Claude channel" ;; esac
check "tool server reaches the app, and the app refuses a script link" "$mcp" 'denied'

# the shortcut's session, driven the way a test copy allows: no microphone is opened and the keys themselves are not taken
out=$("$BIN" send '{"cmd":"call"}')
check "the shortcut starts a session" "$out" '"hearing":true'
check "and opens the bar for typing" "$out" '"bar":true'
out=$("$BIN" send '{"cmd":"hear","text":"What is two plus two? Answer in one short sentence."}')
"$BIN" send '{"cmd":"hear","text":"What is three plus three? Answer in one short sentence."}' >/dev/null
check "a thing said closes the bar" "$out" '"bar":false'
for i in $(seq 1 60); do [ "$(grep -c ' plus ' "$GLIDE_HOME/history.jsonl")" -ge 2 ] && break; sleep 0.25; done
check "two things said run one after the other" "$(grep -o 'two plus two\|three plus three' "$GLIDE_HOME/history.jsonl" | tr '\n' ' ')" 'two plus two three plus three'
check "and both finish" "$(grep ' plus ' "$GLIDE_HOME/history.jsonl" | grep -c '"status":"done"')" "2"
"$BIN" send '{"cmd":"hear","text":"Write twelve lines about the sea."}' >/dev/null
"$BIN" send '{"cmd":"hear","text":"What is five times five?"}' >/dev/null
"$BIN" send '{"cmd":"hear","text":"stop"}' >/dev/null
sleep 4
check "stop ends the task in hand" "$(grep 'the sea' "$GLIDE_HOME/history.jsonl")" '"status":"cancelled"'
check "and drops what was waiting behind it" "$(grep -c 'five times five' "$GLIDE_HOME/history.jsonl")" "0"
check "the shortcut again ends the session" "$("$BIN" send '{"cmd":"call"}')" '"hearing":false'

# hard request with Claude listening: it must arrive as a channel message
echo '{"speak": false, "brain": "claude"}' > "$GLIDE_HOME/config.json"
kill $APP; wait $APP 2>/dev/null
"$BIN" & APP=$!
for i in 1 2 3 4 5 6 7 8 9 10; do "$BIN" send '{"cmd":"status"}' | grep -q '"status":"ok"' && break; sleep 0.5; done
check "with nobody listening, it says Claude is not connected" "$("$BIN" send '{"cmd":"ask","text":"tidy my inbox"}')" 'not connected'
mcp=$( (printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"e2e","version":"0"}}}' '{"jsonrpc":"2.0","method":"notifications/initialized"}'; sleep 1.5; "$BIN" send '{"cmd":"ask","text":"tidy my inbox"}' >/dev/null; sleep 2) | "$BIN" mcp)
check "a plain tool server (Codex, Cursor) leaves the request for Claude" "$mcp$("$BIN" send '{"cmd":"status"}')" '"claude":false'
mcp=$( (printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"e2e","version":"0"}}}' '{"jsonrpc":"2.0","method":"notifications/initialized"}'; sleep 1.5; "$BIN" send '{"cmd":"ask","text":"tidy my inbox"}' >/dev/null; sleep 2) | "$BIN" mcp channel)
check "a hard request reaches Claude as a channel message" "$mcp" 'notifications/claude/channel'
check "the message carries the user's words" "$mcp" 'tidy my inbox'

echo "memory: $(ps -o rss= -p $APP | awk '{printf "%.0f MB resident", $1/1024}')"
kill $APP; wait $APP 2>/dev/null
[ -z "$calc" ] && pkill -x Calculator
[ -z "$edit" ] && pkill -x TextEdit
grep -h '"do":"plan"' "$GLIDE_HOME"/log/*.jsonl | head -3
rm -rf "$GLIDE_HOME"
exit $fail
