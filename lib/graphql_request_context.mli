(** What one GraphQL request carries: the workspace, the caller, the injected readers, the reads it keeps, and the snapshots its answer came from. *)

open Graphql_goal_activity

type keeper_group_row = Keeper_types_profile.keeper_group = {
  group_name : string option;
  keepers : string list;
}

type keeper_groups_snapshot = {
  groups : keeper_group_row list;
  configured_keeper_names : string list;
}

type memoized_goals = {
  mg_goals : Goal_store.goal list;
  mg_by_id : Goal_store.goal Map.Make(String).t;
}

type memoized_verification_runs = {
  mvr_runs : Verification_run_registry.run list;
  mvr_by_id : Verification_run_registry.run Map.Make(String).t;
}

type memoized_goal_verification_runs = {
  mgvr_rows : Goal_verification_run_registry.row list;
  mgvr_reviews_by_id : Goal_verification_run_registry.run Map.Make(String).t;
}

type memoized_lane_runs = {
  mlr_generated_at : string;
  mlr_exact_runs : Exact_lane_run_registry.run list;
  mlr_verification_runs : Verification_run_registry.run list;
  mlr_goal_verification_runs : Goal_verification_run_registry.run list;
  mlr_details : (string, Retained_lane_runs.lookup_result) Hashtbl.t;
}

type memoized_keeper_groups = {
  mkg_snapshot : keeper_groups_snapshot;
  mkg_named : keeper_group_row Map.Make(String).t;
  mkg_ungrouped : keeper_group_row option;
  mkg_by_keeper : keeper_group_row Map.Make(String).t;
}

val memo_load_observer : (string -> unit) option Atomic.t

val observe_memo_load : string -> unit

val memoize : string -> 'a option ref -> (unit -> 'a) -> 'a

type backing_cache_stamp =
  | Stamp_planning of { base_path : string; gen : int; entry_id : int }
  | Stamp_workspace_memory_ledger of {
      base_path : string;
      gen : int;
      entry_id : int;
    }
  | Stamp_workspace_memory_context of {
      base_path : string;
      gen : int;
      entry_id : int;
    }
  | Stamp_harness_health of {
      base_path : string;
      since : string option;
      until : string option;
      gen : int;
      entry_id : int;
    }

val next_backing_entry_id : unit -> int

type live_ctx = {
  workspace_config : Workspace_utils.config;
  candle_request : Graphql_candle.request;
  caller : Auth_gate.authenticated;
  (* The cost window over the workspace's Keepers, for a window the caller
     named in minutes. [None] when the entry point did not supply one; a field
     that reads it then fails instead of answering no Keepers. The reader
     refuses a window outside its range. *)
  keeper_costs :
    (window_minutes:int -> (Keeper_cost_view.t, string) result) option;
  (* The runtime reachability probe the server's probe loop last found, and how
     a read stands against it. [None] when the entry point did not supply one;
     a field that reads it then fails instead of answering no runtimes. [force]
     asks the loop for a new probe and still answers the value it has. *)
  runtime_probe : (force:bool -> Runtime_probe_view.envelope) option;
  (* The tool-call series for the last [since_hours] hours in buckets of
     [width], optionally shifted to [utc_offset_min] and filtered to
     [tool_name]. [None] when the entry point did not supply one; a field that
     reads it then fails instead of answering an empty series. *)
  tool_series :
    (since_hours:float ->
     width:Tool_metrics_series.width ->
     ?utc_offset_min:int ->
     ?tool_name:string ->
     unit ->
     (Tool_metrics_series.t, string) result)
    option;
  (* The per-model inference metrics for the last [window_minutes] minutes in
     buckets of [bucket_minutes], refused when either is out of bounds. [None]
     when the entry point did not supply one; a field that reads it then fails
     instead of answering no models. *)
  models_metrics :
    (window_minutes:int ->
     bucket_minutes:int ->
     (Model_inference_metrics.aggregate, string) result)
    option;
  (* Whether the caller may read one Keeper's private records. [None] when the
     entry point did not supply a judge; a field that lists per-Keeper rows
     then fails instead of listing every Keeper's. *)
  reads_keeper : (string -> bool) option;
  (* The Keeper census with waiting summaries that [Query.keeperTurns] and
     [Keeper.activeTurn] read. *)
  keeper_turn_census :
    Workspace.config ->
    (Server_keeper_waiting_inventory.turns_waiting, string) result;
  (* The Board reader of the caller: which posts the caller may read. [None]
     when the entry point did not supply one; a field that reads the Board
     then fails instead of reading it as anyone. *)
  board_reader : Masc_board_handlers.Board_access.reader option;
  (* Whether the caller may read one stored attachment. [None] when the entry
     point did not supply a judge; reading an attachment then fails. *)
  reads_attachment : (Attachment_store.t -> Attachment_store.meta -> bool) option;
  (* The authorization state the request was judged against. [None] when the
     entry point did not supply it; a field that reads a person's own records
     from it then fails instead of reading no records. *)
  authz_state : Authz_state.t option;
  observer_instance_id : string;
  sandbox_request : Graphql_sandboxes.fleet_request;
  criterion_review_lookup : (Goal_store.goal -> Graphql_goal_ledgers.criterion_review_view) Lazy.t;
  verification_lookup :
    (Goal_store.goal -> (Graphql_goal_ledgers.verification_record_view, string) result) Lazy.t;
  pending_approvals_lookup :
    (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result
    Lazy.t;
  runtime_tools_usage_request : Graphql_runtime_tools_usage.request Lazy.t;
  lane_addons_request : Graphql_lane_addons.request;
  goal_links_lookup : (Graphql_goal_ledgers.goal_links_table, string) result Lazy.t;
  goal_activity_lookup : (Goal_store.goal -> goal_activity_view, string) result Lazy.t;
  measurement_lookup : (Goal_measurement.t list, string) result Lazy.t;
  goals_cache : (memoized_goals, Goal_store.unavailable) result option ref;
  tasks_cache : (Graphql_goal_ledgers.memoized_tasks, string) result option ref;
  task_goal_map_cache :
    (string list Workspace_goal_index.Task_id_map.t, string) result option ref;
  verification_rocq_cache : (Graphql_rocq.snapshot, string) result option ref;
  verification_runs_cache : memoized_verification_runs option ref;
  goal_verification_runs_cache : memoized_goal_verification_runs option ref;
  lane_runs_cache : memoized_lane_runs option ref;
  keeper_groups_cache : memoized_keeper_groups option ref;
  keeper_reader_cache : Graphql_keepers.keeper_reader option ref;
  entity_edge_resolutions : int ref;
  response_cache_stamps : backing_cache_stamp list ref;
  response_cache_taint : bool ref;
}

val record_backing_stamp : live_ctx -> backing_cache_stamp -> unit

val taint_response_cache : live_ctx -> unit

type ctx =
  | Introspection_only
  | Live of live_ctx

val make_live_ctx :
  config:Workspace_utils.config -> caller:Auth_gate.authenticated ->
  ?keeper_costs:(window_minutes:int -> (Keeper_cost_view.t, string) result) ->
  ?runtime_probe:(force:bool -> Runtime_probe_view.envelope) ->
  ?tool_series:(since_hours:float -> width:Tool_metrics_series.width -> ?utc_offset_min:int -> ?tool_name:string -> unit -> (Tool_metrics_series.t, string) result) ->
  ?models_metrics:(window_minutes:int -> bucket_minutes:int -> (Model_inference_metrics.aggregate, string) result) ->
  ?reads_keeper:(string -> bool) ->
  ?keeper_turn_census:(Workspace.config -> (Server_keeper_waiting_inventory.turns_waiting, string) result) ->
  ?board_reader:Masc_board_handlers.Board_access.reader ->
  ?reads_attachment:(Attachment_store.t -> Attachment_store.meta -> bool) ->
  ?authz_state:Authz_state.t -> ?observer_instance_id:string -> unit -> ctx

val consume_entity_edge_budget : live_ctx -> int -> (unit, Gql_field_error.t) result

val load_goals_memoized : live_ctx -> (memoized_goals, Goal_store.unavailable) result

val load_tasks_memoized : live_ctx -> (Graphql_goal_ledgers.memoized_tasks, string) result

val load_task_goal_map_memoized :
  live_ctx -> (string list Workspace_goal_index.Task_id_map.t, string) result

val load_verification_runs_memoized : live_ctx -> memoized_verification_runs

val load_goal_verification_runs_memoized : live_ctx -> memoized_goal_verification_runs

val retained_review_run :
  live_ctx -> run_id:Map.Make(String).key -> Goal_verification_run_registry.run option

val load_keeper_groups_memoized : live_ctx -> memoized_keeper_groups

val keepers_reader : live_ctx -> Graphql_keepers.authorized

val require_live : ctx -> live_ctx
