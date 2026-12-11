#!/usr/bin/env bash
# Execute the real episode driver with controlled admission/status responses.
set -euo pipefail
repo="$1"
proof_dir="$2"
response="$3"
wire_mode="${4:-text}"
curl() {
  if [[ -f "${proof_dir}/config-response.json" ]]; then
    cat "${proof_dir}/config-response.json"
  fi
}
# shellcheck source=scripts/harness_coding_eval.sh
source "${repo}/scripts/harness_coding_eval.sh" --models fixture:model --out "${proof_dir}/out" --memory-mode off
TARGET_DIR="${proof_dir}/target"
CONFIG_DIR="${proof_dir}/config"
export PORT=0 MCP_SESSION_HEADER_FILE="${proof_dir}/operator.headers"
EXPERIMENT_DIGEST="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
assert_experiment_inputs() { :; }
if [[ -f "${proof_dir}/clock-readings" ]]; then
  exec 3<"${proof_dir}/clock-readings"
  coding_eval_clock() {
    local reading
    IFS= read -r reading <&3 || return 1
    printf '%s\n' "${reading}"
  }
fi
# Controlled transport fixtures do not exercise the Docker grader.
grade_case_stages() {
  printf '%s\n' '{"verify":0,"regression":null,"build":null}' > "$3/grading.json"
}
mkdir -p "${CONFIG_DIR}"
: > "${CONFIG_DIR}/runtime.toml"
if [[ -n "${5:-}" ]]; then
  case_request="$(cat "$5")"
  case_dir="${repo}/benchmarks/coding/cases/$(jq -r '.id' <<< "${case_request}")"
else
  case_dir="${proof_dir}/case"
  mkdir -p "${case_dir}/workspace" "${case_dir}/solution"
  printf '%s' '{"id":"l1-calc-add","timeout_sec":60,"verify":"verify.sh","prompt":"controlled operation response"}' > "${case_dir}/case.json"
  case_request="$(jq -c '. + {test_files:[],worker_check:null}' "${case_dir}/case.json")"
  printf '%s' 'controlled artifact' > "${case_dir}/workspace/value.txt"
  cat > "${case_dir}/verify.sh" <<'VERIFY'
#!/usr/bin/env bash
test -f "$1/value.txt"
VERIFY
fi
coding_keeper_up() { jq -cn --arg name "$1" '{ok:true,action:"up",name:$name}' > "$3"; }
call_tool() {
  local payload
  case "$2" in
    masc_keeper_up) payload='{}' ;;
    masc_keeper_msg)
      printf '%s' "$3" > "${proof_dir}/submitted-message.json"
      payload='{"operation_id":"kmsg-accepted","state":"Queued"}' ;;
    masc_keeper_delegate_status)
      printf '%s' "$3" > "${proof_dir}/status-request.json"
      payload="${response}"
      ;;
    *) return 1 ;;
  esac
  local envelope
  envelope="$(jq -cn --argjson id "$1" --arg payload "${payload}" \
    '{jsonrpc:"2.0",id:$id,result:{content:[{type:"text",text:$payload}]}}')"
  if [[ "$2" == masc_keeper_delegate_status && "${wire_mode}" == raw ]]; then
    envelope="${response}"
  fi
  if [[ "$2" == masc_keeper_delegate_status ]]; then
    printf '%s' "${envelope}" > "${proof_dir}/status-response.json"
  fi
  printf '%s' "${envelope}"
}
keeper_tool_call_names() { printf '[]'; }
request_keeper_shutdown() { :; }
run_one fixture model "${case_dir}" 1 "${case_request}"
