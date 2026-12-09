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
  let task move =
    P.Task_moved
      {
        event_id = "ev-task";
        task_id = "task-1";
        move;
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
        producer = Some "k";
        actor = Some "run-1";
      }
  in
  let tool outcome =
    P.Tool_settled
      { event_id = "ev-tool"; tool_name = "t"; outcome; actor = Some "k" }
  in
  List.map task
    (P.Submitted
    :: List.map
         (fun transition -> P.Transitioned transition)
         S.[ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]
    )
  @ List.map verdict S.[ Verdict_approved; Verdict_rejected ]
  @ List.map tool P.[ Succeeded; Failed ]
  @ [
      P.Keeper_turn_closed { event_id = "ev-turn"; keeper_name = "k" };
      P.Addon_output_committed
        {
          event_id = "ev-out";
          run_id = "r";
          installation_id = "i";
          output_id = "rows";
          output_ref = pointer FC.Addon_output_ref "r/i:rows";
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
    FC.Mod_connector FC.Connector_slack;
    FC.Mod_addon { run_id = "r"; installation_id = "i" };
    FC.Mod_tool "t";
    FC.Mod_artifacts;
    FC.Mod_candle;
    FC.Mod_utility (slug "u");
  ]

let ports =
  FC.
    [
      Out_all;
      Out_turn_closed;
      Out_task_submitted;
      Out_task_claimed;
      Out_task_started;
      Out_task_done;
      Out_task_cancelled;
      Out_verdict_approved;
      Out_verdict_rejected;
      Out_artifact_published;
      Out_group_all_idle;
      Out_stalled;
      Out_goal_phase_changed;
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
      Out_schedule_completed;
      Out_schedule_failed;
      Out_connector_message_received;
      Out_connector_mention_received;
      Out_addon_output "rows";
      Out_addon_action_completed "compose";
      Out_tool_called;
      Out_tool_succeeded;
      Out_tool_failed;
      Out_candle_payout_recorded;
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
  {
    id;
    from_jack;
    (* Distinct recipient per cable so single-step (keeper, event_id) wake
       merging does not hide parallel heard_at cables from the same event. *)
    to_jack =
      { target = FC.Mod_keeper ("listener-" ^ id); port = FC.In_keeper_inbox };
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

(* #58026: a jack the grammar accepts either rings or is gone from the
   grammar. RFC patchbay-stages §7.2-§7.4 and §7.12: tool [called], Board,
   Goal and group jacks get producers; connector, candle and artifacts jacks
   are deleted. [schedule:] is deleted later (§7.4), so it is not listed. *)
let test_kept_jacks_ring_and_deleted_jacks_are_refused () =
  List.iter
    (fun raw ->
      match FC.parse_out_jack raw with
      | Error reason -> Alcotest.failf "%s should parse: %s" raw reason
      | Ok jack ->
          Alcotest.(check bool)
            (Printf.sprintf "%s rings on a real event" raw)
            true (P.produces jack))
    [
      "tool:masc_tasks.out.called";
      "domain:board.out.post_published";
      "goal:g1.out.completed";
      "group:reviewers.out.task_submitted";
    ];
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "%s is refused by the grammar" raw)
        true
        (Result.is_error (FC.parse_out_jack raw)))
    [
      "connector:slack.out.message_received";
      "domain:candle.out.payout_recorded";
      "domain:artifacts.out.artifact_published";
      "keeper:k.out.artifact_published";
      "group:reviewers.out.artifact_published";
    ]

let () =
  Alcotest.run "Patchbay_producer"
    [
      ( "produces",
        [
          Alcotest.test_case "every jack a producer rings is produced" `Quick
            test_every_jack_a_producer_rings_is_produced;
          Alcotest.test_case "every produced jack is rung by a producer" `Quick
            test_every_produced_jack_is_rung_by_a_producer;
          Alcotest.test_case "kept jacks ring and deleted jacks are refused"
            `Quick test_kept_jacks_ring_and_deleted_jacks_are_refused;
        ] );
    ]
