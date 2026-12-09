(** Whether an out jack can ring ([Patchbay_jack_rings.can_ring]), port by
    port ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md]
    §7.2).

    Every port has rows, and the match that lists them has no wildcard: a new
    port does not compile until it says what its jacks answer. The engine's
    own signals also go through [Patchbay_engine.step_trigger], and every
    jack the engine rings there is a jack [can_ring] answers [true] for. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module R = Patchbay_jack_rings

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let jack owner port : FC.out_jack = { owner; port }
let addon installation_id = FC.Mod_addon { run_id = "r"; installation_id }

(* The add-ons the server runs here. [reports] declares one output and one
   action; [empty] declares neither. [missing] is not among them. *)
let installed : R.installed_addon list =
  [
    {
      run_id = "r";
      installation_id = "reports";
      outputs = [ "rows" ];
      actions = [ "compose" ];
    };
    { run_id = "r"; installation_id = "empty"; outputs = []; actions = [] };
  ]

(* The utilities of the patch the utility jacks below are in. *)
let utilities =
  [
    (slug "still-counting", FC.Util_gate);
    (slug "pair", FC.Util_join [ "a"; "b" ]);
    (slug "route", FC.Util_switch [ "hot" ]);
  ]

(* What a row's jack answers. An observer's jack answers as
   [Patchbay_producer.produces] does; that suite checks [produces] against
   the engine in both directions. *)
type expect =
  | Rings
  | Silent
  | As_producer

let observer label owner port = (label, jack owner port, As_producer)

(* The rows of every port. A new port stops this match from compiling. *)
let rows_of_port : FC.out_port -> (string * FC.out_jack * expect) list =
  function
  | FC.Out_all ->
      [
        observer "out.all of domain:tasks" FC.Mod_tasks FC.Out_all;
        ("out.all of an add-on that declares an output", jack (addon "reports") FC.Out_all, Rings);
        ("out.all of an add-on that declares nothing", jack (addon "empty") FC.Out_all, Silent);
        ("out.all of an add-on the server does not run", jack (addon "missing") FC.Out_all, Silent);
      ]
  | FC.Out_turn_closed ->
      [ observer "keeper turn_closed" (FC.Mod_keeper "k") FC.Out_turn_closed ]
  | FC.Out_task_submitted ->
      [ observer "tasks task_submitted" FC.Mod_tasks FC.Out_task_submitted ]
  | FC.Out_task_claimed ->
      [ observer "tasks task_claimed" FC.Mod_tasks FC.Out_task_claimed ]
  | FC.Out_task_started ->
      [ observer "tasks task_started" FC.Mod_tasks FC.Out_task_started ]
  | FC.Out_task_done -> [ observer "tasks task_done" FC.Mod_tasks FC.Out_task_done ]
  | FC.Out_task_cancelled ->
      [ observer "tasks task_cancelled" FC.Mod_tasks FC.Out_task_cancelled ]
  | FC.Out_verdict_approved ->
      [ observer "verifier verdict_approved" FC.Mod_verifier FC.Out_verdict_approved ]
  | FC.Out_verdict_rejected ->
      [ observer "verifier verdict_rejected" FC.Mod_verifier FC.Out_verdict_rejected ]
  | FC.Out_artifact_published ->
      [ observer "artifacts artifact_published" FC.Mod_artifacts FC.Out_artifact_published ]
  | FC.Out_group_all_idle ->
      [ observer "group all_idle" (FC.Mod_group (slug "g")) FC.Out_group_all_idle ]
  | FC.Out_stalled ->
      [
        ("a Keeper's out.stalled", jack (FC.Mod_keeper "c") FC.Out_stalled, Rings);
        ("a group's out.stalled", jack (FC.Mod_group (slug "g")) FC.Out_stalled, Rings);
      ]
  | FC.Out_goal_phase_changed ->
      [ observer "goal phase_changed" (FC.Mod_goal FC.All_goals) FC.Out_goal_phase_changed ]
  | FC.Out_goal_verifying ->
      [ observer "goal verifying" (FC.Mod_goal FC.All_goals) FC.Out_goal_verifying ]
  | FC.Out_goal_awaiting_confirmation ->
      [
        observer "goal awaiting_confirmation" (FC.Mod_goal FC.All_goals)
          FC.Out_goal_awaiting_confirmation;
      ]
  | FC.Out_goal_completed ->
      [ observer "goal completed" (FC.Mod_goal FC.All_goals) FC.Out_goal_completed ]
  | FC.Out_goal_blocked ->
      [ observer "goal blocked" (FC.Mod_goal FC.All_goals) FC.Out_goal_blocked ]
  | FC.Out_goal_paused ->
      [ observer "goal paused" (FC.Mod_goal FC.All_goals) FC.Out_goal_paused ]
  | FC.Out_goal_dropped ->
      [ observer "goal dropped" (FC.Mod_goal FC.All_goals) FC.Out_goal_dropped ]
  | FC.Out_goal_criterion_reviewed ->
      [
        observer "goal criterion_reviewed" (FC.Mod_goal FC.All_goals)
          FC.Out_goal_criterion_reviewed;
      ]
  | FC.Out_fusion_settled ->
      [ observer "fusion settled" (FC.Mod_fusion (slug "f")) FC.Out_fusion_settled ]
  | FC.Out_fusion_degraded ->
      [ observer "fusion degraded" (FC.Mod_fusion (slug "f")) FC.Out_fusion_degraded ]
  | FC.Out_board_post_published ->
      [ observer "board post_published" (FC.Mod_board FC.All_boards) FC.Out_board_post_published ]
  | FC.Out_board_comment_published ->
      [
        observer "board comment_published" (FC.Mod_board FC.All_boards)
          FC.Out_board_comment_published;
      ]
  | FC.Out_board_upvoted ->
      [ observer "board upvoted" (FC.Mod_board FC.All_boards) FC.Out_board_upvoted ]
  | FC.Out_schedule_tick ->
      [ observer "schedule tick" (FC.Mod_schedule "s") FC.Out_schedule_tick ]
  | FC.Out_schedule_completed ->
      [ observer "schedule completed" (FC.Mod_schedule "s") FC.Out_schedule_completed ]
  | FC.Out_schedule_failed ->
      [ observer "schedule failed" (FC.Mod_schedule "s") FC.Out_schedule_failed ]
  | FC.Out_connector_message_received ->
      [
        observer "connector message_received" (FC.Mod_connector FC.Connector_slack)
          FC.Out_connector_message_received;
      ]
  | FC.Out_connector_mention_received ->
      [
        observer "connector mention_received" (FC.Mod_connector FC.Connector_slack)
          FC.Out_connector_mention_received;
      ]
  | FC.Out_addon_output _ ->
      [
        ("an output the add-on declares", jack (addon "reports") (FC.Out_addon_output "rows"), Rings);
        ("an output the add-on does not declare", jack (addon "reports") (FC.Out_addon_output "other"), Silent);
        ("an output of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_output "rows"), Silent);
      ]
  | FC.Out_addon_action_completed _ ->
      [
        ("an action the add-on declares", jack (addon "reports") (FC.Out_addon_action_completed "compose"), Rings);
        ("an action the add-on does not declare", jack (addon "reports") (FC.Out_addon_action_completed "other"), Silent);
        ("an action of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_action_completed "compose"), Silent);
      ]
  | FC.Out_tool_called -> [ observer "tool called" (FC.Mod_tool "t") FC.Out_tool_called ]
  | FC.Out_tool_succeeded ->
      [ observer "tool succeeded" (FC.Mod_tool "t") FC.Out_tool_succeeded ]
  | FC.Out_tool_failed -> [ observer "tool failed" (FC.Mod_tool "t") FC.Out_tool_failed ]
  | FC.Out_candle_payout_recorded ->
      [ observer "candle payout_recorded" FC.Mod_candle FC.Out_candle_payout_recorded ]
  | FC.Out_utility_fire ->
      [
        ("a Gate's out.fire", jack (FC.Mod_utility (slug "still-counting")) FC.Out_utility_fire, Rings);
        ("a Join's out.fire", jack (FC.Mod_utility (slug "pair")) FC.Out_utility_fire, Rings);
        ("out.fire of a utility the patch does not declare", jack (FC.Mod_utility (slug "ghost")) FC.Out_utility_fire, Silent);
      ]
  | FC.Out_switch_branch _ ->
      [
        ("a branch the Switch declares", jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "hot"), Rings);
        ("a branch the Switch does not declare", jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "cold"), Silent);
      ]

(* A new port stops this match from compiling. Give it the next rank, rows in
   [rows_of_port], a sample in [ports], and count it in [port_count]. *)
let port_rank : FC.out_port -> int = function
  | FC.Out_all -> 0
  | FC.Out_turn_closed -> 1
  | FC.Out_task_submitted -> 2
  | FC.Out_task_claimed -> 3
  | FC.Out_task_started -> 4
  | FC.Out_task_done -> 5
  | FC.Out_task_cancelled -> 6
  | FC.Out_verdict_approved -> 7
  | FC.Out_verdict_rejected -> 8
  | FC.Out_artifact_published -> 9
  | FC.Out_group_all_idle -> 10
  | FC.Out_stalled -> 11
  | FC.Out_goal_phase_changed -> 12
  | FC.Out_goal_verifying -> 13
  | FC.Out_goal_awaiting_confirmation -> 14
  | FC.Out_goal_completed -> 15
  | FC.Out_goal_blocked -> 16
  | FC.Out_goal_paused -> 17
  | FC.Out_goal_dropped -> 18
  | FC.Out_goal_criterion_reviewed -> 19
  | FC.Out_fusion_settled -> 20
  | FC.Out_fusion_degraded -> 21
  | FC.Out_board_post_published -> 22
  | FC.Out_board_comment_published -> 23
  | FC.Out_board_upvoted -> 24
  | FC.Out_schedule_tick -> 25
  | FC.Out_schedule_completed -> 26
  | FC.Out_schedule_failed -> 27
  | FC.Out_connector_message_received -> 28
  | FC.Out_connector_mention_received -> 29
  | FC.Out_addon_output _ -> 30
  | FC.Out_addon_action_completed _ -> 31
  | FC.Out_tool_called -> 32
  | FC.Out_tool_succeeded -> 33
  | FC.Out_tool_failed -> 34
  | FC.Out_candle_payout_recorded -> 35
  | FC.Out_utility_fire -> 36
  | FC.Out_switch_branch _ -> 37

let port_count = 38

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
      Out_switch_branch "hot";
    ]

let test_every_port_has_rows () =
  Alcotest.(check (list int))
    "one rank per port, each sampled"
    (List.init port_count Fun.id)
    (List.sort_uniq Int.compare (List.map port_rank ports))

let test_each_row_answers () =
  List.iter
    (fun port ->
      List.iter
        (fun (label, jack, expect) ->
          let want =
            match expect with
            | Rings -> true
            | Silent -> false
            | As_producer ->
                Alcotest.(check bool)
                  (label ^ " is a jack a cable may start from")
                  true
                  (Result.is_ok (FC.validate_out_jack jack));
                P.produces jack
          in
          Alcotest.(check bool)
            (Printf.sprintf "%s (%s)" label (FC.out_jack_to_string jack))
            want
            (R.can_ring ~installed ~utilities jack))
        (rows_of_port port))
    ports

(* The engine's own signals, run through [step_trigger]. A Keeper submits a
   Task; its submission passes a Gate, fills a Join slot and takes a Switch
   branch; a verdict on the same Task fills the other Join slot; the same
   submission again stalls the cable that already carried it. *)

let inbox keeper : FC.in_jack = { target = FC.Mod_keeper keeper; port = FC.In_keeper_inbox }

let into_utility name port : FC.in_jack =
  { target = FC.Mod_utility (slug name); port }

let cable id from to_jack : S.cable =
  {
    id;
    from_jack = from;
    to_jack;
    wake = FC.Wake_now;
    filter = S.Filter_any;
    exclude_actor = false;
    gate = None;
  }

let submitted_by_k = jack (FC.Mod_keeper "k") FC.Out_task_submitted

let engine_patch : Patchbay_toml.patch_doc =
  {
    id = "engine-signals";
    name = "Engine signals";
    description = "";
    enabled = true;
    operator_authority = false;
    archetype = None;
    cover = None;
    mounted = [];
    bays = [];
    utilities =
      [
        (slug "still-counting", `Gate (S.Gate_const true));
        (slug "pair", `Join [ "a"; "b" ]);
        (slug "route", `Switch [ ("hot", S.Filter_any) ]);
      ];
    cables =
      [
        cable "to-x" submitted_by_k (inbox "x");
        cable "to-gate" submitted_by_k (into_utility "still-counting" FC.In_utility_trigger);
        cable "gate-fire"
          (jack (FC.Mod_utility (slug "still-counting")) FC.Out_utility_fire)
          (inbox "after-gate");
        cable "to-pair-a" submitted_by_k (into_utility "pair" (FC.In_utility_slot "a"));
        cable "to-pair-b"
          (jack FC.Mod_verifier FC.Out_verdict_approved)
          (into_utility "pair" (FC.In_utility_slot "b"));
        cable "pair-fire"
          (jack (FC.Mod_utility (slug "pair")) FC.Out_utility_fire)
          (inbox "after-join");
        cable "to-route" submitted_by_k (into_utility "route" FC.In_utility_trigger);
        cable "route-hot"
          (jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "hot"))
          (inbox "after-switch");
        cable "k-stalled" (jack (FC.Mod_keeper "k") FC.Out_stalled) (inbox "stall-k");
        cable "x-stalled" (jack (FC.Mod_keeper "x") FC.Out_stalled) (inbox "stall-x");
        cable "g-stalled" (jack (FC.Mod_group (slug "g")) FC.Out_stalled) (inbox "stall-g");
      ];
    inserts = [];
  }

let engine_rosters : Patchbay_engine.group_roster list =
  [ { group_id = slug "g"; members = [ ("k", Patchbay_engine.Member_idle) ] } ]

let submission event_id =
  P.Task_moved
    {
      event_id;
      task_id = "task-1";
      move = P.Submitted;
      revision_digest = "rev-1";
      actor = Some "k";
    }

let approval =
  P.Verdict_given
    {
      event_id = "ev-verdict";
      task_id = "task-1";
      verification_id = "ver-1";
      verdict = S.Verdict_approved;
      producer = Some "k";
      actor = Some "run-1";
    }

(* The jacks of the cables that woke a Keeper while the events ran, in
   order, each once. *)
let rung_jacks () =
  let step (state, rung) producer =
    let state, effects =
      Patchbay_engine.step_trigger ~patches:[ engine_patch ]
        ~eval_gate:(fun (_ : S.gate_condition) -> true)
        ~rosters:engine_rosters
        ~owner_of_subject:(fun ~subject_key:_ -> None)
        state (P.envelope producer)
    in
    let woke =
      List.filter_map
        (function
          | Patchbay_engine.Wake_keeper { cable_id; _ } -> (
              match
                List.find_opt
                  (fun (c : S.cable) -> String.equal c.id cable_id)
                  engine_patch.cables
              with
              | Some c -> Some c.from_jack
              | None -> Alcotest.failf "unknown cable %s" cable_id)
          | Patchbay_engine.Enqueued_group_inbox _
          | Patchbay_engine.Emit_derived_trigger _
          | Patchbay_engine.Quorum_understaffed _
          | Patchbay_engine.Trigger_addon_refresh _
          | Patchbay_engine.Trigger_addon_act _
          | Patchbay_engine.Trigger_fusion_deliberate _ ->
              None)
        effects
    in
    (state, rung @ woke)
  in
  let _state, rung =
    List.fold_left step
      (Patchbay_engine.empty_state, [])
      [ submission "ev-submit-1"; approval; submission "ev-submit-2" ]
  in
  List.sort_uniq
    (fun a b -> String.compare (FC.out_jack_to_string a) (FC.out_jack_to_string b))
    rung

let test_every_jack_the_engine_rings_can_ring () =
  let rung = rung_jacks () in
  let patch_utilities =
    List.map
      (fun (id, spec) -> (id, S.utility_kind_of_spec spec))
      engine_patch.utilities
  in
  List.iter
    (fun jack ->
      Alcotest.(check bool)
        (Printf.sprintf "the engine rang %s" (FC.out_jack_to_string jack))
        true
        (R.can_ring ~installed:[] ~utilities:patch_utilities jack))
    rung;
  let rang source_is =
    List.exists (fun jack -> source_is (R.source jack) jack.FC.port) rung
  in
  Alcotest.(check bool)
    "a stall notice rang an out.stalled jack" true
    (rang (fun source port ->
         source = R.Engine && FC.equal_out_port port FC.Out_stalled));
  Alcotest.(check bool)
    "a Gate or a Join rang its out.fire" true
    (rang (fun source port ->
         source = R.Engine && FC.equal_out_port port FC.Out_utility_fire));
  Alcotest.(check bool)
    "a Switch rang its branch" true
    (rang (fun source port ->
         source = R.Engine
         && FC.equal_out_port port (FC.Out_switch_branch "hot")))

let () =
  Alcotest.run "Patchbay_jack_rings"
    [
      ( "can_ring",
        [
          Alcotest.test_case "every port has rows" `Quick test_every_port_has_rows;
          Alcotest.test_case "each row answers" `Quick test_each_row_answers;
          Alcotest.test_case "every jack the engine rings can ring" `Quick
            test_every_jack_the_engine_rings_can_ring;
        ] );
    ]
