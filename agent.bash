#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "error: $*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"
}

usage() {
  cat >&2 <<'EOF'
Usage:
  agent.bash [--model MODEL] [--trace] [--] [PROMPT...]

Environment:
  DEEPSEEK_API   DeepSeek API key (required)
  DEEPSEEK_URL  Override API base URL (optional, default: https://api.deepseek.com)

Behavior:
  - If PROMPT is provided, runs one request and prints the assistant output.
  - If no PROMPT is provided, starts an interactive REPL.
  - Enabled tools are loaded from tools.json (default: ./tools.json).

REPL:
  - /help        Show REPL help
  - /tools       List enabled tools
  - /exit        Quit
  - /<tool> JSON Call a tool directly, e.g. /read_file {"path":"README.md"}
  - !<cmd>       Run a local shell command

Examples:
  DEEPSEEK_API=... ./bashagent/agent.bash "Summarize README.md" 
  DEEPSEEK_API=... ./bashagent/agent.bash
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_JSON_PATH="${TOOLS_JSON_PATH:-$SCRIPT_DIR/tools.json}"

DEEPSEEK_URL="${DEEPSEEK_URL:-https://api.deepseek.com}"
MODEL="deepseek-chat"

# If enabled, the agent may output ANSI escape sequences (e.g. "\e[31m") and
# this script will render them in the terminal.
if [[ -z "${BASH_ESCAPES:-}" ]]; then
  if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    BASH_ESCAPES=1
  else
    BASH_ESCAPES=0
  fi
fi

if [[ -t 0 && -t 1 && -z "${NO_COLOR:-}" ]]; then
  USER_PROMPT_DEFAULT='\[\e[32m\](me)\[\e[0m\] # '
  AGENT_PROMPT_DEFAULT='\[\e[36m\](agent)\[\e[0m\] > '
else
  USER_PROMPT_DEFAULT='(me) # '
  AGENT_PROMPT_DEFAULT='(agent) > '
fi

: "${USER_PROMPT:=$USER_PROMPT_DEFAULT}"
: "${AGENT_PROMPT:=$AGENT_PROMPT_DEFAULT}"

CURL_CONNECT_TIMEOUT_SECS="${CURL_CONNECT_TIMEOUT_SECS:-10}"
CURL_MAX_TIME_SECS="${CURL_MAX_TIME_SECS:-90}"
CURL_RETRY_COUNT="${CURL_RETRY_COUNT:-2}"
CURL_RETRY_DELAY_SECS="${CURL_RETRY_DELAY_SECS:-1}"
TRACE=0

PROMPT_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -x|--trace)
      TRACE=1
      shift
      ;;
    --model)
      shift
      [[ $# -gt 0 ]] || die "--model requires a value"
      MODEL="$1"
      shift
      ;;
    --bash-escapes)
      BASH_ESCAPES=1
      shift
      ;;
    --no-bash-escapes)
      BASH_ESCAPES=0
      shift
      ;;
    --)
      shift
      PROMPT_ARGS+=("$@")
      break
      ;;
    *)
      PROMPT_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ "$TRACE" -eq 1 ]]; then
  set -x
fi

[[ -n "${DEEPSEEK_API:-}" ]] || die "DEEPSEEK_API env var is required"
need_cmd curl
need_cmd jq
need_cmd sed
need_cmd grep
need_cmd python3

TOOLS_BASH_PATH="${TOOLS_BASH_PATH:-$SCRIPT_DIR/tools.bash}"
if [[ -f "$TOOLS_BASH_PATH" ]]; then
  # shellcheck disable=SC1090
  source "$TOOLS_BASH_PATH"
fi

reload_tools() {
  TOOLS_JSON='[]'
  TOOL_NAMES=''
  if [[ -f "$TOOLS_BASH_PATH" ]]; then
    # shellcheck disable=SC1090
    source "$TOOLS_BASH_PATH"
  fi
  if [[ -f "$TOOLS_JSON_PATH" ]]; then
    TOOLS_JSON="$(cat "$TOOLS_JSON_PATH")"
    if ! echo "$TOOLS_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then
      die "tools file must be a JSON array: $TOOLS_JSON_PATH"
    fi
    TOOL_NAMES="$(echo "$TOOLS_JSON" | jq -r '.[].function.name' | paste -sd ',' - | sed 's/,/, /g')"
  fi

  build_system_prompt
}

build_system_prompt() {
  local bash_escapes_prompt
  if [[ "${BASH_ESCAPES:-0}" -eq 1 ]]; then
    bash_escapes_prompt='You MAY use ANSI escape sequences in your responses (e.g. "\e[31m" for red, "\e[0m" to reset). The terminal will render them.'
  else
    bash_escapes_prompt='Do NOT use ANSI escape sequences in your responses. Output must be plain text. If asked about colors, show the sequences as literal text.'
  fi

  if [[ -n "${TOOL_NAMES}" ]]; then
    SYSTEM_PROMPT=$(
      cat <<'EOF'
You are a Bash-based AI agent.

Tooling:
- You may call the following tools: __TOOL_NAMES__.
- Do not request any other tools.

When answering, be concise and practical.
__BASH_ESCAPES__
EOF
    )
    SYSTEM_PROMPT="${SYSTEM_PROMPT/__TOOL_NAMES__/$TOOL_NAMES}"
    SYSTEM_PROMPT="${SYSTEM_PROMPT/__BASH_ESCAPES__/$bash_escapes_prompt}"
  else
    SYSTEM_PROMPT=$(
      cat <<'EOF'
You are a Bash-based AI assistant.

When answering, be concise and practical.
EOF
    )
  fi
}

# Initial load
reload_tools

json_escape() {
  jq -Rs .
}

render_prompt() {
  local s="$1"
  # Support typical bash prompt escape syntax:
  # - interpret \e, \n, etc via printf %b
  # - convert \[ and \] to readline non-printing markers (\001, \002)
  s="${s//\\[/\001}"
  s="${s//\\]/\002}"
  printf '%b' "$s"
}

render_output() {
  local s="$1"
  # Interpret bash-style escapes so strings like "\033[31m" render as ANSI color.
  if [[ "${BASH_ESCAPES:-0}" -eq 1 && -t 1 ]]; then
    printf '%b' "$s"
  else
    printf '%s' "$s"
  fi
}

print_repl_help() {
  cat >&2 <<EOF
Commands:
  /help
  /tools
  /exit
  /<tool> <json>
  !<shell command>
EOF
}

SPINNER_PID=""

start_spinner() {
  local label="$1"
  local frames='|/-\\'
  (
    local i=0
    while true; do
      printf "\r%s %c" "$label" "${frames:i%4:1}" >&2
      i=$((i+1))
      sleep 0.08
    done
  ) &
  SPINNER_PID=$!
}

stop_spinner() {
  if [[ -n "${SPINNER_PID:-}" ]]; then
    kill "$SPINNER_PID" 2>/dev/null || true
    wait "$SPINNER_PID" 2>/dev/null || true
    SPINNER_PID=""
    # Clear the spinner line
    printf "\r\033[K" >&2
  fi
}

tool_notice() {
  local phase="$1"
  local name="$2"
  local args_json="$3"

  local max_chars=200
  local args_short="$args_json"
  if [[ ${#args_short} -gt $max_chars ]]; then
    args_short="${args_short:0:$max_chars}..."
  fi

  if [[ "$phase" == "start" ]]; then
    echo "(tool) -> $name $args_short" >&2
  else
    echo "(tool) <- $name" >&2
  fi
}

trap 'stop_spinner' EXIT INT TERM

tool_is_enabled() {
  local name="$1"
  jq -e --arg n "$name" 'any(.[]?; .function.name == $n)' <<<"$TOOLS_JSON" >/dev/null 2>&1
}

call_tool_capture() {
  local __outvar="$1"
  local fn="$2"
  local args_json="$3"

  local tmp rc
  tmp="$(mktemp -t bashagent_tool.XXXXXX)"
  local tmp_err
  tmp_err="$(mktemp -t bashagent_tool_err.XXXXXX)"
  dispatch_tool_call "$fn" "$args_json" >"$tmp" 2>"$tmp_err"
  rc=$?
  local captured_out
  captured_out="$(cat "$tmp")"
  local captured_err
  captured_err="$(cat "$tmp_err")"
  if [[ -n "$captured_err" ]]; then
    echo "$captured_err" >&2
  fi
  rm -f "$tmp" 2>/dev/null || true
  rm -f "$tmp_err" 2>/dev/null || true

  if [[ -z "$captured_out" ]]; then
    if [[ -n "$captured_err" ]]; then
      captured_out="$(jq -n --arg error "Tool returned empty output: $fn" --arg stderr "$captured_err" '{error:$error, stderr:$stderr}')"
    else
      captured_out="$(jq -n --arg error "Tool returned empty output: $fn" '{error:$error}')"
    fi
  fi

  printf -v "$__outvar" '%s' "$captured_out"
  return $rc
}

dispatch_tool_call() {
  local fn="$1"
  local args_json="$2"

  if [[ "${#TOOL_NAMES}" -eq 0 ]]; then
    jq -n --arg error "No tools are enabled" '{error:$error}'
    return 0
  fi

  if ! tool_is_enabled "$fn"; then
    echo "no such tool: $fn" >&2
    jq -n --arg error "Tool not enabled: $fn" '{error:$error}'
    return 0
  fi

  local tool_fn="tool_${fn}"
  if declare -F "$tool_fn" >/dev/null 2>&1; then
    tool_notice start "$fn" "$args_json"
    "$tool_fn" "$args_json"
    local rc=$?
    tool_notice end "$fn" "$args_json"
    return $rc
  else
    echo "no such tool: $fn" >&2
    jq -n --arg error "Tool not implemented: $fn" '{error:$error}'
  fi
}


tool_err() {
  local msg="$1"
  jq -n --arg error "$msg" '{error:$error}'
}

tool_ok_content() {
  local content="$1"
  jq -n --arg content "$content" '{content:$content}'
}

tool_ok_path() {
  local path="$1"
  jq -n --arg path "$path" '{path:$path}'
}

tool_arg_str() {
  local args_json="$1"
  local key="$2"
  jq -r --arg key "$key" '.[$key] // empty' <<<"$args_json"
}

tool_arg_int() {
  local args_json="$1"
  local key="$2"
  local default="$3"
  local v
  v="$(jq -r --arg key "$key" --argjson d "$default" '.[$key] // $d' <<<"$args_json")"
  [[ "$v" =~ ^[0-9]+$ ]] || v="$default"
  echo "$v"
}

tool_arg_json() {
  local args_json="$1"
  local key="$2"
  local default_json="$3"
  jq -c --arg key "$key" --argjson d "$default_json" '.[$key] // $d' <<<"$args_json"
}

tool_reload_tools() {
  local _args_json="$1"
  if declare -F reload_tools >/dev/null 2>&1; then
    reload_tools
    tool_ok_content "reloaded"
  else
    tool_err "reload_tools is not available"
  fi
}
 

call_deepseek() {
  local messages_json="$1"

  local payload
  payload="$(build_payload "$messages_json")"

  curl -sS "$DEEPSEEK_URL/chat/completions" \
    --connect-timeout "$CURL_CONNECT_TIMEOUT_SECS" \
    --max-time "$CURL_MAX_TIME_SECS" \
    --retry "$CURL_RETRY_COUNT" \
    --retry-delay "$CURL_RETRY_DELAY_SECS" \
    --retry-connrefused \
    -H "Authorization: Bearer $DEEPSEEK_API" \
    -H "Content-Type: application/json" \
    -d "$payload"
}

build_payload() {
  local messages_json="$1"

  local payload
  payload=$(
    jq -n \
      --arg model "$MODEL" \
      --argjson messages "$messages_json" \
      --argjson tools "$TOOLS_JSON" \
      '{model: $model, messages: $messages} +
      (if ($tools | length) > 0 then {tools: $tools, tool_choice: "auto"} else {} end)'
  )

  echo "$payload"
}

run_turn() {
  local messages_json="$1"

  local resp
  resp="$(call_deepseek "$messages_json")"

  local api_error
  api_error="$(echo "$resp" | jq -c '.error // empty')"
  if [[ -n "$api_error" ]]; then
    die "api error: $api_error"
  fi

  # Extract primary assistant message
  local assistant_msg
  assistant_msg="$(echo "$resp" | jq -c '.choices[0].message')"
  [[ "$assistant_msg" != "null" ]] || die "unexpected API response: $(echo "$resp" | jq -c '.')"

  local tool_calls
  tool_calls="$(echo "$assistant_msg" | jq -c '.tool_calls // []')"

  # Append assistant message first
  messages_json="$(jq -n -c --argjson msgs "$messages_json" --argjson m "$assistant_msg" '$msgs + [$m]')"

  if [[ "$(echo "$tool_calls" | jq 'length')" -eq 0 ]]; then
    echo "$messages_json"
    return 0
  fi

  # Execute tool calls
  local i
  local n
  n="$(echo "$tool_calls" | jq 'length')"
  i=0
  while [[ "$i" -lt "$n" ]]; do
    local tc
    tc="$(echo "$tool_calls" | jq -c ".[$i]")"

    local tc_id
    local fn
    local args
    tc_id="$(echo "$tc" | jq -r '.id')"
    fn="$(echo "$tc" | jq -r '.function.name')"
    args="$(echo "$tc" | jq -r '.function.arguments')"

    local tool_out=""
    if ! call_tool_capture tool_out "$fn" "$args"; then
      tool_out="$(jq -n --arg error "Tool execution failed: $fn" '{error:$error}')"
    fi

    messages_json="$(jq -n -c \
      --argjson msgs "$messages_json" \
      --arg id "$tc_id" \
      --arg t "$fn" \
      --arg content "$tool_out" \
      '$msgs + [{role:"tool", tool_call_id:$id, content:$content}]')"

    i=$((i+1))
  done

  # Continue until model stops requesting tools
  run_turn "$messages_json"
}

init_messages() {
  jq -c -n --arg sys "$SYSTEM_PROMPT" '[{role:"system", content:$sys}]'
}

one_shot() {
  local prompt="$1"
  local messages
  messages="$(init_messages)"
  messages="$(jq -n -c --argjson msgs "$messages" --arg p "$prompt" '$msgs + [{role:"user", content:$p}]')"

  local final_messages
  final_messages="$(run_turn "$messages")"

  echo "$final_messages" | jq -r '.[-1].content // empty'
}

repl() {
  local messages
  messages="$(init_messages)"

  local history_file
  history_file="${BASHAGENT_HISTORY_FILE:-$HOME/.bashagent_history}"
  if [[ -f "$history_file" ]]; then
    history -r "$history_file" || true
  fi

  echo "DeepSeek Bash Agent (type /exit to quit)" >&2
  while true; do
    local line
    # -e enables readline (arrow keys, line editing). History is managed manually.
    IFS= read -e -r -p "$(render_prompt "$USER_PROMPT")" line || break
    [[ -n "$line" ]] || continue
    if [[ "$line" == "/exit" ]]; then
      break
    fi

    history -s "$line" || true
    history -w "$history_file" || true

    if [[ "$line" == /* ]]; then
      # Slash commands.
      local cmd rest
      cmd="${line%% *}"
      rest=""
      if [[ "$line" == *" "* ]]; then
        rest="${line#* }"
      fi

      case "$cmd" in
        /exit)
          break
          ;;
        /help)
          print_repl_help
          continue
          ;;
        /tools)
          if [[ -n "${TOOL_NAMES}" ]]; then
            echo "$TOOL_NAMES" >&2
          else
            echo "(no tools enabled)" >&2
          fi
          continue
          ;;
      esac

      # Tool call: /tool_name {json}
      local tool_name
      tool_name="${cmd:1}"
      if [[ -z "$tool_name" ]]; then
        continue
      fi
      if [[ -z "$rest" ]]; then
        echo "usage: /$tool_name {json}" >&2
        continue
      fi

      local args_json
      if ! args_json="$(echo "$rest" | jq -c . 2>/dev/null)"; then
        echo "invalid JSON args" >&2
        continue
      fi

      local tool_out=""
      if ! call_tool_capture tool_out "$tool_name" "$args_json"; then
        tool_out="$(jq -n --arg error "Tool execution failed: $tool_name" '{error:$error}')"
      fi
      if [[ -z "$tool_out" ]]; then
        tool_out="$(jq -n --arg error "Tool returned empty output: $tool_name" '{error:$error}')"
      fi
      echo "$tool_out" | jq '.' >&2 || echo "$tool_out" >&2

      # Add to conversation history so the model can reference the tool result later.
      messages="$(jq -n -c --argjson msgs "$messages" --arg t "$tool_name" --arg a "$args_json" --arg o "$tool_out" '$msgs + [{role:"user", content:("Tool call (manual): " + $t + "\nArgs: " + $a + "\nResult: " + $o)}]')"
      continue
    fi

    if [[ "$line" == \!* ]]; then
      local cmd
      cmd="${line:1}"
      if [[ -z "$cmd" ]]; then
        continue
      fi

      local out rc
      set +e
      out="$(bash -lc "$cmd" 2>&1)"
      rc=$?
      set -e

      # Avoid flooding the chat history.
      local max_chars
      max_chars=8000
      if [[ ${#out} -gt $max_chars ]]; then
        out="${out:0:$max_chars}\n... (truncated)"
      fi

      echo "$out" >&2
      echo "(exit=$rc)" >&2

      messages="$(jq -n -c --argjson msgs "$messages" --arg c "$cmd" --arg o "$out" --argjson r "$rc" '$msgs + [{role:"user", content:("Shell command:\n" + $c + "\n\nExit code: " + ($r|tostring) + "\n\nOutput:\n" + $o)}]')"
      continue
    fi

    messages="$(jq -n -c --argjson msgs "$messages" --arg p "$line" '$msgs + [{role:"user", content:$p}]')"

    start_spinner "(thinking...)"
    messages="$(run_turn "$messages")"
    stop_spinner
    local agent_response
    agent_response="$(echo "$messages" | jq -r '.[-1].content // empty')"
    printf '%b' "$(render_prompt "$AGENT_PROMPT")"
    render_output "$agent_response"
    printf '\n'
  done
}

if [[ ${#PROMPT_ARGS[@]} -gt 0 ]]; then
  one_shot "${PROMPT_ARGS[*]}"
else
  repl
fi