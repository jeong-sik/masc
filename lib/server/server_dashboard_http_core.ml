open Masc_domain
open Server_utils
open Server_auth

(* Re-export cache types and helpers from sub-module *)
include Server_dashboard_http_cache

let deep_surface_cache_ttl_s = Server_dashboard_http_core_cache.deep_surface_cache_ttl_s
let shell_surface_cache_ttl_s = Server_dashboard_http_core_cache.shell_surface_cache_ttl_s

type dashboard_compute_mode =
      Server_dashboard_http_runtime_support.dashboard_compute_mode =
  | Inline_shared
  | Offloaded_readonly

(* Dashboard runtime helpers extracted to
   [Server_dashboard_http_core_runtime] (godfile decomp). *)
let run_dashboard_compute = Server_dashboard_http_core_runtime.run_dashboard_compute

(* ================================================================ *)
(* Dashboard Data (Batch API)                                       *)
(* ================================================================ *)

include Dashboard_http_helpers
include Dashboard_http_keeper

let shell_warmed = Server_dashboard_http_core_cache.shell_warmed
let shell_warming = Server_dashboard_http_core_cache.shell_warming
let last_good_shell = Server_dashboard_http_core_cache.last_good_shell
let last_good_shell_light = Server_dashboard_http_core_cache.last_good_shell_light
let with_dashboard_timeout = Server_dashboard_http_core_cache.with_dashboard_timeout
let dashboard_cache_key = Server_dashboard_http_core_cache.dashboard_cache_key
let dashboard_briefing_timeout_s = Server_dashboard_http_core_cache.dashboard_briefing_timeout_s


let json_assoc_int_opt = Server_dashboard_http_core_json.json_assoc_int_opt
(* Operator query-JSON + envelope metadata helpers extracted to
   [Server_dashboard_http_core_operator_query] (godfile decomp). *)
let start_operator_snapshot_refresh_loop = Server_dashboard_http_core_snapshot_refresh.start_operator_snapshot_refresh_loop

let start_operator_digest_refresh_loop = Server_dashboard_http_core_digest_refresh.start_operator_digest_refresh_loop

let operator_snapshot_http_json = Server_dashboard_http_core_operator_snapshot_http.operator_snapshot_http_json

let operator_snapshot_for_actor_http_json =
  Server_dashboard_http_core_operator_snapshot_http.operator_snapshot_for_actor_http_json

let operator_digest_http_json = Server_dashboard_http_core_operator_digest_http.operator_digest_http_json

let operator_digest_for_actor_http_json =
  Server_dashboard_http_core_operator_digest_http.operator_digest_for_actor_http_json

(* Mission owns captured scope, read debt and canonical completion in its
   sibling; the facade carries the same abstract request context. *)
let mission_cache = Server_dashboard_http_core_mission.cache
let start_mission_refresh_loop = Server_dashboard_http_core_mission.start
type mission_http_request = Server_dashboard_http_core_mission.request
let mission_http_request = Server_dashboard_http_core_mission.request
let dashboard_briefing_for_request = Server_dashboard_http_core_mission.json
let dashboard_briefing_http_prepared = Server_dashboard_http_core_mission.prepared
let dashboard_health_line_for_request = Server_dashboard_http_core_mission.health_line

let dashboard_briefing_sections_http_json ~state ~sw ~clock request =
  let actor =
    dashboard_actor_for_request ~base_path:(Mcp_server.workspace_config state).base_path request
  in
  let force = bool_query_param request "force" ~default:false in
  let compute () =
    Dashboard_briefing_sections.json
      ?actor
      ~force
      ~config:(Mcp_server.workspace_config state)
      ~sw
      ~clock
      ~proc_mgr:state.Mcp_server.proc_mgr
      ()
  in
  if force
  then with_dashboard_timeout ~clock compute
  else (
    let cache_key =
      dashboard_cache_key
        (Mcp_server.workspace_config state)
        "mission_briefing"
        (Option.value ~default:"" actor)
    in
    Dashboard_cache.get_or_compute_with_timeout
      cache_key
      ~ttl:deep_surface_cache_ttl_s
      ~clock
      ~timeout_sec:dashboard_briefing_timeout_s
      (Pool_work.cpu ~name:__FUNCTION__ compute))
;;

let dashboard_shell_status_json =
  Server_dashboard_http_core_entities.dashboard_shell_status_json
;;

let dashboard_tasks_safe = Server_dashboard_http_core_entities.dashboard_tasks_safe
let dashboard_agents_safe = Server_dashboard_http_core_entities.dashboard_agents_safe

let dashboard_general_agent_count =
  Server_dashboard_http_core_entities.dashboard_general_agent_count
;;

let dashboard_general_agent_count_light =
  Server_dashboard_http_core_entities.dashboard_general_agent_count_light
;;

let provider_capacity_json = Server_dashboard_http_core_entities.provider_capacity_json

(* #10544: light mode skips the full board scan, so it should also have a smaller wall-clock
   budget. Pre-fix both modes shared the 16s timeout (post-#9766 8→16
   bump for the full path), which masked any "light isn't really light"
   regression — the operator cannot tell from log noise alone whether
   light is genuinely under-scoped or has accidentally taken on full's
   work. Splitting the budget makes that distinction visible: a light
   timeout means "light path is doing too much"; a full timeout means
   "the full path needs more headroom or a real perf fix". *)
let dashboard_shell_timeout_s = Env_config_runtime.Dashboard.shell_timeout_sec
let dashboard_shell_light_timeout_s = Env_config_runtime.Dashboard.shell_light_timeout_sec

(* Grace period after shell timeout during startup — allows the first
   snapshot to arrive before the dashboard reports "not ready". *)
let startup_grace_period_s = 10.0

let dashboard_shell_timeout_for ~light =
  if light then dashboard_shell_light_timeout_s else dashboard_shell_timeout_s
;;

let dashboard_shell_cache_prefix (config : Workspace.config) =
  Printf.sprintf "shell:workspace=%s:" config.base_path
;;

let dashboard_shell_cache_key ?(light = false) (config : Workspace.config) =
  Printf.sprintf
    "%sworkspace=%s:mode=%s"
    (dashboard_shell_cache_prefix config)
    config.workspace_path
    (if light then "light" else "full")
;;

let dashboard_shell_paths_json = Server_dashboard_http_core_shell_bootstrap.dashboard_shell_paths_json
let dashboard_shell_bootstrap_json = Server_dashboard_http_core_shell_bootstrap.dashboard_shell_bootstrap_json

let dashboard_shell_last_good_with_source ~light () =
  let full_last_good () =
    match Atomic.get last_good_shell with
    | `Assoc [] -> None
    | json -> Some (json, "last_good")
  in
  if light
  then (
    match Atomic.get last_good_shell_light with
    | `Assoc [] -> full_last_good ()
    | json -> Some (json, "last_good_light"))
  else full_last_good ()
;;

let remember_dashboard_shell_last_good ~light json =
  if light
  then Atomic.set last_good_shell_light json
  else Atomic.set last_good_shell json
;;

module Shell_projection_trace = Server_dashboard_shell_projection_trace

type shell_projection_trace_status =
  Shell_projection_trace.shell_projection_trace_status =
  | Shell_trace_running
  | Shell_trace_finished
  | Shell_trace_failed

let shell_projection_trace_start = Shell_projection_trace.start
let shell_projection_trace_start_projection = Shell_projection_trace.start_projection
let shell_projection_trace_finish_projection = Shell_projection_trace.finish_projection
let shell_projection_trace_finish = Shell_projection_trace.finish
let shell_projection_trace_diagnostics = Shell_projection_trace.diagnostics
let shell_projection_trace_log = Shell_projection_trace.log

(* Mapping from internal projection labels to Server_timing phases.
   Known dedicated phases map to typed constructors; secondary projections such
   as [persisted_keepers] and [scorecard_24h] emit as [Custom label] so they
   still surface in Server-Timing headers rather than vanishing silently. *)
let shell_projection_label_to_phase : string -> Server_timing.phase = function
  | "status" -> Projection_status
  | "agents" -> Projection_agents
  | "tasks" -> Projection_tasks
  | "keepers" -> Projection_keepers
  | "configured_keepers" -> Projection_configured_keepers
  | "config_resolution" -> Projection_config_resolution
  | "runtime_resolution" -> Projection_runtime_resolution
  | other -> Custom other
;;

let parse_rfc3339_unix (s : string) : float option =
  match Ptime.of_rfc3339 ~strict:false (String.trim s) with
  | Ok (t, _, _) -> Some (Ptime.to_float_s t)
  | Error _ -> None
;;

let tasks_24h_rollup ~now (tasks : Masc_domain.task list) =
  let cutoff = now -. Masc_time_constants.day in
  let done_24h = ref 0 in
  let done_total = ref 0 in
  let in_progress = ref 0 in
  let claimed = ref 0 in
  let awaiting_verification = ref 0 in
  let todo = ref 0 in
  let cancelled = ref 0 in
  List.iter
    (fun (t : Masc_domain.task) ->
      match t.task_status with
      | Masc_domain.Todo -> incr todo
      | Masc_domain.Claimed _ -> incr claimed
      | Masc_domain.InProgress _ -> incr in_progress
      | Masc_domain.AwaitingVerification _ -> incr awaiting_verification
      | Masc_domain.Cancelled _ -> incr cancelled
      | Masc_domain.Done { completed_at; _ } ->
        incr done_total;
        (match parse_rfc3339_unix completed_at with
         | Some ts when ts >= cutoff && ts <= now +. 300.0 -> incr done_24h
         | Some _ | None -> ()))
    tasks;
  ( !done_24h
  , !done_total
  , !in_progress
  , !claimed
  , !awaiting_verification
  , !todo
  , !cancelled )
;;

let tasks_24h_rollup_json ~now (tasks : Masc_domain.task list) : Yojson.Safe.t =
  let ( done_24h
      , done_total
      , in_progress
      , claimed
      , awaiting_verification
      , todo
      , cancelled )
    =
    tasks_24h_rollup ~now tasks
  in
  `Assoc
    [ "tasks_done_24h", `Int done_24h
    ; "tasks_done_total", `Int done_total
    ; "tasks_in_progress", `Int in_progress
    ; "tasks_claimed", `Int claimed
    ; "tasks_awaiting_verification", `Int awaiting_verification
    ; "tasks_todo", `Int todo
    ; "tasks_cancelled", `Int cancelled
    ]
;;

let compare_group_names a b =
  match a, b with
  | None, None -> 0
  | None, Some _ -> 1
  | Some _, None -> -1
  | Some a, Some b -> String.compare a b
;;

let keeper_groups_json (keepers : (string * string option) list) : Yojson.Safe.t =
  let tbl : (string option, string list) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (name, group_opt) ->
      let g = Keeper_types_profile.normalize_keeper_group group_opt in
      let prev = Option.value ~default:[] (Hashtbl.find_opt tbl g) in
      Hashtbl.replace tbl g (name :: prev))
    keepers;
  let rows =
    Hashtbl.fold
      (fun group members acc ->
        let sorted = List.sort String.compare members in
        ( group
        , `Assoc
            [ "group", Json_util.string_opt_to_json group
            ; "keeper_count", `Int (List.length sorted)
            ; "keepers", `List (List.map (fun s -> `String s) sorted)
            ] )
        :: acc)
      tbl
      []
    |> List.sort (fun (a, _) (b, _) -> compare_group_names a b)
    |> List.map snd
  in
  `List rows
;;

let keeper_groups_of_snapshot snapshot configured_names =
  configured_names
  |> List.filter_map (fun name ->
       match Keeper_types_profile.snapshot_keeper_declaration snapshot name with
       | Ok declaration -> Some (name, declaration.declared_group)
       | Error _ -> None)
  |> keeper_groups_json
;;

let configured_keeper_groups_json (config : Workspace.config) =
  let snapshot =
    Keeper_types_profile.read_keeper_profile_snapshot ~base_path:config.base_path
  in
  let names = Keeper_types_profile.snapshot_configured_keeper_names snapshot in
  `Assoc
    [ "groups", keeper_groups_of_snapshot snapshot names
    ; "configured_keeper_names", `List (List.map (fun name -> `String name) names)
    ]
;;

let fleet_turns_24h_from_pulse ~now ~base_path (keeper_names : string list) : int option =
  let total = ref 0 in
  let seeded = ref 0 in
  List.iter
    (fun keeper_name ->
      match Keeper_turn_pulse.get ~base_path ~keeper_name with
      | None -> ()
      | Some pulse ->
        incr seeded;
        total := !total + Keeper_turn_pulse.turns_in_window ~now pulse)
    keeper_names;
  if !seeded > 0 then Some !total else None
;;

let verifications_24h_of_runs ~now (runs : Verification_run_registry.run list)
  : (int * int) option
  =
  match runs with
  | [] -> None
  | _ :: _ ->
    let cutoff = now -. Masc_time_constants.day in
    let passed = ref 0 in
    let rejected = ref 0 in
    List.iter
      (fun (run : Verification_run_registry.run) ->
        match run.status with
        | Verification_run_registry.Running -> ()
        | Verification_run_registry.Completed { outcome; elapsed_s; _ } ->
          let finished_at = run.started_at +. Float.max 0.0 elapsed_s in
          if finished_at >= cutoff && finished_at <= now +. 300.0
          then (
            match outcome with
            | Verification_run_registry.Approved _ -> incr passed
            | Verification_run_registry.Rejected _ -> incr rejected
            | Verification_run_registry.Infrastructure_unavailable _
            | Verification_run_registry.Not_reviewed _
            | Verification_run_registry.Commit_failed _
            | Verification_run_registry.Execution_pending _
            | Verification_run_registry.Execution_repair_required _
            | Verification_run_registry.Raised _
            | Verification_run_registry.Review_cancelled _
            | Verification_run_registry.Superseded_by _ -> ()))
      runs;
    Some (!passed, !rejected)
;;

let scorecard_future_skew_s = 300.0

let board_posts_24h_in_process ~config ~now ~light : int option =
  if light || not (String.equal (Board_dispatch.backend_name ()) "jsonl")
  then None
  else (
    try
      let store = Board_dispatch.backend () in
      match Board_dispatch.check_store_workspace ~base_path:config.Workspace.base_path store with
      | Error _ -> None
      | Ok () ->
        let cutoff = now -. Masc_time_constants.day in
        Some
          (Board.count_posts_in_window
             store
             ~since:cutoff
             ~until:(now +. scorecard_future_skew_s))
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | _ -> None)
;;

(* 24h provider cost aggregation scans every keeper decisions.jsonl and dated
   cost file on cold cache, which can exceed the 16s shell timeout and cancel
   before the cursor is stored. [Server_dashboard_snapshot_sources] warms and
   refreshes the shared 1440-minute cursor in an independent background worker;
   shell reads only the zero-I/O cached observation, matching how [turns_24h]
   reads the pre-seeded [Keeper_turn_pulse] table. *)
let cost_24h_usd_in_process ~base_path ~now : float option =
  try
    Server_model_metrics_stream.peek_cached_cost_24h_usd ~base_path ~now
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | _ -> None
;;

let dashboard_shell_payload_json
      ?timing
      ?(light = false)
      (config : Workspace.config)
  : Yojson.Safe.t
  =
  let cache_key = dashboard_shell_cache_key ~light config in
  let trace = shell_projection_trace_start ~cache_key in
  let started_at = Unix.gettimeofday () in
  let record_timing label elapsed_ms =
    match timing with
    | None -> ()
    | Some t ->
      Server_timing.record_ms t (shell_projection_label_to_phase label)
        (float_of_int elapsed_ms)
  in
  let measure_ms label f =
    shell_projection_trace_start_projection trace label;
    let t0 = Unix.gettimeofday () in
    match f () with
    | value ->
      let elapsed_ms = int_of_float ((Unix.gettimeofday () -. t0) *. 1000.0) in
      shell_projection_trace_finish_projection trace label elapsed_ms;
      record_timing label elapsed_ms;
      value, elapsed_ms
    | exception (Eio.Cancel.Cancelled _ as exn) ->
      (* Keep the active projection marker for timeout fallback diagnostics. *)
      raise exn
    | exception exn ->
      let elapsed_ms = int_of_float ((Unix.gettimeofday () -. t0) *. 1000.0) in
      shell_projection_trace_finish_projection trace label elapsed_ms;
      record_timing label elapsed_ms;
      raise exn
  in
  let measure_json_projection label f =
    measure_ms label (fun () ->
      try f () with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn ->
        Log.Server.warn
          "dashboard shell %s projection failed: %s"
          label
          (Printexc.to_string exn);
        `Null)
  in
  match
    (* Cold workspaces lazily materialize workspace/keeper state on first access.
       Keep those stateful reads sequential so one failing init path does not
       cancel sibling fibers and poison shared Eio mutexes. Retain parallelism
       only for projection-style reads that are safe to drop to `Null`. *)
    let status_json, status_ms =
      measure_ms "status" (fun () -> dashboard_shell_status_json config)
    in
    let general_agents, agents_ms =
      if light
      then measure_ms "agents" (fun () -> dashboard_general_agent_count_light config)
      else (
        let agents, agents_ms =
          measure_ms "agents" (fun () -> dashboard_agents_safe config)
        in
        dashboard_general_agent_count agents, agents_ms)
    in
    let tasks, tasks_ms = measure_ms "tasks" (fun () -> dashboard_tasks_safe config) in
    let persisted_keepers, persisted_keepers_ms =
      measure_ms "persisted_keepers" (fun () -> keeper_count config)
    in
    let (configured_keepers, profile_snapshot), configured_keepers_ms =
      measure_ms "configured_keepers" (fun () ->
        let snapshot =
          Keeper_types_profile.read_keeper_profile_snapshot
            ~base_path:config.Workspace.base_path
        in
        List.length (Keeper_types_profile.snapshot_configured_keeper_names snapshot), Some snapshot)
    in
    let config_resolution_r = ref (`Null, 0) in
    let runtime_resolution_r = ref (`Null, 0) in
    let active_keepers, keepers_ms =
      if light
      then (
        let runtime_resolution_json, runtime_resolution_ms =
          measure_json_projection "runtime_resolution" (fun () ->
            Server_dashboard_http_runtime_info.light_runtime_resolution_json ?profile_snapshot config)
        in
        runtime_resolution_r := (runtime_resolution_json, runtime_resolution_ms);
        ( Option.value
            ~default:0
            (json_assoc_int_opt "keeper_fibers" runtime_resolution_json)
        , 0 ))
      else measure_ms "keepers" (fun () -> running_keeper_count config)
    in
    if not light
    then
      (* Isolate each parallel section: in [Eio.Fiber.all] a single fiber's
         exception cancels its siblings and fails the whole payload. Route each
         through [Cancel_safe.observe] (RFC-0106 SSOT) so an unexpected section
         failure logs and lets the other sections complete; the section's ref
         keeps its [(`Null, 0)] default, so the payload renders that one section
         as null instead of returning a 500. [Eio.Cancel.Cancelled] is re-raised
         by [Cancel_safe.observe] so fiber-tree unwind is preserved. *)
      Eio.Fiber.all
        [ (fun () ->
            Cancel_safe.observe
              ~on_exn:(fun exn ->
                Log.Dashboard.error
                  "dashboard config_resolution section failed: %s"
                  (Printexc.to_string exn))
              (fun () ->
                config_resolution_r
                := measure_json_projection "config_resolution" (fun () ->
                     Config_dir_resolver.(resolve () |> to_json))))
        ; (fun () ->
            Cancel_safe.observe
              ~on_exn:(fun exn ->
                Log.Dashboard.error
                  "dashboard runtime_resolution section failed: %s"
                  (Printexc.to_string exn))
              (fun () ->
                runtime_resolution_r
                := measure_json_projection "runtime_resolution" (fun () ->
                     Server_dashboard_http_runtime_info.runtime_resolution_json config)))
        ];
    let config_resolution_json, config_resolution_ms = !config_resolution_r in
    let runtime_resolution_json, runtime_resolution_ms = !runtime_resolution_r in
    let ( tasks_done_24h
        , done_total
        , in_progress
        , claimed
        , awaiting_verification
        , todo
        , cancelled )
      =
      tasks_24h_rollup ~now:started_at tasks
    in
    let profile_snapshot =
      match profile_snapshot with
      | Some snap -> snap
      | None ->
        Keeper_types_profile.read_keeper_profile_snapshot
          ~base_path:config.Workspace.base_path
    in
    let configured_names =
      Keeper_types_profile.snapshot_configured_keeper_names profile_snapshot
    in
    let scorecard_24h_json, scorecard_24h_ms =
      measure_ms "scorecard_24h" (fun () ->
        let turns_24h_opt =
          fleet_turns_24h_from_pulse
            ~now:started_at
            ~base_path:config.Workspace.base_path
            configured_names
        in
        let verif_passed_opt, verif_rejected_opt =
          match
            verifications_24h_of_runs
              ~now:started_at
              (Verification_run_registry.list_runs (Verification_run_registry.global ()))
          with
          | Some (passed, rejected) -> Some passed, Some rejected
          | None -> None, None
        in
        let board_posts_opt =
          board_posts_24h_in_process ~config ~now:started_at ~light
        in
        let cost_24h_opt =
          cost_24h_usd_in_process ~base_path:config.Workspace.base_path ~now:started_at
        in
        let additive_fields =
          (match turns_24h_opt with
           | Some turns_24h -> [ "turns_24h", `Int turns_24h ]
           | None -> [])
          @ [ "verifications_passed_24h", Json_util.int_opt_to_json verif_passed_opt
            ; "verifications_rejected_24h", Json_util.int_opt_to_json verif_rejected_opt
            ; "board_posts_24h", Json_util.int_opt_to_json board_posts_opt
            ; "cost_24h_usd", Json_util.float_opt_to_json cost_24h_opt
            ]
        in
        `Assoc
          ([ "tasks_done_24h", `Int tasks_done_24h
           ; "tasks_done_total", `Int done_total
           ; "tasks_in_progress", `Int in_progress
           ; "tasks_claimed", `Int claimed
           ; "tasks_awaiting_verification", `Int awaiting_verification
           ; "tasks_todo", `Int todo
           ; "tasks_cancelled", `Int cancelled
           ]
           @ additive_fields))
    in
    let groups_json = keeper_groups_of_snapshot profile_snapshot configured_names in
    shell_projection_trace_finish trace Shell_trace_finished;
    `Assoc
      [ "generated_at", `String (Masc_domain.now_iso ())
      ; "status", status_json
      ; "paths", dashboard_shell_paths_json config
      ; ( "counts"
        , `Assoc
            [ "agents", `Int general_agents
            ; "tasks", `Int (List.length tasks)
            ; "tasks_done_24h", `Int tasks_done_24h
            ; "keepers", `Int active_keepers
            ; "persisted_keepers", Json_util.int_opt_to_json persisted_keepers
            ; "total_runtimes", `Int (general_agents + active_keepers)
            ] )
      ; "scorecard_24h", scorecard_24h_json
      ; "groups", groups_json
      ; "capabilities", Server_health_public.capabilities_json
      ; "persisted_keepers", Json_util.int_opt_to_json persisted_keepers
      ; "configured_keepers", `Int configured_keepers
      ; "providers", provider_capacity_json ()
      ; "config_resolution", config_resolution_json
      ; "runtime_resolution", runtime_resolution_json
      ]
    |> Server_dashboard_http_core_cache.with_projection_diagnostics
         ~surface:"shell"
         ~started_at
         ~extra:
           ([ "workspace_root", `String config.base_path
            ; "workspace_path", `String config.workspace_path
            ; "status_ms", `Int status_ms
            ; "agents_ms", `Int agents_ms
            ; "tasks_ms", `Int tasks_ms
            ; "keepers_ms", `Int keepers_ms
            ; "persisted_keepers_ms", `Int persisted_keepers_ms
            ; "configured_keepers_ms", `Int configured_keepers_ms
            ; "config_resolution_ms", `Int config_resolution_ms
            ; "runtime_resolution_ms", `Int runtime_resolution_ms
            ; "scorecard_24h_ms", `Int scorecard_24h_ms
            ; "light", `Bool light
            ]
            @ shell_projection_trace_diagnostics cache_key)
  with
  | payload -> payload
  | exception (Eio.Cancel.Cancelled _ as e) ->
    shell_projection_trace_finish ~clear_active:false trace Shell_trace_failed;
    raise e
  | exception exn ->
    shell_projection_trace_finish trace Shell_trace_failed;
    raise exn
;;

type shell_auth_summary = {
  enabled : bool;
  require_token : bool;
  token_present : bool;
  token_valid : bool;
  token_agent : string option;
  requested_agent : string option;
  effective_agent : string option;
  effective_role : string option;
  auth_error_code : string option;
  auth_error_detail : string option;
  effective_admin : bool option;
  can_keeper_msg : bool;
  keeper_msg_error : string option;
}

let equal_shell_auth_summary (a : shell_auth_summary) (b : shell_auth_summary) =
  Bool.equal a.enabled b.enabled
  && Bool.equal a.require_token b.require_token
  && Bool.equal a.token_present b.token_present
  && Bool.equal a.token_valid b.token_valid
  && Option.equal String.equal a.token_agent b.token_agent
  && Option.equal String.equal a.requested_agent b.requested_agent
  && Option.equal String.equal a.effective_agent b.effective_agent
  && Option.equal String.equal a.effective_role b.effective_role
  && Option.equal String.equal a.auth_error_code b.auth_error_code
  && Option.equal String.equal a.auth_error_detail b.auth_error_detail
  && Option.equal Bool.equal a.effective_admin b.effective_admin
  && Bool.equal a.can_keeper_msg b.can_keeper_msg
  && Option.equal String.equal a.keeper_msg_error b.keeper_msg_error
;;

let hash_shell_auth_summary (s : shell_auth_summary) = Hashtbl.hash s
;;

let dashboard_shell_auth_summary ~(request : Httpun.Request.t) (config : Workspace.config)
  : shell_auth_summary
  =
  (* SSOT: typed-error → dashboard auth code lives in
     [Masc_domain.dashboard_auth_error_code] so this shell summary and
     the HTTP 401 error body ([Server_auth.auth_error_json]) emit the
     same code. *)
  let dashboard_auth_error_code = Masc_domain.dashboard_auth_error_code in
  let auth_cfg = Auth.load_auth_config config.base_path in
  let actor_resolution =
    dashboard_actor_bearer_resolution_for_request ~base_path:config.base_path request
  in
  let token = auth_token_from_request request in
  let requested_agent = request_actor_hint request in
  let token_present =
    match actor_resolution with
    | Authenticated_actor_bearer _ | Rejected_credential_bearer _ -> true
    | Anonymous_actor_hint_bearer _ -> false
  in
  let token_valid =
    match actor_resolution with
    | Authenticated_actor_bearer _ -> true
    | Anonymous_actor_hint_bearer _ | Rejected_credential_bearer _ -> false
  in
  let token_agent =
    match actor_resolution with
    | Authenticated_actor_bearer (agent_name, _) -> Some agent_name
    | Anonymous_actor_hint_bearer _ | Rejected_credential_bearer _ -> None
  in
  let resolved_agent_name_result =
    match actor_resolution with
    | Authenticated_actor_bearer (agent_name, _) -> Ok agent_name
    | Anonymous_actor_hint_bearer (Some agent_name) -> Ok agent_name
    | Anonymous_actor_hint_bearer None -> Ok "dashboard"
    | Rejected_credential_bearer (Auth_error_kind.Outcome_error { err; _ }) -> Error err
    | Rejected_credential_bearer Auth_error_kind.Outcome_none ->
      Error
        (Masc_domain.Auth
           (Masc_domain.Auth_error.InvalidToken
              "Bearer token did not resolve to an agent."))
  in
  let effective_agent =
    match resolved_agent_name_result with
    | Ok agent_name -> Some agent_name
    | Error _ -> None
  in
  let effective_role_result =
    match actor_resolution, resolved_agent_name_result, token with
    | _, Error err, _ -> Error err
    | Authenticated_actor_bearer (_, resolved), Ok _, Some raw_token ->
      Auth.resolve_role_of_resolved_bearer config.base_path ~auth_cfg ~token:raw_token resolved
    | (Authenticated_actor_bearer _ | Anonymous_actor_hint_bearer _ | Rejected_credential_bearer _),
      Ok agent_name,
      token ->
      Auth.resolve_role_with_auth_config config.base_path ~auth_cfg ~agent_name ~token
  in
  let endpoint_gate_result =
    match
      if token_present
      then Ok ()
      else
        ensure_same_origin_browser_request
          ~request_authority:(Server_request_authority.current_exn ())
          request
    with
    | Error err -> Error err
    | Ok () ->
      (match
         ensure_strict_http_token_auth
           ~endpoint:"HTTP tool access for masc_keeper_delegate"
           auth_cfg
       with
       | Ok _ -> Ok ()
       | Error msg -> Error (Masc_domain.Auth (Masc_domain.Auth_error.Unauthorized
           { reason = Generic; message = msg })))
  in
  let keeper_authorization_result =
    match endpoint_gate_result with
    | Error err -> Error err
    | Ok () ->
      (match resolved_agent_name_result, effective_role_result with
       | Error err, _ | _, Error err -> Error err
       | Ok agent_name, Ok role ->
         Auth.authorize_tool_for_role ~agent_name ~role ~tool_name:Keeper_tool_name.(to_string Keeper_delegate))
  in
  let can_keeper_msg, keeper_msg_error =
    match keeper_authorization_result with
    | Ok () -> true, None
    | Error err -> false, Some (Masc_domain.masc_error_to_string err)
  in
  let effective_admin =
    match effective_role_result with
    | Ok role -> Some (role = Masc_domain.Admin)
    | Error _ -> None
  in
  let effective_role =
    match effective_role_result with
    | Ok role -> Some (Masc_domain.agent_role_to_string role)
    | Error _ -> None
  in
  let auth_error =
    match resolved_agent_name_result with
    | Error err -> Some err
    | Ok _ ->
      (match keeper_authorization_result with
       | Error err -> Some err
       | Ok () -> None)
  in
  { enabled = auth_cfg.enabled
  ; require_token = auth_cfg.require_token
  ; token_present
  ; token_valid
  ; token_agent
  ; requested_agent
  ; effective_agent
  ; effective_role
  ; auth_error_code = Option.bind auth_error dashboard_auth_error_code
  ; auth_error_detail = Option.map Masc_domain.masc_error_to_string auth_error
  ; effective_admin
  ; can_keeper_msg
  ; keeper_msg_error
  }
;;

let shell_auth_summary_to_json (s : shell_auth_summary) : Yojson.Safe.t =
  `Assoc
    [ "enabled", `Bool s.enabled
    ; "require_token", `Bool s.require_token
    ; "token_present", `Bool s.token_present
    ; "token_valid", `Bool s.token_valid
    ; "token_agent", Json_util.string_opt_to_json s.token_agent
    ; "requested_agent", Json_util.string_opt_to_json s.requested_agent
    ; "effective_agent", Json_util.string_opt_to_json s.effective_agent
    ; "effective_role", Json_util.string_opt_to_json s.effective_role
    ; "auth_error_code", Json_util.string_opt_to_json s.auth_error_code
    ; "auth_error_detail", Json_util.string_opt_to_json s.auth_error_detail
    ; "effective_admin", Json_util.bool_opt_to_json s.effective_admin
    ; "can_keeper_msg", `Bool s.can_keeper_msg
    ; "keeper_msg_error", Json_util.string_opt_to_json s.keeper_msg_error
    ]
;;

let dashboard_shell_auth_json ~(request : Httpun.Request.t) (config : Workspace.config)
  : Yojson.Safe.t
  =
  dashboard_shell_auth_summary ~request config |> shell_auth_summary_to_json
;;

let dashboard_shell_with_request_auth_json ~request (config : Workspace.config) payload =
  match payload with
  | `Assoc fields ->
    `Assoc
      (("auth", dashboard_shell_auth_json ~request config)
       :: List.remove_assoc "auth" fields)
  | other -> other
;;

let dashboard_shell_http_json
      ?clock
      ?request
      ?timing
      ?(light = false)
      (config : Workspace.config)
  : Yojson.Safe.t
  =
  let cache_key = dashboard_shell_cache_key ~light config in
  let compute =
    (* Shell endpoint is read-only; use config directly without isolation
       since state is not available in this context.

       The payload compute runs status / agents / tasks / keepers and
       configuration/runtime-resolution projections. Under cache miss this
       used to run inline on the calling
       fiber's Eio main domain, blocking every other HTTP fiber for the
       duration — the same Eio cooperative scheduling violation that
       PRs #18991 / #18993 / #18994 / #19007 / #19015 / #19023 / #19024 /
       #19025 / #19031 fixed for the other dashboard projections.

       [Dashboard_cache] runs this [Pool_work.cpu] compute on a
       worker domain when the pool is wired, so the main HTTP domain
       keeps serving requests during the cold-shell refresh. *)
    Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      dashboard_shell_payload_json ?timing ~light config)
  in
  let clock_opt =
    match clock with
    | Some clock -> Some clock
    | None -> Eio_context.get_clock_opt ()
  in
  let fallback_payload_with_source () =
    match dashboard_shell_last_good_with_source ~light () with
    | Some (json, source) -> json, source
    | None -> dashboard_shell_bootstrap_json config, "bootstrap"
  in
  let fallback_payload () =
    let payload, _source = fallback_payload_with_source () in
    payload
  in
  let timeout_fallback_payload timeout_sec =
    let fallback, fallback_source = fallback_payload_with_source () in
    let trace_status, active, top, elapsed_ms = shell_projection_trace_log cache_key in
    Log.Dashboard.warn
      "dashboard shell timeout fallback: key=%s timeout=%.0fs source=%s trace=%s \
       elapsed=%dms active=[%s] top=[%s]"
      cache_key
      timeout_sec
      fallback_source
      trace_status
      elapsed_ms
      active
      top;
    extend_projection_diagnostics
      fallback
      ([ "cache_state", `String "timeout_fallback"
       ; "fallback_source", `String fallback_source
       ; "timeout_cache_key", `String cache_key
       ; "timeout_sec", `Float timeout_sec
       ]
       @ shell_projection_trace_diagnostics cache_key)
  in
  let startup_shell_bootstrap_pending =
    let current = Server_startup_state.snapshot () in
    (not (Atomic.get shell_warmed))
    && current.state_ready
    && Server_startup_state.elapsed_since_start () < dashboard_shell_timeout_s +. startup_grace_period_s
  in
  let apply_startup_prewarm_guard = Option.is_some request in
  let startup_prewarm_pending =
    apply_startup_prewarm_guard
    && (Atomic.get shell_warming || startup_shell_bootstrap_pending)
    && not (Atomic.get shell_warmed)
  in
  let cache_load () =
    match clock_opt with
    | Some clock ->
      Dashboard_cache.get_or_compute_with_timeout
        cache_key
        ~ttl:shell_surface_cache_ttl_s
        ~clock
        ~timeout_sec:(dashboard_shell_timeout_for ~light)
        compute
    | None -> Dashboard_cache.get_or_compute cache_key ~ttl:shell_surface_cache_ttl_s compute
  in
  let payload =
    if startup_prewarm_pending
    then fallback_payload ()
    else (
      let computed =
        match timing with
        | None -> cache_load ()
        | Some t -> Server_timing.measure t Cache_lookup cache_load
      in
      if Dashboard_cache.is_timeout_envelope computed
      then timeout_fallback_payload (dashboard_shell_timeout_for ~light)
      else (
        remember_dashboard_shell_last_good ~light computed;
        computed))
  in
  match request with
  | None -> payload
  | Some request -> dashboard_shell_with_request_auth_json ~request config payload
;;
