(** Runtime & Telemetry wire codecs: Provider/Model-Free Quotas & Subscription
    Windows vs API Credit Balances (strict [$0 Sub] / [$0 Exhausted] /
    [? Unreported] classification), Efficiency & Prompt Cache % + Dual Token
    Velocity, Failover Lanes decoupled from Runtime Probe, Exact Lanes, Fusion
    fan-out, Tool Metrics, Connectors, Browser Lane, and MCP Clients. *)

open Masc_tui_core

val runtime_resolved_path : string

val runtime_accounts_path : string
(** [GET /graphql] of [Query.runtimeAccounts]: the operator's accounts and
    their usage windows. Admin only (RFC operator-quota-under-accounts §4.2). *)

val runtime_config_raw_path : string
val runtime_config_raw_read_path : string
val runtime_config_raw_preview_path : string
val runtime_assignment_path : string
val runtime_routing_path : string
val exact_lane_run_detail_path : run_id:string -> string
(** [GET /graphql] path of [Query.laneRun(runId: $run_id)]. *)
val verification_runs_path : string
val goal_verification_runs_path : string
val setup_inventory_read_path : string
val setup_credential_path : string

(** Whose account a setup login makes. A person's login makes their own
    provider account ([/api/v1/setup/accounts/login]); an operator's makes an
    account Keepers run on ([/api/v1/setup/host-accounts/login], admin). A
    login's status, input and cancel go under the path that started it. *)
type setup_login_owner = Setup_login_person | Setup_login_operator

val equal_setup_login_owner : setup_login_owner -> setup_login_owner -> bool

val setup_login_start_path : setup_login_owner -> string
val setup_login_status_path : setup_login_owner -> login_id:string -> string
val setup_login_input_path : setup_login_owner -> login_id:string -> string
val setup_login_cancel_path : setup_login_owner -> login_id:string -> string

val runtime_probe_path : ?force:bool -> unit -> string
val keeper_costs_path : window_minutes:int -> string
val keeper_efficiency_path : string
val models_chart_window_minutes : int
val models_chart_bucket_minutes : int
(** The model spend chart reads 24 hours in 60-minute buckets. *)

val models_metrics_path : window_minutes:int -> bucket_minutes:int -> string
(** [GET /graphql] path of [Query.modelsMetrics]. The window reads as at least 1
    minute and the bucket width as at least 0 (no buckets). The stream path
    below keeps the REST route. *)

val models_metrics_stream_path : string
(** The live stream asks for the chart's window and bucket. Without them the
    server streams its 30-minute unbucketed aggregate, which cannot replace
    the chart's snapshot. *)
val runtime_metrics_path : string
val tool_series_path : bucket:[ `Hour | `Day ] -> since_hours:int -> string
(** [GET /graphql] path of [Query.toolSeries] for the bucket chart: every tool,
    the clock at offset 0, a span under one hour read as one. *)
val tool_series_filtered_path :
  bucket:[ `Hour | `Day ] -> since_hours:int -> ?tool:string -> unit -> string
(** [GET /graphql] path of [Query.toolSeries] with window totals, failure
    classes, and an optional trimmed [toolName] filter; the clock stays at
    offset 0 and a span under one hour reads as one. *)
val dashboard_tools_path : ?keeper:string -> unit -> string
val tool_quality_path : window_hours:int -> string
val keeper_waiting_inventory_path : keeper:string -> string
val keeper_board_attention_status_path : keeper:string -> string
val mcp_rpc_path : string
val skills_path : string
val skill_editor_sources_path : string
val skill_editor_tools_path : string
val skill_editor_read_path : string
val skill_editor_preview_new_path : string
val skill_editor_create_path : string
val skill_editor_preview_path : string
val skill_editor_save_path : string
val skill_editor_delete_path : string
val skills_refresh_path : string
val async_requests_path : string
val prompts_path : string
val prompts_catalog_path : string
val presets_path : string
val presets_listing_path : string
val preset_show_path : name:string -> string
(** [GET /graphql] path of [Query.preset(name: $name)]. *)
val preset_create_path : string
val preset_restore_path : string
val preset_delete_path : string
val runtime_params_path : string
val runtime_param_set_path : string
val runtime_param_clear_path : string
val connector_unbind_path : connector:string -> string
type connector_name_scope = Channel_names | Server_names | Person_names

val connector_names_path : connector:string -> scope:connector_name_scope -> string
val fusion_runs_path : string
val fusion_run_detail_path : run_id:string -> string
val fusion_config_path : string
val fusion_board_post_path : post_id:string -> string
(** [GET /graphql] path of [Query.boardPost] for Fusion board evidence. *)
val fusion_launch_path : keeper:string -> string
val exact_lane_runs_path : limit:int -> string
val connectors_path : string

val connector_bind_path : connector:string -> string
(** [POST /api/v1/gate/connector/bind?name=<connector>]. *)
val browser_lane_path : string
val browser_lane_read_path : string
val browser_lane_scene_path : string
val browser_lane_screenshot_path : string
val browser_lane_command_path : string
val browser_lane_interact_path : string
val lane_addons_path : string
val lane_addon_declaration_read_path : source_path:string -> string
val lane_addon_declaration_save_path : string
val lane_addon_attach_path : string
val lane_addon_detach_path : string
val lane_addon_observe_path : string
val lane_addon_retain_path : string
val lane_addon_evidence_path : string
val lane_addon_actions_path : string
val lane_addon_action_status_path :
  instance_id:string -> request_id:string -> string
val lane_addon_slice_path : ?run_id:string -> ?lane_id:string -> unit -> string
val lane_addon_asks_path : ?include_resolved:bool -> unit -> string
val lane_addon_ask_answer_path : string
val lane_addon_operator_path : string
val lane_addon_package_catalog_path : unit -> string
val lane_addon_package_preview_path : manifest_path:string -> string
val mcp_clients_path : string

(** {1 Provider-Free Quotas, Subscription Windows & Credit Balances} *)

type usage_window_kind =
  | Window_five_hour
  | Window_seven_day
  | Window_duration_minutes of int
  | Window_provider_label of string

type usage_window_role =
  | Role_gates_model_calls
  | Role_counts_other_use
  | Role_unclassified_limit

type usage_window_source =
  | Antigravity_usage
  | Antigravity_model_group of { index : int; count : int }
  | Other_usage

type usage_utilization =
  | Util_fraction of float
  | Util_percent of int
  | Util_usd of { used : float; limit : float option }
  | Util_credit_balance of {
      currency : string;
      total : float option;
      remaining : float;
    }
  | Util_credit_unlimited
  | Util_credit_overage of { in_use : bool }
  | Util_credit_retracted

type usage_window = {
  limit_id : string option;
  kind : usage_window_kind;
  role : usage_window_role;
  source : usage_window_source option;
  utilization : usage_utilization;
  resets_at_unix : float option;
  observed_at_unix : float;
}

type account_usage_state =
  | Account_not_reported_since_start
  | Account_reported_no_windows of {
      observed_at_unix : float;
      source : usage_window_source;
    }
  | Account_reported of usage_window list

type credential_state =
  | Credential_configured
  | Credential_not_required
  | Credential_client_managed
  | Credential_person_scoped
  | Credential_missing
  | Credential_unconfigured

type usage_provider_ref = {
  id : string;
  display_name : string;
}

(** Where an account's credential lives, as [Query.runtimeAccounts] names
    it: a reference, never the secret. *)
type credential_source =
  | Source_env of string  (** the environment variable name *)
  | Source_file of string  (** the key file path *)
  | Source_official_client_home of { client : string; home : string }
  | Source_provider_row of string  (** inline or no credential: the provider row id *)

val credential_source_line : credential_source -> string
(** One display line naming where the credential lives. *)

type account_usage = {
  scope : string;
  scope_id : string;
  credential_source : credential_source;
  runtime_ids : string list;
      (** The runtimes that use this account, by [runtime_option.id]. The
          runtime document names no account; this is the only join. *)
  credential_state : credential_state option;
  providers : usage_provider_ref list;
  state : account_usage_state;
  cost_state : Format_val.cost_state;
  standing : Wire_runtime_standing.t option;
      (** The account's standing from its runtimes' standings, as the server
          decides it (D4). [None] when no runtime uses the account: the
          server sends [null] for it. *)
}

type provider_usage_windows = { accounts : account_usage list }

val is_display_only_booster_credit : usage_window -> bool
(** [true] for Kimi Coding's auxiliary [booster credit balance] wallet row
    ([Role_counts_other_use]), which is displayed beside gating plan limits
    and does not bypass a spent gating plan window. *)

val spent_gating_windows :
  is_spent:(usage_window -> bool) -> usage_window list -> usage_window list
(** Spent limits affecting the entire account. Each Antigravity group must
    have a spent limit. Reports without groups retain the all-windows rule. *)

val classify_account_cost_state : account_usage_state -> Format_val.cost_state
(** Classify account billing/quota state strictly into {!Format_val.cost_state}:
    - An explicit gating [Util_usd] cap reached ([used >= limit]) maps to
      [Exhausted_zero] (["$0 Exhausted"]).
    - Positive API credit balance wins over zero-balance rows in other
      currencies (e.g. DeepSeek multi-currency) and over spent plan windows,
      mapping to [Credit_amount { remaining; total; currency }].
    - [Util_credit_unlimited] maps to [Subscription_zero] (["$0 Sub"]);
      [Util_credit_overage { in_use }] maps to [Overage { in_use }] when in use
      or when no active plan window remains, otherwise [Subscription_zero].
    - All-zero credit balances with no active subscription map to
      [Exhausted_zero] (["$0 Exhausted"]).
    - Unspent [Util_usd] maps to [Amount used]; subscription windows map to
      [Subscription_zero] (["$0 Sub"]).
    - [Account_not_reported_since_start] / [Account_reported_no_windows] /
      [Util_credit_retracted] map to [Unreported] (["? Unreported"]). *)

val decode_provider_usage_windows :
  Yojson.Safe.t -> (provider_usage_windows, string) result
(** Decode the answer of {!runtime_accounts_path}. An enum value or a union
    member this client does not know is an error, and so is an answer with no
    [runtimeAccounts]. *)

type keeper_cost_row = {
  keeper_name : string;
  sample_count : int;
  total_tokens : int Observed.t;
  total_cost_usd : float Observed.t;
  tokens_reported_samples : int;
  tokens_missing_samples : int;
  cost_reported_samples : int;
  cost_missing_samples : int;
}

type keeper_costs_window = {
  generated_at_unix : float;
  window_minutes : int;
  rows : keeper_cost_row list;
}

val decode_keeper_costs_window :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (keeper_costs_window, string) result
(** Decode the answer of {!keeper_costs_path}. A sum the server left null is
    [Observed.absent], never 0. An answer with GraphQL errors, with no
    [keeperCosts], or with a field of another shape is an error. *)

(** {1 Efficiency, Prompt Cache % & Dual Token Velocity} *)

type keeper_efficiency_row = {
  keeper : string;
  turns : int;
  input_tokens : int;
  cache_read_tokens : int Observed.t;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_creation_tokens : int Observed.t;
  output_tokens : int;
  cache_hit_pct : float Observed.t;
  cost_usd : float;
  cost_complete : bool;
  calls : int;
  failed : int;
  deferred : int;
  tool_ms : float;
}

type fleet_efficiency = {
  turns_total : int;
  calls_per_turn : float;
  tool_s_per_turn : float;
  output_tokens_per_turn : float;
  input_tokens_per_turn : float;
  cost_usd_per_turn : float;
  cost_complete : bool;
  fleet_cache_hit_pct : float Observed.t;
}

type token_velocity_sample = {
  at_unix : float;
  input_tok_per_min : float Observed.t;
  cache_read_tok_per_min : float Observed.t;
  output_tok_per_min : float Observed.t;
}

type efficiency_window_kind =
  | Efficiency_month_mtd
  | Efficiency_month_complete

type efficiency_month = {
  month : string;
  window_kind : efficiency_window_kind option;
  generated_at_unix : float;
  days_covered : int;
  keepers : keeper_efficiency_row list;
  fleet : fleet_efficiency;
  velocity : token_velocity_sample list;
}

val compute_cache_hit_pct :
  input_tokens:int -> cache_read_tokens:int -> float option
(** Compute prompt cache hit percentage as [cache_read_tokens / input_tokens * 100],
    clamped to [[0.0, 100.0]]. Cache reads are a subset of inclusive
    [input_tokens] per [Model_inference_metrics_entry]. *)

val decode_efficiency_month :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (efficiency_month, string) result
(** Decodes the answer to [keeper_efficiency_path]. The server answers no
    [velocity] samples, so that list is empty. *)

(** {1 24h Model & Runtime Inference Metrics (GraphQL [Query.modelsMetrics] and [Query.runtimeMetrics]; the model stream keeps [/api/v1/models/metrics/stream])} *)

type paired_cached_input = {
  input_tokens : int;
  cache_read_tokens : int;
  sample_count : int;
}

type model_metrics_bucket = {
  ts_start : float;
  entry_count : int;
  success_count : int;
  error_count : int;
  p50_latency_ms : float option;
  p95_latency_ms : float option;
  error_rate : float;
  total_cost_usd : float option;
  cache_hit_ratio : float option;
  cached_input : paired_cached_input option;
  input_tokens : int option;
  output_tokens : int option;
  cache_read_tokens : int option;
}

type model_metrics_row = {
  model_id : string;
  entry_count : int;
  success_count : int;
  error_count : int;
  avg_tok_per_sec : float option;
  p50_latency_ms : float option;
  p95_latency_ms : float option;
  total_input_tokens : int option;
  total_output_tokens : int option;
  total_cache_read_tokens : int option;
  total_cache_creation_tokens : int option;
  cached_input : paired_cached_input option;
  total_cost_usd : float option;
  total_tool_calls : int;
  buckets : model_metrics_bucket list;
}

type aggregated_metrics_bucket = {
  ts_start : float;
  entry_count : int;
  success_count : int;
  error_count : int;
  total_cost_usd : float option;
  p95_latency_ms : float option;
  cache_hit_pct : float option;
  input_tokens : int option;
  output_tokens : int option;
  cache_read_tokens : int option;
}

type models_metrics_snapshot = {
  window_minutes : int;
  bucket_minutes : int;
  total_entries : int;
  total_error_entries : int;
  models : model_metrics_row list;
  hourly_buckets : aggregated_metrics_bucket list;
  fleet_cache_hit_pct : float Observed.t;
  fleet_cost_usd : float Observed.t;
  fleet_input_tokens : int;
  fleet_output_tokens : int;
  fleet_cache_read_tokens : int;
  fleet_cache_creation_tokens : int;
  fleet_tool_calls : int;
  fleet_p95_latency_ms : float option;
}

(** Why the history cannot be answered: the decision log did not read. *)
type runtime_metrics_unavailable_cause =
  | Runtime_metrics_directory_unavailable
  | Runtime_metrics_files_unreadable of int
  | Runtime_metrics_rows_invalid of {
      malformed_rows : int;
      schema_violation_rows : int;
    }

type runtime_metrics_state =
  | Runtime_metrics_ready
  | Runtime_metrics_unavailable of runtime_metrics_unavailable_cause

type runtime_metrics_snapshot = {
  state : runtime_metrics_state;
  observed_at_unix : float option;
  window_minutes : int;
  attributed_entries : int;
  unattributed_entries : int;
  runtimes : model_metrics_row list;
  hourly_buckets : aggregated_metrics_bucket list;
  fleet_cache_hit_pct : float Observed.t;
  fleet_cost_usd : float Observed.t;
  fleet_input_tokens : int;
  fleet_output_tokens : int;
  fleet_cache_read_tokens : int;
  fleet_cache_creation_tokens : int;
  fleet_tool_calls : int;
}

val decode_models_metrics :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (models_metrics_snapshot, string) result
(** Decode the REST body, which the model-metrics stream's frames carry. *)

val decode_models_metrics_query :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (models_metrics_snapshot, string) result
(** Decode the answer of {!models_metrics_path}. A count that is not a JSON
    integer, a latency that is not a finite JSON number, a negative count and a
    cached-input pair that does not fit its input tokens are errors, as in the
    REST body. *)

val decode_runtime_metrics :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (runtime_metrics_snapshot, string) result

(** {1 Failover Lanes & Decoupled Runtime Probe} *)

type failover_lane = {
  id : string;
  declared : bool;
  runtime_ids : string list;
}

type runtime_option = {
  id : string;
  provider_id : string;
  provider : string;
  model : string option;
  declared_reasoning_effort : string option;
  transport : string option;
  is_local : bool;
  is_default : bool;
  credential_state : credential_state option;
  supports_image_input : bool option;
  supports_image_output : bool option;
}

type runtime_media_overrides = {
  vision_reader : string option;
  image_generator : string option;
}

type provider_admission_snapshot = {
  max_slots : int;
  active : int;
  available : int;
  queue_length : int;
}

type provider_admission = {
  declared_max : int option;
  enforced_for_runtime : bool;
  snapshot : provider_admission_snapshot option;
}

type runtime_resolved_snapshot = {
  generated_at_iso : string;
  config_path : string option;
  default_route : string option;
  lanes : failover_lane list;
  runtimes : runtime_option list;
  provider_admission : (string * provider_admission) list;
  media : runtime_media_overrides option;
}

val decode_runtime_resolved :
  Yojson.Safe.t ->
  (runtime_resolved_snapshot * (string * Wire_runtime_standing.t) list, string)
  result
(** Reads GraphQL [Query.runtimeResolved] with one parse. The second part is
    each runtime's [standing], keyed by runtime id: what the server proved
    about calling it now (RFC D4). The default runtime's row comes first when
    the list does not hold it. A runtime whose standing, credential state or
    transport this client cannot read fails the whole read. *)

(** {1 Human Provider & Runtime Slot Aliases} *)

val human_provider_id_label :
  ?runtimes:runtime_option list ->
  ?display_name:string ->
  string ->
  string
(** Convert a raw provider ID (e.g. ["claude_code_a1b2c3d4"],
    ["antigravity_e5f60718"], ["kimi_coding"]) into a clean human display name
    without raw 8-char hex hashes (falling back to short ["#1c05"] when
    unbound). *)

val human_provider_label :
  ?lang:Say.lang ->
  ?runtimes:runtime_option list ->
  ?all_accounts:account_usage list ->
  account_usage ->
  string
(** Clean human display label for a provider usage account: resolves raw hash
    IDs via binding tags ([alice], [bob]) or short hash ([#1c05]), collapses
    unique CLI accounts ([Codex CLI (N계정)]),
    and NEVER appends [(#scope_id)] when the label is already unique. *)

val human_runtime_slot_label :
  ?runtimes:runtime_option list -> string -> string
(** Format a failover lane candidate slot ID cleanly as
    ["<Human Provider> · <model>"]. *)

type probe_refresh_state =
  | Probe_fresh
  | Probe_recent
  | Probe_served_stale
  | Probe_warming_up

type probe_status =
  | Probe_ok
  | Probe_idle
  | Probe_degraded
  | Probe_unreachable
  | Probe_warming

type provider_probe_row = {
  runtime_id : string;
  transport : [ `Http | `Cli ];
  status : string;
  reachable : bool option;
  http_status : int option;
  latency_ms : float option;
  error : string option;
  checked_at : string;
}

type runtime_probe_snapshot = {
  generated_at : string;
  cache_ttl_sec : float;
  cache_age_sec : float option;
  cache_hit : bool;
  refresh_state : probe_refresh_state;
  status : probe_status;
  default_runtime_id : string option;
  runtimes_count : int;
  probed_count : int;
  reachable_count : int;
  failed_count : int;
  skipped_count : int;
  providers : provider_probe_row list;
  errors : string list;
  observations : string list;
  limitations : string list;
}

val decode_runtime_probe :
  Yojson.Safe.t -> (runtime_probe_snapshot, string) result
(** Decode the answer of {!runtime_probe_path}. [UNAVAILABLE] and [UNREACHABLE]
    both read as [Probe_unreachable]. An answer with GraphQL errors, with no
    [runtimeProbe], or with a field of another shape is an error. *)

val partition_probe_by_active_lanes :
  lanes:failover_lane list ->
  runtime_probe_snapshot ->
  provider_probe_row list * provider_probe_row list
(** Split probe rows into [(active_lane_probes, outside_lane_probes)] so
    outside-lane failures never pollute active-lane health headers. *)

(** {1 Exact Lanes & Fusion Fan-Out} *)

(** [/api/v1/dashboard/exact-lane-runs] merges three registries. Each names
    its statuses with its own [status_label]: [Exact_lane_run_registry],
    [Verification_run_registry] and [Goal_verification_run_registry]. *)
type exact_output_status =
  | Exact_running
  | Exact_succeeded
  | Exact_cancelled
  | Exact_failed of { code : string; detail : string }
  | Exact_completion_persistence_failed
  | Exact_completion_durability_unknown

type task_review_status =
  | Task_review_running
  | Task_review_approved
  | Task_review_rejected
  | Task_review_infrastructure_unavailable
  | Task_review_not_reviewed
  | Task_review_commit_failed
  | Task_review_execution_pending
  | Task_review_execution_repair_required
  | Task_review_raised
  | Task_review_cancelled
  | Task_review_superseded

type goal_review_status =
  | Goal_review_running
  | Goal_review_reviewed
  | Goal_review_committed
  | Goal_review_superseded
  | Goal_review_deferred
  | Goal_review_raised
  | Goal_review_cancelled

type lane_run_status =
  | Exact_output of exact_output_status
  | Task_verification of task_review_status
  | Goal_verification of goal_review_status

type exact_lane_run = {
  run_id : string;
  lane : string;
  subject_id : string option;
      (** The reviewed task or goal id; [None] for an exact-output run. *)
  status : lane_run_status;
  started_at_unix : float;
}

val lane_run_status_label : lane_run_status -> string
(** The server's spelling of the status. *)

val decode_exact_lane_runs : Yojson.Safe.t -> (exact_lane_run list, string) result

type fusion_topology =
  | Simple
  | Refine
  | Conditional
  | Judge_of_judges
  | Staged_judge_of_judges

type fusion_run_status =
  | Fusion_running
  | Fusion_completed
  | Fusion_failed of { code : string; error : string }

type fusion_run = {
  run_id : string;
  keeper : string;
  preset : string;
  topology : fusion_topology;
  started_at_unix : float;
  finished_at_unix : float option;
  status : fusion_run_status;
  stage : string;
  decision : string option;
  summary : string option;
}

type fusion_launch_request = {
  prompt : string;
  preset : string option;
  topology : fusion_topology option;
  web_tools : bool;
}

val fusion_topology_of_string : string -> fusion_topology option
val fusion_topology_to_string : fusion_topology -> string
val encode_fusion_launch : fusion_launch_request -> Yojson.Safe.t

(** {1 Tool Metrics, Connectors, Browser Lane & MCP Clients} *)

type tool_series_activity =
  | Series_idle
  | Series_active of {
      calls : int;
      failures : int;
      deferred : int;
      p95_ms : float;
    }

type tool_series_bucket = {
  start_unix : float;
  activity : tool_series_activity;
}

type tool_series = {
  generated_at_unix : float;
  bucket_width : [ `Hour | `Day ];
  utc_offset_min : int;
  buckets : tool_series_bucket list;
}

val decode_tool_series : Yojson.Safe.t -> (tool_series, string) result
(** Decode the REST series body, which the filtered read and the series stream
    answer. *)

val decode_tool_series_chart :
  bucket_width:[ `Hour | `Day ] -> Yojson.Safe.t -> (tool_series, string) result
(** Decode the answer of {!tool_series_path}. The answer names neither the
    bucket width nor the clock offset, so the width is the one asked for and
    the offset is 0. A bucket that counts a call without a p95, or more failed
    or deferred calls than calls, is an error, as in the REST body. *)

type tool_summary = {
  name : string;
  description : string option;
  calls : int Observed.t;
      (** Calls over the server's retained metrics window, [0] for a tool the
          server lists as never called. Unreported when the usage report names
          the tool nowhere (a hidden tool with no call). *)
  failure_rate_pct : float Observed.t;
}

type tool_series_failure_classes = {
  dependency_unavailable : int;
  policy_rejection : int;
  runtime_failure : int;
  workflow_rejection : int;
  operator_cancelled : int;
  unclassified : int;
}

type tool_series_summary = {
  tool_filter : string option;
  total_calls : int;
  total_failures : int;
  total_deferred : int;
  p50_ms : float option;
  p95_ms : float option;
  failure_classes : tool_series_failure_classes;
  series : tool_series;
}

val decode_tool_series_summary :
  Yojson.Safe.t -> (tool_series_summary, string) result
(** Decodes a REST/SSE tool-metrics series summary payload (used by the
    [/api/v1/tool-metrics/series/stream] SSE stream). *)

val decode_tool_series_summary_graphql :
  bucket_width:[ `Hour | `Day ] ->
  ?tool_filter:string ->
  Yojson.Safe.t ->
  (tool_series_summary, string) result
(** Decodes a GraphQL [Query.toolSeries] summary response from
    {!tool_series_filtered_path}, filling [bucket_width], offset [0], and the
    trimmed [tool_filter] from the request. *)

(** One tool row's reading of a field the server sends per tool. *)
type 'a tool_field =
  | Field_reported of 'a
  | Field_not_reported
      (** The row has no such field, or it is [null]. Rows built from the
          summary-only catalog carry none. *)
  | Field_unreadable of string
      (** The field is there but holds a value this TUI does not know. The
          message names the field and what arrived. The row itself still
          decodes. *)

(** [Tool_catalog.visibility] as the server writes it in [visibility]. *)
type tool_visibility = Visibility_default | Visibility_hidden

val tool_visibility_to_wire : tool_visibility -> string
(** ["default"] / ["hidden"], the server's [Tool_catalog.visibility_to_string]. *)

type tool_catalog_entry = {
  name : string;
  description : string option;
  public_names : string list;
  calls_count : int Observed.t;
  failure_count : int;
  failure_rate_pct : float Observed.t;
  p95_ms : float option;
  direct_call_allowed : bool option;
  surfaces : string list;
  domain : string;
  family : string;
  doc_refs : string list;
  visibility : tool_visibility tool_field;  (** From [visibility]. *)
  required_permission : Masc_domain.permission tool_field;
      (** From [requiredPermission], read with
          {!Masc_domain.permission_of_string}. *)
}

type effective_keeper_tool_entry = {
  name : string;
  origin : string;
}

type effective_keeper_surface =
  | Keeper_surface_unavailable of {
      keeper_name : string;
      reason : string;
      detail : string;
    }
  | Keeper_surface_available of {
      keeper_name : string;
      runtime_id : string;
      tool_delivery : string;
      tool_surface_bytes : int;
      skill_tool_surface_bytes : int;
      skill_discovery_bytes : int;
      skill_body_bytes : int;
      tool_surface_sha256 : string option;
      tools : effective_keeper_tool_entry list;
      skills_left_out : string list;
      lane_addon_conflicts : string list;
    }

type tools_dashboard_snapshot = {
  is_warming : bool;
  entries : tool_catalog_entry list;
  total_calls : int;
  distinct_tools_called : int;
  registered_count : int;
  effective_keeper_surface : effective_keeper_surface option;
  volume_gc_summary : string option;
  keeper_cleanup_summary : string option;
}

val decode_tools_dashboard :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (tools_dashboard_snapshot, string) result

type tool_domain =
  | Domain_board
  | Domain_work
  | Domain_run
  | Domain_keeper_ops
  | Domain_keeper_self
  | Domain_system
  | Domain_unsorted
  | Domain_other of string

val tool_domain_of_string : string -> tool_domain
val tool_domain_to_string : tool_domain -> string
val tool_domain_rank : tool_domain -> int
val classify_tool_domain_family : string -> tool_domain * string

type skill_surface_kind =
  | Skill_instruction
  | Skill_unavailable

val skill_surface_kind_label : skill_surface_kind -> string

type skill_surface_entry = {
  reference : string;
  reference_json : Yojson.Safe.t option;
  kind : skill_surface_kind;
  summary : string option;
  error : string option;
}

type skills_snapshot = {
  state : string;
  snapshot_revision : string option;
  surfaces : skill_surface_entry list;
  shadows : string list;
  rejections : string list;
}

val decode_skills_snapshot : Yojson.Safe.t -> (skills_snapshot, string) result

type connector_connection =
  | Connector_connected
  | Connector_connected_unavailable
  | Connector_disconnected
  | Connector_offline
  | Connector_stale

(** What a binding row covers: one channel, every channel of a Discord
    server, or every direct message of a Slack workspace (its team id). *)
type binding_target =
  | Channel_target of string
  | Server_target of string
  | Direct_messages_target of string

val binding_target_id : binding_target -> string
(** The channel, server or workspace id, whichever the row covers. *)

val equal_binding_target : binding_target -> binding_target -> bool
(** A channel and a server with the same id are different targets. *)

(** What a row does with a message that does not start a turn: wake the Keeper,
    record it as conversation the Keeper reads when asked, or drop it. *)
type unmentioned_stance =
  | Unmentioned_wake
  | Unmentioned_passive
  | Unmentioned_ignore

type binding_stance = {
  trigger : string option;
      (** [None] when the row inherits the connector's trigger policy. *)
  unmentioned : unmentioned_stance;
}

type connector_binding = {
  target : binding_target;
  keeper_name : string;
  stance : binding_stance option;
      (** Only a connector that keeps stances (Discord) reports one. *)
}

type connector_bindings =
  | Bindings_read of connector_binding list
  | Bindings_unreadable of string
      (** The server could not read the binding store; the string is its
          reason. An unreadable store is not an unbound connector. *)

(** The gateway socket's phase, as the Discord and Slack connectors report it.
    Slack never reports identifying or resuming. *)
type gateway_state =
  | Gateway_disconnected
  | Gateway_awaiting_hello
  | Gateway_identifying
  | Gateway_resuming
  | Gateway_connected
  | Gateway_reconnect_pending
  | Gateway_failed

type directory_state =
  | Directory_not_started
  | Directory_refreshing
  | Directory_complete
  | Directory_partial

type server_directory = {
  bot_user_name : string option;
  guild_count : int;
  directory_state : directory_state;
  authentication_failed : string list;
      (** Directory read scopes the token was rejected for. *)
  permission_denied : string list;
  directory_errors : string list;
}
(** What the Discord connector knows about its servers. *)

type connector_config_state =
  | Config_enabled
  | Config_disabled
  | Config_invalid of string
(** Whether a gateway connector's runtime configuration admits a gateway:
    distinct from [error], which also carries binding-store, DM-file, and
    Keeper-app faults. *)

type connector_gateway = {
  gateway_state : gateway_state;
  bot_token_present : bool;
  app_token_present : bool option;
      (** Slack only: its Socket Mode connection also needs an app token. *)
  config_state : connector_config_state;
  trigger_policy : string;  (** As configured, e.g. [mention_only]. *)
  last_ready_at : string option;
  server_directory : server_directory option;  (** Discord only. *)
}

type connector_row = {
  connector_id : string;
  display_name : string;
  connection : connector_connection;
  error : string option;
  configured_bindings : connector_bindings;
  gateway : connector_gateway option;
      (** [None] for a connector without a gateway socket. *)
}

val decode_connectors : Yojson.Safe.t -> (connector_row list, string) result
(** A binding row without a non-blank [channel_id] and [keeper_name] fails the
    whole decode, so the listed bindings and their count never disagree.
    A connector that sends [configured_targets] (Discord) is read from it,
    server rows and stances included; any other from [configured_bindings]. *)

val unmentioned_to_wire : unmentioned_stance -> string
(** The word the server reads for [unmentioned]: [wake], [passive] or
    [ignore]. *)

(** What the operator asked a bind to set. A field left [None] is not sent, so
    the server applies its default: the connector's trigger policy, and
    [wake]. *)
type bind_stance = {
  requested_trigger : string option;
  requested_unmentioned : unmentioned_stance option;
}

val no_bind_stance : bind_stance

val encode_connector_bind :
  target:binding_target ->
  keeper_name:string ->
  stance:bind_stance ->
  Yojson.Safe.t
(** Body for {!connector_bind_path}: the row to bind and the Keeper that
    answers it. A channel with no stance sends [channel_id], which every
    connector reads; anything else sends [target_kind] and [target_id], which
    only Discord accepts. *)

val encode_connector_unbind :
  target:binding_target -> keeper_name:string -> Yojson.Safe.t
(** Body for {!connector_unbind_path}: the row to remove and the Keeper that
    must still own it. *)

type browser_space_ref = {
  space_id : int;
  space_name : string;
}

type browser_interaction_row = {
  request_id : string;
  actor : string option;
  action : string;
  tab_id : int option;
  phase : string;
}

type browser_settled_activity = {
  work : browser_interaction_row;
  outcome : string;
}

type browser_client_row = {
  client_id : string;
  browser : string;
  version : string;
  engine_version : string;
  transport : string;
  space : browser_space_ref option;
  ownership : string option;
  presence_state : string option;
  presence_reason : string option;
  interactions : browser_interaction_row list;
  last_activities : browser_settled_activity list;
}

type browser_inventory_issue = {
  kind : string;
  instance_id : string option;
  client_id : string option;
  space : string option;
  space_id : int option;
  message : string;
}

type browser_lane_status = {
  ok : bool;
  available : bool;
  inventory_complete : bool;
  client_count : int;
  issue_count : int;
  automatic_browse_ok : bool;
  detail : string option;
  clients : browser_client_row list;
  issues : browser_inventory_issue list;
}

val decode_browser_lane : Yojson.Safe.t -> (browser_lane_status, string) result

type browser_tab_origin =
  | Tab_origin_agent
  | Tab_origin_unknown

type browser_tab_row = {
  id : int;
  title : string;
  url : string;
  active : bool;
  window_id : int option;
  opened_by : browser_tab_origin option;
  label : string option;
  dialog_present : bool;
  dialog_kind : string option;
}

type browser_tabs_response = {
  client_id : string option;
  tabs : browser_tab_row list;
  complete : bool;
  unavailable_count : int;
  error : string option;
}

val encode_browser_tabs_request : client_id:string -> Yojson.Safe.t
val decode_browser_tabs_response :
  Yojson.Safe.t -> (browser_tabs_response, string) result

type addon_runtime_presence =
  | Addon_live
  | Addon_retained

type addon_phase =
  | Addon_attached
  | Addon_observing
  | Addon_detaching
  | Addon_detached
  | Addon_failed
  | Addon_phase_other of string

type addon_declaration = {
  id : string;
  source_path : string;
  enabled : bool;
  source_revision : string;
  desired_revision : string;
  applied_revision : string option;
  instance_id : string option;
  application_kind : string;
  application_messages : string list;
  ui_category : string option;
}

type addon_instance = {
  runtime_presence : addon_runtime_presence;
  instance_id : string;
  addon_id : string;
  title : string;
  revision : string;
  phase : addon_phase;
  execution_kind : string option;
  resolved_image : string option;
  observation_seq : int;
  rows_count : int;
  observation_pending : bool;
  visibility_kind : string option;
  visibility_keeper : string option;
  host_cycles : int option;
  host_waiting_count : int;
  host_issue_kind : string option;
  action_names : string list;
  config_declaration_id : string option;
}

type lane_addons_issue = {
  source_path : string;
  id : string option;
  message : string;
}

type lane_addons_snapshot = {
  configuration_complete : bool;
  declarations : addon_declaration list;
  instances : addon_instance list;
  issues : lane_addons_issue list;
}

val decode_lane_addons : Yojson.Safe.t -> (lane_addons_snapshot, string) result

type lane_addon_ask_row = {
  declaration_id : string;
  title : string;
  ask_id : string;
  asked_at : float;
  context : string option;
  questions : Wire_work.ask_question list;
  resolution : Wire_work.ask_resolution;
}

val decode_lane_addon_asks :
  Yojson.Safe.t -> (lane_addon_ask_row list, string) result

val encode_lane_addon_attach :
  manifest_path:string -> run_id:string -> binding:Yojson.Safe.t -> Yojson.Safe.t

val encode_lane_addon_detach : instance_id:string -> Yojson.Safe.t

val encode_lane_addon_action :
  instance_id:string ->
  expected_incarnation:string ->
  request_id:string ->
  action:Yojson.Safe.t ->
  Yojson.Safe.t

val encode_lane_addon_ask_answer :
  declaration_id:string ->
  ask_id:string ->
  ?session_id:string ->
  answers:(string * Wire_work.ask_response) list ->
  unit ->
  Yojson.Safe.t

type mcp_client_row = {
  name : string;
  agent_type : string;
  keeper_name : string option;
  keeper_id : string option;
  status : string;
  current_task : string option;
  session_bound_at_unix : float option;
  last_seen_unix : float option;
  capabilities : string list;
}

type mcp_clients_snapshot = {
  clients : mcp_client_row list;
  read_failures : string list;
}

val decode_mcp_clients :
  Yojson.Safe.t -> (mcp_clients_snapshot, string) result
(** Decode a [GET /graphql?query=...] response for
    {!Mcp_clients_graphql_query.query} via the [atdgen] reader generated from
    [mcp_clients_graphql.atd], preserving trimmed non-blank [readFailures]
    entries alongside [clients]. Fails closed on GraphQL errors, blank
    [name]/[agentType], unknown [AgentStatus] values, or invalid non-null
    RFC 3339 timestamps. *)

(** {1 Runtime Assignment, Routing & Setup Inventory / Login} *)

type runtime_config_raw_meta = {
  source_revision : string;
  source_text : string option;
  assignments : (string * string) list;
}

val decode_runtime_config_raw_meta :
  Yojson.Safe.t -> (runtime_config_raw_meta, string) result

type runtime_edit_source = {
  path : string;
  revision : string;
  text : string;
}

val decode_runtime_config_raw_source :
  Yojson.Safe.t -> (runtime_edit_source, string) result
val encode_runtime_edit : runtime_edit_source -> text:string -> Yojson.Safe.t

type runtime_edit_commit = Durable | Durability_unconfirmed

val decode_runtime_edit_commit :
  path:string -> Yojson.Safe.t -> (runtime_edit_commit, string) result

val encode_runtime_assignment :
  keeper_name:string ->
  runtime_id:string option ->
  source_revision:string option ->
  previous_runtime_id:string option ->
  unit ->
  Yojson.Safe.t

val encode_runtime_default_route : runtime_id:string -> Yojson.Safe.t

type lane_kind =
  | Lane_failover
  | Lane_exact_output

val lane_kind_of_string : string -> lane_kind option
val known_exact_lane_ids : string list
val is_known_exact_lane_id : string -> bool
val is_lowercase_sha256_hex : string -> bool
val parse_candidate_runtime_ids : string -> string list

val encode_runtime_lane_create :
  lane_id:string ->
  kind:lane_kind ->
  runtime_ids:string list ->
  Yojson.Safe.t

val encode_runtime_lane_update :
  lane_id:string ->
  kind:lane_kind ->
  runtime_ids:string list ->
  ?expected_source_revision:string ->
  unit ->
  Yojson.Safe.t

val encode_runtime_lane_delete :
  lane_id:string -> ?expected_source_revision:string -> unit -> Yojson.Safe.t

type setup_integration = {
  id : string;
  display_name : string;
  protocol : string option;
  origin : string;
  setup_support : string;
  enabled : bool;
  credential_kind : string option;
  configured_runtime_ids : string list;
}

(** The email and plan labels a provider's own login file reports
    (setup inventory [account_emails]), or why it was not read. Display only. *)
type setup_account_state =
  | Account_read of { email : string; plan : string list }
  | Account_not_read of { cause : string }

type setup_account_email = {
  integration_id : string;
  account : setup_account_state;
}

type setup_inventory = {
  default_runtime_id : string option;
  integrations : setup_integration list;
  account_emails : setup_account_email list;
}

val setup_account_line : setup_account_state -> string
(** [email · plan…] for a read login, [? <cause>] otherwise. *)

val decode_setup_inventory : Yojson.Safe.t -> (setup_inventory, string) result

type setup_login_status =
  | Setup_login_complete
  | Setup_login_failed
  | Setup_login_cancelled
  | Setup_login_pending
  | Setup_login_other of string

val classify_setup_login_status : string -> setup_login_status
val is_terminal_setup_login_status : setup_login_status -> bool

type setup_login_receipt = {
  login_id : string;
  integration_id : string;
  status : string;
  account : string option;
  account_ref : string option;
  authentication : string option;
}

val decode_setup_login_receipt :
  Yojson.Safe.t -> (setup_login_receipt, string) result

type setup_login_key =
  | Login_key_enter
  | Login_key_up
  | Login_key_down
  | Login_key_tab
  | Login_key_eof

type setup_login_input =
  | Setup_login_text of string
  | Setup_login_key of setup_login_key

val encode_setup_login_input : setup_login_input -> Yojson.Safe.t
(** Exact 2-field payload for [POST /api/v1/setup/accounts/login/:id/input]
    matching [Runtime_setup_login_session.input_of_json]. *)

val extract_https_url : string -> string option
(** Extract the first [https://...] URL from CLI login output/screen text,
    stripping ANSI escapes and trailing punctuation. *)

val extract_device_code : string -> string option
(** Extract a hyphenated uppercase device code (e.g. [ABCD-1234]) when present
    in CLI login output/screen text. *)

val encode_setup_credential :
  provider_id:string -> secret:string -> source_revision:string ->
  ?expected_scope_id:string -> unit -> Yojson.Safe.t

(** {1 Account removal ([/api/v1/setup/accounts/removal] and [remove])}

    Removing an official-client account (a Claude Code, Codex or Antigravity
    sign-in) from runtime.toml. The preview names what the removal changes at
    one config revision; [remove] commits it only while the file is still
    that revision. *)

val setup_account_removal_path : string
val setup_account_remove_path : string

(** One thing a removal changes in runtime.toml. *)
type account_removal_change =
  | Removal_table of string  (** a table removed, by its header path *)
  | Removal_lane_candidate of { lane : string; runtime : string }
  | Removal_exact_lane_slot of { lane : string; runtime : string }
  | Removal_media_override of { key : string; runtime : string }
  | Removal_assignment of { keeper : string; runtime : string }
      (** the Keeper now routes to the default *)

type account_removal_state =
  | Removal_removable of {
      changes : account_removal_change list;
      login_store : string option;
          (** the sign-in's store, which stays on disk *)
    }
  | Removal_refused of string  (** why the server will not remove it *)

type account_removal_preview = {
  removal_integration_id : string;
  removal_revision : string;
  removal_state : account_removal_state;
}

val decode_account_removal_preview :
  Yojson.Safe.t -> (account_removal_preview, string) result

val encode_account_removal_preview : integration_id:string -> Yojson.Safe.t
val encode_account_remove :
  integration_id:string -> revision:string -> Yojson.Safe.t

val clamp_setup_login_terminal_size :
  rows:int -> columns:int -> (int * int) option
(** Clamp [(rows, columns)] to the server's PTY/VTE contract
    ([1 <= rows, columns <= 65535] and [rows * columns <= 65536]), scaling
    proportionally when a large terminal exceeds 65,536 cells. Returns [None]
    when either dimension is non-positive so the caller omits [terminal_size]. *)

val encode_setup_account_login_start :
  integration_id:string -> ?account_ref:string -> ?terminal_size:(int * int) ->
  unit -> Yojson.Safe.t

(** {1 Wave 3: Fusion Detail, Config Presets, Addon Package Catalog & Connector Names} *)

type fusion_replay_status =
  | Replay_not_replayed
  | Replay_absent
  | Replay_complete of {
      lines_read : int;
      malformed_lines : int;
      dropped_running : int;
    }
  | Replay_incomplete of {
      reason : string;
      lines_read : int;
      malformed_lines : int;
    }

type fusion_historical_evidence = {
  run_id : string;
  post_id : string;
  title : string;
  created_at_unix : float;
}

type fusion_runs_snapshot = {
  generated_at : string;
  replay : fusion_replay_status option;
  historical_evidence : fusion_historical_evidence list;
  runs : fusion_run list;
}

type fusion_panel_entry = {
  model : string;
  status : [ `Answered | `Failed ];
  answer : string option;
  input_tokens : int option;
  output_tokens : int option;
  reason_code : string option;
  reason_detail : string option;
}

type fusion_judge_node = {
  role : string;
  identity : string;
  status : string;
  decision : string option;
  resolved_answer : string option;
  synthesis : string option;
  input_tokens : int;
  output_tokens : int;
  failure_code : string option;
  error : string option;
  elapsed_s : float option;
  timed_out : bool option;
}

type fusion_seat_attempt = {
  runtime : string;
  code : string;
  detail : string;
}

type fusion_seat_route = {
  phase : string;
  seat : string;
  judge_role : string option;
  route : string;
  answered_by : string option;
  failed_attempts : fusion_seat_attempt list;
}

type fusion_tool_output_preview = {
  text : string;
  truncated : bool;
}

type fusion_tool_event_preview = {
  summary : string;
  output : fusion_tool_output_preview option;
      (** [None] when the event carries no readable output preview. *)
}

type fusion_tool_trace = {
  status : string;
  observed_actors : string list;
  dropped_events : int;
  gaps : string list;
  events_count : int;
  events_preview : fusion_tool_event_preview list;
}

type fusion_evidence_post = {
  post_id : string;
  title : string;
  author : string;
  body : string;
  question : string option;
  panel : fusion_panel_entry list;
  judge_status : string option;
  judge_decision : string option;
  judge_synthesis : string option;
  judge_resolved_answer : string option;
  judge_failure : string option;
  judges : fusion_judge_node list;
  seat_routes : fusion_seat_route list;
  tool_trace : fusion_tool_trace option;
}

type fusion_evidence_status =
  | Evidence_recorded of fusion_evidence_post
  | Evidence_pending
  | Evidence_absent

type fusion_run_detail = {
  run : fusion_run;
  evidence : fusion_evidence_status;
}

type fusion_run_detail_read =
  | Fusion_run_detail_found of fusion_run_detail
  | Fusion_run_detail_invalid_id of { message : string }
  | Fusion_run_detail_not_found of {
      run_id : string;
      message : string;
      historical_evidence : fusion_historical_evidence option;
    }

type fusion_preset_option = {
  name : string;
  panels : string list;
  judge : string option;
  judges : string list;
  min_answered : int option;
}

type fusion_config_options = {
  enabled : bool;
  default_preset : string;
  staged_judge_group_size : int;
  presets : fusion_preset_option list;
}

val decode_fusion_runs_snapshot :
  Yojson.Safe.t -> (fusion_runs_snapshot, string) result
(** Decodes a GraphQL [Query.fusionRuns] response from {!fusion_runs_path} via
    {!Planning_graphql_normalize} and {!Fusion_runs_graphql_j}. *)
val decode_fusion_run_detail_read :
  Yojson.Safe.t -> (fusion_run_detail_read, string) result
(** Decodes a GraphQL [Query.fusionRun] response from {!fusion_run_detail_path}
    via {!Planning_graphql_normalize} and {!Fusion_run_detail_graphql_j},
    preserving typed [InvalidId] and [NotFound] outcomes. *)
val decode_fusion_run_detail :
  Yojson.Safe.t -> (fusion_run_detail, string) result
(** Convenience wrapper over {!decode_fusion_run_detail_read} returning [Error]
    for [InvalidId] and [NotFound]. *)
val decode_fusion_board_evidence :
  Yojson.Safe.t -> (fusion_evidence_post, string) result
(** Decodes a GraphQL [Query.boardPost] Fusion board evidence response from
    {!fusion_board_post_path} via {!Planning_graphql_normalize} and
    {!Fusion_board_post_graphql_j}. *)
val decode_fusion_config_options :
  Yojson.Safe.t -> (fusion_config_options, string) result

(* Installed packages only: no folder rows, no parent to walk to (#56655). *)
type addon_catalog_entry =
  | Catalog_issue of { path : string; message : string }
  | Catalog_package of {
      manifest_path : string;
      id : string;
      title : string;
      revision : string;
      description : string option;
      ui_category : string option;
    }

type addon_package_catalog = {
  root : string;
  entries : addon_catalog_entry list;
}

type addon_package_preview = {
  manifest_path : string;
  id : string;
  revision : string;
  title : string;
  ui_category : string option;
  execution_kind : string;
  image_name : string option;
  image_state : string option;
  exported_tools : string list;
  contributions : string list;
  command : string list;
  directory : string option;
}

val decode_addon_package_catalog :
  Yojson.Safe.t -> (addon_package_catalog, string) result
val decode_addon_package_preview :
  Yojson.Safe.t -> (addon_package_preview, string) result

type connector_name_mapping = {
  id : string;
  name : string;
}

type connector_names_page = {
  connector_id : string;
  kind : connector_name_scope;
  total : int;
  has_more : bool;
  mappings : connector_name_mapping list;
}

val decode_connector_names_page :
  scope:connector_name_scope ->
  Yojson.Safe.t ->
  (connector_names_page, string) result

(** {1 Wave 4 Layer 2: Tool Quality, Keeper Waiting Inventory & Stateless MCP 2026-07-28} *)

type tool_quality_tool_row = {
  name : string;
  calls : int;
  success_pct : float;
  avg_ms : float;
  output_truncated_count : int;
  avg_output_chars : float;
}

type tool_quality_rate_row = {
  name : string;
  calls : int;
  success_pct : float;
}

type tool_quality_failure_cat = {
  category : string;
  count : int;
}

type tool_quality_snapshot = {
  generated_at : string;
  sampling_mode : string;
  total : int;
  success : int;
  failure : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  success_rate : float;
  by_tool : tool_quality_tool_row list;
  by_keeper : tool_quality_rate_row list;
  by_runtime : tool_quality_rate_row list;
  failure_categories : tool_quality_failure_cat list;
}

val decode_tool_quality : Yojson.Safe.t -> (tool_quality_snapshot, string) result

type keeper_waiting_row = {
  keeper_name : string option;
  source : string;
  waiting_on : string;
  what : string;
  wake_producer : string;
  since : float option;
  due_at : float option;
  next_action : string;
}

type keeper_waiting_inventory = {
  keeper_count : int;
  waiting_keeper_count : int;
  row_count : int;
  total_row_count : int;
  oldest_age_seconds : float option;
  rows : keeper_waiting_row list;
}

val decode_keeper_waiting_inventory :
  Yojson.Safe.t -> (keeper_waiting_inventory, string) result

(** One Keeper's Board-attention judging as the server counts it
    ([Query.keeperBoardAttention]). Read only. *)
type board_attention_waiting = { count : int; oldest_created_at : float }

type board_attention_failed = { count : int; latest_failed_at : float }

(** The partition ledger's own kinds of a record failure that held a root. *)
type board_attention_held_reason =
  | Board_attention_candidate_membership_conflict
  | Board_attention_durable_partition_invariant
  | Board_attention_exact_flow_replayed
  | Board_attention_exact_flow_bookkeeping_failed
  | Board_attention_exact_completion_failed
  | Board_attention_unexpected_worker_failure
  | Board_attention_exact_execution_quarantined

val board_attention_held_reason_to_string : board_attention_held_reason -> string
(** The ledger's own kind name, shown as is. *)

type board_attention_held = {
  reason : board_attention_held_reason;
  count : int;
  latest_blocked_at : float;
}

type board_attention_keeper = {
  keeper_name : string;
  waiting : board_attention_waiting option;
  failed : board_attention_failed option;
  held : board_attention_held list;
}

type board_attention_ledger =
  | Board_attention_candidate_ledger
  | Board_attention_partition_ledger

type board_attention_read_problem =
  | Board_attention_ledger_unavailable
  | Board_attention_rows_unreadable of int

type board_attention_read_error = {
  keeper_name : string;
  ledger : board_attention_ledger;
  problem : board_attention_read_problem;
}

type board_attention_status = {
  keepers : board_attention_keeper list;
  errors : board_attention_read_error list;
}

val decode_board_attention_status :
  Yojson.Safe.t -> (board_attention_status, string) result

val mcp_headers :
  method_:string -> ?tool_name:string -> unit -> (string * string) list
(** Required HTTP headers for stateless MCP [2026-07-28] [POST /mcp], including
    [Accept], [MCP-Protocol-Version], [Mcp-Method], and optional [Mcp-Name]. *)

val encode_mcp_tools_list_body : id:int -> Yojson.Safe.t

val encode_mcp_tools_call_body :
  id:[ `Int of int | `String of string ] -> tool_name:string ->
  arguments:Yojson.Safe.t -> Yojson.Safe.t

type mcp_tool_schema_entry = {
  name : string;
  description : string option;
  input_schema : Yojson.Safe.t;
  required_params : string list;
  param_names : string list;
}

val decode_mcp_tools_list :
  Yojson.Safe.t -> (mcp_tool_schema_entry list, string) result

type mcp_tool_call_result = {
  tool_name : string;
  is_error : bool;
  content_texts : string list;
  structured_json : Yojson.Safe.t option;
  raw_error : string option;
}

val decode_mcp_tools_call_result :
  tool_name:string -> Yojson.Safe.t -> (mcp_tool_call_result, string) result

(** {1 Wave 4 Layer 3: Skill Editor, Async Requests, Prompts, Presets & Runtime Params} *)

type skill_access =
  | Skill_read_only
  | Skill_read_write

val skill_access_to_string : skill_access -> string

type skill_authoring_tool = {
  name : string;
  description : string option;
  execution : string option;
}

type skill_editor_loaded = {
  reference : string;
  reference_json : Yojson.Safe.t;
  snapshot_revision : string;
  source_text : string;
  access : skill_access;
}

type skill_editor_preview = {
  reference : string option;
  kind : string option;
  activation_tool : string option;
  execution : string option;
  body_bytes : int option;
  diagnostics : string list;
}

type skill_write_status =
  | Skill_saved_published
  | Skill_saved_unpublished
  | Skill_created_published
  | Skill_created_shadowed
  | Skill_created_unpublished
  | Skill_deleted_published
  | Skill_deleted_unpublished
  | Skill_write_other of string

val classify_skill_write_status : string -> skill_write_status

type skill_editor_outcome = {
  status : string;
  snapshot_revision : string option;
  reason : string option;
  recovery_id : string option;
  audit_status : string option;
  preview : skill_editor_preview option;
}

type skill_refresh_receipt = {
  ok : bool;
  snapshot_revision : string;
  publication : string;
}

val encode_skill_read_body : reference_json:Yojson.Safe.t -> Yojson.Safe.t

val encode_skill_preview_or_save_body :
  reference_json:Yojson.Safe.t -> source_text:string -> Yojson.Safe.t

val encode_skill_create_body :
  source_id:string ->
  package_id:string ->
  kind:[ `Instruction | `Composition ] ->
  source_text:string ->
  Yojson.Safe.t

val encode_skill_delete_body :
  reference_json:Yojson.Safe.t -> confirmed:bool -> Yojson.Safe.t

val decode_skill_editor_sources : Yojson.Safe.t -> (string list, string) result

val decode_skill_editor_tools :
  Yojson.Safe.t -> (skill_authoring_tool list, string) result

val decode_skill_editor_loaded :
  Yojson.Safe.t -> (skill_editor_loaded, string) result

val decode_skill_editor_preview :
  Yojson.Safe.t -> (skill_editor_preview, string) result

val decode_skill_editor_outcome :
  Yojson.Safe.t -> (skill_editor_outcome, string) result

val decode_skill_refresh_receipt :
  Yojson.Safe.t -> (skill_refresh_receipt, string) result

type async_request_row = {
  request_id : string;
  keeper_name : string;
  submitted_by : string;
  status : string;
  worker_ownership : string option;
  submitted_at : float option;
  elapsed_sec : float option;
  completed_at : float option;
  ok : bool option;
  result_preview : string option;
}

type async_requests_counts = {
  active : int;
  runtime_owned : int;
  ownership_unknown : int;
  record_errors_count : int;
}

type async_requests_state =
  | Async_ready of async_requests_counts
  | Async_unavailable of {
      status : string;
      error_detail : string option;
    }

type async_requests_snapshot = {
  state : async_requests_state;
  requests : async_request_row list;
}

val decode_async_requests :
  Yojson.Safe.t -> (async_requests_snapshot, string) result

type prompt_item = {
  key : string;
  category : string;
  operator_surface : string;
  description : string;
  effective : string;
  file_value : string option;
  override_value : string option;
  file_path : string option;
  source : string;
  has_override : bool;
  override_default_moved : bool;
  char_count : int;
  template_variables : string list;
}

type prompt_held_back = {
  key : string;
  bytes : int;
  reason : string;
}

type prompts_catalog = {
  prompts : prompt_item list;
  held_back : prompt_held_back list;
}

val encode_prompt_set : key:string -> value:string -> Yojson.Safe.t
val encode_prompt_clear : key:string -> Yojson.Safe.t
val decode_prompts_catalog : Yojson.Safe.t -> (prompts_catalog, string) result

type preset_manifest = {
  name : string;
  description : string;
  created_at : string;
  override_count : int;
  override_keys : string list;
  keepers : string list;
  assignment_count : int;
  lane_count : int;
}

type preset_unreadable = {
  name : string;
  reason : string;
}

type presets_listing = {
  presets : preset_manifest list;
  unreadable : preset_unreadable list;
}

type preset_detail = {
  name : string;
  description : string;
  created_at : string;
  directory : string;
  saved_settings_status : string;
  saved_settings_reason : string option;
  default_prompts_status : string;
  default_prompts_changes_count : int;
  override_keys : string list;
  keeper_files : string list;
  assignments : (string * string) list;
  lane_ids : string list;
}

type preset_restore_report = {
  restored : string;
  autosave : string;
  runtime_status : string;
  overrides_applied_count : int;
  instructions_applied_count : int;
  skipped_count : int;
}

val encode_preset_save : name:string -> description:string -> Yojson.Safe.t
val encode_preset_name : name:string -> Yojson.Safe.t
val decode_presets_listing : Yojson.Safe.t -> (presets_listing, string) result
type preset_detail_read =
  | Preset_detail_found of preset_detail
  | Preset_detail_not_found of { name : string }
  | Preset_detail_unavailable of { name : string; reason : string }

val decode_preset_detail_read :
  Yojson.Safe.t -> (preset_detail_read, string) result
(** Decode [Query.preset] GraphQL union result, preserving [NotFound] vs
    [Unavailable] semantics for retry policy. *)

val decode_preset_detail : Yojson.Safe.t -> (preset_detail, string) result
val decode_preset_restore_report :
  Yojson.Safe.t -> (preset_restore_report, string) result

type runtime_param_item = {
  key : string;
  current : Yojson.Safe.t;
  default : Yojson.Safe.t;
  has_override : bool;
  description : string option;
  value_type : string option;
  choices : string list;
}

type runtime_params_snapshot = {
  parameters : runtime_param_item list;
}

val encode_runtime_param_set :
  param_key:string -> value:Yojson.Safe.t -> Yojson.Safe.t

val encode_runtime_param_clear : param_key:string -> Yojson.Safe.t

val decode_runtime_params :
  Yojson.Safe.t -> (runtime_params_snapshot, string) result

(** {1 Wave 4 Layer 4: Runtime Lane CRUD, Exact Run Detail, Verifier, Add-ons & Browser Operator} *)

type runtime_routing_action =
  | Route_api_concurrency of {
      runtime_id : string;
      max_concurrent : int;
      expected_source_revision : string;
    }
  | Route_create of { lane : string; runtime_ids : string list }
  | Route_rename of { lane : string; to_lane : string }
  | Route_set_default of { runtime_id : string }
  | Route_set_named of {
      lane : string;
      runtime_ids : string list;
      expected_source_revision : string option;
    }
  | Route_exact_append of { lane_id : string; runtime_id : string }
  | Route_exact_drop of { lane_id : string; runtime_id : string }
  | Route_exact_move of {
      lane_id : string;
      runtime_id : string;
      direction : [ `Up | `Down | `First ];
    }
  | Route_exact_replace of {
      lane_id : string;
      runtime_id : string;
      replacement_runtime_id : string;
    }

type routing_lane_kind =
  | Route_default
  | Route_exact of string
  | Route_named of string

val classify_routing_lane : string -> routing_lane_kind
val is_named_routing_lane : string -> bool

val set_routing_action :
  lane:string -> runtime_ids:string list -> expected_source_revision:string option ->
  (runtime_routing_action, string) result

val encode_runtime_routing_action : runtime_routing_action -> Yojson.Safe.t

type runtime_raw_preview_result = {
  ok : bool;
  can_save : bool;
  runtime_validation : string option;
  exact_output_warnings : string list;
  validation_json : Yojson.Safe.t option;
}

val encode_runtime_raw_preview : source_text:string -> Yojson.Safe.t
val decode_runtime_raw_preview :
  Yojson.Safe.t -> (runtime_raw_preview_result, string) result

type exact_lane_run_detail = {
  run_id : string;
  run_kind : string;
  lane : string;
  subject_id : string option;
  actor : string option;
  status : string;
  started_at : float option;
  elapsed_s : float option;
  selected_slot : string option;
  skill_evidence_state : string option;
  input_json : Yojson.Safe.t option;
  output_json : Yojson.Safe.t option;
  raw_json : Yojson.Safe.t;
}

type exact_lane_run_detail_read =
  | Lane_run_detail_found of exact_lane_run_detail
  | Lane_run_detail_not_found of { run_id : string }
  | Lane_run_detail_ambiguous of { run_id : string; reason : string }
  | Lane_run_detail_changed of { run_id : string }

val decode_exact_lane_run_detail_read :
  Yojson.Safe.t -> (exact_lane_run_detail_read, string) result
(** A snapshot changed while reading the payload needs a new read.
    Missing and ambiguous run IDs retain their separate outcomes. *)

val decode_exact_lane_run_detail :
  Yojson.Safe.t -> (exact_lane_run_detail, string) result

type verifier_run_row = {
  run_id : string;
  kind : [ `Task | `Goal ];
  subject_id : string;
  actor : string option;
  status : string;
  started_at : float option;
  elapsed_s : float option;
  evaluator_runtime : string option;
  detail : string option;
}

type verifier_runs_snapshot = {
  generated_at : string;
  count : int;
  runs : verifier_run_row list;
}

val decode_verification_runs :
  Yojson.Safe.t -> (verifier_runs_snapshot, string) result
val decode_goal_verification_runs :
  Yojson.Safe.t -> (verifier_runs_snapshot, string) result

type addon_declaration_document = {
  file_name : string;
  source_path : string;
  source_text : string;
  source_revision : string;
  desired_revision : string option;
  valid : bool;
  messages : string list;
}

val encode_addon_declaration_save :
  mode:[ `Create | `Save ] ->
  file_name:string ->
  source_text:string ->
  expected_source_revision:string option ->
  Yojson.Safe.t

val decode_addon_declaration_document :
  Yojson.Safe.t -> (addon_declaration_document, string) result

val encode_addon_evidence :
  instance_id:string ->
  row_ids:string list ->
  ?keeper_name:string ->
  ?broadcast:bool ->
  ?request_id:string ->
  unit ->
  Yojson.Safe.t

type addon_action_receipt = {
  instance_id : string;
  request_id : string;
  state : string;
  detail : string option;
  result_json : Yojson.Safe.t option;
}

val decode_addon_action_receipt :
  Yojson.Safe.t -> (addon_action_receipt, string) result

type addon_slice_snapshot = {
  raw_json : Yojson.Safe.t;
  row_count : int;
  summary_lines : string list;
}

val decode_addon_slice : Yojson.Safe.t -> (addon_slice_snapshot, string) result

type addon_operator_mode =
  | Operator_describe
  | Operator_invoke of Yojson.Safe.t

val encode_addon_operator :
  instance_id:string ->
  expected_incarnation:string ->
  mode:addon_operator_mode ->
  Yojson.Safe.t

type browser_scene_node_summary = {
  node_id : string;
  kind : string;
  tag : string;
  text : string;
  clickable : bool;
  editable : bool;
}

type browser_scene_snapshot = {
  document_id : string;
  tab_id : int option;
  url : string;
  title : string;
  width : float;
  height : float;
  scroll_x : float;
  scroll_y : float;
  view : string;
  truncated : bool;
  elapsed_ms : float option;
  nodes : browser_scene_node_summary list;
}

val encode_browser_scene_request :
  client_id:string -> tab_id:int -> view:[ `Content | `Regions ] -> Yojson.Safe.t

val decode_browser_scene_response :
  Yojson.Safe.t -> (browser_scene_snapshot, string) result

type browser_screenshot_meta = {
  tab_id : int;
  url : string;
  title : string;
  mime_type : string;
  base64_bytes : int;
  elapsed_ms : float option;
}

val encode_browser_screenshot_request :
  client_id:string -> tab_id:int -> Yojson.Safe.t

val decode_browser_screenshot_response :
  Yojson.Safe.t -> (browser_screenshot_meta, string) result

val encode_browser_interact_request :
  client_id:string ->
  tab_id:int ->
  ?expected_url:string ->
  action:string ->
  ?selector:string ->
  ?text:string ->
  ?x:int ->
  ?y:int ->
  unit ->
  Yojson.Safe.t

type browser_op_receipt = {
  ok : bool;
  summary : string;
  data_json : Yojson.Safe.t option;
  error : string option;
}

val decode_browser_op_receipt :
  Yojson.Safe.t -> (browser_op_receipt, string) result

type window_label_kind =
  | Window_label_session
  | Window_label_weekly
  | Window_label_daily
  | Window_label_monthly
  | Window_label_other of string

val classify_window_provider_label : string -> window_label_kind

type setup_support_kind =
  | Setup_unsupported
  | Setup_supported of string

val classify_setup_support : string -> setup_support_kind

