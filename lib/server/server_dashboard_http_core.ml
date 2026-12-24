let json_assoc_int_opt key json =
  match Json_util.assoc_member_opt key json with
  | Some (`Int value) -> Some value
  | Some (`Float value) -> Some (int_of_float value)
  | _ -> None
;;

let dashboard_shell_status_json =
  Server_dashboard_http_core_entities.dashboard_shell_status_json
;;

let dashboard_agents_safe = Server_dashboard_http_core_entities.dashboard_agents_safe

let dashboard_general_agent_count =
  Server_dashboard_http_core_entities.dashboard_general_agent_count
;;

let dashboard_general_agent_count_light =
  Server_dashboard_http_core_entities.dashboard_general_agent_count_light
;;

let provider_capacity_json = Server_dashboard_http_core_entities.provider_capacity_json

let dashboard_shell_paths_json (config : Workspace.config) : Yojson.Safe.t =
  Server_base_path_diagnostics.detect
    ?input_base_path:(Server_startup_state.input_base_path ())
    ~effective_base_path:config.base_path
    ~effective_masc_root:(Workspace.masc_dir config)
    ()
  |> Server_base_path_diagnostics.to_yojson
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

let task_scorecard ~now tasks =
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
  done_24h,
    [ "tasks_done_24h", `Int done_24h
    ; "tasks_done_total", `Int done_total
    ; "tasks_in_progress", `Int in_progress
    ; "tasks_claimed", `Int claimed
    ; "tasks_awaiting_verification", `Int awaiting_verification
    ; "tasks_todo", `Int todo
    ; "tasks_cancelled", `Int cancelled
    ]
;;

let keeper_groups_to_json (groups : Keeper_types_profile.keeper_group list) : Yojson.Safe.t =
  `List
    (List.map
       (fun (g : Keeper_types_profile.keeper_group) ->
          `Assoc
            [ "group", Json_util.string_opt_to_json g.group_name
            ; "keeper_count", `Int (List.length g.keepers)
            ; "keepers", `List (List.map (fun s -> `String s) g.keepers)
            ])
       groups)
;;

let keeper_groups_of_snapshot snapshot configured_names =
  Keeper_types_profile.snapshot_keeper_groups snapshot configured_names
  |> keeper_groups_to_json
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


let scorecard_future_skew_s = 300.0

(* Verdicts of the last day, counted from the task event log. The review
   registry keeps only its newest completed rows, so a count taken from it
   stops rising on a day with more verdicts than it keeps.

   The light payload does not read the log, as it does not scan the board:
   light must not take on the full payload's work. A log that could not be
   read, and one with rows that did not read, is no count: a count that is
   short by an unknown number is not reported as the count. *)
let verifications_24h_of_events ~config ~now ~light : (int * int) option =
  if light
  then None
  else (
    match
      Dashboard_task_loop.read
        config
        ~window_start:(now -. Masc_time_constants.day)
        ~window_end:(now +. scorecard_future_skew_s)
    with
    | Ok { loop; unreadable_rows = 0 } -> Some (loop.approved, loop.rejected)
    | Ok { unreadable_rows; loop = _ } ->
      Log.Dashboard.warn
        "scorecard verdict counts withheld: %d row(s) of the task event log did not read"
        unreadable_rows;
      None
    | Error error ->
      Log.Dashboard.warn
        "scorecard verdict counts unread: %s"
        (Dated_jsonl.read_error_to_string error);
      None)
;;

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

type shell_payloads =
  { shell : Yojson.Safe.t
  ; shell_light : Yojson.Safe.t
  }

type shell_tasks =
  { count : int
  ; done_24h : int
  ; scorecard : (string * Yojson.Safe.t) list
  ; rejections : (string * Yojson.Safe.t) list
  }

let read_shell_tasks ~now config =
  let tasks, rejections = Workspace.get_tasks_with_unanswered_rejections_safe config in
  let done_24h, scorecard = task_scorecard ~now tasks in
  { count = List.length tasks
  ; done_24h
  ; scorecard
  ; rejections = unanswered_rejection_scorecard_fields rejections
  }
;;

(* Keep the values for only one publication. The second view uses the same
   task window and profile declarations even if a write arrives in between. *)
type shell_inputs =
  { status : Yojson.Safe.t
  ; tasks : shell_tasks
  ; persisted_keepers : int option
  ; profiles : Server_routes_http_runtime_health_fleet.shell_profiles
  ; fleet : Server_dashboard_http_runtime_info.shell_fleet option
  ; turns_24h : int option
  ; cost_24h : float option
  ; groups : Yojson.Safe.t
  ; paths : Yojson.Safe.t
  }

(* A projection the shell can do without: when it fails, the rest of the
   answer stands and this part is null. *)
let resolution_section label read =
  Cancel_safe.protect
    ~on_exn:(fun exn ->
      Log.Dashboard.error "dashboard %s section failed: %s" label (Printexc.to_string exn);
      `Null, None)
    read
;;

let shell_resolutions ~light ~fleet ~profiles ~count_running config =
  if light
  then (
    let runtime, _ =
      resolution_section "runtime_resolution" (fun () ->
        ( Server_dashboard_http_runtime_info.shell_light_runtime_resolution ~profiles ~fleet config
        , None ))
    in
    Option.value ~default:0 (json_assoc_int_opt "keeper_fibers" runtime), `Null, runtime, None)
  else (
    let (resolved, _), (runtime, fleet) =
      Eio.Fiber.pair
        (fun () ->
           resolution_section "config_resolution" (fun () ->
             Config_dir_resolver.(resolve () |> to_json), None))
        (fun () ->
           resolution_section "runtime_resolution" (fun () ->
             Server_dashboard_http_runtime_info.shell_runtime_resolution config))
    in
    (* The full fleet has already read the persisted entries. A missing
       or failed runtime section leaves the independent count available. *)
    count_running fleet, resolved, runtime, fleet)
;;

let render_shell ~light ~inputs (config : Workspace.config) =
  let now = Unix.gettimeofday () in
  let shared read select =
    match inputs with
    | None -> read ()
    | Some (captured : shell_inputs) -> select captured
  in
  (* Cold workspaces lazily materialize workspace/keeper state on first access.
     Keep those stateful reads sequential so one failing init path does not
     cancel sibling fibers and poison shared Eio mutexes. Only the two
     resolutions, which are safe to drop to [`Null], overlap. *)
  let status = shared (fun () -> dashboard_shell_status_json config) (fun s -> s.status) in
  let general_agents =
    if light
    then dashboard_general_agent_count_light config
    else dashboard_general_agent_count (dashboard_agents_safe config)
  in
  let tasks = shared (fun () -> read_shell_tasks ~now config) (fun s -> s.tasks) in
  let persisted_keepers =
    shared (fun () -> Dashboard_http_keeper.keeper_count config) (fun s -> s.persisted_keepers)
  in
  let profiles =
    shared
      (fun () -> Server_routes_http_runtime_health_fleet.read_shell_profiles config)
      (fun s -> s.profiles)
  in
  let profile_snapshot =
    Server_routes_http_runtime_health_fleet.shell_profile_snapshot profiles
  in
  let configured_names =
    (Keeper_types_profile.snapshot_configured_keeper_names profile_snapshot :> string list)
  in
  let active_keepers, config_resolution, runtime_resolution, fleet =
    shell_resolutions
      ~light
      ~profiles
      ~fleet:(Option.bind inputs (fun s -> s.fleet))
      ~count_running:(fun fleet ->
        match
          Option.bind fleet
            (Server_routes_http_runtime_health_fleet.paired_running_count ~config)
        with
        | Some count -> count
        | None -> Dashboard_http_keeper.running_keeper_count config)
      config
  in
  let turns_24h =
    shared
      (fun () ->
         fleet_turns_24h_from_pulse ~now ~base_path:config.base_path configured_names)
      (fun s -> s.turns_24h)
  in
  let verifications_passed, verifications_rejected =
    match verifications_24h_of_events ~config ~now ~light with
    | Some (passed, rejected) -> Some passed, Some rejected
    | None -> None, None
  in
  let board_posts = board_posts_24h_in_process ~config ~now ~light in
  let cost_24h =
    shared
      (fun () -> cost_24h_usd_in_process ~base_path:config.base_path ~now)
      (fun s -> s.cost_24h)
  in
  let scorecard =
    tasks.scorecard
    @ (match turns_24h with
       | Some turns -> [ "turns_24h", `Int turns ]
       | None -> [])
    @ tasks.rejections
    @ [ "verifications_passed_24h", Json_util.int_opt_to_json verifications_passed
      ; "verifications_rejected_24h", Json_util.int_opt_to_json verifications_rejected
      ; "board_posts_24h", Json_util.int_opt_to_json board_posts
      ; "cost_24h_usd", Json_util.float_opt_to_json cost_24h
      ]
  in
  let groups =
    shared
      (fun () -> keeper_groups_of_snapshot profile_snapshot configured_names)
      (fun s -> s.groups)
  in
  let paths = shared (fun () -> dashboard_shell_paths_json config) (fun s -> s.paths) in
  ( { status; tasks; persisted_keepers; profiles; fleet; turns_24h; cost_24h; groups; paths }
  , `Assoc
      [ "generated_at", `String (Masc_domain.now_iso ())
      ; "status", status
      ; "paths", paths
      ; ( "counts"
        , `Assoc
            [ "agents", `Int general_agents
            ; "tasks", `Int tasks.count
            ; "tasks_done_24h", `Int tasks.done_24h
            ; "keepers", `Int active_keepers
            ; "persisted_keepers", Json_util.int_opt_to_json persisted_keepers
            ; "total_runtimes", `Int (general_agents + active_keepers)
            ] )
      ; "scorecard_24h", `Assoc scorecard
      ; "groups", groups
      ; "capabilities", Server_health_public.capabilities_json
      ; "persisted_keepers", Json_util.int_opt_to_json persisted_keepers
      ; "configured_keepers", `Int (List.length configured_names)
      ; "providers", provider_capacity_json ()
      ; "config_resolution", config_resolution
      ; "runtime_resolution", runtime_resolution
      ] )
;;

let dashboard_shell_payload_json ?(light = false) config =
  snd (render_shell ~light ~inputs:None config)
;;

let dashboard_shell_payloads config =
  let inputs, shell = render_shell ~light:false ~inputs:None config in
  let _, shell_light = render_shell ~light:true ~inputs:(Some inputs) config in
  { shell; shell_light }
;;
