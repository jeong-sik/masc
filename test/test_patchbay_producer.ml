(** Both directions between the patchbay's producers and the out jacks they
    ring ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md]
    §7.2): every jack a producer's envelope rings is [produces], and every
    jack that is [produces] is rung by some producer.

    The engine decides what rings. One patch draws a cable from every jack
    below to one listening Keeper, and each producer's envelope is routed
    through [Patchbay_engine.step_trigger] on a fresh state. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let pointer kind id : FC.payload_ref = { kind; id; revision_digest = "rev-1" }

(* One producer of every constructor and every case, with the names the
   modules below use. *)
let producers : P.t list =
  let task ~goal_ids move =
    P.Task_moved
      {
        event_id = "ev-task";
        task_id = "task-1";
        move;
        goal_ids;
        revision_digest = "rev-1";
        actor = Some "k";
      }
  in
  let verdict verdict =
    P.Verdict_given
      {
        event_id = "ev-verdict";
        task_id = "task-1";
        verification_id = "ver-1";
        verdict;
        goal_ids = [];
        producer = Some "k";
        actor = Some "run-1";
      }
  in
  let tool outcome =
    P.Tool_settled
      { event_id = "ev-tool"; tool_name = "t"; outcome; actor = Some "k" }
  in
  let goal move =
    P.Goal_recorded
      {
        event_id = "ev-goal";
        goal_id = "g1";
        move;
        revision_digest = "rev-1";
        actor = Some "k";
      }
  in
  task ~goal_ids:[ "g1" ] P.Created
  :: List.map (task ~goal_ids:[])
       (P.Created :: P.Submitted
       :: List.map
            (fun transition -> P.Transitioned transition)
            S.[ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]
       )
  @ List.map verdict S.[ Verdict_approved; Verdict_rejected ]
  @ List.map tool P.[ Succeeded; Failed ]
  @ List.map (fun result -> P.Fusion_finished {event_id="ev-fusion";preset=slug "f";
      subject_key="task-1";result;subject_ref=Some (pointer FC.Task_ref "task-1");
      output_ref=pointer FC.Fusion_run_ref "fusion-1";causes=[]})
      S.[Fusion_settled;Fusion_degraded]
  @ List.map goal
      (P.Criterion_reviewed
      :: List.map (fun phase -> P.Phase_moved phase) S.all_of_goal_phase)
  @ [
      P.Keeper_turn_closed { event_id = "ev-turn"; keeper_name = "k" };
      P.Schedule_due
        { schedule_id = "s"; occurrence_id = "occ-1"; keeper_name = "radio-dj";
          message = "Start the show" };
      P.Schedule_due
        { schedule_id = "s"; occurrence_id = "occ-2"; keeper_name = "clock-listener";
          message = "Start the show" };
      P.Addon_output_committed
        {
          event_id = "ev-out"; parents=None;
          run_id = "r";
          installation_id = "i";
          output_id = "rows";
          output_ref = pointer FC.Addon_output_ref "r/i:rows";
        };
      P.Addon_action_completed
        {
          event_id = "ev-act";
          parents = [];
          run_id = "r";
          installation_id = "i";
          action_id = "compose";
          subject_key = "task-1";
          output_ref = pointer FC.Addon_output_ref "r/i:act:compose";
          subject_ref = None;
        };
      P.Group_all_idle { event_id = "ev-idle"; group_id = slug "g" };
    ]

let modules =
  [
    FC.Mod_keeper "k";
    FC.Mod_group (slug "g");
    FC.Mod_goal FC.All_goals;
    FC.Mod_goal (FC.Specific_goal "g1");
    FC.Mod_tasks;
    FC.Mod_verifier;
    FC.Mod_fusion (slug "f");
    FC.Mod_board FC.All_boards;
    FC.Mod_board (FC.Sub_board (slug "b"));
    FC.Mod_schedule "s";
    FC.Mod_addon { run_id = "r"; installation_id = "i" };
    FC.Mod_tool "t";


    FC.Mod_utility (slug "u");
  ]

let ports =
  FC.
    [
      Out_all;
      Out_turn_closed;
      Out_task_submitted;
      Out_task_created;
      Out_task_claimed;
      Out_task_started;
      Out_task_done;
      Out_task_cancelled;
      Out_verdict_approved;
      Out_verdict_rejected;

      Out_group_all_idle;
      Out_stalled;
      Out_goal_phase_changed;
      Out_goal_executing;
      Out_goal_verifying;
      Out_goal_awaiting_confirmation;
      Out_goal_completed;
      Out_goal_blocked;
      Out_goal_paused;
      Out_goal_dropped;
      Out_goal_criterion_reviewed;
      Out_fusion_settled;
      Out_fusion_degraded;
      Out_board_post_published;
      Out_board_comment_published;
      Out_board_upvoted;
      Out_schedule_tick;
      Out_addon_output "rows";
      Out_addon_action_completed "compose";
      Out_tool_called;
      Out_tool_succeeded;
      Out_tool_failed;

      Out_utility_fire;
      Out_switch_branch "x";
    ]

(* Every jack the grammar lets a cable start from, keyed by its cable id. *)
let cabled =
  List.concat_map
    (fun owner ->
      List.filter_map
        (fun port ->
          let jack = { FC.owner; port } in
          match FC.validate_out_jack jack with
          | Ok () -> Some jack
          | Error (_ : FC.jack_error list) -> None)
        ports)
    modules
  |> List.mapi (fun index jack -> (Printf.sprintf "c%d" index, jack))

let cable (id, from_jack) : S.cable =
  let keeper_name =
    match from_jack.FC.owner, from_jack.FC.port with
    | FC.Mod_schedule _, FC.Out_all -> "clock-listener"
    | FC.Mod_schedule _, _ -> "radio-dj"
    | _ -> "listener-" ^ id
  in
  {
    id;
    from_jack;
    (* Distinct recipient per cable so single-step (keeper, event_id) wake
       merging does not hide parallel heard_at cables from the same event. *)
    to_jack =
      { target = FC.Mod_keeper keeper_name; port = FC.In_keeper_inbox };
    wake = FC.Wake_now;
    filter = S.Filter_any;
    exclude_actor = false;
    gate = None;
  }

let patch : Patchbay_toml.patch_doc =
  {
    id = "every-jack";
    name = "Every jack";
    description = "";
    enabled = true;
    operator_authority = false;
    archetype = None;
    cover = None;
    mounted = [];
    bays = [];
    utilities = [];
    cables = List.map cable cabled;
    inserts = [];
  }

let rosters : Patchbay_engine.group_roster list =
  [ { group_id = slug "g"; members = [ ("k", Patchbay_engine.Member_idle) ] } ]

(* The cables that woke the listener for [producer]'s envelope, each with the
   jack it starts from. *)
let rung_by producer =
  let _state, effects =
    Patchbay_engine.step_trigger ~patches:[ patch ]
      ~eval_gate:(fun (_ : S.gate_condition) -> true)
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state (P.envelope producer)
  in
  List.map
    (function
      | Patchbay_engine.Wake_keeper { cable_id; _ } -> (
          match List.assoc_opt cable_id cabled with
          | Some jack -> (cable_id, jack)
          | None -> Alcotest.failf "unknown cable %s" cable_id)
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          Alcotest.fail "a cable into a Keeper inbox only wakes the Keeper")
    effects

let test_every_jack_a_producer_rings_is_produced () =
  List.iter
    (fun producer ->
      let envelope = P.envelope producer in
      let event =
        Printf.sprintf "%s from %s"
          (S.trigger_fact_to_string envelope.fact)
          (FC.module_addr_to_string envelope.source)
      in
      match rung_by producer with
      | [] -> Alcotest.failf "%s rings no jack" event
      | rung ->
          List.iter
            (fun (_, jack) ->
              Alcotest.(check bool)
                (Printf.sprintf "%s rings %s" event (FC.out_jack_to_string jack))
                true (P.produces jack))
            rung)
    producers

let test_every_produced_jack_is_rung_by_a_producer () =
  let rung = List.concat_map rung_by producers in
  List.iter
    (fun (id, jack) ->
      if P.produces jack then
        Alcotest.(check bool)
          (Printf.sprintf "some producer rings %s" (FC.out_jack_to_string jack))
          true
          (List.mem_assoc id rung))
    cabled

let test_has_runtime_source_matches_producers_and_engine_jacks () =
  let g = slug "g" in
  let u = slug "u" in
  let sw = slug "sw" in
  let b = slug "b" in
  let utilities = [ (u, FC.Util_gate); (sw, FC.Util_switch [ "ok" ]) ] in
  List.iter
    (fun (label, jack, expected) ->
      Alcotest.(check bool) label expected
        (P.has_runtime_source ~utilities jack))
    [
      ( "produced task submitted",
        { FC.owner = FC.Mod_tasks; port = FC.Out_task_submitted },
        true );
      ( "produced tool succeeded",
        { FC.owner = FC.Mod_tool "t"; port = FC.Out_tool_succeeded },
        true );
      ( "produced tool failed",
        { FC.owner = FC.Mod_tool "t"; port = FC.Out_tool_failed },
        true );
      ( "produced tool all",
        { FC.owner = FC.Mod_tool "t"; port = FC.Out_all },
        true );
      ( "unproduced tool called",
        { FC.owner = FC.Mod_tool "t"; port = FC.Out_tool_called },
        false );
      ( "unproduced board post_published",
        { FC.owner = FC.Mod_board (FC.Sub_board b); port = FC.Out_board_post_published },
        false );
      ( "unproduced board comment_published",
        { FC.owner = FC.Mod_board (FC.Sub_board b); port = FC.Out_board_comment_published },
        false );
      ( "unproduced board upvoted",
        { FC.owner = FC.Mod_board (FC.Sub_board b); port = FC.Out_board_upvoted },
        false );
      ( "unproduced domain:board out.all",
        { FC.owner = FC.Mod_board FC.All_boards; port = FC.Out_all },
        false );
      ( "engine stall notice on keeper",
        { FC.owner = FC.Mod_keeper "k"; port = FC.Out_stalled },
        true );
      ( "engine stall notice on group",
        { FC.owner = FC.Mod_group g; port = FC.Out_stalled },
        true );
      ( "invalid stall notice on tasks",
        { FC.owner = FC.Mod_tasks; port = FC.Out_stalled },
        false );
      ( "declared utility fire",
        { FC.owner = FC.Mod_utility u; port = FC.Out_utility_fire },
        true );
      ( "undeclared utility fire",
        { FC.owner = FC.Mod_utility (slug "ghost"); port = FC.Out_utility_fire },
        false );
      ( "declared switch branch",
        { FC.owner = FC.Mod_utility sw; port = FC.Out_switch_branch "ok" },
        true );
      ( "undeclared switch branch",
        { FC.owner = FC.Mod_utility sw; port = FC.Out_switch_branch "missing" },
        false );
    ]

let pointers (env : S.trigger_envelope) =
  List.map
    (fun (r : FC.payload_ref) ->
      FC.payload_ref_kind_to_string r.kind ^ " " ^ r.id)
    env.refs

(* A Task created under a Goal carries a [goal] pointer at it, so a goal
   filter on a created Task's jack hears that Task and no other. *)
let test_a_task_created_under_a_goal_points_at_it () =
  let created goal_id =
    P.envelope
      (P.Task_moved
         {
           event_id = "ev-created";
           task_id = "task-1";
           move = P.Created;
           goal_ids = Option.to_list goal_id;
           revision_digest = "rev-1";
           actor = Some "k";
         })
  in
  let under_goal = created (Some "goal-1") in
  let loose = created None in
  Alcotest.(check (list string))
    "a Task created under goal-1" [ "task task-1"; "goal goal-1" ]
    (pointers under_goal);
  Alcotest.(check (list string))
    "a Task created under no Goal" [ "task task-1" ] (pointers loose);
  let hears filter env = S.filter_matches_envelope filter env in
  Alcotest.(check bool)
    "goal:goal-1 hears the Task created under goal-1" true
    (hears (S.Filter_goal_id "goal-1") under_goal);
  Alcotest.(check bool)
    "goal:goal-2 does not" false
    (hears (S.Filter_goal_id "goal-2") under_goal);
  Alcotest.(check bool)
    "goal:goal-1 does not hear a Task created under no Goal" false
    (hears (S.Filter_goal_id "goal-1") loose);
  Alcotest.(check bool)
    "has_ref:goal hears the Task created under goal-1" true
    (hears (S.Filter_has_ref FC.Goal_ref) under_goal);
  Alcotest.(check bool)
    "has_ref:goal does not hear a Task created under no Goal" false
    (hears (S.Filter_has_ref FC.Goal_ref) loose)

(* A submission and a verdict point at each Goal their Task is linked to,
   and at none when it is linked to none. *)
let test_a_submission_and_a_verdict_point_at_the_tasks_goals () =
  let submitted goal_ids =
    P.envelope
      (P.Task_moved
         {
           event_id = "ev-submitted";
           task_id = "task-1";
           move = P.Submitted;
           goal_ids;
           revision_digest = "rev-1";
           actor = Some "k";
         })
  in
  let approved goal_ids =
    P.envelope
      (P.Verdict_given
         {
           event_id = "ev-verdict";
           task_id = "task-1";
           verification_id = "ver-1";
           verdict = S.Verdict_approved;
           goal_ids;
           producer = Some "k";
           actor = Some "run-1";
         })
  in
  let hears_g1 env = S.filter_matches_envelope (S.Filter_goal_id "g1") env in
  Alcotest.(check (list string))
    "a submission of a Task under g1" [ "task task-1"; "goal g1" ]
    (pointers (submitted [ "g1" ]));
  Alcotest.(check (list string))
    "a submission of a Task under no Goal" [ "task task-1" ]
    (pointers (submitted []));
  Alcotest.(check (list string))
    "an approval of a Task under g1"
    [ "task task-1"; "verification ver-1"; "goal g1" ]
    (pointers (approved [ "g1" ]));
  Alcotest.(check (list string))
    "an approval of a Task under no Goal"
    [ "task task-1"; "verification ver-1" ]
    (pointers (approved []));
  Alcotest.(check bool)
    "goal:g1 hears the submission" true (hears_g1 (submitted [ "g1" ]));
  Alcotest.(check bool)
    "goal:g1 hears the approval" true (hears_g1 (approved [ "g1" ]));
  Alcotest.(check bool)
    "goal:g1 hears neither with no Goal" false
    (hears_g1 (submitted []) || hears_g1 (approved []))

(* A Goal ledger row is heard at its own Goal and at every Goal, with one
   [goal] pointer whose revision is the Goal's. *)
let test_a_goal_row_points_at_its_goal () =
  let env =
    P.envelope
      (P.Goal_recorded
         {
           event_id = "row-1";
           goal_id = "g1";
           move = P.Phase_moved S.Goal_executing;
           revision_digest = "goal-rev";
           actor = None;
         })
  in
  Alcotest.(check (list string))
    "heard at the Goal and at every Goal"
    (List.map FC.module_addr_to_string
       [ FC.Mod_goal (FC.Specific_goal "g1"); FC.Mod_goal FC.All_goals ])
    (List.map FC.module_addr_to_string
       (S.heard_at ~groups_of_keeper:(fun (_ : string) -> []) env));
  let ref_text (r : FC.payload_ref) =
    String.concat " " [ FC.payload_ref_kind_to_string r.kind; r.id; r.revision_digest ]
  in
  Alcotest.(check (list string))
    "one goal pointer"
    [ ref_text { FC.kind = FC.Goal_ref; id = "g1"; revision_digest = "goal-rev" } ]
    (List.map ref_text env.refs);
  Alcotest.(check string) "the row's id" "row-1" env.event_id;
  Alcotest.(check string) "the Goal is the subject" "g1" env.subject_key

let test_schedule_occurrence_is_the_causal_source () =
  let event =
    P.envelope
      (P.Schedule_due
         {
           schedule_id = "daily-radio";
           occurrence_id = "occurrence-42";
           keeper_name = "radio-dj";
           message = "Start the show";
         })
  in
  Alcotest.(check string) "event id" "schedule-tick-occurrence-42" event.event_id;
  Alcotest.(check string)
    "schedule source" "schedule:daily-radio" (FC.module_addr_to_string event.source);
  Alcotest.(check string) "occurrence subject" "occurrence-42" event.subject_key;
  let reference (r : FC.payload_ref) =
    (FC.payload_ref_kind_to_string r.kind, (r.id, r.revision_digest))
  in
  Alcotest.(check (list (pair string (pair string string))))
    "exact reference" [ ("schedule_occurrence", ("occurrence-42", "occurrence-42")) ]
    (List.map reference event.refs);
  Alcotest.(check (option string)) "no actor" None event.actor;
  Alcotest.(check int) "root event has no prior causes" 0 (List.length event.causes);
  match event.fact with
  | S.Schedule_tick { keeper_name; message } ->
      Alcotest.(check (pair string string))
        "scheduled Keeper and instruction" ("radio-dj", "Start the show")
        (keeper_name, message)
  | fact -> Alcotest.failf "unexpected fact %s" (S.trigger_fact_to_string fact)

let () =
  Alcotest.run "Patchbay_producer"
    [
      ( "produces",
        [
          Alcotest.test_case "every jack a producer rings is produced" `Quick
            test_every_jack_a_producer_rings_is_produced;
          Alcotest.test_case "every produced jack is rung by a producer" `Quick
            test_every_produced_jack_is_rung_by_a_producer;
          Alcotest.test_case "has_runtime_source matches producers and engine jacks"
            `Quick test_has_runtime_source_matches_producers_and_engine_jacks;
        ] );
      ( "pointers",
        [
          Alcotest.test_case "a Task created under a Goal points at it" `Quick
            test_a_task_created_under_a_goal_points_at_it;
          Alcotest.test_case "a submission and a verdict point at the Task's Goals"
            `Quick test_a_submission_and_a_verdict_point_at_the_tasks_goals;
          Alcotest.test_case "a Goal row points at its Goal" `Quick
            test_a_goal_row_points_at_its_goal;
          Alcotest.test_case "a tick uses the exact schedule occurrence" `Quick
            test_schedule_occurrence_is_the_causal_source;
        ] );
    ]
