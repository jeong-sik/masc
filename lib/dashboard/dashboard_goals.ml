(** Dashboard Goals — goal tree with explicit task linkage and direct
    goal-first observations. *)




(* Types + task helpers moved to Dashboard_goals_types. *)
include Dashboard_goals_types

module String_map = Map.Make (String)
module String_set = Set.Make (String)

let ( let* ) = Result.bind

let keeper_runtime_trust_snapshot_json ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  try Keeper_runtime_trust_snapshot.snapshot_json ~config ~meta with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      let error = Printexc.to_string exn in
      `Assoc
        [
          ("snapshot_status", `String "unavailable");
          ("snapshot_error", `String error);
          ("latest_causal_event", `Null);
          ("causal_timeline", `List []);
        ]





let read_forest_sources ~(config : Workspace.config) =
  let* goal_task_links = Workspace_goal_index.read_goal_task_links_authoritative_r config in
  let keeper_metas =
    (match Keeper_meta_store.keeper_names_result config with
     | Ok names -> names
     | Error detail ->
       Log.Keeper.warn "goal forest: keeper names unread: %s" detail;
       [])
    |> List.filter_map (fun keeper_name ->
           match Keeper_meta_store.read_meta config keeper_name with
           | Ok (Some meta) -> Some meta
           | Ok None | Error _ -> None)
  in
  Ok (Workspace_goal_index.build_task_goal_index ~goal_task_links (), keeper_metas)

let build_forest_with_activity_readers ~read_receipts ~read_trust
    ~(config : Workspace.config) ~goals ~tasks ~pending_approvals =
  let* goal_task_index, keeper_metas = read_forest_sources ~config in
  let keeper_metas_by_name =
    List.fold_left
      (fun acc (meta : Keeper_meta_contract.keeper_meta) ->
         String_map.update
           meta.name
           (function
            | Some _ as existing -> existing
            | None -> Some meta)
           acc)
      String_map.empty
      keeper_metas
  in
  let assigned_keeper_names =
    List.fold_left
      (fun acc (task : Masc_domain.task) ->
         match task_assignee task with
         | Some assignee when String_map.mem assignee keeper_metas_by_name ->
           String_set.add assignee acc
         | Some _ | None -> acc)
      String_set.empty
      tasks
    |> String_set.elements
  in
  let latest_receipts =
    read_receipts config assigned_keeper_names
  in
  (* A goal reads the runtime trust of the Keepers its tasks are assigned to,
     and nothing else. Computing every Keeper's snapshot up front cost the
     whole tree: on 2026-10-28 the 40 snapshots took 7.3 s of a 7.5 s tree,
     and the 19 Keepers any goal names took 2.0 s of them. Each snapshot is
     computed the first time a goal asks for it and kept in an immutable map
     for this build. *)
  let runtime_trust_of =
    let computed = Atomic.make String_map.empty in
    fun keeper_name ->
      match String_map.find_opt keeper_name (Atomic.get computed) with
      | Some trust -> Some trust
      | None ->
        match String_map.find_opt keeper_name keeper_metas_by_name with
        | None -> None
        | Some meta ->
          let trust = read_trust ~config ~meta in
          Atomic.set computed (String_map.add keeper_name trust (Atomic.get computed));
          Some trust
  in
  let context =
    {
      now_ts = Time_compat.now ();
      all_tasks = tasks;
      pending_approvals;
      keeper_metas;
      latest_receipts;
      runtime_trust_of;
      goal_task_index;
    }
  in
  Ok (goals |> List.map (build_tree context))

let build_forest_with_trust_reader =
  build_forest_with_activity_readers ~read_receipts:Keeper_execution_receipt.latest_json_by_keeper

let build_forest =
  build_forest_with_trust_reader ~read_trust:keeper_runtime_trust_snapshot_json



let read_goal_events ~(config : Workspace.config) =
  let path = Goal_store.goal_events_path config in
  if Workspace.path_exists config path then
    Fs_compat.load_jsonl_diagnostics path
  else
    [], 0

let build_goal_events_projection goal_events =
  let events_by_goal_id =
    let rev_map =
      List.fold_left
        (fun acc json ->
           match Json_util.get_string json "goal_id" with
           | Some goal_id ->
             let existing =
               Option.value
                 (Goal_store.Goal_id_map.find_opt goal_id acc)
                 ~default:[]
             in
             Goal_store.Goal_id_map.add goal_id (json :: existing) acc
           | None -> acc)
        Goal_store.Goal_id_map.empty
        goal_events
    in
    Goal_store.Goal_id_map.map List.rev rev_map
  in
  fun goal_id ->
    Option.value
      (Goal_store.Goal_id_map.find_opt goal_id events_by_goal_id)
      ~default:[]

(* One goal as the event log remembers it. Local to this reader: the JSON is the
   contract, and putting the record in the interface would invite a second
   reader of the same rows. *)
type snapshot_title =
  | No_snapshot_title
  | Committed_title of { version : int; title : string }
  | Conflicting_title of int

type goal_history_entry = {
  gh_opened_at : string option;
  gh_title : snapshot_title;
  gh_unordered_snapshot : bool;
  gh_last_phase : string option;
  gh_last_phase_at : string option;
}

let empty_goal_history_entry =
  { gh_opened_at = None; gh_title = No_snapshot_title; gh_unordered_snapshot = false;
    gh_last_phase = None; gh_last_phase_at = None }

(* Goals the event log remembers and goals.json no longer lists. goals.json
   holds only the current set, so a goal that reached a terminal phase and left
   it had no record anywhere that it had existed -- which is why "how many goals
   were opened" and "what were they" had no answer (#35359).

   This reads the log without asking the current list what to look for, which is
   the part [build_goal_events_projection] cannot do: its table holds every row,
   but its callers walk the current forest and so never ask about a goal that
   left.

   [opened_at] comes from [goal_created], and [title] from the latest creation
   or update with the greatest committed store version, never append order.
   Missing/invalid versions or conflicting latest titles report unknown title
   ordering rather than inventing a winner. A goal without a creation row reports no guessed opening. [closed_at]
   is filled only when the last phase reached is terminal -- a goal that left the
   list without one is a gap, and dating it would invent an outcome. A negative
   [lifetime_hours] is reported as measured rather than clamped: out-of-order
   rows are a fact about the log, not a number to tidy. Rows this reader does
   not recognise are counted and named under [coverage] instead of dropped. *)
let unlisted_goal_history_of_rows ~listed ~rows ~malformed_lines =
  let listed_set = String_set.of_list listed in
  let snapshot_title ~unordered_snapshot_rows current payload =
    match payload with
    | `Assoc fields ->
        (match List.filter (fun (key, _) -> String.equal key "store_version") fields,
               List.filter (fun (key, _) -> String.equal key "title") fields with
         | [ _, `Int version ], [ _, `String title ] when version > 0 ->
             let gh_title = match current.gh_title with
               | No_snapshot_title -> Committed_title {version; title}
               | Committed_title previous when version > previous.version ->
                   Committed_title {version; title}
               | Conflicting_title previous when version > previous ->
                   Committed_title {version; title}
               | Committed_title previous
                 when version = previous.version && not (String.equal title previous.title) ->
                   Conflicting_title version
               | Committed_title _ | Conflicting_title _ -> current.gh_title in
             unordered_snapshot_rows, {current with gh_title}
         | _ ->
             unordered_snapshot_rows + 1, {current with gh_unordered_snapshot = true})
    | _ ->
        unordered_snapshot_rows + 1, {current with gh_unordered_snapshot = true}
  in
  let note_unrecognised (seen, rev_names) name =
    if String_set.mem name seen
    then seen, rev_names
    else String_set.add name seen, name :: rev_names
  in
  let ( entries_by_goal_id
      , rows_without_goal_id
      , unordered_snapshot_rows
      , (_unrecognised_seen, unrecognised_rev) )
    =
    List.fold_left
      (fun ( entries
           , rows_without_goal_id
           , unordered_snapshot_rows
           , unrecognised_state )
           json ->
         match Json_util.get_string json "goal_id" with
         | None ->
           ( entries
           , rows_without_goal_id + 1
           , unordered_snapshot_rows
           , unrecognised_state )
         | Some goal_id when String_set.mem goal_id listed_set ->
           ( entries
           , rows_without_goal_id
           , unordered_snapshot_rows
           , unrecognised_state )
         | Some goal_id ->
           let ts = Json_util.get_string json "ts" in
           let payload = Yojson.Safe.Util.member "payload" json in
           let current =
             match Goal_store.Goal_id_map.find_opt goal_id entries with
             | Some entry -> entry
             | None -> empty_goal_history_entry
           in
           let unordered_snapshot_rows, unrecognised_state, updated =
             match Json_util.get_string json "event_type" with
             | Some "goal_created" ->
               let unordered_snapshot_rows, snapshot =
                 snapshot_title ~unordered_snapshot_rows current payload
               in
               ( unordered_snapshot_rows
               , unrecognised_state
               , { snapshot with gh_opened_at = ts } )
             | Some "goal_updated" ->
               let unordered_snapshot_rows, snapshot =
                 snapshot_title ~unordered_snapshot_rows current payload
               in
               unordered_snapshot_rows, unrecognised_state, snapshot
             | Some "goal_phase" ->
               ( unordered_snapshot_rows
               , unrecognised_state
               , { current with
                   gh_last_phase = Json_util.get_string payload "phase"
                 ; gh_last_phase_at = ts
                 } )
             | Some "goal_edited" ->
               (* A due date or priority edit changes neither when the goal opened
                  nor the phase it reached. *)
               unordered_snapshot_rows, unrecognised_state, current
             | Some other ->
               ( unordered_snapshot_rows
               , note_unrecognised unrecognised_state other
               , current )
             | None ->
               ( unordered_snapshot_rows
               , note_unrecognised unrecognised_state "(no event_type)"
               , current )
           in
           ( Goal_store.Goal_id_map.add goal_id updated entries
           , rows_without_goal_id
           , unordered_snapshot_rows
           , unrecognised_state ))
      (Goal_store.Goal_id_map.empty, 0, 0, (String_set.empty, []))
      rows
  in
  let lifetime_hours opened closed =
    match opened, closed with
    | Some opened, Some closed -> (
      match
        Masc_domain.parse_iso8601_opt opened, Masc_domain.parse_iso8601_opt closed
      with
      | Some opened, Some closed when Float.is_finite (closed -. opened) ->
        Some ((closed -. opened) /. 3600.)
      | (Some _, _) | (None, _) -> None)
    | (None, _) | (_, None) -> None
  in
  let entry_json (goal_id, entry) =
    (* Every phase is named rather than folded into a catch-all, so a phase
       added later stops the compiler here instead of silently reading as
       "still open". *)
    let reached_terminal =
      match Option.bind entry.gh_last_phase Goal_phase.of_string with
      | Some Goal_phase.Completed | Some Goal_phase.Dropped -> true
      | Some Goal_phase.Executing
      | Some Goal_phase.Verifying
      | Some (Goal_phase.Paused _ | Goal_phase.Blocked _)
      | Some Goal_phase.Awaiting_confirmation
      | None -> false
    in
    let closed_at = if reached_terminal then entry.gh_last_phase_at else None in
    `Assoc
      [ "goal_id", `String goal_id
      ; ("title", match entry.gh_title, entry.gh_unordered_snapshot with
          | Committed_title {title; _}, false -> `String title
          | (No_snapshot_title | Committed_title _ | Conflicting_title _), _ -> `Null)
      ; ("title_ordering", `String (match entry.gh_title, entry.gh_unordered_snapshot with
          | Committed_title _, false -> "committed"
          | Conflicting_title _, false -> "conflicting"
          | (No_snapshot_title | Committed_title _ | Conflicting_title _), _ -> "unknown"))
      ; "opened_at", Json_util.string_opt_to_json entry.gh_opened_at
      ; "closed_at", Json_util.string_opt_to_json closed_at
      ; "final_phase", Json_util.string_opt_to_json entry.gh_last_phase
      ; ( "lifetime_hours"
        , match lifetime_hours entry.gh_opened_at closed_at with
          | Some hours -> `Float hours
          | None -> `Null )
      ]
  in
  (* [Goal_id_map.bindings] yields entries ordered by [goal_id] directly without
     a secondary sort pass. *)
  let ordered = Goal_store.Goal_id_map.bindings entries_by_goal_id in
  `Assoc
    [ "unlisted", `List (List.map entry_json ordered)
    ; ( "coverage"
      , `Assoc
          [ "unordered_snapshot_rows", `Int unordered_snapshot_rows
          ; "malformed_event_lines", `Int malformed_lines
          ; "rows_without_goal_id", `Int rows_without_goal_id
          ; ( "unrecognised_event_types"
            , `List (List.rev_map (fun name -> `String name) unrecognised_rev) )
          ] )
    ]

(* The file read kept apart from the counting above, so the counting is testable
   without a workspace on disk. *)
let unlisted_goal_history_json ~(config : Workspace.config) ~goals =
  let rows, malformed_lines = read_goal_events ~config in
  unlisted_goal_history_of_rows
    ~listed:(List.map (fun (goal : Goal_store.goal) -> goal.id) goals)
    ~rows
    ~malformed_lines

let verification_projection ~config =
  let records_by_goal_id =
    Goal_verification.load_records_by_goal_id_authoritative config
  in
  fun (goal : Goal_store.goal) ->
    match records_by_goal_id with
    | Error detail -> Goal_verification.ledger_error_to_yojson detail
    | Ok records_by_goal_id ->
        let record =
          match Goal_store.Goal_id_map.find_opt goal.id records_by_goal_id with
          | Some record -> record
          | None ->
              (* The primary ledger decoded successfully and contains no row
                 for this Goal. Only this known absence projects idle; read
                 failures were returned above. *)
              Goal_verification.default_record ~goal_id:goal.id
        in
        Goal_verification.record_to_yojson_for_goal ~with_confirmation_timing:true ~goal record

let measurement_projection ~config =
  Goal_measurement.projection (Goal_measurement.load config)

let criterion_review_projection ~config =
  Goal_criterion_review.projector (Goal_criterion_review.load config)

let rec tree_node_to_json ?(events_for_goal = fun _ -> [])
    ?(verification_for_goal = fun _ -> Goal_verification.ledger_error_to_yojson "proof source not loaded")
    ?(measurement_for_goal = fun _ -> `Assoc [ "state", `String "not_loaded" ])
    ?(criterion_review_for_goal = fun _ -> `Assoc
      ["state", `String "unavailable"; "detail", `String "criterion review source not loaded"]) node =
  let goal = node.goal in
  let task_summary = task_summary_to_json node.tasks in
  `Assoc
    [
      ("id", `String goal.id);
      ("title", `String goal.title);
      ("criterion_revision", `String goal.criterion_revision);
      ("verification", verification_for_goal goal);
      ("measurement", measurement_for_goal goal);
      ("criterion_review", criterion_review_for_goal goal);
      ("phase", `String (Goal_phase.to_string goal.phase));
      ("resume_phase", Goal_phase.resume_phase_to_yojson goal.phase);
      ("phase_color", `String (goal_phase_color goal.phase));
      ("goal_fsm", goal_fsm_to_json goal node);
      ("priority", `Int goal.priority);
      ("measure", Goal_measure.to_yojson goal.measure);
      ("procedure", `String goal.procedure);
      ("due_date", Json_util.string_opt_to_json goal.due_date);
      ("last_review_note", Json_util.string_opt_to_json goal.last_review_note);
      ("tasks", `List (List.map task_to_tree_json node.tasks));
      ("task_count", `Int (List.length node.tasks));
      ("task_done_count",
       `Int
         (List.length
            (List.filter
               (fun (task : Masc_domain.task) -> task_is_done task)
               node.tasks)));
      ("task_summary", task_summary);
      (* The normalizer, not the raw ledger row. [build_goal_events_projection]
         hands back whatever [goal_events.jsonl] holds — {event_type, payload} —
         and every consumer of this field reads the normalized shape
         {kind, lane, title, summary, severity}. The detail view has always
         mapped through [goal_event_timeline_json] (see [build_goal_timeline]);
         the tree emitted the raw rows, so the dashboard's strict decoder
         dropped all of them and every goal read as having no history (#29299). *)
      ( "timeline_events",
        `List (List.map goal_event_timeline_json (events_for_goal goal.id)) );
      ( "children",
        `List
          (List.map
             (tree_node_to_json ~events_for_goal ~verification_for_goal
                ~measurement_for_goal ~criterion_review_for_goal)
             node.children) );
      ("child_count", `Int (List.length node.children));
      ("last_activity_at", `String node.last_activity_at);
      ("stagnation_seconds", Json_util.int_opt_to_json node.stagnation_seconds);
      ("activity_observation", `String node.activity_observation);
      ( "linked_keeper_names",
        `List
          (List.map (fun keeper_name -> `String keeper_name) node.linked_keeper_names)
      );
      ("pending_approval_count", `Int node.pending_approval_count);
      ("latest_keeper_ref", Json_util.string_opt_to_json node.latest_keeper_ref);
      ("latest_turn_ref", Json_util.int_opt_to_json node.latest_turn_ref);
      ("created_at", `String goal.created_at);
      ("updated_at", `String goal.updated_at);
    ]

(* A Goal store this build cannot read is answered with the one wire
   projection the MCP goal tools also send, [Goal_unavailable_envelope];
   the dashboard renders no line of its own. The
   Goal–Task link registry is a different source and keeps its own envelope. *)
let goal_task_links_unavailable_json detail =
  `Assoc
    [ "ok", `Bool false
    ; "error_code", `String "goal_task_links_unavailable"
    ; "error", `String detail
    ]

let goal_detail_json_ready ~(config : Workspace.config)
    ~(pending_approvals : Yojson.Safe.t list) ~goal_id :
    (Yojson.Safe.t, string) result =
  match Goal_store.list_goals_result config () with
  | Error detail -> Ok (Goal_unavailable_envelope.to_yojson detail)
  | Ok goals ->
  let tasks = Workspace.get_tasks_safe config in
  let goal_events, _ = read_goal_events ~config in
  let events_for_goal = build_goal_events_projection goal_events in
  let verification_for_goal = verification_projection ~config in
  let measurement_for_goal = measurement_projection ~config in
  let criterion_review_for_goal = criterion_review_projection ~config in
  match build_forest ~config ~goals ~tasks ~pending_approvals with
  | Error detail -> Ok (goal_task_links_unavailable_json detail)
  | Ok forest ->
  let all_nodes = flatten_tree [] forest in
  match List.find_opt (fun (node : tree_node) -> String.equal node.goal.id goal_id) all_nodes with
  | None -> Error (Printf.sprintf "Goal %s not found" goal_id)
  | Some node ->
      let linked_keeper_set = String_set.of_list node.linked_keeper_names in
      let latest_receipts_by_keeper =
        Keeper_execution_receipt.latest_json_by_keeper
          config
          node.linked_keeper_names
        |> List.fold_left
             (fun acc (keeper_name, receipt) ->
                String_map.update
                  keeper_name
                  (function
                   | Some _ as existing -> existing
                   | None -> Some receipt)
                  acc)
             String_map.empty
      in
      let keeper_details =
        (match Keeper_meta_store.keeper_names_result config with
         | Ok names -> names
         | Error detail ->
           Log.Keeper.warn "goal detail: keeper names unread: %s" detail;
           [])
        |> List.filter_map (fun keeper_name ->
               match Keeper_meta_store.read_meta config keeper_name with
               | Ok (Some meta) when String_set.mem meta.name linked_keeper_set ->
                   let latest_receipt =
                     String_map.find_opt meta.name latest_receipts_by_keeper
                   in
                   let runtime_trust =
                     keeper_runtime_trust_snapshot_json ~config ~meta
                   in
                   Some
                     {
                       meta;
                       latest_receipt;
                       runtime_trust;
                     }
               | Ok None | Error _ | Ok (Some _) -> None)
      in
      let approvals =
        pending_approvals |> List.filter (approval_matches_goal goal_id)
      in
      let latest_receipts =
        keeper_details
        |> List.filter_map (fun detail ->
               detail.latest_receipt |> Option.map (fun receipt -> receipt))
      in
      let goal_events = events_for_goal goal_id in
      Ok
        (`Assoc
          [
            ("generated_at", `String (Masc_domain.now_iso ()));
            ( "approval_queue_state",
              Keeper_approval_queue_result.approval_queue_ready_state_json );
            ("goal", tree_node_to_json ~events_for_goal ~verification_for_goal
                        ~measurement_for_goal ~criterion_review_for_goal node);
            ("linked_tasks", `List (List.map task_to_tree_json node.tasks));
            ("linked_keepers", `List (List.map goal_detail_keeper_json keeper_details));
            ("approvals", `List approvals);
            ("execution_receipts", `List latest_receipts);
            ( "timeline",
              `List
                (build_goal_timeline node keeper_details approvals goal_events) );
          ])

let goal_detail_json_with_pending_reader
    ~(read_pending :
       base_path:string ->
       (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result)
    ~(config : Workspace.config) ~goal_id =
  match read_pending ~base_path:config.base_path with
  | Ok pending_approvals ->
      goal_detail_json_ready ~config ~pending_approvals ~goal_id
  | Error error ->
      Ok
        (`Assoc
          [
            ("generated_at", `String (Masc_domain.now_iso ()));
            ( "approval_queue_state",
              Keeper_approval_queue_result.approval_queue_unavailable_state_json
                error );
            ("goal", `Null);
            ("linked_tasks", `Null);
            ("linked_keepers", `Null);
            ("approvals", `Null);
            ("execution_receipts", `Null);
            ("timeline", `Null);
          ])

let goal_detail_json ~(config : Workspace.config) ~goal_id =
  goal_detail_json_with_pending_reader
    ~read_pending:
      Keeper_approval_queue.list_pending_dashboard_json_for_workspace
    ~config ~goal_id

type tree_view = Full_tree | Work_tree | Pulse_summary

let pulse_goal_node_json (goal : Goal_store.goal) links =
  `Assoc
    [ "id", `String goal.id
    ; "title", `String goal.title
    ; "phase", `String (Goal_phase.to_string goal.phase)
    ; "task_summary", task_summary_to_json links.linked_tasks
    ; "pending_approval_count", `Int (List.length links.linked_approvals)
    ; "linked_keeper_names", `List (List.map (fun name -> `String name) links.linked_keepers)
    ; "updated_at", `String goal.updated_at
    ; "children", `List []
    ]

let full_goals_tree_renderer ~config ~goals ~pending_approvals =
  (* Both views belong to this read: a second load could include later appends
     only in the unlisted history, as well as parsing the whole log twice. *)
  let goal_events, malformed_lines = read_goal_events ~config in
  let events_for_goal = build_goal_events_projection goal_events in
  let verification_for_goal = verification_projection ~config in
  let measurement_for_goal = measurement_projection ~config in
  let criterion_review_for_goal = criterion_review_projection ~config in
  fun forest ->
  let all_nodes = flatten_tree [] forest in
  let total_goals = List.length goals in
  let total_tasks =
    List.fold_left
      (fun acc (node : tree_node) -> acc + List.length node.tasks)
      0 all_nodes
  in
  let done_tasks =
    List.fold_left
      (fun acc (node : tree_node) ->
        acc
        + List.length
            (List.filter
               (fun (task : Masc_domain.task) -> task_is_done task)
               node.tasks))
      0 all_nodes
  in

  let active_goal_count =
    goals
    |> List.filter (fun (goal : Goal_store.goal) ->
           goal.phase = Goal_phase.Executing)
    |> List.length
  in
  let pending_approval_total = List.length pending_approvals in
  `Assoc
    [
      ("generated_at", `String (Masc_domain.now_iso ()));
      ( "approval_queue_state",
        Keeper_approval_queue_result.approval_queue_ready_state_json );
      ( "tree",
        `List
          (List.map
             (tree_node_to_json ~events_for_goal ~verification_for_goal
                ~measurement_for_goal ~criterion_review_for_goal)
             forest) );
      ( "summary",
        `Assoc
          [
            ("total_goals", `Int total_goals);
            ("active_goals", `Int active_goal_count);
            ( "phase_counts",
              `Assoc (List.map (fun kind ->
                Goal_phase.Kind.to_string kind,
                `Int (List.length (List.filter (fun (g : Goal_store.goal) -> Goal_phase.kind g.phase = kind) goals)))
                Goal_phase.Kind.all) );
            ("total_tasks", `Int total_tasks);
            ("done_tasks", `Int done_tasks);
            ("pending_approvals", `Int pending_approval_total);
          ] );
      ( "goal_history",
        unlisted_goal_history_of_rows
          ~listed:(List.map (fun (goal : Goal_store.goal) -> goal.id) goals)
          ~rows:goal_events ~malformed_lines );
    ]

let work_goals_tree_json ~config forest =
  let verification = verification_projection ~config in
  let criterion_review =
    Goal_criterion_review.summary_projector (Goal_criterion_review.load config)
  in
  let task_ref (task : Masc_domain.task) =
    `Assoc
      [ "id", `String task.id
      ; "title", `String task.title
      ; "status", `String (Masc_domain.task_status_to_string task.task_status)
      ; "assignee", Json_util.string_opt_to_json (task_assignee task)
      ; "priority", `Int task.priority ]
  in
  let rec work_node (node : tree_node) =
    let goal = node.goal in
    let fields = Yojson.Safe.Util.to_assoc (Goal_store.goal_to_yojson goal) in
    `Assoc (fields @
      [ "criterion_review", criterion_review goal
      ; "verification", verification goal
      ; "tasks", `List (List.map task_ref node.tasks)
      ; "task_count", `Int (List.length node.tasks)
      ; "pending_approval_count", `Int node.pending_approval_count
      ; "activity_observation", `String node.activity_observation
      ; "last_activity_at", `String node.last_activity_at
      ; "stagnation_seconds", Json_util.int_opt_to_json node.stagnation_seconds
      ; "children", `List (List.map work_node node.children) ])
  in
  `Assoc
    [ "generated_at", `String (Masc_domain.now_iso ())
    ; "approval_queue_state", Keeper_approval_queue_result.approval_queue_ready_state_json
    ; "tree", `List (List.map work_node forest) ]

let pulse_goals_tree_json ~config ~goals ~tasks ~pending_approvals =
  let* goal_task_index, keeper_metas = read_forest_sources ~config in
  let links_for = select_goal_links ~tasks ~pending_approvals ~keeper_metas ~goal_task_index in
  Ok (`Assoc
    [ "generated_at", `String (Masc_domain.now_iso ())
    ; "approval_queue_state", Keeper_approval_queue_result.approval_queue_ready_state_json
    ; "tree", `List (List.map (fun goal -> pulse_goal_node_json goal (links_for goal)) goals)
    ; "summary", `Assoc [ "pending_approvals", `Int (List.length pending_approvals) ]
    ])

let dashboard_goals_tree_json_ready ~build_full_forest ~(config : Workspace.config)
    ~(pending_approvals : Yojson.Safe.t list) view : Yojson.Safe.t =
  match Goal_store.list_goals_result config () with
  | Error detail -> Goal_unavailable_envelope.to_yojson detail
  | Ok goals ->
    let tasks = Workspace.get_tasks_safe config in
    let projected =
      match view with
      | Full_tree ->
        let render = full_goals_tree_renderer ~config ~goals ~pending_approvals in
        Result.map render (build_full_forest ~config ~goals ~tasks ~pending_approvals)
      | Work_tree ->
        Result.map (work_goals_tree_json ~config)
          (build_full_forest ~config ~goals ~tasks ~pending_approvals)
      | Pulse_summary -> pulse_goals_tree_json ~config ~goals ~tasks ~pending_approvals
    in
    match projected with
    | Error detail -> goal_task_links_unavailable_json detail
    | Ok json -> json

let dashboard_goals_tree_json_with_pending_reader ~build_full_forest
    ~(read_pending :
       base_path:string ->
       (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result)
    ~(config : Workspace.config) view =
  match read_pending ~base_path:config.base_path with
  | Ok pending_approvals ->
      dashboard_goals_tree_json_ready ~build_full_forest ~config ~pending_approvals view
  | Error error ->
      `Assoc
        [
          ("generated_at", `String (Masc_domain.now_iso ()));
          ( "approval_queue_state",
            Keeper_approval_queue_result.approval_queue_unavailable_state_json error );
          ("tree", `Null);
          ("summary", `Null);
        ]

let dashboard_goals_tree_for_view_with_activity_readers
    ~read_receipts ~read_trust ~(config : Workspace.config) view =
  dashboard_goals_tree_json_with_pending_reader
    ~build_full_forest:(build_forest_with_activity_readers ~read_receipts ~read_trust)
    ~read_pending:
      Keeper_approval_queue.list_pending_dashboard_json_for_workspace
    ~config view

let dashboard_goals_tree_for_view =
  dashboard_goals_tree_for_view_with_activity_readers
    ~read_receipts:Keeper_execution_receipt.latest_json_by_keeper
    ~read_trust:keeper_runtime_trust_snapshot_json

let dashboard_goals_tree_json ~config = dashboard_goals_tree_for_view ~config Full_tree
