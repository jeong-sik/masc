(** Whether an out jack can ring ([Patchbay_jack_rings.can_ring]), port by
    port ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md]
    §7.2).

    Every port has rows, and the match that lists them has no wildcard: a new
    port does not compile until it says what its jacks answer. The rows are
    asked inside one patch, the rack below, whose cables decide what its
    utilities and add-on actions pass on. The engine's own signals also go
    through [Patchbay_engine.step_trigger], and every jack the engine rings
    there is a jack [can_ring] answers [true] for. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module R = Patchbay_jack_rings

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let jack owner port : FC.out_jack = { owner; port }

(* Each add-on runs under its own run id, so a jack that names the right
   installation under another run id names nothing the server runs. *)
let addon ?run_id installation_id =
  let run_id = Option.value run_id ~default:("run-" ^ installation_id) in
  FC.Mod_addon { run_id; installation_id }

(* The add-ons the server runs here. [reports] announces one output and
   takes actions; [quiet] announces one output and takes none; [empty] does
   neither; [actor] and [idle-actor] take actions and announce nothing.
   [missing] is not among them. *)
let installed : R.installed_addon list =
  List.map
    (fun (installation_id, outputs, acts) ->
      { R.run_id = "run-" ^ installation_id; installation_id; outputs; acts })
    [
      ("reports", [ "rows" ], true);
      ("quiet", [ "rows" ], false);
      ("empty", [], false);
      ("actor", [], true);
      ("idle-actor", [], true);
    ]

let inbox keeper : FC.in_jack = { target = FC.Mod_keeper keeper; port = FC.In_keeper_inbox }

let into_utility name port : FC.in_jack =
  { target = FC.Mod_utility (slug name); port }

let act_on installation_id action_id : FC.in_jack =
  { target = addon installation_id; port = FC.In_addon_act action_id }

let cable ?gate id from to_jack : S.cable =
  {
    id;
    from_jack = from;
    to_jack;
    wake = FC.Wake_now;
    filter = S.Filter_any;
    exclude_actor = false;
    gate;
  }

let submitted_by_k = jack (FC.Mod_keeper "k") FC.Out_task_submitted
let fire name = jack (FC.Mod_utility (slug name)) FC.Out_utility_fire

(* A jack that never rings: the add-on is not installed. *)
let silent = jack (addon "missing") (FC.Out_addon_output "rows")

(* The patch the rows are asked in. A Keeper's submission, which rings,
   feeds most utilities; the rest are fed by nothing, by a silent jack, by
   each other, or through a gate its constants keep shut. *)
let rack_utilities : (FC.slug * S.utility_spec) list =
  [
    (slug "still-counting", `Gate (S.Gate_const true));
    (slug "after-gate", `Gate (S.Gate_const true));
    (slug "shut", `Gate (S.Gate_not (S.Gate_const true)));
    (slug "unfed", `Gate (S.Gate_const true));
    (slug "loop-a", `Gate (S.Gate_const true));
    (slug "loop-b", `Gate (S.Gate_const true));
    (slug "pair", `Join [ "a"; "b" ]);
    (slug "half", `Join [ "a"; "b" ]);
    (slug "slotless", `Join []);
    (slug "route", `Switch [ ("hot", S.Filter_any) ]);
    (slug "idle-route", `Switch [ ("hot", S.Filter_any) ]);
  ]

let rack_cables : S.cable list =
  [
    cable "to-gate" submitted_by_k (into_utility "still-counting" FC.In_utility_trigger);
    cable "gate-to-gate" (fire "still-counting") (into_utility "after-gate" FC.In_utility_trigger);
    cable "to-shut" submitted_by_k (into_utility "shut" FC.In_utility_trigger);
    cable "loop-ab" (fire "loop-a") (into_utility "loop-b" FC.In_utility_trigger);
    cable "loop-ba" (fire "loop-b") (into_utility "loop-a" FC.In_utility_trigger);
    cable "to-pair-a" submitted_by_k (into_utility "pair" (FC.In_utility_slot "a"));
    cable "to-pair-b"
      (jack FC.Mod_verifier FC.Out_verdict_approved)
      (into_utility "pair" (FC.In_utility_slot "b"));
    cable "to-half-a" submitted_by_k (into_utility "half" (FC.In_utility_slot "a"));
    cable "to-half-b" silent (into_utility "half" (FC.In_utility_slot "b"));
    cable "to-route" submitted_by_k (into_utility "route" FC.In_utility_trigger);
    cable "ask-reports" submitted_by_k (act_on "reports" "publish_card");
    cable "ask-shut" ~gate:(S.Gate_const false) submitted_by_k
      (act_on "reports" "shut_off");
    cable "ask-in-silence" silent (act_on "reports" "from_silence");
    cable "ask-quiet" submitted_by_k (act_on "quiet" "publish_card");
    cable "ask-actor" (fire "still-counting") (act_on "actor" "go");
  ]

let rack = R.In_patch { utilities = rack_utilities; cables = rack_cables }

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
        ("out.all of an add-on that announces and acts", jack (addon "reports") FC.Out_all, Rings);
        ("out.all of an add-on that only announces", jack (addon "quiet") FC.Out_all, Rings);
        ("out.all of an add-on that does neither", jack (addon "empty") FC.Out_all, Silent);
        ("out.all of an add-on that only acts, asked by a cable", jack (addon "actor") FC.Out_all, Rings);
        ("out.all of an add-on that only acts, asked by no cable", jack (addon "idle-actor") FC.Out_all, Silent);
        ("out.all of an add-on the server does not run", jack (addon "missing") FC.Out_all, Silent);
      ]
  | FC.Out_turn_closed ->
      [ observer "keeper turn_closed" (FC.Mod_keeper "k") FC.Out_turn_closed ]
  | FC.Out_task_submitted ->
      [ observer "tasks task_submitted" FC.Mod_tasks FC.Out_task_submitted ]
  | FC.Out_task_created ->
      [ observer "tasks task_created" FC.Mod_tasks FC.Out_task_created ]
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
  | FC.Out_goal_executing ->
      [ observer "goal executing" (FC.Mod_goal FC.All_goals) FC.Out_goal_executing ]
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
        ("an output the add-on announces", jack (addon "reports") (FC.Out_addon_output "rows"), Rings);
        ("an output the add-on does not announce", jack (addon "reports") (FC.Out_addon_output "other"), Silent);
        ("an output of an add-on that announces none", jack (addon "actor") (FC.Out_addon_output "rows"), Silent);
        ("an output named under another add-on's run id", jack (addon ~run_id:"run-quiet" "reports") (FC.Out_addon_output "rows"), Silent);
        ("an output of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_output "rows"), Silent);
      ]
  | FC.Out_addon_action_completed _ ->
      [
        (* The id is the one an in.act cable sends, not a tool name. *)
        ("an action a ringing cable asks of an add-on that acts", jack (addon "reports") (FC.Out_addon_action_completed "publish_card"), Rings);
        ("an action a utility's output asks for", jack (addon "actor") (FC.Out_addon_action_completed "go"), Rings);
        ("an action id no cable asks for", jack (addon "reports") (FC.Out_addon_action_completed "other"), Silent);
        ("an action asked through a gate its constants keep shut", jack (addon "reports") (FC.Out_addon_action_completed "shut_off"), Silent);
        ("an action asked only by a jack that never rings", jack (addon "reports") (FC.Out_addon_action_completed "from_silence"), Silent);
        ("an action asked of an add-on that takes none", jack (addon "quiet") (FC.Out_addon_action_completed "publish_card"), Silent);
        ("an action of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_action_completed "publish_card"), Silent);
      ]
  | FC.Out_tool_called -> [ observer "tool called" (FC.Mod_tool "t") FC.Out_tool_called ]
  | FC.Out_tool_succeeded ->
      [ observer "tool succeeded" (FC.Mod_tool "t") FC.Out_tool_succeeded ]
  | FC.Out_tool_failed -> [ observer "tool failed" (FC.Mod_tool "t") FC.Out_tool_failed ]
  | FC.Out_candle_payout_recorded ->
      [ observer "candle payout_recorded" FC.Mod_candle FC.Out_candle_payout_recorded ]
  | FC.Out_utility_fire ->
      [
        ("a Gate a ringing cable triggers", fire "still-counting", Rings);
        ("a Gate another Gate's out.fire triggers", fire "after-gate", Rings);
        ("a Gate whose constants keep it shut", fire "shut", Silent);
        ("a Gate no cable triggers", fire "unfed", Silent);
        ("Gates that only trigger each other", fire "loop-a", Silent);
        ("a Join whose every slot a ringing cable fills", fire "pair", Rings);
        ("a Join with a slot only a silent jack fills", fire "half", Silent);
        ("a Join with no slots", fire "slotless", Silent);
        ("out.fire of a utility the patch does not declare", fire "ghost", Silent);
      ]
  | FC.Out_switch_branch _ ->
      [
        ("a branch of a Switch a ringing cable triggers", jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "hot"), Rings);
        ("a branch the Switch does not declare", jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "cold"), Silent);
        ("a branch of a Switch no cable triggers", jack (FC.Mod_utility (slug "idle-route")) (FC.Out_switch_branch "hot"), Silent);
      ]

(* One constructor per out port, without its argument. A new port stops
   [kind_of_port] from compiling until it has a kind, then [sample_of_kind]
   until the kind has a sample; [all_of_kind] then lists it, so [ports]
   cannot leave it out. *)
type kind =
  | K_all
  | K_turn_closed
  | K_task_submitted
  | K_task_created
  | K_task_claimed
  | K_task_started
  | K_task_done
  | K_task_cancelled
  | K_verdict_approved
  | K_verdict_rejected
  | K_artifact_published
  | K_group_all_idle
  | K_stalled
  | K_goal_phase_changed
  | K_goal_executing
  | K_goal_verifying
  | K_goal_awaiting_confirmation
  | K_goal_completed
  | K_goal_blocked
  | K_goal_paused
  | K_goal_dropped
  | K_goal_criterion_reviewed
  | K_fusion_settled
  | K_fusion_degraded
  | K_board_post_published
  | K_board_comment_published
  | K_board_upvoted
  | K_schedule_tick
  | K_schedule_completed
  | K_schedule_failed
  | K_connector_message_received
  | K_connector_mention_received
  | K_addon_output
  | K_addon_action_completed
  | K_tool_called
  | K_tool_succeeded
  | K_tool_failed
  | K_candle_payout_recorded
  | K_utility_fire
  | K_switch_branch
[@@deriving enumerate]

let kind_of_port : FC.out_port -> kind = function
  | FC.Out_all -> K_all
  | FC.Out_turn_closed -> K_turn_closed
  | FC.Out_task_submitted -> K_task_submitted
  | FC.Out_task_created -> K_task_created
  | FC.Out_task_claimed -> K_task_claimed
  | FC.Out_task_started -> K_task_started
  | FC.Out_task_done -> K_task_done
  | FC.Out_task_cancelled -> K_task_cancelled
  | FC.Out_verdict_approved -> K_verdict_approved
  | FC.Out_verdict_rejected -> K_verdict_rejected
  | FC.Out_artifact_published -> K_artifact_published
  | FC.Out_group_all_idle -> K_group_all_idle
  | FC.Out_stalled -> K_stalled
  | FC.Out_goal_phase_changed -> K_goal_phase_changed
  | FC.Out_goal_executing -> K_goal_executing
  | FC.Out_goal_verifying -> K_goal_verifying
  | FC.Out_goal_awaiting_confirmation -> K_goal_awaiting_confirmation
  | FC.Out_goal_completed -> K_goal_completed
  | FC.Out_goal_blocked -> K_goal_blocked
  | FC.Out_goal_paused -> K_goal_paused
  | FC.Out_goal_dropped -> K_goal_dropped
  | FC.Out_goal_criterion_reviewed -> K_goal_criterion_reviewed
  | FC.Out_fusion_settled -> K_fusion_settled
  | FC.Out_fusion_degraded -> K_fusion_degraded
  | FC.Out_board_post_published -> K_board_post_published
  | FC.Out_board_comment_published -> K_board_comment_published
  | FC.Out_board_upvoted -> K_board_upvoted
  | FC.Out_schedule_tick -> K_schedule_tick
  | FC.Out_schedule_completed -> K_schedule_completed
  | FC.Out_schedule_failed -> K_schedule_failed
  | FC.Out_connector_message_received -> K_connector_message_received
  | FC.Out_connector_mention_received -> K_connector_mention_received
  | FC.Out_addon_output _ -> K_addon_output
  | FC.Out_addon_action_completed _ -> K_addon_action_completed
  | FC.Out_tool_called -> K_tool_called
  | FC.Out_tool_succeeded -> K_tool_succeeded
  | FC.Out_tool_failed -> K_tool_failed
  | FC.Out_candle_payout_recorded -> K_candle_payout_recorded
  | FC.Out_utility_fire -> K_utility_fire
  | FC.Out_switch_branch _ -> K_switch_branch

let sample_of_kind : kind -> FC.out_port = function
  | K_all -> FC.Out_all
  | K_turn_closed -> FC.Out_turn_closed
  | K_task_submitted -> FC.Out_task_submitted
  | K_task_created -> FC.Out_task_created
  | K_task_claimed -> FC.Out_task_claimed
  | K_task_started -> FC.Out_task_started
  | K_task_done -> FC.Out_task_done
  | K_task_cancelled -> FC.Out_task_cancelled
  | K_verdict_approved -> FC.Out_verdict_approved
  | K_verdict_rejected -> FC.Out_verdict_rejected
  | K_artifact_published -> FC.Out_artifact_published
  | K_group_all_idle -> FC.Out_group_all_idle
  | K_stalled -> FC.Out_stalled
  | K_goal_phase_changed -> FC.Out_goal_phase_changed
  | K_goal_executing -> FC.Out_goal_executing
  | K_goal_verifying -> FC.Out_goal_verifying
  | K_goal_awaiting_confirmation -> FC.Out_goal_awaiting_confirmation
  | K_goal_completed -> FC.Out_goal_completed
  | K_goal_blocked -> FC.Out_goal_blocked
  | K_goal_paused -> FC.Out_goal_paused
  | K_goal_dropped -> FC.Out_goal_dropped
  | K_goal_criterion_reviewed -> FC.Out_goal_criterion_reviewed
  | K_fusion_settled -> FC.Out_fusion_settled
  | K_fusion_degraded -> FC.Out_fusion_degraded
  | K_board_post_published -> FC.Out_board_post_published
  | K_board_comment_published -> FC.Out_board_comment_published
  | K_board_upvoted -> FC.Out_board_upvoted
  | K_schedule_tick -> FC.Out_schedule_tick
  | K_schedule_completed -> FC.Out_schedule_completed
  | K_schedule_failed -> FC.Out_schedule_failed
  | K_connector_message_received -> FC.Out_connector_message_received
  | K_connector_mention_received -> FC.Out_connector_mention_received
  | K_addon_output -> FC.Out_addon_output "rows"
  | K_addon_action_completed -> FC.Out_addon_action_completed "publish_card"
  | K_tool_called -> FC.Out_tool_called
  | K_tool_succeeded -> FC.Out_tool_succeeded
  | K_tool_failed -> FC.Out_tool_failed
  | K_candle_payout_recorded -> FC.Out_candle_payout_recorded
  | K_utility_fire -> FC.Out_utility_fire
  | K_switch_branch -> FC.Out_switch_branch "hot"

let ports = List.map sample_of_kind all_of_kind

let test_every_kind_has_its_sample () =
  List.iter
    (fun kind ->
      Alcotest.(check bool)
        (FC.out_port_to_string (sample_of_kind kind) ^ " samples its own kind")
        true
        (kind_of_port (sample_of_kind kind) = kind))
    all_of_kind

let test_each_row_answers () =
  let rings = R.can_ring ~installed rack in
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
            (rings jack))
        (rows_of_port port))
    ports

(* A jack no patch holds yet is offered as the add-on and the grammar
   allow: no cable asks for an action there, so any action of an add-on that
   acts may complete, and no utility is declared. *)
let test_outside_a_patch () =
  let rings = R.can_ring ~installed R.Outside_patch in
  List.iter
    (fun (label, jack, want) ->
      Alcotest.(check bool)
        (Printf.sprintf "%s (%s)" label (FC.out_jack_to_string jack))
        want (rings jack))
    [
      ("any action of an add-on that acts", jack (addon "reports") (FC.Out_addon_action_completed "other"), true);
      ("an action of an add-on that takes none", jack (addon "quiet") (FC.Out_addon_action_completed "publish_card"), false);
      ("out.all of an add-on that only acts", jack (addon "idle-actor") FC.Out_all, true);
      ("an output the add-on announces", jack (addon "reports") (FC.Out_addon_output "rows"), true);
      ("a Keeper's out.stalled", jack (FC.Mod_keeper "c") FC.Out_stalled, true);
      ("a utility's out.fire", fire "still-counting", false);
    ]

(* The engine's own signals, run through [step_trigger]. A Keeper submits a
   Task; its submission passes a Gate, fills a Join slot and takes a Switch
   branch; a verdict on the same Task fills the other Join slot; the same
   submission again stalls the cable that already carried it. *)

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
  let rings =
    R.can_ring ~installed:[]
      (R.In_patch
         { utilities = engine_patch.utilities; cables = engine_patch.cables })
  in
  List.iter
    (fun jack ->
      Alcotest.(check bool)
        (Printf.sprintf "the engine rang %s" (FC.out_jack_to_string jack))
        true (rings jack))
    rung;
  (* Each kind of engine signal is checked on its own, so the list above
     cannot pass with one of them missing. *)
  let rang wanted =
    List.exists
      (fun (rung_jack : FC.out_jack) ->
        FC.equal_module_addr rung_jack.owner wanted.FC.owner
        && FC.equal_out_port rung_jack.port wanted.FC.port)
      rung
  in
  Alcotest.(check bool)
    "a stall notice rang a Keeper's out.stalled" true
    (rang (jack (FC.Mod_keeper "k") FC.Out_stalled));
  Alcotest.(check bool)
    "the Gate rang its out.fire" true (rang (fire "still-counting"));
  Alcotest.(check bool)
    "the Join released once both slots filled and rang its out.fire" true
    (rang (fire "pair"));
  Alcotest.(check bool)
    "the Switch rang its branch" true
    (rang (jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "hot")))

let () =
  Alcotest.run "Patchbay_jack_rings"
    [
      ( "can_ring",
        [
          Alcotest.test_case "every kind of port has its sample" `Quick
            test_every_kind_has_its_sample;
          Alcotest.test_case "each row answers" `Quick test_each_row_answers;
          Alcotest.test_case "a jack outside a patch" `Quick test_outside_a_patch;
          Alcotest.test_case "every jack the engine rings can ring" `Quick
            test_every_jack_the_engine_rings_can_ring;
        ] );
    ]
