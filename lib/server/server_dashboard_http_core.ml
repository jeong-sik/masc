open Masc_domain

(* Re-export cache types and helpers from sub-module *)
include Server_dashboard_http_cache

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

(* When the oldest rejection still unanswered was committed, in the text the
   backlog holds. The times are compared as times; one that does not read
   takes no part in the choice. *)
let oldest_unanswered_rejection_at rejections =
  List.fold_left
    (fun oldest rejection ->
       let at = (Workspace.rejection_of_unanswered rejection).committed_at in
       match parse_rfc3339_unix at, oldest with
       | None, _ -> oldest
       | Some time, Some (earliest, _) when Float.compare earliest time <= 0 -> oldest
       | Some time, (Some _ | None) -> Some (time, at))
    None
    rejections
  |> Option.map snd
;;

let unanswered_rejection_scorecard_fields rejections =
  [ "unanswered_rejections", `Int (List.length rejections)
  ; ( "oldest_unanswered_rejection_at"
    , Json_util.string_opt_to_json (oldest_unanswered_rejection_at rejections) )
  ]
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
    let (tasks, unanswered_rejections), tasks_ms =
      measure_ms "tasks" (fun () ->
        Workspace.get_tasks_with_unanswered_rejections_safe config)
    in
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
          @ unanswered_rejection_scorecard_fields unanswered_rejections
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
  payload
;;
