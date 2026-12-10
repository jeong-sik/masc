type lane_configuration =
  | Configured of
      { admitted_slots : string list
      ; bindings : (string * Agent_core.Exact_output.binding_observation) list
      ; cli_slots : string list
      ; dropped_slots : string list
      ; declared_slots : string list
          (** [slots] in the order the file writes them, admitted or not. The
              three lists above are an admission reading and cannot be put back
              in file order once a sibling was rejected, so an editor that
              moves or drops one slot needs this to say where the slot sits. *)
      ; declared_cli_slots : string list
          (** [cli_slots] in source order, including any client admission rejected. *)
      ; admission_error : string option
      }
  | Disabled of { declared_slots : string list; declared_cli_slots : string list }
  | Unconfigured of string
  | Registry_unavailable of string

type terminal_kind =
  | Succeeded
  | Failed
  | Cancelled

type observed_terminal =
  { kind : terminal_kind
  ; elapsed_s : float option
    (** Only an actual measured duration can supply latency/finish statistics.
        Unknown and replay interruption durations remain absent. *)
  ; answered_by : answered_by
  }

(* Who a finished run's record names. The run registry keeps one
   [selected_slot : string option], and [None] means different things
   depending on how the run ended, so the reading is made here, once, from
   the typed row. *)
and answered_by =
  | Slot of string
  | Vendor_system_one
      (** A Board Attention run that succeeded without a slot. The registry
          contract (exact_lane_run_registry.mli, [mark_completed]) says
          Vendor System One answers before any HTTP or CLI slot is bound and
          leaves [selected_slot] empty; every other success binds one. *)
  | Closed_by_restart
      (** Closed on replay after a restart; replay cannot know the slot. *)
  | No_slot
      (** Finished without a slot for another reason: it failed or was
          cancelled before one was bound, or its producer recorded none. *)

type observed_status =
  | Running
  | Terminal of observed_terminal

type observation_id =
  | Exact_id of string
  | Task_verification_id of string
  | Goal_verification_id of string

type observed_run =
  { observation_id : observation_id
  ; lane : Lane_run_identity.t
  ; started_at : float
  ; status : observed_status
  }

type lane_spec =
  { lane : Standalone_lane.t
  ; label : string
  ; purpose : string
  ; required : bool
  }

(* Every lane's row. The label and purpose come from [Lane_manifest] and the
   obligation from [Standalone_lane.obligation], the one place each is
   written; both are exhaustive, so a lane added to [Standalone_lane.t] does
   not compile there until it has them. *)
let lane_spec (lane : Standalone_lane.t) =
  { lane
  ; label = Lane_manifest.label (Lane_id.Exact lane)
  ; purpose = Lane_manifest.purpose (Lane_id.Exact lane)
  ; required =
      (match Standalone_lane.obligation lane with
       | Standalone_lane.Required -> true
       | Standalone_lane.Optional -> false)
  }
;;

(* The order the Lanes table draws: the two required lanes first. That is not
   [Standalone_lane.all]'s order, which the runtime file editor keeps, so the
   list is its own; test_server_standalone_lane_projection holds it to
   [Standalone_lane.all] as a set. *)
let lane_specs =
  List.map
    lane_spec
    [ Standalone_lane.Board_attention
    ; Standalone_lane.Hitl_auto_judge
    ; Standalone_lane.Librarian
    ; Standalone_lane.Verifier
    ; Standalone_lane.Candle_appraiser
    ; Standalone_lane.Librarian_memory
    ; Standalone_lane.Workspace_memory_curator
    ]
;;

(* The overview above joins three durable registries into all declared lanes. The run
   drill-down must read the same set: serving only [Exact_lane_run_registry]
   made the Verifier row open an empty list even while its task and Goal
   registries held reviews, tool observations, and verdicts. Keep the source
   variant private so no caller can accidentally flatten away which durable
   record owns the detail. *)
type retained_run =
  | Exact_run of Exact_lane_run_registry.run
  | Task_verification_run of Verification_run_registry.run
  | Goal_verification_run of Goal_verification_run_registry.run

(* The run list serves this many runs when no limit is asked for, and never
   more than the maximum. Both are bounded because a retained exact output run
   carries its whole prompt. *)
let run_page_default = 50
let run_page_max = 200

type run_kind = Exact_output | Task_verification | Goal_verification
[@@deriving enumerate]

let run_kind_label = function
  | Exact_output -> "exact_output"
  | Task_verification -> "task_verification"
  | Goal_verification -> "goal_verification"
;;

let run_kind_of_string value =
  match
    List.find_opt
      (fun kind -> String.equal (run_kind_label kind) value)
      all_of_run_kind
  with
  | Some kind -> Ok kind
  | None ->
    Error (Printf.sprintf
      "unknown standalone run kind %S; expected exact_output, task_verification, or goal_verification"
      value)
;;

(* The run list's [status] query. Only [running] exists: the Quotas now tab
   asks for the runs still open, and a client that filtered one page of
   recent runs would lose a long run behind newer ones (Quotas RFC D13). *)
type status_filter = Running_only

let status_filter_of_string = function
  | "running" -> Ok Running_only
  | value -> Error (Printf.sprintf "unknown run status %S; expected running" value)
;;

let retained_run_kind = function
  | Exact_run _ -> Exact_output
  | Task_verification_run _ -> Task_verification
  | Goal_verification_run _ -> Goal_verification
;;

(* A skipped verifier scan is retained beside the Goal
   reviews but is not a lane run: no lane admitted it and no model ran. The
   lane overview and the run drill-down read only the reviews; the skipped
   scans are served by GraphQL [Query.goalVerificationRuns]. *)
let retained_goal_reviews () =
  Goal_verification_run_registry.list_runs (Goal_verification_run_registry.global ())
  |> List.filter_map (function
    | Goal_verification_run_registry.Review run -> Some run
    | Goal_verification_run_registry.Scan_skipped _ -> None)
;;

type detail_lookup =
  | Detail_found of Yojson.Safe.t
  | Detail_not_found
  | Detail_ambiguous

let retained_run_id = function
  | Exact_run run -> run.Exact_lane_run_registry.run_id
  | Task_verification_run run -> run.Verification_run_registry.verification_id
  | Goal_verification_run run -> run.Goal_verification_run_registry.run_id
;;

(* Registered and not yet finished. A completion that failed to persist has
   finished, so it is not running. *)
let retained_run_is_running = function
  | Exact_run run ->
    (match run.Exact_lane_run_registry.status with
     | Exact_lane_run_registry.Running -> true
     | Exact_lane_run_registry.Completed _
     | Exact_lane_run_registry.Completion_persistence_failed _ -> false)
  | Task_verification_run run ->
    (match run.Verification_run_registry.status with
     | Verification_run_registry.Running -> true
     | Verification_run_registry.Completed _ -> false)
  | Goal_verification_run run ->
    (match run.Goal_verification_run_registry.status with
     | Goal_verification_run_registry.Running -> true
     | Goal_verification_run_registry.Completed _ -> false)
;;

let retained_run_lane = function
  | Exact_run run ->
    Exact_lane_run_registry.lane_id run.Exact_lane_run_registry.lane
  | Task_verification_run _ | Goal_verification_run _ ->
    Lane_run_identity.to_id Lane_run_identity.Verifier
;;

let retained_run_started_at = function
  | Exact_run run -> run.Exact_lane_run_registry.started_at
  | Task_verification_run run -> run.Verification_run_registry.started_at
  | Goal_verification_run run -> run.Goal_verification_run_registry.started_at
;;

let known_lane lane_id = Option.is_some (Lane_run_identity.of_id lane_id)
;;

let selected_slot_field = function
  | None -> "selected_slot", `Null
  | Some slot -> "selected_slot", `String slot
;;

let task_verification_summary_fields (run : Verification_run_registry.run) =
  let completion =
    match run.status with
    | Verification_run_registry.Running -> []
    | Verification_run_registry.Completed
        { evaluator_runtime; elapsed_s; _ } ->
      [ "elapsed_s", `Float elapsed_s; selected_slot_field evaluator_runtime ]
  in
  [ "run_id", `String run.verification_id
  ; "run_kind", `String (run_kind_label Task_verification)
  ; "lane", `String (Lane_run_identity.to_id Lane_run_identity.Verifier)
  ; "subject_id", `String run.task_id
  ; "actor", `String run.authority_actor
  ; "started_at", `Float run.started_at
  ; "status", `String (Verification_run_registry.status_label run.status)
  ]
  @ completion
;;

let goal_verification_summary_fields (run : Goal_verification_run_registry.run) =
  let completion =
    match run.status with
    | Goal_verification_run_registry.Running -> []
    | Goal_verification_run_registry.Completed
        { evaluator_runtime; elapsed_s; _ } ->
      [ "elapsed_s", `Float elapsed_s; selected_slot_field evaluator_runtime ]
  in
  [ "run_id", `String run.run_id
  ; "run_kind", `String (run_kind_label Goal_verification)
  ; "lane", `String (Lane_run_identity.to_id Lane_run_identity.Verifier)
  ; "subject_id", `String run.goal_id
  ; "actor", `String run.authority_actor
  ; "started_at", `Float run.started_at
  ; "status", `String (Goal_verification_run_registry.status_label run.status)
  ]
  @ completion
;;

let assoc_fields = function
  | `Assoc fields -> fields
  | _ -> invalid_arg "standalone lane run serializer returned a non-object"
;;

let retained_run_summary_json = function
  | Exact_run run ->
    `Assoc
      (("run_kind", `String (run_kind_label Exact_output))
       :: assoc_fields (Exact_lane_run_registry.run_summary_to_yojson run))
  | Task_verification_run run -> `Assoc (task_verification_summary_fields run)
  | Goal_verification_run run -> `Assoc (goal_verification_summary_fields run)
;;

let verifier_input ~kind ~subject_key ~subject_id fields =
  `Assoc
    [ "kind", `String "exact"
    ; ( "payload"
      , `Assoc
          ([ "kind", `String kind; subject_key, `String subject_id ] @ fields) )
    ]
;;

let retained_run_skill_evidence_json = function
  | Exact_run run ->
    (match run.Exact_lane_run_registry.lane with
     | Exact_lane_run_registry.Librarian
     | Exact_lane_run_registry.Hitl_auto_judge
     | Exact_lane_run_registry.Board_attention
     | Exact_lane_run_registry.Candle_appraiser ->
       `Assoc [ "state", `String "no_keeper_skills" ])
  | Task_verification_run _ | Goal_verification_run _ ->
    `Assoc [ "state", `String "no_keeper_skills" ]
;;

let retained_run_detail_json run =
  let with_skill_evidence fields =
    let available =
      Exact_lane_run_registry.availability_to_yojson Exact_lane_run_registry.Available
    in
    let verifier_availability has_output =
      [ "payload_availability", `Assoc
          [ "input", available; "output", (if has_output then available else `Null) ] ]
    in
    let availability =
      match run with
      | Exact_run _ -> []
      | Task_verification_run run ->
        verifier_availability
          (match run.Verification_run_registry.status with Running -> false | Completed _ -> true)
      | Goal_verification_run run ->
        verifier_availability
          (match run.Goal_verification_run_registry.status with Running -> false | Completed _ -> true)
    in
    `Assoc (("skill_evidence", retained_run_skill_evidence_json run) :: availability @ fields)
  in
  match run with
  | Exact_run run ->
    with_skill_evidence
      (("run_kind", `String (run_kind_label Exact_output))
       :: assoc_fields (Exact_lane_run_registry.run_to_yojson run))
  | Task_verification_run run ->
    let output =
      match run.Verification_run_registry.status with
      | Verification_run_registry.Running -> []
      | Verification_run_registry.Completed _ ->
        [ "output", Verification_run_registry.run_to_yojson run ]
    in
    with_skill_evidence
      (task_verification_summary_fields run
       @ [ ( "input"
           , verifier_input
               ~kind:(run_kind_label Task_verification)
               ~subject_key:"task_id"
               ~subject_id:run.task_id
               [ "producer", `String run.producer
               ; "authority_kind", `String (Verification_run_registry.authority_kind_to_string run.authority_kind)
               ; "authority_actor", `String run.authority_actor
               ] ) ]
       @ output)
  | Goal_verification_run run ->
    let output =
      match run.Goal_verification_run_registry.status with
      | Goal_verification_run_registry.Running -> []
      | Goal_verification_run_registry.Completed _ ->
        [ "output", Goal_verification_run_registry.run_to_yojson run ]
    in
    with_skill_evidence
      (goal_verification_summary_fields run
       @ [ ( "input"
           , verifier_input
               ~kind:(run_kind_label Goal_verification)
               ~subject_key:"goal_id"
               ~subject_id:run.goal_id
               [ "review_kind", `String "proof"
               ; "request_id", `String run.request_id
               ; "criterion", Goal_store.criterion_to_yojson run.criterion
               ; "authority_actor", `String run.authority_actor
               ] ) ]
       @ output)
;;

let newer_first left right =
  match Float.compare (retained_run_started_at right) (retained_run_started_at left) with
  | 0 -> String.compare (retained_run_id right) (retained_run_id left)
  | order -> order
;;

let is_older_than ~before run =
  match before with
  | None -> true
  | Some (started_at, run_id) ->
    Float.compare (retained_run_started_at run) started_at < 0
    || (Float.equal (retained_run_started_at run) started_at
        && String.compare (retained_run_id run) run_id < 0)
;;

let retained_runs ~exact_runs ~verification_runs ~goal_verification_runs =
  List.map (fun run -> Exact_run run) exact_runs
  @ List.map (fun run -> Task_verification_run run) verification_runs
  @ List.map (fun run -> Goal_verification_run run) goal_verification_runs
;;

let take_page ~limit runs =
  let rec loop taken count = function
    | [] -> List.rev taken, false
    | _ :: _ when count >= limit -> List.rev taken, true
    | run :: rest -> loop (run :: taken) (count + 1) rest
  in
  if limit <= 0 then [], false else loop [] 0 runs
;;

type run_page =
  { page_runs : retained_run list
  ; page_total : int
  ; page_has_more : bool
  }

(* The filters apply before the page is cut, so [total] counts every run the
   filters let through and a quiet lane is not hidden behind a busier one. *)
let select_run_page
      ~limit
      ~before
      ~lane
      ~run_kind
      ~status
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs
  =
  let all =
    retained_runs ~exact_runs ~verification_runs ~goal_verification_runs
    |> List.filter (fun run ->
      match status with
      | None -> true
      | Some Running_only -> retained_run_is_running run)
    |> List.filter (fun run ->
      match run_kind with
      | None -> true
      | Some kind -> retained_run_kind run = kind)
  in
  let relevant =
    match lane with
    | None -> all
    | Some lane_id ->
      List.filter (fun run -> String.equal (retained_run_lane run) lane_id) all
  in
  let candidates =
    relevant |> List.filter (is_older_than ~before) |> List.sort newer_first
  in
  let runs, has_more = take_page ~limit candidates in
  { page_runs = runs; page_total = List.length relevant; page_has_more = has_more }
;;

let recent_run_page_json_with
      ~limit
      ~before
      ~lane
      ~run_kind
      ~status
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs
  =
  match lane with
  | Some lane_id when not (known_lane lane_id) ->
    Error (Printf.sprintf "unknown standalone lane %S" lane_id)
  | None | Some _ ->
    let page =
      select_run_page
        ~limit
        ~before
        ~lane
        ~run_kind
        ~status
        ~exact_runs
        ~verification_runs
        ~goal_verification_runs
    in
    Ok
      (`Assoc
        [ "generated_at", `String (Masc_domain.now_iso ())
        ; "count", `Int (List.length page.page_runs)
        ; "total", `Int page.page_total
        ; "has_more", `Bool page.page_has_more
        ; "runs", `List (List.map retained_run_summary_json page.page_runs)
        ])
;;

let registered_runs () =
  ( Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
  , Verification_run_registry.list_runs (Verification_run_registry.global ())
  , retained_goal_reviews () )
;;

let recent_run_page_json ~limit ~before ~lane ~run_kind ~status =
  let exact_runs, verification_runs, goal_verification_runs = registered_runs () in
  recent_run_page_json_with
    ~limit
    ~before
    ~lane
    ~run_kind
    ~status
    ~exact_runs
    ~verification_runs
    ~goal_verification_runs
;;

let run_detail_json_with
      ~run_id
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs
  =
  let matches =
    retained_runs ~exact_runs ~verification_runs ~goal_verification_runs
    |> List.filter (fun run -> String.equal (retained_run_id run) run_id)
  in
  match matches with
  | [] -> Detail_not_found
  | [ run ] ->
    Detail_found
      (`Assoc
        [ "generated_at", `String (Masc_domain.now_iso ())
        ; "run", retained_run_detail_json run
        ])
  | _ -> Detail_ambiguous
;;

let run_detail_json ~run_id =
  let exact_runs =
    match Exact_lane_run_registry.get (Exact_lane_run_registry.global ()) ~run_id with
    | Some run -> [ run ]
    | None -> []
  in
  run_detail_json_with
    ~run_id
    ~exact_runs
    ~verification_runs:
      (Verification_run_registry.list_runs (Verification_run_registry.global ()))
    ~goal_verification_runs:(retained_goal_reviews ())
;;

let terminal_kind_to_string = function
  | Succeeded -> "succeeded"
  | Failed -> "failed"
  | Cancelled -> "cancelled"
;;

let json_float_opt = function
  | None -> `Null
  | Some value -> `Float value
;;

let json_string_opt = function
  | None -> `Null
  | Some value -> `String value
;;

type jev_lane_readiness =
  | Jev_off
  | Jev_configured of { destinations : Typesafeai_client.destination_id list }
  | Jev_cli_only
  | Jev_lane_unavailable

let jev_lane_readiness configuration = function
  | Typesafeai_config.Off -> Jev_off
  | Typesafeai_config.Configured { destinations } ->
    (match configuration with
     | Configured { admitted_slots = _ :: _; _ } -> Jev_configured { destinations }
     | Configured { admitted_slots = []; cli_slots = _ :: _; _ } -> Jev_cli_only
     | Configured { admitted_slots = []; cli_slots = []; _ }
     | Disabled _ | Unconfigured _ | Registry_unavailable _ -> Jev_lane_unavailable)
;;

let jev_readiness_json = function
  | Jev_off -> `Assoc [ "state", `String "off" ]
  | Jev_cli_only -> `Assoc [ "state", `String "cli_only" ]
  | Jev_lane_unavailable -> `Assoc [ "state", `String "lane_unavailable" ]
  | Jev_configured { destinations } ->
    `Assoc
      [ "state", `String "configured"
      ; "destinations", `List (List.map Typesafeai_client.destination_id_to_yojson destinations)
      ]
;;

let terminal_of_exact_outcome = function
  | Exact_lane_run_registry.Succeeded -> Succeeded
  | Exact_lane_run_registry.Cancelled -> Cancelled
  | Exact_lane_run_registry.Failed _ -> Failed
;;

let exact_answered_by ~lane ~outcome ~origin selected_slot =
  match origin with
  | Exact_lane_run_registry.Restart_replay -> Closed_by_restart
  | Exact_lane_run_registry.Producer -> match selected_slot with
    | Some slot -> Slot slot
    | None -> match lane,outcome with
      | Exact_lane_run_registry.Board_attention,Exact_lane_run_registry.Succeeded -> Vendor_system_one
      | (Exact_lane_run_registry.Board_attention | Librarian | Hitl_auto_judge | Candle_appraiser),
        (Exact_lane_run_registry.Succeeded | Cancelled | Failed _) -> No_slot
;;

let optional_slot = function
  | Some slot -> Slot slot
  | None -> No_slot
;;

let observed_exact_run (run : Exact_lane_run_registry.run) =
  let status =
    match run.status with
    | Exact_lane_run_registry.Running -> Running
    | Exact_lane_run_registry.Completed { outcome; origin; elapsed_s; selected_slot; _ } ->
      Terminal
        { kind = terminal_of_exact_outcome outcome
        ; elapsed_s
        ; answered_by = exact_answered_by ~lane:run.lane ~outcome ~origin selected_slot
        }
    | Exact_lane_run_registry.Completion_persistence_failed
        { intended_outcome; elapsed_s; selected_slot; _ } ->
      (* Counted as Failed: the record did not persist. Who answered is still
         the intended outcome's answer. *)
      Terminal
        { kind = Failed
        ; elapsed_s
        ; answered_by =
            exact_answered_by ~lane:run.lane ~outcome:intended_outcome ~origin:Exact_lane_run_registry.Producer selected_slot
        }
  in
  { observation_id = Exact_id run.run_id
  ; lane = Exact_lane_run_registry.run_lane run.lane; started_at = run.started_at; status }
;;

(* Success for this lane means A VERDICT WAS PRODUCED. [Not_reviewed] is
   emitted when every evaluator slot was exhausted without a verdict
   (Evaluator_unavailable / Invalid_verdict) — counting it as succeeded made
   the panel unreadable as a judgement metric (lane audit W5). *)
let terminal_of_verification_outcome = function
  | Verification_run_registry.Infrastructure_unavailable _
  | Verification_run_registry.Commit_failed _
  | Verification_run_registry.Raised _
  | Verification_run_registry.Execution_pending _
  | Verification_run_registry.Execution_repair_required _
  | Verification_run_registry.Not_reviewed _ -> Failed
  | Verification_run_registry.Approved _
  | Verification_run_registry.Rejected _ -> Succeeded
  | Verification_run_registry.Review_cancelled _ -> Cancelled
  | Verification_run_registry.Superseded_by _ -> Cancelled
;;

let observed_verification_run (run : Verification_run_registry.run) =
  let status =
    match run.status with
    | Verification_run_registry.Running -> Running
    | Verification_run_registry.Completed
        { outcome; evaluator_runtime; elapsed_s; _ } ->
      Terminal
        { kind = terminal_of_verification_outcome outcome
        ; elapsed_s = Some elapsed_s
        ; answered_by = optional_slot evaluator_runtime
        }
  in
  { observation_id = Task_verification_id run.verification_id
  ; lane = Lane_run_identity.Verifier; started_at = run.started_at; status }
;;

let terminal_of_goal_verification_outcome ~evaluated_verdict = function
  | Goal_verification_run_registry.Review_cancelled _ -> Cancelled
  | Goal_verification_run_registry.Raised _
  | Goal_verification_run_registry.Deferred _
  | Goal_verification_run_registry.Reviewed
  | Goal_verification_run_registry.Committed
  | Goal_verification_run_registry.Superseded _ ->
    (* This is judgement production, not application success. Replacing a
       request, or a later commit failure, cannot change whether it evaluated. *)
    (match evaluated_verdict with Some _ -> Succeeded | None -> Failed)
;;

let observed_goal_verification_run (run : Goal_verification_run_registry.run) =
  let status =
    match run.status with
    | Goal_verification_run_registry.Running -> Running
    | Goal_verification_run_registry.Completed
        { outcome; evaluated_verdict; evaluator_runtime; elapsed_s; _ } ->
      Terminal
        { kind = terminal_of_goal_verification_outcome ~evaluated_verdict outcome
        ; elapsed_s = Some elapsed_s
        ; answered_by = optional_slot evaluator_runtime
        }
  in
  { observation_id = Goal_verification_id run.run_id
  ; lane = Lane_run_identity.Verifier; started_at = run.started_at; status }
;;

let p50 values =
  match List.sort Float.compare values with
  | [] -> None
  | sorted -> Some (List.nth sorted (List.length sorted / 2))
;;

let compare_observation_id (a : observation_id) (b : observation_id) =
  let rank = function
    | Exact_id _ -> 0
    | Task_verification_id _ -> 1
    | Goal_verification_id _ -> 2
  in
  match a, b with
  | Exact_id x, Exact_id y
  | Task_verification_id x, Task_verification_id y
  | Goal_verification_id x, Goal_verification_id y -> String.compare x y
  | (Exact_id _ | Task_verification_id _ | Goal_verification_id _),
    (Exact_id _ | Task_verification_id _ | Goal_verification_id _) ->
    Int.compare (rank a) (rank b)
;;

(* A measured finish orders known completions. For an unmeasured terminal,
   its registration is an ordering anchor only: first observation may occur
   after execution completed. It is not a lower bound or finish timestamp.
   [last_terminal_at] remains absent for that row. Stable source/id ties do not
   depend on the input registry traversal order. *)
let terminal_order run terminal = match terminal.elapsed_s with
  | Some elapsed -> run.started_at +. elapsed
  | None -> run.started_at
;;

let lane_json
      ~now:_
      ~resolve_lane
      ~jev_readiness
      ~lane_exact_runs
      (runs : observed_run list)
      (spec : lane_spec)
  =
  let running_count = ref 0 in
  let succeeded_count = ref 0 in
  let failed_count = ref 0 in
  let cancelled_count = ref 0 in
  let vendor_system_one_count = ref 0 in
  let server_restarted_count = ref 0 in
  let no_slot_count = ref 0 in
  let retained_count = ref 0 in
  let elapsed_values = ref [] in
  let latest = ref None in
  let latest_terminal = ref None in
  let slot_tbl : (string, int) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (run : observed_run) ->
       incr retained_count;
       (match !latest with
        | None -> latest := Some run
        | Some current
          when run.started_at > current.started_at
               || (Float.equal run.started_at current.started_at
                   && compare_observation_id run.observation_id current.observation_id > 0) ->
          latest := Some run
        | Some _ -> ());
       match run.status with
       | Running -> incr running_count
       | Terminal terminal ->
         (match terminal.kind with
          | Succeeded -> incr succeeded_count
          | Failed -> incr failed_count
          | Cancelled -> incr cancelled_count);
         (match terminal.elapsed_s with
          | Some e -> elapsed_values := e :: !elapsed_values
          | None -> ());
         (match terminal.answered_by with
          | Slot slot_id ->
            let prev = match Hashtbl.find_opt slot_tbl slot_id with Some c -> c | None -> 0 in
            Hashtbl.replace slot_tbl slot_id (prev + 1)
          | Vendor_system_one -> incr vendor_system_one_count
          | Closed_by_restart -> incr server_restarted_count
          | No_slot -> incr no_slot_count);
         (match !latest_terminal with
          | None -> latest_terminal := Some (run, terminal)
          | Some (current, current_terminal) ->
            let order =
              Float.compare
                (terminal_order run terminal)
                (terminal_order current current_terminal)
            in
            if order > 0
               || (order = 0
                   && compare_observation_id run.observation_id current.observation_id > 0)
            then latest_terminal := Some (run, terminal)))
    runs;
  let latest = !latest in
  let latest_terminal = !latest_terminal in
  let latest_terminal_kind =
    match latest_terminal with
    | None -> None
    | Some (_, terminal) -> Some terminal.kind
  in
  let sorted_slot_counts =
    Hashtbl.fold (fun slot_id count acc -> (slot_id, count) :: acc) slot_tbl []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  let unavailable_runs_count =
    List.fold_left
      (fun count (run : Exact_lane_run_registry.run) ->
         match run.slot_observations with
         | Some (Error _) -> count + 1
         | None | Some (Ok _) -> count)
      0
      lane_exact_runs
  in
  let lane_id = Standalone_lane.to_id spec.lane in
  let configuration = resolve_lane lane_id in
  let configured, config_state, admitted_slots, admission_error =
    match configuration with
    | Configured { admitted_slots; bindings=_; cli_slots; dropped_slots; declared_slots; declared_cli_slots; admission_error } ->
      Some true,
      (if Option.is_some admission_error || admitted_slots = [] && cli_slots = []
       then "degraded" else "ready"),
      (admitted_slots, cli_slots, dropped_slots, declared_slots, declared_cli_slots),
      admission_error
    | Disabled { declared_slots; declared_cli_slots } ->
      Some true, "off", ([], [], [], declared_slots, declared_cli_slots), None
    | Unconfigured error -> Some false, "unconfigured", ([], [], [], [], []), Some error
    | Registry_unavailable error -> None, "unavailable", ([], [], [], [], []), Some error
  in
  let admitted_slots, cli_slots, dropped_slots, declared_slots, declared_cli_slots = admitted_slots in
  let status =
    match configuration with
    | Disabled _ -> "off"
    | Registry_unavailable _ | Unconfigured _ -> "unavailable"
    | Configured { admitted_slots = []; cli_slots = []; _ } -> "degraded"
    (* A lane that could not admit is not healthy while it runs, and this word
       is where a reader learns that: the table beside it draws slot names,
       not the sentence saying why. *)
    | Configured { admission_error = Some _; _ } -> "degraded"
    | Configured _ when !running_count > 0 -> "running"
    | Configured _ when !retained_count = 0 -> "no_retained_observation"
    | Configured _ ->
      (match latest_terminal_kind with
       | Some Failed -> "degraded"
       | Some (Succeeded | Cancelled) | None -> "idle")
  in
  let last_started_at = Option.map (fun run -> run.started_at) latest in
  (* This is the selected original's measured finish, never the clock when
     replay or another observer noticed that original. *)
  let last_terminal_at = Option.bind latest_terminal (fun (run,terminal) ->
    Option.map (fun elapsed -> run.started_at +. elapsed) terminal.elapsed_s) in
  let jev_field =
    match spec.lane with
    | Standalone_lane.Board_attention ->
      [ "jev", jev_readiness_json (jev_lane_readiness configuration jev_readiness) ]
    | Standalone_lane.Librarian
    | Standalone_lane.Hitl_auto_judge
    | Standalone_lane.Candle_appraiser
    | Standalone_lane.Verifier
    | Standalone_lane.Librarian_memory
    | Standalone_lane.Workspace_memory_curator -> []
  in
  `Assoc
    ([ "lane_id", `String lane_id
    ; "label", `String spec.label
    ; "purpose", `String spec.purpose
    ; "required", `Bool spec.required
    ; "observation_only", `Bool true
    ; "configured", (match configured with None -> `Null | Some value -> `Bool value)
    ; "configuration_state", `String config_state
    ; "admitted_slots", `List (List.map (fun slot -> `String slot) admitted_slots)
    ; "cli_slots", `List (List.map (fun slot -> `String slot) cli_slots)
    ; "dropped_slots", `List (List.map (fun slot -> `String slot) dropped_slots)
    ; ( "declared_slots"
      , `List (List.map (fun slot -> `String slot) declared_slots) )
    ; ( "declared_cli_slots"
      , `List (List.map (fun slot -> `String slot) declared_cli_slots) )
    ; "admission_error", json_string_opt admission_error
    ; "slot_states", Server_exact_slot_projection.slots_json ~owner:(Runtime_schema.Builtin spec.lane)
        ~current_http:(match configuration with Configured configured -> configured.bindings
          | Disabled _ | Unconfigured _ | Registry_unavailable _ -> [])
        ~declared_http:declared_slots ~declared_cli:declared_cli_slots
        ~runs:lane_exact_runs
    ; "slot_observation_unavailable_runs", `Int unavailable_runs_count
    ; "status", `String status
    ; "retained_run_count", `Int !retained_count
    ; "running_count", `Int !running_count
    ; "succeeded_count", `Int !succeeded_count
    ; "failed_count", `Int !failed_count
    ; "cancelled_count", `Int !cancelled_count
    ; "last_started_at", json_float_opt last_started_at
    ; "last_terminal_at", json_float_opt last_terminal_at
    ; ( "last_outcome"
      , match latest_terminal_kind with
        | None -> `Null
        | Some kind -> `String (terminal_kind_to_string kind) )
    ; "p50_elapsed_s", json_float_opt (p50 !elapsed_values)
    ; ( "selected_slots"
      , `List
          (List.map
             (fun (slot_id, count) ->
                `Assoc [ "slot_id", `String slot_id; "count", `Int count ])
             sorted_slot_counts) )
    ; ( "runs_without_slot"
      , `Assoc
          [ "vendor_system_one", `Int !vendor_system_one_count
          ; "server_restarted", `Int !server_restarted_count
          ; "no_slot", `Int !no_slot_count
          ] )
    ]
     @ jev_field)
;;

let group_exact_runs_by_lane_id (exact_runs : Exact_lane_run_registry.run list) =
  let tbl : (string, Exact_lane_run_registry.run list) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (run : Exact_lane_run_registry.run) ->
       let id = Exact_lane_run_registry.lane_id run.lane in
       let prev = match Hashtbl.find_opt tbl id with Some l -> l | None -> [] in
       Hashtbl.replace tbl id (run :: prev))
    exact_runs;
  Hashtbl.filter_map_inplace (fun _ l -> Some (List.rev l)) tbl;
  tbl
;;

let group_exact_runs_by_obs_lane_key (exact_runs : Exact_lane_run_registry.run list) =
  let tbl : (string, Exact_lane_run_registry.run list) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (run : Exact_lane_run_registry.run) ->
       match run.slot_observations with
       | None | Some (Error _) -> ()
       | Some (Ok observations) ->
         let seen = Hashtbl.create 4 in
         List.iter
           (fun (obs : Exact_lane_slot_observation.t) ->
              match obs.lane_key with
              | Some key when not (Hashtbl.mem seen key) ->
                Hashtbl.add seen key ();
                let prev = match Hashtbl.find_opt tbl key with Some l -> l | None -> [] in
                Hashtbl.replace tbl key (run :: prev)
              | Some _ | None -> ())
           observations)
    exact_runs;
  Hashtbl.filter_map_inplace (fun _ l -> Some (List.rev l)) tbl;
  tbl
;;

let snapshot_json_with
      ~now
      ~resolve_lane
      ~jev_readiness
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs
  =
  let exact_by_lane_id = group_exact_runs_by_lane_id exact_runs in
  let observed_by_lane : (Lane_run_identity.t, observed_run list) Hashtbl.t =
    Hashtbl.create 16
  in
  let add_observed (run : observed_run) =
    let prev =
      match Hashtbl.find_opt observed_by_lane run.lane with
      | Some l -> l
      | None -> []
    in
    Hashtbl.replace observed_by_lane run.lane (run :: prev)
  in
  List.iter (fun r -> add_observed (observed_exact_run r)) exact_runs;
  List.iter (fun r -> add_observed (observed_verification_run r)) verification_runs;
  List.iter (fun r -> add_observed (observed_goal_verification_run r)) goal_verification_runs;
  Hashtbl.filter_map_inplace (fun _ l -> Some (List.rev l)) observed_by_lane;
  `Assoc
    [ "schema", `String "masc.standalone_llm_lanes.v2"
    ; "generated_at", `String (Masc_domain.now_iso ())
    ; "observed_at_unix", `Float now
    ; "observation_only", `Bool true
    ; ( "lanes"
      , `List
          (List.map
             (fun (spec : lane_spec) ->
                let lane_id = Standalone_lane.to_id spec.lane in
                let lane_exact_runs =
                  Option.value ~default:[] (Hashtbl.find_opt exact_by_lane_id lane_id)
                in
                let lane_observed =
                  Option.value
                    ~default:[]
                    (Hashtbl.find_opt observed_by_lane (Standalone_lane.run_identity spec.lane))
                in
                lane_json ~now ~resolve_lane ~jev_readiness ~lane_exact_runs lane_observed spec)
             lane_specs) )
    ]
;;

let live_lane_configuration registry lane_id =
  (* The file's own order for [slots], which no admission reading reproduces:
     [admitted_slots] and [dropped_slots] are two lists by then, and a slot's
     position among its siblings is gone. The slot editor moves and drops by
     position, so it reads this. *)
  let declared_slots, declared_cli_slots =
    match Runtime_exact_output_registry.declared_lane registry ~lane_id with
    | Some declared -> declared.Runtime_schema.slot_ids, declared.cli_slot_ids
    | None -> [], []
  in
  (* Publication keeps declared-but-inadmissible slots as typed observations;
     surfacing them per lane is what lets an operator distinguish "configured
     single" from "configured double, one silently dropped" without going
     back to the boot log. *)
  let dropped_slots =
    Runtime_exact_output_registry.rejected_slots registry
    |> List.filter_map
         (fun (rejected : Runtime_exact_output_registry.rejected_slot) ->
            if String.equal rejected.lane_id lane_id
            then Some rejected.slot_id
            else None)
  in
  match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
  | Ok { selected_slots; cli_slots } ->
    (* [verifier_exact] dispatches each of its slots as a judge, so the ids it
       can actually judge through are a shorter list than the declaration
       whenever one names a binding that takes no inline tools or no system
       prompt, a client with no native-tool suppression, or a Claude Code
       binding without tools-support. Showing the declaration here would read
       as a configured judge that then refuses every review (#37179, #37382).
       Sibling lanes answer an unresolved cli id with a typed error at
       execution and walk on, so their declaration is what to show. *)
    let registry_admitted_catalog_slots =
      List.map
        (fun (slot : Runtime_exact_output_registry.selected_slot) -> slot.slot_id)
        selected_slots
    in
    let typed_lane = Standalone_lane.of_id lane_id in
    let admitted_catalog_slots, admitted_cli_slots, slot_rejections =
      match
        typed_lane,
        Runtime_exact_output_registry.declared_lane registry ~lane_id
      with
      | Some Runtime.Verifier, Some declared ->
        let lane =
          Runtime.verifier_exact_lane_admission ~declared ~registry_admitted_catalog_slots
        in
        ( lane.Runtime.admitted_catalog_slot_ids
        , lane.Runtime.admitted_cli_slot_ids
        , lane.Runtime.slot_rejections )
      | Some Runtime.Verifier, None
      | Some
          ( Runtime.Librarian
          | Runtime.Hitl_auto_judge
          | Runtime.Board_attention
          | Runtime.Candle_appraiser
          | Runtime.Librarian_memory
          | Runtime.Workspace_memory_curator )
        , _
      | None, _ -> registry_admitted_catalog_slots, cli_slots, []
    in
    let dropped_slots =
      dropped_slots
      @ List.map
          (fun (rejection : Runtime.verifier_slot_rejection) ->
             rejection.Runtime.slot_id)
          slot_rejections
    in
    Configured
      { admitted_slots = admitted_catalog_slots
      ; bindings = List.filter_map (fun (slot:Runtime_exact_output_registry.selected_slot) ->
          if List.mem slot.slot_id admitted_catalog_slots then
            Some (slot.slot_id,Agent_core.Exact_output.admitted_target_binding slot.admitted_target)
          else None) selected_slots
      ; cli_slots = admitted_cli_slots
      ; dropped_slots
      ; declared_slots
      ; declared_cli_slots
      ; admission_error =
          (match admitted_catalog_slots, admitted_cli_slots with
           | [], [] ->
             (match slot_rejections with
              | [] -> None
              | _ :: _ as rejections ->
                Some
                  (String.concat
                     "; "
                     (List.map Runtime.verifier_slot_rejection_to_string rejections)))
           | [], _ :: _ | _ :: _, [] | _ :: _, _ :: _ -> None)
      }
  | Error (Runtime_exact_output_registry.Exact_lane_off _) ->
    Disabled { declared_slots; declared_cli_slots }
  | Error (Runtime_exact_output_registry.Exact_lane_unconfigured _) ->
    Unconfigured
      (Runtime_exact_output_registry.lane_resolution_error_to_string
         (Runtime_exact_output_registry.Exact_lane_unconfigured { lane_id }))
  | Error (Runtime_exact_output_registry.No_admitted_lane_slots _) ->
    Configured
      { admitted_slots = []
      ; bindings = []
      ; cli_slots = []
      ; dropped_slots
      ; declared_slots
      ; declared_cli_slots
      ; admission_error =
          Some
            (Runtime_exact_output_registry.lane_resolution_error_to_string
               (Runtime_exact_output_registry.No_admitted_lane_slots { lane_id }))
      }
;;

let lane_runtime_ids () =
  match Runtime_exact_output_registry.current () with
  | Error error ->
    Error (Runtime_exact_output_registry.publication_error_to_string error)
  | Ok registry ->
    Ok
      (Runtime_exact_output_registry.declared_lanes registry
       |> List.filter_map (fun (lane : Runtime_schema.exact_output_lane_decl) ->
         let lane_id = Runtime_schema.exact_lane_key lane.owner in
         match live_lane_configuration registry lane_id with
         | Configured { admitted_slots; cli_slots; _ } ->
           Some (lane_id, admitted_slots @ cli_slots)
         | Disabled _ | Unconfigured _ | Registry_unavailable _ -> None))
;;

type observation = {
  now : float;
  resolve_lane : string -> lane_configuration;
  resolve_addon : Runtime_schema.addon_lane -> lane_configuration;
  addon_lanes : Runtime_schema.addon_lane list;
  jev_readiness : Typesafeai_config.readiness;
  exact_runs : Exact_lane_run_registry.run list;
  exact_runs_by_obs_lane_key : (string, Exact_lane_run_registry.run list) Hashtbl.t;
  verification_runs : Verification_run_registry.run list;
  goal_verification_runs : Goal_verification_run_registry.run list;
}

let observe () =
  let registry_result = Runtime_exact_output_registry.current () in
  let resolve_lane lane_id =
    match registry_result with
    | Ok registry -> live_lane_configuration registry lane_id
    | Error error ->
      Registry_unavailable
        (Runtime_exact_output_registry.publication_error_to_string error)
  in
  let resolve_addon addon = resolve_lane (Runtime_schema.exact_lane_key (Runtime_schema.Addon addon)) in
  let addon_lanes = match registry_result with
    | Error _ -> []
    | Ok registry ->
        List.filter_map (fun (lane : Runtime_schema.exact_output_lane_decl) -> match lane.owner with
          | Runtime_schema.Addon addon -> Some addon
          | Runtime_schema.Builtin _ -> None) (Runtime_exact_output_registry.declared_lanes registry) in
  let configurations = List.map (fun lane ->
    let id = Standalone_lane.to_id lane in id,resolve_lane id) Standalone_lane.all in
  let resolve_lane lane_id = match List.assoc_opt lane_id configurations with
    | Some configuration -> configuration
    | None -> Registry_unavailable "unknown standalone lane" in
  (* The matrix reads every run the registry retains. The registry's own
     bound is per lane, applied on every register and completion, so a busy
     lane cannot evict a quiet one (#31480, lane audit W8). A second bound
     taken here across all lanes would cut a quiet lane's runs behind a busy
     one. [list_runs] is already newest-first; do not call [recent_runs],
     which sorts it again. *)
  let exact_runs =
    Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
  in
  let exact_runs_by_obs_lane_key = group_exact_runs_by_obs_lane_key exact_runs in
  { now=Time_compat.now (); resolve_lane; resolve_addon; addon_lanes;
    jev_readiness=Typesafeai_config.readiness (); exact_runs;
    exact_runs_by_obs_lane_key;
    verification_runs=Verification_run_registry.list_runs (Verification_run_registry.global ());
    goal_verification_runs=retained_goal_reviews () }
;;

let configuration observation lane = observation.resolve_lane (Standalone_lane.to_id lane)
let addon_configuration observation addon = observation.resolve_addon addon
let slot_states observation owner =
  let configuration = match owner with
    | Runtime_schema.Builtin lane -> configuration observation lane
    | Addon addon -> addon_configuration observation addon in
  let current_http,declared_http,declared_cli = match configuration with
    | Configured c -> c.bindings,c.declared_slots,c.declared_cli_slots
    | Disabled c -> [],c.declared_slots,c.declared_cli_slots
    | Unconfigured _ | Registry_unavailable _ -> [],[],[] in
  let lane_key = Runtime_schema.exact_lane_key owner in
  let runs =
    Option.value ~default:[]
      (Hashtbl.find_opt observation.exact_runs_by_obs_lane_key lane_key)
  in
  Server_exact_slot_projection.slots_json ~owner ~current_http ~declared_http ~declared_cli
    ~runs
let slot_observation_unavailable_run_count observation =
  List.fold_left (fun count (run:Exact_lane_run_registry.run) ->
    match run.slot_observations with Some (Error _) -> count+1
      | None | Some (Ok _) -> count) 0 observation.exact_runs
let addon_tables observation ~declaration_id =
  List.filter_map (fun (addon : Runtime_schema.addon_lane) ->
    if String.equal addon.declaration_id declaration_id then Some addon.output else None) observation.addon_lanes
let observation_to_json observation =
  snapshot_json_with ~now:observation.now ~resolve_lane:observation.resolve_lane
    ~jev_readiness:observation.jev_readiness ~exact_runs:observation.exact_runs ~verification_runs:observation.verification_runs
    ~goal_verification_runs:observation.goal_verification_runs
let snapshot_json () = observation_to_json (observe ())

type run_row =
  { run_id : string
  ; run_kind : run_kind
  ; lane : string
  ; subject_id : string option
  ; status : Lane_run_status.t
  ; failure : Lane_run_status.failure option
  ; started_at : float
  }

let retained_run_row run =
  let status, failure =
    match run with
    | Exact_run run -> Lane_run_status.of_exact run.Exact_lane_run_registry.status
    | Task_verification_run run ->
      Lane_run_status.of_task run.Verification_run_registry.status, None
    | Goal_verification_run run ->
      Lane_run_status.of_goal run.Goal_verification_run_registry.status, None
  in
  let subject_id =
    match run with
    | Exact_run _ -> None
    | Task_verification_run run -> Some run.Verification_run_registry.task_id
    | Goal_verification_run run -> Some run.Goal_verification_run_registry.goal_id
  in
  { run_id = retained_run_id run
  ; run_kind = retained_run_kind run
  ; lane = retained_run_lane run
  ; subject_id
  ; status
  ; failure
  ; started_at = retained_run_started_at run
  }
;;

let recent_run_rows_with ~limit ~exact_runs ~verification_runs ~goal_verification_runs =
  (select_run_page
     ~limit
     ~before:None
     ~lane:None
     ~run_kind:None
     ~status:None
     ~exact_runs
     ~verification_runs
     ~goal_verification_runs)
    .page_runs
  |> List.map retained_run_row
;;

let recent_run_rows ~limit =
  let exact_runs, verification_runs, goal_verification_runs = registered_runs () in
  recent_run_rows_with ~limit ~exact_runs ~verification_runs ~goal_verification_runs
;;

module For_testing = struct
  let snapshot_json_with = snapshot_json_with
  let recent_run_page_json_with = recent_run_page_json_with
  let recent_run_rows_with = recent_run_rows_with
  let run_detail_json_with = run_detail_json_with
end
