module StringMap = Map.Make (String)
open Graphql_goal_activity

type keeper_group_row = Keeper_types_profile.keeper_group = {
  group_name : string option;
  keepers : string list;
}

type keeper_groups_snapshot = {
  groups : keeper_group_row list;
  configured_keeper_names : string list;
}

let load_keeper_groups_snapshot (config : Workspace_utils.config) :
    keeper_groups_snapshot =
  let snapshot =
    Keeper_types_profile.read_keeper_profile_snapshot ~base_path:config.base_path
  in
  let configured_keeper_names =
    (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list)
  in
  let groups =
    Keeper_types_profile.snapshot_keeper_groups snapshot
      configured_keeper_names
  in
  { groups; configured_keeper_names }

type memoized_goals = {
  mg_goals : Goal_store.goal list;
  mg_by_id : Goal_store.goal StringMap.t;
}

type memoized_verification_runs = {
  mvr_runs : Verification_run_registry.run list;
  mvr_by_id : Verification_run_registry.run StringMap.t;
}

type memoized_goal_verification_runs = {
  mgvr_reviews : Goal_verification_run_registry.run list;
  mgvr_reviews_by_id : Goal_verification_run_registry.run StringMap.t;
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
  mkg_named : keeper_group_row StringMap.t;
  mkg_ungrouped : keeper_group_row option;
  mkg_by_keeper : keeper_group_row StringMap.t;
}

let memo_load_observer : (string -> unit) option Atomic.t = Atomic.make None

let observe_memo_load label =
  Option.iter (fun observe -> observe label) (Atomic.get memo_load_observer)

let memoize (label : string) (slot : 'a option ref) (f : unit -> 'a) : 'a =
  match !slot with
  | Some v -> v
  | None ->
      observe_memo_load label;
      let v = f () in
      slot := Some v;
      v

type backing_cache_stamp =
  | Stamp_planning of { base_path : string; gen : int; entry_id : int }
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

let backing_entry_id_counter : int Atomic.t = Atomic.make 1

let next_backing_entry_id () = Atomic.fetch_and_add backing_entry_id_counter 1

(* What the entry point of a request gives it besides the workspace and the
   caller. Every reader and judge answers for that caller. *)
type sources = {
  (* The cost window over the workspace's Keepers, for a window the caller
     named in minutes. The reader refuses a window outside its range. *)
  keeper_costs : window_minutes:int -> (Keeper_cost_view.t, string) result;
  (* The tool-call series for the last [since_hours] hours in buckets of
     [width], optionally shifted to [utc_offset_min] and filtered to
     [tool_name]. *)
  tool_series :
    since_hours:float ->
    width:Tool_metrics_series.width ->
    ?utc_offset_min:int ->
    ?tool_name:string ->
    unit ->
    (Tool_metrics_series.t, string) result;
  (* The per-model inference metrics for the last [window_minutes] minutes in
     buckets of [bucket_minutes], refused when either is out of bounds. *)
  models_metrics :
    window_minutes:int ->
    bucket_minutes:int ->
    (Model_inference_metrics.aggregate, string) result;
  (* Whether the caller may read one Keeper's private records. *)
  reads_keeper : string -> bool;
  (* The Keeper census with waiting summaries that [Query.keeperTurns] and
     [Keeper.activeTurn] read. *)
  keeper_turn_census :
    caller:Keeper_access.caller ->
    Workspace.config ->
    (Server_keeper_waiting_inventory.turns_waiting, string) result;
  (* The Board reader of the caller: which posts the caller may read. *)
  board_reader : Masc_board_handlers.Board_access.reader;
  (* Whether the caller may read one stored attachment. *)
  reads_attachment :
    Attachment_store.t ->
    Attachment_store.meta ->
    (bool, Attachment_store.get_error) result;
  (* Asks the curator of a workspace to sort the shared memory again. *)
  refresh_curator : base_path:string -> Workspace_memory_refresh.t;
  (* The authorization state the request was judged against. *)
  authz_state : Authz_state.t;
  (* The captured workspace scope instance
     ([Server_observer_instance.id]). *)
  observer_instance_id : string;
  (* A representation the client explicitly accepts, independent of its
     identity, version, authorization and query document. *)
  include_addon_start_wait : bool;
  include_input_prompt_link : bool;
  include_turn_evidence : bool;
}

type live_ctx = {
  workspace_config : Workspace_utils.config;
  candle_request : Graphql_candle.request;
  caller : Auth_gate.authenticated;
  sources : sources;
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
  verification_page :
    Verification_requests_page.question -> (Verification_requests_page.page, string) result;
  runtime_metrics : unit -> float * Model_inference_metrics.runtime_history;
  tool_quality :
    Dashboard_http_tool_quality.sampling ->
    (Dashboard_http_tool_quality.Summary.t, Gql_field_error.t) result;
  board_post_memories : unit -> (Graphql_board_post_memories.t, string) result;
  keeper_memory_health : unit -> Keeper_memory_health.row list;
  entity_edge_resolutions : int ref;
  response_cache_stamps : backing_cache_stamp list ref;
  response_cache_taint : bool ref;
}

let record_backing_stamp (live : live_ctx) (stamp : backing_cache_stamp) =
  live.response_cache_stamps := stamp :: !(live.response_cache_stamps)

let taint_response_cache (live : live_ctx) =
  live.response_cache_taint := true

type ctx =
  | Introspection_only
  | Live of { mutable live : live_ctx; start_over : unit -> live_ctx }

(* One request asks a question twice: before its pool job and in it. *)
let answer_each_once read =
  let answers = ref [] in
  fun question ->
    match List.assoc_opt question !answers with
    | Some answer -> answer
    | None ->
        let answer = read question in
        answers := (question, answer) :: !answers;
        answer

let make_live_ctx ~(config : Workspace_utils.config) ~caller ~sources =
  let entity_edge_resolutions = ref 0 in
  let response_cache_stamps = ref [] in
  let response_cache_taint = ref false in
  let start_over () =
    let models_metrics =
      answer_each_once (fun (window_minutes, bucket_minutes) ->
        sources.models_metrics ~window_minutes ~bucket_minutes)
    in
    let keeper_costs =
      answer_each_once (fun window_minutes ->
        Result.map
          (fun (view : Keeper_cost_view.t) ->
            { view with
              keepers =
                List.filter
                  (fun (row : Keeper_cost_view.keeper_row) ->
                    sources.reads_keeper row.keeper_name)
                  view.keepers
            })
          (sources.keeper_costs ~window_minutes))
    in
    let tool_series =
      answer_each_once (fun (since_hours, width, utc_offset_min, tool_name) ->
        sources.tool_series ~since_hours ~width ?utc_offset_min ?tool_name ())
    in
    let tasks_cache = ref None in
    let load_tasks () =
      memoize "tasks" tasks_cache (fun () -> Graphql_goal_ledgers.load_tasks_uncached config)
    in
    let pending_approvals_lookup =
      lazy
        (Keeper_approval_queue.list_pending_dashboard_json_for_workspace
           ~base_path:config.base_path)
    in
    let goal_links_lookup =
      lazy (Graphql_goal_ledgers.project_goal_links config pending_approvals_lookup load_tasks)
    in
    let goal_activity_lookup =
      lazy (Graphql_goal_ledgers.project_goal_activity config goal_links_lookup)
    in
    {
      workspace_config = config;
      candle_request = Graphql_candle.create_request config;
      caller;
      sources =
        { sources with
          models_metrics =
            (fun ~window_minutes ~bucket_minutes ->
              models_metrics (window_minutes, bucket_minutes))
        ; keeper_costs = (fun ~window_minutes -> keeper_costs window_minutes)
        ; tool_series =
            (fun ~since_hours ~width ?utc_offset_min ?tool_name () ->
              tool_series (since_hours, width, utc_offset_min, tool_name))
        };
      sandbox_request = Graphql_sandboxes.create_request ~base_path:config.base_path;
      criterion_review_lookup =
        lazy
          (Graphql_goal_ledgers.project_criterion_review
             (Domain_pool_ref.submit_io_or_inline
                ~name:"Graphql_api.load_criterion_review" (fun () ->
                  Goal_criterion_review.load config)));
      verification_lookup = lazy (Graphql_goal_ledgers.project_verification config);
      pending_approvals_lookup;
      runtime_tools_usage_request = lazy (Graphql_runtime_tools_usage.create_request config);
      lane_addons_request = Graphql_lane_addons.create_request config;
      goal_links_lookup;
      goal_activity_lookup;
      measurement_lookup = lazy (Goal_measurement.load config);
      goals_cache = ref None;
      tasks_cache;
      task_goal_map_cache = ref None;
      verification_rocq_cache = ref None;
      verification_runs_cache = ref None;
      goal_verification_runs_cache = ref None;
      lane_runs_cache = ref None;
      keeper_groups_cache = ref None;
      keeper_reader_cache = ref None;
      verification_page = answer_each_once (Verification_requests_page.answer ~config);
      runtime_metrics =
        answer_each_once (fun () ->
          Runtime_metrics_history.history_now ~base_path:config.base_path);
      tool_quality = answer_each_once Graphql_tool_quality_cache.read;
      board_post_memories =
        answer_each_once (fun () ->
          (* Decodes the memory snapshot of every Keeper the caller may read. *)
          Domain_pool_ref.submit_cpu_or_inline ~name:"Graphql_api.board_post_memories" (fun () ->
            Graphql_board_post_memories.read ~base_path:config.base_path
              ~reads_keeper:sources.reads_keeper ~reader:sources.board_reader));
      keeper_memory_health =
        answer_each_once (fun () ->
          Domain_pool_ref.submit_cpu_or_inline ~name:"Graphql_api.keeper_memory_health"
            (fun () -> Keeper_memory_health.read_fleet ~base_path:config.base_path)
          (* The names come from the read itself, so each is judged after it. *)
          |> List.filter (fun (row : Keeper_memory_health.row) ->
            sources.reads_keeper row.health.keeper_id));
      entity_edge_resolutions;
      response_cache_stamps;
      response_cache_taint;
    }
  in
  Live { live = start_over (); start_over }

let forget_reads = function
  | Introspection_only -> ()
  | Live request -> request.live <- request.start_over ()

let max_entity_edge_resolutions = 2000

let consume_entity_edge_budget (live : live_ctx) (count : int) :
    (unit, Gql_field_error.t) result =
  let charge = max 1 count in
  let next = !(live.entity_edge_resolutions) + charge in
  if next > max_entity_edge_resolutions then
    Error
      (Gql_field_error.Failed
         (Printf.sprintf
            "GraphQL entity edge resolution limit exceeded (max %d per request)"
            max_entity_edge_resolutions))
  else (
    live.entity_edge_resolutions := next;
    Ok ())

let load_goals_memoized (live : live_ctx) :
    (memoized_goals, Goal_store.unavailable) result =
  memoize "goals" live.goals_cache (fun () ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Result.map
            (fun mg_goals ->
              let mg_by_id =
                List.fold_left
                  (fun acc (g : Goal_store.goal) -> StringMap.add g.id g acc)
                  StringMap.empty mg_goals
              in
              { mg_goals; mg_by_id })
            (Goal_store.list_goals_result live.workspace_config ())))

let load_tasks_memoized (live : live_ctx) : (Graphql_goal_ledgers.memoized_tasks, string) result =
  memoize "tasks" live.tasks_cache (fun () ->
      Graphql_goal_ledgers.load_tasks_uncached live.workspace_config)

let load_task_goal_map_memoized (live : live_ctx) :
    (string list Workspace_goal_index.Task_id_map.t, string) result =
  memoize "task_goal_map" live.task_goal_map_cache (fun () ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Workspace_goal_index.read_task_goal_map_r live.workspace_config))

let load_verification_runs_memoized (live : live_ctx) :
    memoized_verification_runs =
  memoize "verification_runs" live.verification_runs_cache (fun () ->
      let mvr_runs =
        Verification_run_registry.list_runs
          (Verification_run_registry.global ())
      in
      let mvr_by_id =
        List.fold_left
          (fun acc (r : Verification_run_registry.run) ->
            StringMap.add r.verification_id r acc)
          StringMap.empty mvr_runs
      in
      { mvr_runs; mvr_by_id })

(* One in-memory read of the registry per request. [Goal_verification_run_registry.get]
   would fold the whole JSONL file for every id; this registry keeps each row
   whole in memory, so the listed row is the row [get] would return. A
   skipped scan is not a review run and names no Goal, so it is left out. *)
let load_goal_verification_runs_memoized (live : live_ctx) :
    memoized_goal_verification_runs =
  memoize "goal_verification_runs" live.goal_verification_runs_cache (fun () ->
      let mgvr_reviews =
        Goal_verification_run_registry.list_runs
          (Goal_verification_run_registry.global ())
        |> List.filter_map (function
             | Goal_verification_run_registry.Review run -> Some run
             | Goal_verification_run_registry.Scan_skipped _ -> None)
      in
      let mgvr_reviews_by_id =
        List.fold_left
          (fun acc (run : Goal_verification_run_registry.run) ->
            StringMap.add run.run_id run acc)
          StringMap.empty mgvr_reviews
      in
      { mgvr_reviews; mgvr_reviews_by_id })

(* The review run a verdict or a global id names, while the registry still
   holds it. *)
let retained_review_run (live : live_ctx) ~run_id =
  StringMap.find_opt run_id
    (load_goal_verification_runs_memoized live).mgvr_reviews_by_id

let load_keeper_groups_memoized (live : live_ctx) : memoized_keeper_groups =
  memoize "keeper_groups" live.keeper_groups_cache (fun () ->
      let mkg_snapshot =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            load_keeper_groups_snapshot live.workspace_config)
      in
      let mkg_named, mkg_ungrouped, mkg_by_keeper =
        List.fold_left
          (fun (named, ungrouped, by_keeper) (g : keeper_group_row) ->
            let named, ungrouped =
              match g.group_name with
              | Some name -> (StringMap.add name g named, ungrouped)
              | None -> (named, Some g)
            in
            let by_keeper =
              List.fold_left
                (fun acc keeper_name -> StringMap.add keeper_name g acc)
                by_keeper g.keepers
            in
            (named, ungrouped, by_keeper))
          (StringMap.empty, None, StringMap.empty) mkg_snapshot.groups
      in
      { mkg_snapshot; mkg_named; mkg_ungrouped; mkg_by_keeper })

(* The read context [Query.keepers] and the Keeper Node share. *)
let keepers_reader (live : live_ctx) : Graphql_keepers.authorized =
  { Graphql_keepers.config = live.workspace_config
  ; caller = live.caller
  ; reads_keeper = live.sources.reads_keeper
  ; authz_state = live.sources.authz_state
  ; observer_instance_id = live.sources.observer_instance_id
  ; include_addon_start_wait = live.sources.include_addon_start_wait
  ; read_turn_census = live.sources.keeper_turn_census
  }

let require_live = function
  | Introspection_only -> failwith "unreachable in introspection context"
  | Live { live; _ } -> live
