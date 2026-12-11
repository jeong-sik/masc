#!/usr/bin/env bash
# Exercise the real episode driver, replacing only external transport calls.
set -euo pipefail
repo="$1"
proof_dir="$2"
curl() { return 1; }
# shellcheck source=scripts/harness_coding_eval.sh
source "${repo}/scripts/harness_coding_eval.sh" --models fixture:model --out "${proof_dir}/out"
TARGET_DIR="${proof_dir}/target"
CONFIG_DIR="${proof_dir}/config"
export PORT=0 MCP_SESSION_HEADER_FILE="${proof_dir}/operator.headers"
EXPERIMENT_DIGEST="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
assert_experiment_inputs() { :; }
# Controlled transport fixtures do not exercise the Docker grader.
grade_case_stages() {
  printf '%s\n' '{"verify":0,"regression":null,"build":null}' > "$3/grading.json"
}
case_dir="${proof_dir}/case"
mkdir -p "${case_dir}" "${CONFIG_DIR}"
: > "${CONFIG_DIR}/runtime.toml"
printf '%s' '{"id":"l1-calc-add","timeout_sec":60,"verify":"verify.sh","prompt":"controlled failed admission"}' > "${case_dir}/case.json"
cat > "${case_dir}/verify.sh" <<'VERIFY'
#!/usr/bin/env bash
touch "$1/unexpected-grading"
VERIFY
if [[ "$3" == stale ]]; then
  fixture_run_id="$(run_id_of fixture model l1-calc-add 1)"
  mkdir -p "${TARGET_DIR}/.masc/playground/docker/coding-eval-${fixture_run_id}/workspace"
fi
coding_keeper_up() { printf '%s' '{"ok":false,"error":"controlled admission failure"}' > "$3"; return 1; }
keeper_tool_call_names() { printf '[]'; }
request_keeper_shutdown() { :; }
run_one fixture model "${case_dir}" 1 "$(jq -c '. + {test_files:[],worker_check:null}' "${case_dir}/case.json")"
