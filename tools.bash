#!/usr/bin/env bash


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


tool_read_file() {
  local args_json="$1"
  local path offset limit
  path="$(tool_arg_str "$args_json" path)"
  offset="$(tool_arg_int "$args_json" offset 0)"
  limit="$(tool_arg_int "$args_json" limit 0)"

  [[ -n "$path" ]] || die "read_file: missing path"
  if [[ ! -f "$path" ]]; then
    tool_err "File not found: $path"
    return 0
  fi

  if [[ "$offset" -gt 0 && "$limit" -gt 0 ]]; then
    sed -n "${offset},$((offset+limit-1))p" "$path" | jq -Rs '{content:.}'
  else
    cat "$path" | jq -Rs '{content:.}'
  fi
}

tool_write_file() {
  local args_json="$1"
  local path content
  path="$(tool_arg_str "$args_json" path)"
  content="$(tool_arg_str "$args_json" content)"

  [[ -n "$path" ]] || die "write_file: missing path"
  [[ -n "$content" ]] || die "write_file: missing content"

  mkdir -p "$(dirname "$path")"
  printf "%s" "$content" > "$path"
  tool_ok_path "$path"
}

tool_curl() {
  local args_json="$1"
  local url method headers_json body
  url="$(tool_arg_str "$args_json" url)"
  method="$(tool_arg_str "$args_json" method)"
  headers_json="$(tool_arg_json "$args_json" headers 'null')"
  body="$(tool_arg_str "$args_json" body)"

  [[ -n "$url" ]] || die "curl: missing url"
  if [[ ! "$url" =~ ^https?:// ]]; then
    tool_err "Only http/https URLs are allowed"
    return 0
  fi

  [[ -n "$method" ]] || method="GET"

  local -a header_args=()
  if [[ -n "$headers_json" && "$headers_json" != "null" ]]; then
    local hdr_count
    hdr_count="$(echo "$headers_json" | jq -r 'length' 2>/dev/null || echo 0)"
    local i=0
    while [[ "$i" -lt "$hdr_count" ]]; do
      local k v
      k="$(echo "$headers_json" | jq -r ".[$i].key // empty")"
      v="$(echo "$headers_json" | jq -r ".[$i].value // empty")"
      if [[ -n "$k" ]]; then
        header_args+=("-H" "${k}: ${v}")
      fi
      i=$((i+1))
    done
  fi

  local resp
  local -a cmd
  if [[ "$method" == "GET" ]]; then
    cmd=(curl -sS -L --max-time "$CURL_MAX_TIME_SECS" --connect-timeout "$CURL_CONNECT_TIMEOUT_SECS")
  else
    cmd=(curl -sS -L --max-time "$CURL_MAX_TIME_SECS" --connect-timeout "$CURL_CONNECT_TIMEOUT_SECS" -X "$method" --data "$body")
  fi

  if [[ ${#header_args[@]} -gt 0 ]]; then
    cmd+=("${header_args[@]}")
  fi
  cmd+=("$url")

  resp="$("${cmd[@]}")"
  tool_ok_content "$resp"
}

tool_sed() {
  local args_json="$1"
  local path script
  path="$(tool_arg_str "$args_json" path)"
  script="$(tool_arg_str "$args_json" script)"

  [[ -n "$path" ]] || die "sed: missing path"
  [[ -n "$script" ]] || die "sed: missing script"
  if [[ ! -f "$path" ]]; then
    tool_err "File not found: $path"
    return 0
  fi

  sed -i '' -e "$script" "$path"
  tool_ok_path "$path"
}

tool_jq() {
  local args_json="$1"
  local filter input_json
  filter="$(tool_arg_str "$args_json" filter)"
  input_json="$(tool_arg_str "$args_json" input)"

  [[ -n "$filter" ]] || die "jq: missing filter"
  [[ -n "$input_json" ]] || die "jq: missing input"

  local out
  if ! out="$(jq -c "$filter" <<<"$input_json" 2>&1)"; then
    tool_err "$out"
    return 0
  fi

  tool_ok_content "$out"
}

tool_bash() {
  local args_json="$1"
  local command
  command="$(tool_arg_str "$args_json" command)"

  [[ -n "$command" ]] || die "bash: missing command"

  local out rc
  set +e
  out="$(bash -lc "$command" 2>&1)"
  rc=$?
  set -e

  local max_chars=12000
  if [[ ${#out} -gt $max_chars ]]; then
    out="${out:0:$max_chars}\n... (truncated)"
  fi

  tool_ok_content "Exit code: ${rc}\n\n${out}"
}

tool_python() {
  local args_json="$1"
  local code
  code="$(tool_arg_str "$args_json" code)"

  [[ -n "$code" ]] || die "python: missing code"

  if ! command -v python3 >/dev/null 2>&1; then
    tool_err "python3 not found"
    return 0
  fi

  local out rc
  set +e
  out="$(python3 -c "$code" 2>&1)"
  rc=$?
  set -e

  local max_chars=12000
  if [[ ${#out} -gt $max_chars ]]; then
    out="${out:0:$max_chars}\n... (truncated)"
  fi

  tool_ok_content "Exit code: ${rc}\n\n${out}"
}

tool_grep() {
  local args_json="$1"
  local pattern path recursive ignore_case line_numbers max_count

  pattern="$(tool_arg_str "$args_json" pattern)"
  path="$(tool_arg_str "$args_json" path)"
  recursive="$(jq -r '.recursive // true' <<<"$args_json")"
  ignore_case="$(jq -r '.ignore_case // false' <<<"$args_json")"
  line_numbers="$(jq -r '.line_numbers // true' <<<"$args_json")"
  max_count="$(tool_arg_int "$args_json" max_count 200)"

  [[ -n "$pattern" ]] || die "grep: missing pattern"
  [[ -n "$path" ]] || path="."

  local -a cmd
  cmd=(grep)
  if [[ "$recursive" == "true" ]]; then
    cmd+=(-R)
  fi
  if [[ "$ignore_case" == "true" ]]; then
    cmd+=(-i)
  fi
  if [[ "$line_numbers" == "true" ]]; then
    cmd+=(-n)
  fi
  cmd+=(-m "$max_count" -- "$pattern" "$path")

  local out rc
  set +e
  out="$("${cmd[@]}" 2>&1)"
  rc=$?
  set -e

  # grep returns 0 (match), 1 (no match), 2 (error). Treat 1 as non-error.
  if [[ "$rc" -eq 2 ]]; then
    tool_err "$out"
    return 0
  fi

  local max_chars=12000
  if [[ ${#out} -gt $max_chars ]]; then
    out="${out:0:$max_chars}\n... (truncated)"
  fi

  if [[ "$rc" -eq 1 ]]; then
    tool_ok_content "No matches"
  else
    tool_ok_content "$out"
  fi
}

tool_ping() {
  local args_json="$1"
  local host count timeout
  host="$(tool_arg_str "$args_json" host)"
  count="$(tool_arg_int "$args_json" count 4)"
  timeout="$(tool_arg_int "$args_json" timeout 5)"

  [[ -n "$host" ]] || die "ping: missing host"

  local out rc
  set +e
  out="$(ping -c "$count" -W "$timeout" "$host" 2>&1)"
  rc=$?
  set -e

  local max_chars=12000
  if [[ ${#out} -gt $max_chars ]]; then
    out="${out:0:$max_chars}\n... (truncated)"
  fi

  tool_ok_content "Exit code: ${rc}\n\n${out}"
}

tool_echo() {
  local args_json="$1"
  local message
  message="$(tool_arg_str "$args_json" message)"

  [[ -n "$message" ]] || die "echo: missing message"

  echo "$message" >&2

  tool_ok_content "$message"
}
