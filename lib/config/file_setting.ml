open Env_config_core

type 'a t =
  { store_name : string
  ; toml_key : string
  ; read : unit -> 'a
  }

let make get shipped store_name table key =
  let toml_key = Runtime_toml_namespace.path table key in
  { store_name; toml_key; read = (fun () -> get ~default:(shipped toml_key) store_name) }
;;

let int = make get_int Shipped_runtime_toml.int
let float = make get_float Shipped_runtime_toml.float
let bool = make get_bool Shipped_runtime_toml.bool
let read setting = setting.read ()

let own_board_posts_max = int "MASC_KEEPER_OWN_BOARD_POSTS_MAX" Turn "own_board_posts_max"
let fleet_messages_max = int "MASC_KEEPER_FLEET_MESSAGES_MAX" Turn "fleet_messages_max"
let minimum_own_calls_per_turn = 3
let own_calls_per_turn = int "MASC_KEEPER_OWN_CALLS_PER_TURN" Turn "own_calls_per_turn"
let own_turns_max = int "MASC_KEEPER_OWN_TURNS_MAX" Turn "own_turns_max"

let checkpoint_save_min_interval_sec =
  float "MASC_KEEPER_CHECKPOINT_SAVE_MIN_INTERVAL_SEC" Turn "checkpoint_save_min_interval_sec"
;;

let redact_account_names =
  bool "MASC_KEEPER_REDACT_ACCOUNT_NAMES" Turn "redact_account_names"
;;

let approval_wait_sec = float "MASC_APPROVAL_WAIT_SEC" Approval "wait_sec"

let approval_late_window_sec =
  float "MASC_APPROVAL_LATE_WINDOW_SEC" Approval "late_window_sec"
;;

let judge_max_concurrent =
  int "MASC_APPROVAL_JUDGE_MAX_CONCURRENT" Approval "judge_max_concurrent"
;;

let judge_thinking_blocks =
  int "MASC_APPROVAL_JUDGE_THINKING_BLOCKS" Approval "judge_thinking_blocks"
;;

let judge_stderr_bytes = int "MASC_APPROVAL_JUDGE_STDERR_BYTES" Approval "judge_stderr_bytes"

let judge_reads_instructions_and_results =
  bool
    "MASC_APPROVAL_JUDGE_READS_INSTRUCTIONS_AND_RESULTS"
    Approval
    "judge_reads_instructions_and_results"
;;

let keeper_retry_sec = int "MASC_KEEPER_RETRY_SEC" Bootstrap "keeper_retry_sec"

let task_archive_retention_days =
  int "MASC_TASK_ARCHIVE_RETENTION_DAYS" Maintenance "task_archive_retention_days"
;;

let checkpoint_history_retained =
  int "MASC_CHECKPOINT_HISTORY_RETAINED" Maintenance "checkpoint_history_retained"
;;

let completion_review_retention_days =
  int "MASC_COMPLETION_REVIEW_RETENTION_DAYS" Maintenance "completion_review_retention_days"
;;

let webhook_retention_days =
  int "MASC_WEBHOOK_RETENTION_DAYS" Maintenance "webhook_retention_days"
;;

let cleanup_interval_sec =
  float "MASC_WORKSPACE_CLEANUP_INTERVAL_SEC" Workspace_cleanup "interval_sec"
;;

let cleanup_builds = bool "MASC_WORKSPACE_CLEANUP_BUILDS" Workspace_cleanup "builds"

let cleanup_builds_retention_sec =
  float "MASC_WORKSPACE_CLEANUP_BUILDS_RETENTION_SEC" Workspace_cleanup "builds_retention_sec"
;;

let cleanup_remote = bool "MASC_WORKSPACE_CLEANUP_REMOTE" Workspace_cleanup "remote"

let cleanup_remote_retention_sec =
  float "MASC_WORKSPACE_CLEANUP_REMOTE_RETENTION_SEC" Workspace_cleanup "remote_retention_sec"
;;

let cleanup_remote_timeout_sec =
  float "MASC_WORKSPACE_CLEANUP_REMOTE_TIMEOUT_SEC" Workspace_cleanup "remote_timeout_sec"
;;
