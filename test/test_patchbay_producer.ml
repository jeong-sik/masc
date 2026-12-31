(** Both directions between the patchbay's producers and the out jacks they
    ring. Every jack a producer's envelope rings is [produces], and every
    jack that is [produces] is rung by some producer.

    The engine decides what rings. One patch draws a cable from every jack
    below to one listening Keeper. A panel result carries the id of that
    patch into the routing step. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let pointer kind id : FC.payload_ref = { kind; id; revision_digest = "rev-1" }

(* Every way a check run ends that rings a jack: the end as its event
   carries it, and the jack. The event has no reason in it. *)
let check_endings :
    (Keeper_check_ending.t * Keeper_check_ending.Event.t * FC.out_port) list =
  let steps = Failure_progress_laws.Items ("render", []) in
  [
    (Judged Passed, Passed, FC.Out_check_passed);
    ( Judged (Failed { steps; progress = First }),
      Failed { steps; progress = First },
      FC.Out_check_failed );
    ( Judged (Failed { steps; progress = Shrunk }),
      Failed { steps; progress = Shrunk },
      FC.Out_check_failed );
    ( Judged (Failed { steps; progress = Unread }),
      Failed { steps; progress = Unread },
      FC.Out_check_failed );
    ( Judged (Stopped (By_check "key in page")),
      Stopped_by_check,
      FC.Out_check_stopped );
    ( Judged (Stopped (Not_shrinking { previous = steps; current = steps })),
      Not_shrinking { previous = steps; current = steps },
      FC.Out_check_stopped );
    (Not_judged "the last line is not JSON", No_verdict, FC.Out_check_invalid);
    ( Timed_out { limit_sec = 10 },
      Timed_out { limit_sec = 10 },
      FC.Out_check_invalid );
  ]

let check_finish ending : P.check_finish =
  {
    run_id = "run-1";
    group = slug "g";
    check = slug "page";
    keeper_name = "k";
    task_id = "task-1";
    ending;
    revision_digest = "rev-1";
  }

(* One producer of every constructor and every case, with the names the
   modules below use. *)
let producers : P.t list =
  let task ~goal_ids move =
    P.Task_moved
      {
        event_id = "ev-task";
        task_id = "task-1";
        move;
        goals = P.Goals_linked goal_ids;
        revision_digest = "rev-1";
        actor = Some "k";
      }
  in
  let verdict (verdict, flaw_progress) =
    P.Verdict_given
      {
        event_id = "ev-verdict";
        task_id = "task-1";
        verification_id = "ver-1";
        verdict;
        flaw_progress;
        goals = P.Goals_linked [];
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
       (P.Created :: P.Submitted None
       :: List.map
            (fun transition -> P.Transitioned transition)
            S.[ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]
       )
  @ List.map verdict
      ((S.Verdict_approved, None) :: (S.Verdict_rejected, None)
      :: List.map
           (fun progress -> (S.Verdict_rejected, Some progress))
           S.Flaw_progress.all)
  @ List.map tool P.[ Succeeded; Failed ]
  @ List.map goal
      (P.Measured :: P.Criterion_reviewed
      :: List.map (fun phase -> P.Phase_moved phase) S.all_of_goal_phase)
  @ List.map
      (fun moment ->
        P.Approval_moved
          {
            approval_id = "appr-1";
            keeper_name = "k";
            tool_name = "t";
            moment;
            task = Some ("task-1", P.Goals_linked [ "g1" ]);
          })
      S.all_of_approval_moment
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
          event_id = "ev-out";
          run_id = "r";
          installation_id = "i";
          output_id = "rows";
          output_ref = pointer FC.Addon_output_ref "r/i:rows";
        };
      P.Addon_exact_requested
        {
          event_id = "ev-ask";
          run_id = "r";
          installation_id = "i";
          output_id = "grade";
          request_id = "req-1";
          request_ref = pointer FC.Exact_request_ref "r/i:req-1";
        };
      P.Addon_action_completed
        {
          event_id = "ev-act";
          run_id = "r";
          installation_id = "i";
          action_id = "compose";
          subject_key = "task-1";
          output_ref = pointer FC.Addon_output_ref "r/i:act:compose";
        };
      P.Group_all_idle { event_id = "ev-idle"; group_id = slug "g" };
    ]
  @ List.concat_map
      (fun board ->
        List.map
          (fun move ->
            P.Board_moved
              {
                event_id = "ev-board";
                board;
                post_id = "post-1";
                move;
                actor = Some "k";
              })
          P.
            [
              Post_published;
              Comment_published { comment_id = "c1" };
              Post_upvoted { voter = "k" };
            ])
      [ Some (slug "b"); None ]
  @ List.map
      (fun ending ->
        P.Panel_finished
          {
            event_id = "ev-panel";
            preset = slug "f";
            subject_key = "task-1";
            ending;
            run_id = "run-1";
            evidence_digest = "digest-1";
          })
      P.[ Settled; Degraded ]
  @ List.map
      (fun (ending, (_ : Keeper_check_ending.Event.t), (_ : FC.out_port)) ->
        P.Check_finished
          { finish = check_finish ending; goals = P.Goals_linked [ "g1" ] })
      check_endings

let modules =
  [
    FC.Mod_keeper "k";
    FC.Mod_group (slug "g");
    FC.Mod_goal FC.All_goals;
    FC.Mod_goal (FC.Specific_goal "g1");
    FC.Mod_tasks;
    FC.Mod_verifier;
    FC.Mod_panel (slug "f");
    FC.Mod_board FC.All_boards;
    FC.Mod_board (FC.Sub_board (slug "b"));
    FC.Mod_schedule "s";
    FC.Mod_addon { run_id = "r"; installation_id = "i" };
    FC.Mod_tool "t";
  ]

let ports =
  FC.
    [
      Out_all;
      Out_turn_closed;
      Out_approval_requested;
      Out_approval_approved;
      Out_approval_rejected;
      Out_task_submitted;
      Out_task_created;
      Out_task_claimed;
      Out_task_started;
      Out_task_done;
      Out_task_cancelled;
      Out_verdict_approved;
      Out_verdict_rejected;
      Out_verdict_stopped;

      Out_group_all_idle;
      Out_goal_phase_changed;
      Out_goal_executing;
      Out_goal_verifying;
      Out_goal_awaiting_confirmation;
      Out_goal_completed;
      Out_goal_blocked;
      Out_goal_paused;
      Out_goal_dropped;
      Out_goal_measured;
      Out_goal_criterion_reviewed;
      Out_panel_settled;
      Out_panel_degraded;
      Out_board_post_published;
      Out_board_comment_published;
      Out_board_upvoted;
      Out_schedule_tick;
      Out_addon_output "rows";
      Out_addon_exact "grade";
      Out_addon_action_completed "compose";
      Out_tool_called;
      Out_tool_succeeded;
      Out_tool_failed;
      Out_check_passed;
      Out_check_failed;
      Out_check_stopped;
      Out_check_invalid;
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
    to_members = S.Every_member;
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
    authority = Patchbay_toml.Shared;
    archetype = None;
    walks = [];
    judges = [];
    outside_text = [];
    cover = None;
    mounted = [];
    bays = [];
    utilities = [];
    cables = List.map cable cabled;
  }

let rosters : Patchbay_engine.group_roster list =
  [ { group_id = slug "g"; members = [ ("k", Patchbay_engine.Member_idle) ] } ]

(* The cables that woke the listener for [producer]'s envelope, each with the
   jack it starts from. *)
let rung_by producer =
  let envelope = P.envelope producer in
  let step =
    match envelope.source with
    | FC.Mod_panel _ -> Patchbay_engine.step_panel_end ~patch_id:patch.id
    | FC.Mod_walk _ ->
        Patchbay_engine.step_walk_end ~patch_id:patch.id
          ~cable_ids:(Patchbay_engine.walk_end_cables ~patch envelope)
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
    | FC.Mod_tool _ | FC.Mod_utility _ -> Patchbay_engine.step_trigger
  in
  let effects =
    step ~patches:[ patch ]
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> Patchbay_engine.Gate_opens)
      envelope
  in
  List.map
    (function
      | Patchbay_engine.Wake_keeper { cable_id; _ } -> (
          match List.assoc_opt cable_id cabled with
          | Some jack -> (cable_id, jack)
          | None -> Alcotest.failf "unknown cable %s" cable_id)
      | Patchbay_engine.Withheld_from_keeper _
      | Patchbay_engine.Withheld_goal_links_unread _
      | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
      | Patchbay_engine.Withheld_loop _
      | Patchbay_engine.Withheld_quorum_short _
      | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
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

(* A routing pass reads no roster when [some_port_hears] answers [false], so a
   cable it answers [false] for must not ring, whatever the event is. *)
let test_a_cable_whose_port_does_not_hear_never_rings () =
  List.iter
    (fun producer ->
      let envelope = P.envelope producer in
      let event = S.trigger_fact_to_string envelope.fact in
      let hears cables =
        Patchbay_engine.some_port_hears
          ~patches:[ { patch with cables } ]
          envelope
      in
      let unheard =
        List.filter (fun cabled -> not (hears [ cable cabled ])) cabled
      in
      Alcotest.(check bool) (event ^ ": some port does not hear it") false
        (List.is_empty unheard);
      let rung = rung_by producer in
      Alcotest.(check (list string)) (event ^ ": no such cable rings") []
        (List.filter_map
           (fun (id, jack) ->
             if List.mem_assoc id rung then Some (FC.out_jack_to_string jack)
             else None)
           unheard);
      Alcotest.(check bool) (event ^ ": every cable together") true
        (hears patch.cables);
      Alcotest.(check bool) (event ^ ": a disabled patch does not hear") false
        (Patchbay_engine.some_port_hears
           ~patches:[ { patch with enabled = false } ]
           envelope))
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
  let u = slug "u" in
  let sw = slug "sw" in
  let b = slug "b" in
  let walk = slug "imp-guest" in
  let utilities = [ (u, FC.Util_gate); (sw, FC.Util_switch [ "ok" ]) ] in
  List.iter
    (fun (label, jack, expected) ->
      Alcotest.(check bool) label expected
        (P.has_runtime_source ~utilities ~walks:[ walk ] jack))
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
      ( "produced board post_published",
        { FC.owner = FC.Mod_board (FC.Sub_board b); port = FC.Out_board_post_published },
        true );
      ( "produced board comment_published",
        { FC.owner = FC.Mod_board (FC.Sub_board b); port = FC.Out_board_comment_published },
        true );
      ( "produced board upvoted",
        { FC.owner = FC.Mod_board (FC.Sub_board b); port = FC.Out_board_upvoted },
        true );
      ( "produced domain:board out.all",
        { FC.owner = FC.Mod_board FC.All_boards; port = FC.Out_all },
        true );
      ( "produced check_passed at a group",
        { FC.owner = FC.Mod_group (slug "g"); port = FC.Out_check_passed },
        true );
      ( "produced check_invalid at a Keeper",
        { FC.owner = FC.Mod_keeper "k"; port = FC.Out_check_invalid },
        true );
      ( "a Keeper's Slack guests, read by the guest inbox",
        { FC.owner = FC.Mod_keeper "k"; port = FC.Out_connector_message },
        true );
      ( "invalid connector_message on a group",
        { FC.owner = FC.Mod_group (slug "g"); port = FC.Out_connector_message },
        false );
      ( "produced verdict_stopped at the verifier",
        { FC.owner = FC.Mod_verifier; port = FC.Out_verdict_stopped },
        true );
      ( "invalid verdict_stopped on tasks",
        { FC.owner = FC.Mod_tasks; port = FC.Out_verdict_stopped },
        false );
      ( "invalid check_failed on tasks",
        { FC.owner = FC.Mod_tasks; port = FC.Out_check_failed },
        false );
      ( "invalid turn_closed on tasks",
        { FC.owner = FC.Mod_tasks; port = FC.Out_turn_closed },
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
      ( "declared walk answered",
        { FC.owner = FC.Mod_walk walk; port = FC.Out_walk_answered },
        true );
      ( "declared walk blocked",
        { FC.owner = FC.Mod_walk walk; port = FC.Out_walk_blocked },
        true );
      ( "declared walk failed",
        { FC.owner = FC.Mod_walk walk; port = FC.Out_walk_failed },
        true );
      ( "undeclared walk answered",
        { FC.owner = FC.Mod_walk (slug "ghost"); port = FC.Out_walk_answered },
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
           goals = P.Goals_linked (Option.to_list goal_id);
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
           move = P.Submitted None;
           goals = P.Goals_linked goal_ids;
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
           flaw_progress = None;
           goals = P.Goals_linked goal_ids;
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

let task_done goals =
  P.Task_moved
    {
      event_id = "ev-done";
      task_id = "task-1";
      move = P.Transitioned S.Task_done;
      goals;
      revision_digest = "rev-1";
      actor = Some "k";
    }

(* What the engine does with [producer]'s event over the cables of [doc]: who
   is woken through which cables, and which cables were withheld. *)
let routed_through (doc : Patchbay_toml.patch_doc) producer =
  let effects =
    Patchbay_engine.step_trigger ~patches:[ doc ]
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> Patchbay_engine.Gate_opens)
      ~goal_links:(P.goal_links producer)
      (P.envelope producer)
  in
  List.map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; cable_id; also_via; _ } ->
          Printf.sprintf "wake %s via %s" keeper_name
            (String.concat "+"
               (cable_id
               :: List.map
                    (fun (via : Patchbay_engine.cable_ref) -> via.ref_cable_id)
                    also_via))
      | Patchbay_engine.Withheld_goal_links_unread { cable_id; ends; _ } ->
          Printf.sprintf "withheld %s at %s" cable_id
            (FC.in_jack_to_string ends.to_end)
      | Patchbay_engine.Withheld_from_keeper _
      | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
      | Patchbay_engine.Withheld_loop _
      | Patchbay_engine.Withheld_quorum_short _
      | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
          Alcotest.fail "a cable into a Keeper inbox wakes it or is withheld")
    effects


(* The engine routes a move whose Goal links were not read: a cable that asks
   for a Goal delivers nothing and is named with the jack it ends at, and a
   cable that asks for none still delivers. *)
let test_unread_goal_links_withhold_the_goal_cables () =
  let from_done : FC.out_jack =
    { owner = FC.Mod_tasks; port = FC.Out_task_done }
  in
  let to_keeper id filter keeper_name : S.cable =
    {
      id;
      from_jack = from_done;
      to_jack = { target = FC.Mod_keeper keeper_name; port = FC.In_keeper_inbox };
      to_members = S.Every_member;
      wake = FC.Wake_carry;
      filter;
      exclude_actor = false;
      gate = None;
    }
  in
  let goal_watch =
    {
      patch with
      id = "goal-watch";
      cables =
        [
          to_keeper "of-goal-1" (S.Filter_goal_id "goal-1") "planner";
          to_keeper "of-any-goal" (S.Filter_has_ref FC.Goal_ref) "planner";
          to_keeper "every-task" S.Filter_any "watcher";
        ];
    }
  in
  let routed = routed_through goal_watch in
  Alcotest.(check (list string))
    "with the links read, both Goal cables carry the Task of goal-1"
    [ "wake planner via of-goal-1+of-any-goal"; "wake watcher via every-task" ]
    (routed (task_done (P.Goals_linked [ "goal-1" ])));
  Alcotest.(check (list string))
    "a Task linked to no Goal passes the Goal cables over"
    [ "wake watcher via every-task" ]
    (routed (task_done (P.Goals_linked [])));
  Alcotest.(check (list string))
    "with the links unread, each Goal cable is withheld and named"
    [
      "withheld of-goal-1 at keeper:planner.in.inbox";
      "withheld of-any-goal at keeper:planner.in.inbox";
      "wake watcher via every-task";
    ]
    (routed (task_done P.Goals_unread))

let approval ?(task = Some ("task-1", P.Goals_linked [ "g1" ])) moment =
  P.Approval_moved
    { approval_id = "appr-1"; keeper_name = "k"; tool_name = "t"; moment; task }

(* An approval's moments come from the Keeper whose call waits. Each moment is
   an event of its own, named by the request and the moment alone, and it
   points at the request's Task and that Task's Goals at the moment's own
   revision. *)
let test_an_approvals_moments_are_events_of_its_keeper () =
  let requested = P.envelope (approval S.Approval_requested) in
  let approved = P.envelope (approval S.Approval_approved) in
  let rejected = P.envelope (approval S.Approval_rejected) in
  Alcotest.(check (list string))
    "one event id for each moment"
    [
      "approval:appr-1:requested";
      "approval:appr-1:approved";
      "approval:appr-1:rejected";
    ]
    (List.map
       (fun (env : S.trigger_envelope) -> env.event_id)
       [ requested; approved; rejected ]);
  Alcotest.(check string) "the request is the subject" "appr-1"
    requested.subject_key;
  Alcotest.(check (option string))
    "the Keeper is the actor" (Some "k") requested.actor;
  Alcotest.(check (list string))
    "heard at the Keeper and at its group"
    [ "keeper:k"; "group:g" ]
    (List.map FC.module_addr_to_string
       (S.heard_at
          ~groups_of_keeper:(fun (_ : string) -> [ slug "g" ])
          requested));
  let ref_text (r : FC.payload_ref) =
    String.concat " "
      [ FC.payload_ref_kind_to_string r.kind; r.id; r.revision_digest ]
  in
  Alcotest.(check (list string))
    "the Task and its Goal, at the moment's revision"
    [
      "task task-1 approval:appr-1:approved";
      "goal g1 approval:appr-1:approved";
    ]
    (List.map ref_text approved.refs);
  Alcotest.(check (list string))
    "a request that names no Task carries no pointer" []
    (List.map ref_text
       (P.envelope (approval ~task:None S.Approval_requested)).refs);
  let revision producer = S.envelope_revision_digest (P.envelope producer) in
  Alcotest.(check bool)
    "the request and its decision are two revisions" false
    (String.equal
       (revision (approval S.Approval_requested))
       (revision (approval S.Approval_approved)));
  Alcotest.(check bool)
    "also when the request names no Task" false
    (String.equal
       (revision (approval ~task:None S.Approval_requested))
       (revision (approval ~task:None S.Approval_approved)))

(* The engine routes each moment to the cables of its own port, from the
   Keeper's jack and from its group's. A [tool:<name>] filter reads the tool
   the call asks for. A cable that asks for a Goal is withheld when the Goal
   links of the request's Task were not read. *)
let test_an_approvals_moments_ring_their_own_ports () =
  let keeper_k = FC.Mod_keeper "k" in
  let group_g = FC.Mod_group (slug "g") in
  let to_keeper id owner port filter keeper_name : S.cable =
    {
      id;
      from_jack = { owner; port };
      to_jack = { target = FC.Mod_keeper keeper_name; port = FC.In_keeper_inbox };
      to_members = S.Every_member;
      wake = FC.Wake_carry;
      filter;
      exclude_actor = false;
      gate = None;
    }
  in
  let approvals =
    {
      patch with
      id = "approvals";
      cables =
        [
          to_keeper "asked" keeper_k FC.Out_approval_requested S.Filter_any
            "lead";
          to_keeper "asked-in-group" group_g FC.Out_approval_requested
            S.Filter_any "watcher";
          to_keeper "asked-for-t" keeper_k FC.Out_approval_requested
            (S.Filter_tool_name "t") "tool-watcher";
          to_keeper "asked-for-other" keeper_k FC.Out_approval_requested
            (S.Filter_tool_name "other") "other-watcher";
          to_keeper "approved" group_g FC.Out_approval_approved S.Filter_any
            "approval-watcher";
          to_keeper "rejected" keeper_k FC.Out_approval_rejected S.Filter_any
            "rejection-watcher";
          to_keeper "of-goal" keeper_k FC.Out_all (S.Filter_goal_id "g1")
            "planner";
        ];
    }
  in
  let routed producer =
    List.sort String.compare (routed_through approvals producer)
  in
  Alcotest.(check (list string))
    "a request rings the request cables of the Keeper and of its group"
    [
      "wake lead via asked";
      "wake planner via of-goal";
      "wake tool-watcher via asked-for-t";
      "wake watcher via asked-in-group";
    ]
    (routed (approval S.Approval_requested));
  Alcotest.(check (list string))
    "an approval rings the approval cable"
    [ "wake approval-watcher via approved"; "wake planner via of-goal" ]
    (routed (approval S.Approval_approved));
  Alcotest.(check (list string))
    "a rejection rings the rejection cable"
    [ "wake planner via of-goal"; "wake rejection-watcher via rejected" ]
    (routed (approval S.Approval_rejected));
  Alcotest.(check (list string))
    "a request that names no Task has no Goal for the Goal cable"
    [
      "wake lead via asked";
      "wake tool-watcher via asked-for-t";
      "wake watcher via asked-in-group";
    ]
    (routed (approval ~task:None S.Approval_requested));
  Alcotest.(check (list string))
    "with the Task's Goal links unread, the Goal cable is withheld and named"
    [
      "wake lead via asked";
      "wake tool-watcher via asked-for-t";
      "wake watcher via asked-in-group";
      "withheld of-goal at keeper:planner.in.inbox";
    ]
    (routed
       (approval ~task:(Some ("task-1", P.Goals_unread)) S.Approval_requested))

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
  match event.fact with
  | S.Schedule_tick { keeper_name; message } ->
      Alcotest.(check (pair string string))
        "scheduled Keeper and instruction" ("radio-dj", "Start the show")
        (keeper_name, message)
  | fact -> Alcotest.failf "unexpected fact %s" (S.trigger_fact_to_string fact)

(* A walk's end is the event its receipt publishes: the receipt's own output
   id, its walk as the source, the ending it settled with, and a pointer at
   the stored answer when there is one. *)
let test_a_walks_end_is_the_event_of_its_receipt () =
  let ok label = function
    | Ok value -> value
    | Error reason -> Alcotest.failf "%s: %s" label reason
  in
  let key =
    ok "key"
      (Patch_walk_key.make ~patch_id:(slug "guests")
         ~walk_id:(slug "imp-guest") ~event_id:"ev-question")
  in
  let digest = String.make 64 'a' in
  let answer = ok "answer ref" (Patch_walk_answer_store.answer_ref ~key ~digest) in
  let ended result =
    P.envelope (P.Walk_finished { key; subject_key = "task-1"; result })
  in
  let expected fact refs : S.trigger_envelope =
    {
      event_id = Patch_walk_key.output_event_id key;
      source = FC.Mod_walk (slug "imp-guest");
      subject_key = "task-1";
      fact = S.Walk_ended fact;
      refs;
      actor = None;
    }
  in
  List.iter
    (fun (label, result, fact, refs) ->
      Alcotest.(check bool) label true (ended result = expected fact refs))
    [
      ( "an answer points at the stored answer",
        Patch_walk_receipt_record.Answered answer,
        S.Walk_answered,
        [
          {
            FC.kind = FC.Walk_result_ref;
            id = Patch_walk_key.receipt_id key;
            revision_digest = digest;
          };
        ] );
      ( "an answer its review passed points at the stored answer too",
        Patch_walk_receipt_record.Answered_reviewed answer,
        S.Walk_answered,
        [
          {
            FC.kind = FC.Walk_result_ref;
            id = Patch_walk_key.receipt_id key;
            revision_digest = digest;
          };
        ] );
      ( "a block carries its reason and no pointer",
        Patch_walk_receipt_record.Blocked Patch_walk_laws.Secret,
        S.Walk_blocked Patch_walk_laws.Secret,
        [] );
      ( "a failure carries its kind and no pointer",
        Patch_walk_receipt_record.Failed (Patch_walk_laws.Provider_held 1_765_800_000.),
        S.Walk_failed (Patch_walk_laws.Provider_held ()),
        [] );
    ]

(* A check run's end is the event of its run. Its group is where it comes
   from, the Keeper that started it the actor, and its Task the subject. It
   points at the Task, the run and each Goal of the Task. It rings the jack
   of how the run ended, at the group and at the Keeper, and [out.all] of
   both. *)
let test_a_check_end_is_the_event_of_its_run () =
  let ended ?(goals = P.Goals_linked [ "g1"; "g2" ]) ending =
    P.Check_finished { finish = check_finish ending; goals }
  in
  List.iter
    (fun ((ending : Keeper_check_ending.t), carried, port) ->
      let expected : S.trigger_envelope =
        {
          event_id = "check-end:run-1";
          source = FC.Mod_group (slug "g");
          subject_key = "task-1";
          fact = S.Check_ended { check = slug "page"; ending = carried };
          refs =
            [
              pointer FC.Task_ref "task-1";
              pointer FC.Check_ref "run-1";
              pointer FC.Goal_ref "g1";
              pointer FC.Goal_ref "g2";
            ];
          actor = Some "k";
        }
      in
      let text = Keeper_check_ending.text ending in
      Alcotest.(check bool) text true (P.envelope (ended ending) = expected);
      Alcotest.(check (list string))
        (text ^ ": the jacks it rings")
        (List.concat_map
           (fun owner ->
             List.map
               (fun port -> FC.out_jack_to_string { FC.owner; port })
               [ FC.Out_all; port ])
           [ FC.Mod_group (slug "g"); FC.Mod_keeper "k" ]
        |> List.sort String.compare)
        (rung_by (ended ending)
        |> List.map (fun ((_ : string), jack) -> FC.out_jack_to_string jack)
        |> List.sort String.compare))
    check_endings;
  let links goals = P.goal_links (ended ~goals (Judged Passed)) in
  Alcotest.(check bool) "its Task's Goals were read" true
    (links (P.Goals_linked []) = S.Goal_links_read);
  Alcotest.(check bool) "its Task's Goals were not read" true
    (links P.Goals_unread = S.Goal_links_unread)

let () =
  Alcotest.run "Patchbay_producer"
    [
      ( "produces",
        [
          Alcotest.test_case "every jack a producer rings is produced" `Quick
            test_every_jack_a_producer_rings_is_produced;
          Alcotest.test_case "every produced jack is rung by a producer" `Quick
            test_every_produced_jack_is_rung_by_a_producer;
          Alcotest.test_case "a cable whose port does not hear never rings"
            `Quick test_a_cable_whose_port_does_not_hear_never_rings;
          Alcotest.test_case "has_runtime_source matches producers and engine jacks"
            `Quick test_has_runtime_source_matches_producers_and_engine_jacks;
        ] );
      ( "pointers",
        [
          Alcotest.test_case "a Task created under a Goal points at it" `Quick
            test_a_task_created_under_a_goal_points_at_it;
          Alcotest.test_case "a submission and a verdict point at the Task's Goals"
            `Quick test_a_submission_and_a_verdict_point_at_the_tasks_goals;
          Alcotest.test_case "unread Goal links withhold the Goal cables"
            `Quick test_unread_goal_links_withhold_the_goal_cables;
          Alcotest.test_case "a Goal row points at its Goal" `Quick
            test_a_goal_row_points_at_its_goal;
          Alcotest.test_case "a tick uses the exact schedule occurrence" `Quick
            test_schedule_occurrence_is_the_causal_source;
          Alcotest.test_case "a walk's end is the event of its receipt" `Quick
            test_a_walks_end_is_the_event_of_its_receipt;
          Alcotest.test_case "a check's end is the event of its run" `Quick
            test_a_check_end_is_the_event_of_its_run;
        ] );
      ( "approvals",
        [
          Alcotest.test_case "an approval's moments are events of its Keeper"
            `Quick test_an_approvals_moments_are_events_of_its_keeper;
          Alcotest.test_case "an approval's moments ring their own ports"
            `Quick test_an_approvals_moments_ring_their_own_ports;
        ] );
    ]
