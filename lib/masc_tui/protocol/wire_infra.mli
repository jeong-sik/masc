(** Infrastructure wire codecs: Unified Sandboxes (GraphQL [Query.sandboxes] and
    [Query.keeperSandbox] — microVM guests +
    [remote_ssh] pools + Docker/host volume GC + tool failure breakdown),
    Repositories & Read-Only Git/Keeper Diffs, and Unified Activity & System
    Logs. *)

open Masc_tui_core

val infra_sandboxes_path : string
val infra_sandbox_keeper_path : keeper:string -> string
val repositories_path : string
val repositories_read_path : string
val repository_detail_path : repo_id:string -> string
val repository_activity_path : repo_id:string -> string
(** [GET /api/v1/ide/repository-activity] for the last 24 hours. *)
val system_logs_path : ?limit:int -> ?level:string -> unit -> string
val system_logs_stream_path : ?since_seq:int -> unit -> string
val activity_events_path : string
(** The newest 200 events, the server's own page. *)

val keeper_runtime_trace_path : keeper:string -> ?limit:int -> unit -> string

type workspace_scope =
  | Ws_project
  | Ws_repo of string
  | Ws_keeper of string

val equal_workspace_scope : workspace_scope -> workspace_scope -> bool
val workspace_scope_label : workspace_scope -> string
val workspace_children_path :
  scope:workspace_scope -> path:string -> ?limit:int -> unit -> string
val workspace_files_path :
  scope:workspace_scope -> ?path:string -> unit -> string
val workspace_search_path :
  scope:workspace_scope ->
  ?path:string ->
  query:string ->
  ?ignore_case:bool ->
  unit ->
  string
val workspace_file_path : scope:workspace_scope -> path:string -> unit -> string
val git_branches_path : scope:workspace_scope -> ?path:string -> unit -> string
val git_worktrees_path : scope:workspace_scope -> ?path:string -> unit -> string
val git_status_path : scope:workspace_scope -> unit -> string
val git_blame_path : scope:workspace_scope -> path:string -> unit -> string

(** What [GET /api/v1/lsp/question] asks a Keeper's language server. *)
type lsp_question = Lsp_definition | Lsp_hover | Lsp_references

val lsp_question_to_string : lsp_question -> string
(** The route's word: [definition], [hover] or [references]. *)

type lsp_request = {
  keeper : string;
      (** The server runs in this Keeper's sandbox, so only a Keeper's tree
          can be asked about. *)
  question : lsp_question;
  path : string;  (** Relative to the Keeper root. *)
  line : int;  (** From 1. *)
  symbol : string;
  occurrence : int;
      (** From 1: which start of [symbol] on the line, counted as the server
          counts them, by substring and not by word. *)
}

(** What one request to the route asks: a question about a name at a
    place, the outline of a whole file (its symbols), or a sandbox-local
    [rg + ctags] symbol lookup ([GET /api/v1/lsp/symbol-lookup]). *)
type lsp_ask =
  | Lsp_at of lsp_request
  | Lsp_outline of { keeper : string; path : string  (** Relative to the Keeper root. *) }
  | Lsp_symbol_lookup of {
      keeper : string;
      symbol : string;
      path : string option;
          (** Optional path relative to the Keeper root; [None] searches the
              whole Keeper sandbox. *)
    }

type lsp_attempt = { request : lsp_ask; generation : int }

val equal_lsp_request : lsp_request -> lsp_request -> bool
val equal_lsp_ask : lsp_ask -> lsp_ask -> bool
val lsp_ask_keeper : lsp_ask -> string

val lsp_question_path : lsp_ask -> string
(** An outline sends [question=symbols] and the path only; a symbol lookup
    routes to [/api/v1/lsp/symbol-lookup]. *)
val git_log_path :
  scope:workspace_scope -> path:string -> ?limit:int -> unit -> string
val git_diff_path : scope:workspace_scope -> path:string -> unit -> string

(** {1 Unified Sandboxes (microVM + Remote SSH + Docker + Host Storage/GC)} *)

type probe_freshness =
  | Probe_fresh of float
  | Probe_warming of float
  | Probe_stale of float
  | Probe_error of { measured_at_unix : float; detail : string }

type socket_status =
  | Socket_present of { path_basename : string option }
  | Socket_absent of { path_basename : string option }
  | Socket_non_socket of { file_kind : string option }
  | Socket_unreadable of { detail : string option }

type shim_parity =
  | Shim_matched of string
  | Shim_mismatch of { shim_identity : string; server_identity : string option }
  | Shim_undeclared
  | Shim_unavailable of string

type volume_status =
  | Volume_declared of string
  | Volume_invalid of string

type sandbox_network_mode =
  | Net_inherit
  | Net_none
  | Net_policy

type tool_coverage = Sandboxes_graphql_t.sandbox_tool_coverage =
  | All_recorded
  | Attributed_only

type tool_absence = Sandboxes_graphql_t.sandbox_tool_absence =
  | Not_requested
  | Read_failed
  | Caller_omitted

type tool_measurement = {
  coverage : tool_coverage;
  calls : int;
  failures : int;
  deferred : int;
  p50_ms : float Observed.t;
  p95_ms : float Observed.t;
  max_ms : float Observed.t;
  failure_classes : Wire_tool_series.failure_classes;
}

type tool_metrics_24h =
  | Tools_measured of tool_measurement
  | Tools_unobserved of tool_absence

val tool_metrics_need_notice : tool_metrics_24h -> bool
(** Failure or missing coverage is independent of the host storage status. *)

type guest_presence = Sandboxes_graphql_t.sandbox_guest_presence
type ssh_binding_state = Sandboxes_graphql_t.sandbox_ssh_binding_state

val guest_presence_name : guest_presence -> string
val ssh_binding_name : ssh_binding_state -> string

type microvm_guest = {
  keeper : string;
  backend : string;
  guest_name : string;
  presence : guest_presence;
  agent_socket : socket_status;
  shim_parity : shim_parity;
  network_mode : sandbox_network_mode;
  cpus : int Observed.t;
  memory_mib : int Observed.t;
  volume : volume_status;
  metrics_24h : tool_metrics_24h;
}

type ssh_reachability =
  | Ssh_probe_pending
  | Ssh_reachable of { rtt_ms : float; measured_at_unix : float }
  | Ssh_unreachable of { detail : string; measured_at_unix : float }

type ssh_account_usage = {
  unix_user : string;
  active_sessions : int Observed.t;
  max_sessions : int;
  keepers : string list;
}

type ssh_keeper_session = {
  keeper : string;
  last_dispatch : Yojson.Safe.t;
  metrics_24h : tool_metrics_24h;
}

type ssh_pool = {
  pool_name : string;
  host : string;
  port : int;
  unix_user : string;
  remote_root : string;
  private_home : bool;
  max_sessions : int;
  active_sessions : int Observed.t;
  reachability : ssh_reachability;
  accounts : ssh_account_usage list;
  keeper_sessions : ssh_keeper_session list;
  metrics_24h : tool_metrics_24h;
}

type ssh_unbound_keeper = {
  keeper : string;
  backend : string;
  binding_state : ssh_binding_state;
  remote_endpoint : string option;
  metrics_24h : tool_metrics_24h;
}

type docker_keeper = {
  keeper : string;
  backend : string;
  network_mode : sandbox_network_mode;
  metrics_24h : tool_metrics_24h;
}

type unobserved_reason = {
  scope : string;
  reason : string;
}

type host_storage_status =
  | Storage_ok
  | Storage_warning
  | Storage_degraded
  | Storage_critical
  | Storage_error of string
  | Storage_unknown of string

(** The server's [health_status] for the disk. *)
type host_storage_health =
  | Disk_healthy
  | Disk_low_space
  | Disk_critical_space
  | Disk_exhausted_enospc
  | Disk_probe_unavailable
  | Disk_health_unknown of string

type host_storage_summary = {
  status : host_storage_status option;
  health : host_storage_health option;
  mounted_on : string option;
  available_bytes : int64 option;
  total_bytes : int64 option;
  used_bytes : int64 option;
  capacity_percent : float option;
  enospc_observations : int;
  probe_error : string option;
}

val parse_host_storage : Yojson.Safe.t -> host_storage_summary option
(** Parse typed host filesystem and ENOSPC exhaustion telemetry from a
    [host_storage] JSON object, or [None] when the payload is absent/untyped. *)

val host_storage_has_recent_enospc : host_storage_summary -> bool
(** [true] while the server's [health_status] is [exhausted_enospc]. The
    server ends that state when its ENOSPC window passes, so an old count
    does not keep the alert. *)

val host_storage_is_alert : host_storage_summary -> bool
(** [true] when the server's status is warning/degraded/critical/error, is a
    value this build does not know or is missing (an unread disk),
    {!host_storage_has_recent_enospc} holds, or a probe error was reported.
    The used share does not decide it: the server judges by free space. *)

val host_storage_is_critical : host_storage_summary -> bool
(** [true] when {!host_storage_has_recent_enospc} holds or the server's status
    is critical/error. *)

type sandboxes_snapshot = {
  probe_state : probe_freshness;
  microvm_declared : int;
  microvm_running : int;
  microvm_sockets_present : int;
  microvm_shim_mismatch : int;
  ssh_pools_count : int;
  ssh_keepers_count : int;
  ssh_unbound_keepers_count : int;
  ssh_active_sessions : int Observed.t;
  ssh_max_sessions : int;
  docker_keepers_count : int;
  microvm_guests : microvm_guest list;
  ssh_pools : ssh_pool list;
  ssh_unbound_keepers : ssh_unbound_keeper list;
  docker_keepers : docker_keeper list;
  fleet_metrics_24h : tool_metrics_24h;
  volume_gc_report : Yojson.Safe.t option;
  host_storage : Yojson.Safe.t option;
  cleanup : Sandboxes_graphql_t.keeper_cleanup;
      (** What the storage cleanup last did for each Keeper, read with the
          fleet. *)
  unobserved_reasons : unobserved_reason list;
}

val host_storage_of_snapshot : sandboxes_snapshot -> host_storage_summary option
(** Extract typed {!host_storage_summary} from [snap.host_storage]. *)

type keeper_sandbox_detail =
  | Sandbox_microvm of microvm_guest
  | Sandbox_ssh_keeper of {
      session : ssh_keeper_session;
      pool : ssh_pool;
    }
  | Sandbox_ssh_unbound of ssh_unbound_keeper
  | Sandbox_docker of docker_keeper

val sandbox_keeper : keeper_sandbox_detail -> string
(** The Keeper identified by the detail row, including the SSH session. *)

type keeper_sandbox_response = {
  keeper : string;
  probe_state : probe_freshness option;
  sandbox : keeper_sandbox_detail;
}

type sandboxes_fleet_read =
  | Sandboxes_fleet_pending
  | Sandboxes_fleet_ready of sandboxes_snapshot
  | Sandboxes_fleet_unavailable of { message : string }

type keeper_sandbox_read =
  | Keeper_sandbox_found of keeper_sandbox_response
  | Keeper_sandbox_pending of { keeper : string; message : string }
  | Keeper_sandbox_not_found of { keeper : string; message : string }
  | Keeper_sandbox_invalid_name of { keeper : string; message : string }
  | Keeper_sandbox_unavailable of { message : string }

val decode_sandboxes_fleet_read :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (sandboxes_fleet_read, string) result

val decode_sandboxes_snapshot :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (sandboxes_snapshot, string) result

val decode_keeper_sandbox_read :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (keeper_sandbox_read, string) result
(** Decode GraphQL [Query.keeperSandbox]. *)

(** {1 Repositories & Read-Only Git / Keeper Diffs} *)

type repo_status =
  | Repo_active
  | Repo_paused
  | Repo_cloning
  | Repo_error of string  (** The server's [error_message]. *)

type repository_pull_row = {
  number : int;
  draft : bool;
  checks : Repositories_graphql_t.pull_check_state;
  review : Repositories_graphql_t.pull_review_state;
  mergeable : Repositories_graphql_t.pull_mergeable;
  author : string option;
  keeper : string option;
  title : string option;
  head_review : Repositories_graphql_t.pull_head_review;
  head_approved : bool option;
}

type repository_pulls_state =
  | Pulls_not_read
  | Pulls_not_github
  | Pulls_read of { pulls : repository_pull_row list; undecodable : int }
  | Pulls_failed of string  (** The line the screen shows. *)

type repository = {
  id : string;
  name : string;
  url : string;
      (** Blank, like the folder, for a row that the server could not read. *)
  resolved_local_path : string;
      (** The absolute checkout path the server resolved against its base
          path. *)
  default_branch : string option;
      (** As the checkout names it. [None] where it names none. *)
  status : repo_status;
  keepers : string list;
  auto_sync : bool;
  pulls : repository_pulls_state;
}

val encode_repo_add : url:string -> Yojson.Safe.t

val decode_repo_add : url:string -> Yojson.Safe.t -> (string, string) result
(** Checks the registered resource against the requested URL. The id, which
    the server chooses. *)

type repository_list = {
  repositories : repository list;
  reader_problem : string option;
      (** The line the screen shows when the pull request reader reads
          nothing. *)
  repositories_error : string option;
      (** Why the pull requests are from an earlier reading. *)
}

val decode_repositories : Yojson.Safe.t -> (repository_list, string) result

val pull_states_text : repository_pull_row -> string
(** The checks, the review and the merge state of a pull request, as in
    ["passing/approved/mergeable"]. *)

(** {2 Repository activity}

    One row per logged file-writing tool call, as
    [Keeper_tool_call_file_change.to_json] writes it. The server keeps the
    rows whose target is a file in the asked repository. *)

type line_range = {
  start_line : int;
  end_line : int;
}
(** 1-based, inclusive. *)

type edit_occurrence = {
  old_range : line_range;
  new_range : line_range option;  (** [None] when the edit deleted the text. *)
}

(** The producer's record of the lines a completed change touched. *)
type line_evidence =
  | Edit_ranges of edit_occurrence list  (** One per replaced occurrence. *)
  | Edit_ranges_omitted
      (** More occurrences than the producer records ranges for. *)
  | Write_range of line_range option
      (** The written body's lines; [None] for an empty body. *)

type change_kind =
  | Change_edit of {
      before : string;
      after : string;
      replace_all : bool;
    }
  | Change_write of { content : string }  (** The whole file body. *)
  | Change_insert of {
      line : int;  (** The line the text went above. *)
      text : string;
    }
  | Change_from_host
  | Change_materialize of { sha256 : string }
      (** A blob written into the file; the row names the blob, not its
          text. *)

type file_change = {
  path : string;  (** Relative to the repository root. *)
  keeper : string;
  turn_ref : string option;
      (** Canonical [<trace_id>#<absolute_turn>] join key into the Keeper's
          causal waterfall; [None] when absent or null on the row. *)
  change : change_kind;
  line_evidence : line_evidence option;
      (** [None] on rows logged before the producer recorded it. *)
  succeeded : bool;
      (** A failed or deferred call is still listed: it is a change the keeper
          attempted. *)
}

type repository_activity = {
  window_hours : float;
  changes : file_change list;
  incomplete : int;
      (** Calls in this repository whose row could not be read: over the
          log's inline budget, or malformed. *)
  unattributed : int;
      (** Unreadable calls anywhere in the fleet whose target is unknown. *)
}

val decode_repository_activity :
  repo_id:string -> Yojson.Safe.t -> (repository_activity, string) result
(** Rejects an answer for another repository and a change whose location is
    not this repository. *)

type line_counts = {
  added : int option;
  removed : int option;
}
(** [None] where the row does not determine the count. *)

val file_change_line_counts : file_change -> line_counts
(** Exact counts only. An edit with ranges counts the lines its replaced text
    ([old_range]) and its replacement ([new_range]) occupy. A write with a
    range counts the body's lines; what it replaced is not in the row. An
    insert is one line added. A failed call, an edit or write without ranges,
    and a materialized blob count nothing. *)

(** {1 Unified Activity & System Logs} *)

type log_level =
  | Log_debug
  | Log_info
  | Log_warn
  | Log_error

val equal_log_level : log_level -> log_level -> bool

type system_log_entry = {
  seq : int;
  ts : string;
  level : log_level;
  source : string;
  module_name : string;
  message : string;
  keeper : string option;
  turn_id : int option;
  category : string option;
  details : Yojson.Safe.t;
}

val log_level_to_string : log_level -> string
val decode_system_log_snapshot : Yojson.Safe.t -> (system_log_entry list, string) result

type system_log_frame = { reset : bool; entries : system_log_entry list }
(** One [/api/v1/dashboard/logs/stream] frame, entries newest first. [reset]
    asks the client to replace its list with this page: the stream had no
    cursor, the ring evicted entries the client never got, more entries
    matched than one page, or the cursor came from an earlier server run. *)

val decode_system_log_frame : Yojson.Safe.t -> (system_log_frame, string) result

(** {1 Wave 3: Activity Backfill, Runtime Trace, Workspace Code Browser & Git} *)

type activity_event_item = {
  seq : int;
  ts_ms : int;
  ts_iso : string;
  kind : Activity_event_kind.t;
  actor_id : string option;
  actor_kind : string option;
  subject_id : string option;
  tags : string list;
  payload : Yojson.Safe.t;
}

val decode_activity_events_page :
  Yojson.Safe.t -> (activity_event_item list, string) result

type runtime_trace_snapshot = {
  keeper : string;
  trace_id : string;
  turn_id : int option;
  health : string;
  stale_reason : string option;
  manifest_returned_rows : int;
  receipt_returned_rows : int;
  raw : Yojson.Safe.t;
}

val decode_runtime_trace :
  Yojson.Safe.t -> (runtime_trace_snapshot, string) result

type workspace_tree_node = {
  path : string;
  label : string;
  depth : int;
  parent : string;
  has_children : bool;
}

type workspace_files_catalog = {
  root : string;
  files : string list;
}

type workspace_search_match = {
  path : string;
  line : int;
  text : string;
}

type workspace_search_result = {
  root : string;
  query : string;
  matches : workspace_search_match list;
  truncated : bool;
}

type workspace_file_content = {
  path : string;
  content : string;
  revision : string;
}

type git_branch_entry = {
  name : string;
  current : bool;
  upstream_name : string option;
  ahead : int option;
  behind : int option;
  commit_epoch : int;
  subject : string;
}

type git_worktree_entry = {
  name : string;
  main : bool;
  head : string option;
  state : string;
  branch : string option;
  locked : bool;
  prunable : bool;
}

type git_status_change = {
  path : string;
  staged : bool;
  unstaged : bool;
  untracked : bool;
  conflicted : bool;
}

type git_status_snapshot = {
  head : string option;
  upstream : string option;
  total : int;
  changes : git_status_change list;
}

type git_line_origin =
  | Committed_lines of { hash : string; author : string; authored_at : string }
  | Uncommitted_lines

type git_blame_entry = {
  file_path : string;
  line_start : int;
  line_end : int;
  origin : git_line_origin;
}

type git_log_commit = {
  hash : string;
  timestamp_ms : int;
  author : string;
  subject : string;
}

type git_diff_line = {
  kind : [ `Add | `Delete | `Context ];
  old_line : int option;
  new_line : int option;
  text : string;
}

type git_diff_hunk = {
  old_start : int;
  old_count : int;
  new_start : int;
  new_count : int;
  section : string option;
}

type git_diff_row =
  | Hunk of git_diff_hunk
  | Line of git_diff_line

type git_no_hunk_change =
  | File_added
  | File_deleted
  | Mode_changed of { old_mode : string; new_mode : string }
  | Binary_changed

type git_diff_snapshot = {
  has_changes : bool;
  rows : git_diff_row list;
  no_hunk_change : git_no_hunk_change option;
}

val decode_workspace_children :
  Yojson.Safe.t -> (workspace_tree_node list, string) result
val decode_workspace_files :
  Yojson.Safe.t -> (workspace_files_catalog, string) result
val decode_workspace_search :
  Yojson.Safe.t -> (workspace_search_result, string) result
val decode_workspace_file :
  path:string -> Yojson.Safe.t -> (workspace_file_content, string) result
val decode_git_branches :
  Yojson.Safe.t -> (git_branch_entry list, string) result
val decode_git_worktrees :
  Yojson.Safe.t -> (git_worktree_entry list, string) result
val decode_git_status : Yojson.Safe.t -> (git_status_snapshot, string) result
val decode_git_blame : Yojson.Safe.t -> (git_blame_entry list, string) result

type lsp_location = {
  path : string;
      (** Relative to the Keeper root when [in_workspace], else as the
          server's side spells it. *)
  in_workspace : bool;
  line : int;  (** From 1. *)
  character : int;  (** From 1. *)
}

(** The LSP SymbolKind, by the route's word for it. [Symbol_other] keeps the
    number of a kind the route does not name. *)
type lsp_symbol_kind =
  | Symbol_file
  | Symbol_module
  | Symbol_namespace
  | Symbol_package
  | Symbol_class
  | Symbol_method
  | Symbol_property
  | Symbol_field
  | Symbol_constructor
  | Symbol_enum
  | Symbol_interface
  | Symbol_function
  | Symbol_variable
  | Symbol_constant
  | Symbol_string
  | Symbol_number
  | Symbol_boolean
  | Symbol_array
  | Symbol_object
  | Symbol_key
  | Symbol_null
  | Symbol_enum_member
  | Symbol_struct
  | Symbol_event
  | Symbol_operator
  | Symbol_type_parameter
  | Symbol_other of int

type lsp_symbol = {
  name : string;
  kind : lsp_symbol_kind;
  detail : string option;
  line : int;  (** From 1: where the name is, the place to jump to. *)
  character : int;  (** From 1. *)
  end_line : int;  (** From 1: the last line of the whole symbol. *)
  children : lsp_symbol list;  (** Empty when the server answered a flat list. *)
}

type symbol_lookup_definition = {
  path : string;  (** Relative to the Keeper root. *)
  line : int;  (** From 1. *)
  declaration : string option;
  comment : string option;
}

type symbol_lookup_other_places = {
  path : string;  (** Relative to the Keeper root. *)
  lines : int list;  (** 1-based line numbers. *)
}

type symbol_lookup_result = {
  symbol : string;
  path : string option;
  definitions : symbol_lookup_definition list;
  other_places : symbol_lookup_other_places list;
  truncated : bool;
  definitions_complete : bool;
  notes : string list;
}

type lsp_answer =
  | Lsp_locations of lsp_location list
  | Lsp_hover_text of string option  (** [None]: the server had nothing to say. *)
  | Lsp_symbols of lsp_symbol list  (** [[]]: the server found none. *)
  | Lsp_symbol_lookup_result of symbol_lookup_result

val decode_lsp_answer : Yojson.Safe.t -> (lsp_answer, string) result
(** The [data] of an [{ok; data}] answer: [symbols] for an outline,
    [locations], or [text] for hover. A symbol kind the route does not name
    is an [Error]. *)

val decode_symbol_lookup_answer : Yojson.Safe.t -> (lsp_answer, string) result
(** Strictly decode [GET /api/v1/lsp/symbol-lookup]'s [{ok; data}] answer. *)
val decode_git_log : Yojson.Safe.t -> (git_log_commit list, string) result
val decode_git_diff : Yojson.Safe.t -> (git_diff_snapshot, string) result

(** {1 Per-Repo Git Observation} *)

type repo_git_status =
  | Worktree_clean
  | Worktree_changed of { changed_files : int; conflicted_files : int }
  | Worktree_unavailable of string

type repo_sync_currency =
  | Compared_with_ref of { target_ref : string; behind : int; ahead : int }
  | Comparison_unavailable of { target_ref : string; error : string }

type repository_observation = {
  repo_id : string;
  git_status : repo_git_status;
  sync_currency : repo_sync_currency;
}

val decode_repository_observation :
  repo_id:string -> Yojson.Safe.t -> (repository_observation, string) result
(** Accept only the requested repository's observation. An explicit Git
    failure is displayable alongside the other probe. Incomplete counts,
    unknown states and inconsistent summaries fail the read. The comparison
    is against the fetched reference, with no claim of remote freshness. *)
