#!/bin/sh
# Stand-in for an agent CLI that speaks the claude stream-json format.
# Modes via FAKE_AGENT_MODE: ok (default), slow, fail, text, chatter, codex (chatter in
# the codex JSONL format). FAKE_AGENT_DELAY is the pause between chatter events.
prompt=$(cat)
case "${FAKE_AGENT_MODE:-ok}" in
  slow)
    echo "$$" > "${FAKE_AGENT_PIDFILE:-/dev/null}"
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"calc.lua:4 subtracts."}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"add"}}]}}'
    sleep 30
    ;;
  fail)
    echo "auth exploded" >&2
    exit 3
    ;;
  text)
    printf '%s\n' '{"type":"plan","summary":"plain","steps":[{"title":"Only step"}]}'
    ;;
  chatter)
    while read -r event; do
      printf '%s\n' "$event"
      sleep "${FAKE_AGENT_DELAY:-0}"
    done <<'EVENTS'
{"type":"system","subtype":"init","tools":["Read","Grep","Glob"]}
{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"secret reasoning"}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"I'll look at the code first."}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Glob","input":{"pattern":"**/*.lua"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","content":"calc.lua"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"calc.lua"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","content":"return a - b"}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"Read `M.add` in calc.lua:4 closely: it subtracts.\nIs that on purpose?"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"M.add"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"git log calc.lua"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__docs__lookup","input":{"q":"add"}}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"{\"type\":\"plan\",\"summary\":\"Fix M.add in calc.lua.\",\"steps\":[{\"title\":\"Fix add\"}]}"}]}}
{"type":"result","is_error":false,"result":"{\"type\":\"plan\",\"summary\":\"Fix M.add in calc.lua.\",\"steps\":[{\"title\":\"Fix add\"}]}"}
EVENTS
    ;;
  codex)
    cat <<'EVENTS'
{"type":"thread.started","thread_id":"t"}
{"type":"turn.started"}
{"type":"item.completed","item":{"type":"reasoning","text":"secret reasoning"}}
{"type":"item.completed","item":{"type":"agent_message","text":"I will read it."}}
{"type":"item.started","item":{"type":"command_execution","command":"cat calc.lua"}}
{"type":"item.completed","item":{"type":"command_execution","command":"cat calc.lua","aggregated_output":"return a - b"}}
{"type":"item.completed","item":{"type":"agent_message","text":"Read `M.add` in calc.lua:4 closely: it subtracts.\nIs that on purpose?"}}
{"type":"item.started","item":{"type":"mcp_tool_call","server":"docs","tool":"lookup"}}
{"type":"item.completed","item":{"type":"web_search","query":"lua add"}}
{"type":"item.updated","item":{"type":"todo_list","items":[{"text":"Search the tests","completed":false}]}}
{"type":"item.completed","item":{"type":"agent_message","text":"{\"type\":\"plan\",\"summary\":\"Fix M.add in calc.lua.\",\"steps\":[{\"title\":\"Fix add\"}]}"}}
{"type":"turn.completed","usage":{}}
EVENTS
    ;;
  *)
    case "$prompt" in *"## Goal"*) seen=yes ;; *) seen=no ;; esac
    printf '%s\n' '{"type":"system","subtype":"init"}'
    printf '%s\n' "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Looking around\"},{\"type\":\"tool_use\",\"name\":\"Read\",\"input\":{\"file_path\":\"$PWD/calc.lua\"}}]}}"
    printf '%s' "{\"type\":\"result\",\"is_error\":false,\"result\":\"{\\\"type\\\":\\\"plan\\\",\\\"summary\\\":\\\"prompt on stdin: $seen\\\",\\\"steps\\\":[{\\\"title\\\":\\\"Only step\\\"}]}\"}"
    ;;
esac
