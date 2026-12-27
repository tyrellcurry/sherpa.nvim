#!/bin/sh
# Stand-in for an agent CLI that speaks the claude stream-json format.
# Modes via FAKE_AGENT_MODE: ok (default), slow, fail, text.
prompt=$(cat)
case "${FAKE_AGENT_MODE:-ok}" in
  slow)
    echo "$$" > "${FAKE_AGENT_PIDFILE:-/dev/null}"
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
  *)
    case "$prompt" in *"## Goal"*) seen=yes ;; *) seen=no ;; esac
    printf '%s\n' '{"type":"system","subtype":"init"}'
    printf '%s\n' "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Looking around\"},{\"type\":\"tool_use\",\"name\":\"Read\",\"input\":{\"file_path\":\"$PWD/calc.lua\"}}]}}"
    printf '%s' "{\"type\":\"result\",\"is_error\":false,\"result\":\"{\\\"type\\\":\\\"plan\\\",\\\"summary\\\":\\\"prompt on stdin: $seen\\\",\\\"steps\\\":[{\\\"title\\\":\\\"Only step\\\"}]}\"}"
    ;;
esac
