(** Checks [Patchbay_jack_rings.can_ring] for each output port.

    Every port has rows, and the match that lists them has no wildcard: a new
    port does not compile until it says what its jacks answer. The rows are
    asked inside one patch, the rack below, whose cables decide what its
    utilities pass on; the rack and the patches beside it decide which
    add-on actions complete. Every patch here is one the patch parser takes.
    Events also go through
    [Patchbay_engine.step_trigger], and every jack the engine rings there is
    a jack [can_ring] answers [true] for. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module R = Patchbay_jack_rings

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let jack owner port : FC.out_jack = { owner; port }

(* [doc] as the patch parser reads it back, so the patch passes the checks a
   saved patch passes. *)
let parsed (doc : Patchbay_toml.patch_doc) =
  match
    Patchbay_toml.parse_toml ~id:doc.id (Patchbay_toml.to_toml_string doc)
  with
  | Ok parsed -> parsed
  | Error error ->
      Alcotest.failf "patch %s: %s" doc.id
        (Patchbay_toml.parse_error_to_string error)

let patch_doc ?(enabled = true) ?(operator_authority = false)
    ?(utilities = []) id ~cables : Patchbay_toml.patch_doc =
  parsed
    {
      id;
      name = id;
      description = "";
      enabled;
      authority =
        (if operator_authority then Patchbay_toml.Operator_authority
         else Patchbay_toml.Shared);
      archetype = None;
      walks = [];
      judges = [];
      outside_text = [];
      cover = None;
      mounted = [];
      bays = [];
      utilities;
      cables;
    }

(* Each add-on runs under its own run id, so a jack that names the right
   installation under another run id names nothing the server runs. *)
let run_of installation_id = "run-" ^ installation_id

let addon ?run_id installation_id =
  let run_id = Option.value run_id ~default:(run_of installation_id) in
  FC.Mod_addon { run_id; installation_id }

(* The add-ons the server runs here. [reports] announces one output and
   takes actions; [quiet] announces one output and takes none; [empty] does
   neither; [actor], [idle-actor] and [far] take actions and announce
   nothing. [missing] is not among them. *)
let installed : R.installed_addon list =
  List.map
    (fun (installation_id, outputs, actions) ->
      { R.run_id = run_of installation_id; installation_id; outputs;
        walk_exact = (if String.equal installation_id "reports" then [ "rows" ] else []);
        actions })
    [
      ("reports", [ "rows" ], R.Package_actions);
      ("quiet", [ "rows" ], R.Webhook_actions []);
      ("empty", [], R.Webhook_actions []);
      ("actor", [], R.Package_actions);
      ("idle-actor", [], R.Package_actions);
      ("far", [], R.Package_actions);
      ("export-only", [], R.Webhook_actions ["send"]);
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
    to_members = S.Every_member;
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
   feeds most utilities; the rest are fed by nothing, or through a gate its
   constants keep shut. *)
let rack_utilities : (FC.slug * S.utility_spec) list =
  [
    (slug "still-counting", `Gate (S.Gate_const true));
    (slug "after-gate", `Gate (S.Gate_const true));
    (slug "shut", `Gate (S.Gate_not (S.Gate_const true)));
    (slug "all-shut", `Gate (S.Gate_all [ S.Gate_const true; S.Gate_const false ]));
    (slug "not-all-shut",
      `Gate (S.Gate_not (S.Gate_all [ S.Gate_const true; S.Gate_const false ])));
    (slug "unfed", `Gate (S.Gate_const true));
    (slug "behind-shut-cable", `Gate (S.Gate_const true));
    (slug "after-shut-cable", `Gate (S.Gate_const true));
    (slug "after-far", `Gate (S.Gate_const true));
    (slug "route", `Switch [ ("hot", S.Filter_any) ]);
    (slug "idle-route", `Switch [ ("hot", S.Filter_any) ]);
  ]

let rack_cables : S.cable list =
  [
    cable "to-gate" submitted_by_k (into_utility "still-counting" FC.In_utility_trigger);
    cable "gate-to-gate" (fire "still-counting") (into_utility "after-gate" FC.In_utility_trigger);
    cable "to-shut" submitted_by_k (into_utility "shut" FC.In_utility_trigger);
    cable "to-all-shut" submitted_by_k (into_utility "all-shut" FC.In_utility_trigger);
    cable "to-not-all-shut" submitted_by_k
      (into_utility "not-all-shut" FC.In_utility_trigger);
    cable "to-behind-shut-cable" ~gate:(S.Gate_const false) submitted_by_k
      (into_utility "behind-shut-cable" FC.In_utility_trigger);
    cable "gate-to-shut-cable" ~gate:(S.Gate_const false) (fire "still-counting")
      (into_utility "after-shut-cable" FC.In_utility_trigger);
    cable "far-done"
      (jack (addon "far") (FC.Out_addon_action_completed "go"))
      (into_utility "after-far" FC.In_utility_trigger);
    cable "to-route" submitted_by_k (into_utility "route" FC.In_utility_trigger);
    cable "ask-reports" submitted_by_k (act_on "reports" "publish_card");
    cable "ask-shut" ~gate:(S.Gate_const false) submitted_by_k
      (act_on "reports" "shut_off");
    cable "ask-in-silence" silent (act_on "reports" "from_silence");
    cable "ask-quiet" submitted_by_k (act_on "quiet" "publish_card");
    cable "ask-actor" (fire "still-counting") (act_on "actor" "go");
  ]

let rack_doc =
  {
    (patch_doc ~operator_authority:true "rack" ~utilities:rack_utilities
       ~cables:rack_cables)
    with
    walks =
      [
        {
          id = slug "imp-guest";
          keeper = "imp";
          tools = [];
          memory = Patch_walk_laws.Memory_none;
          sites = [];
          runtime = None;
          review = None;
          instructions = "";
        };
      ];
  }

(* The patches stored beside the rack. A running patch asks [far] for [go];
   a patch that is off asks it for [halt]; a stale stored copy of the rack
   asks it for [stale]. *)
let beside_rack =
  [
    patch_doc ~operator_authority:true "asker"
      ~cables:[ cable "ask-far" submitted_by_k (act_on "far" "go") ];
    patch_doc ~enabled:false ~operator_authority:true "asker-off"
      ~cables:[ cable "ask-far-off" submitted_by_k (act_on "far" "halt") ];
    patch_doc ~operator_authority:true "rack"
      ~cables:[ cable "ask-far-stale" submitted_by_k (act_on "far" "stale") ];
  ]

let rack = R.In_patch { patch = rack_doc; others = beside_rack }

(* What a row's jack answers. A workspace observer's jack answers as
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
        observer "out.all of schedule" (FC.Mod_schedule "daily-radio") FC.Out_all;
        ("out.all of an add-on that announces and acts", jack (addon "reports") FC.Out_all, Rings);
        ("out.all of an add-on that only announces", jack (addon "quiet") FC.Out_all, Rings);
        ("out.all of an add-on that does neither", jack (addon "empty") FC.Out_all, Silent);
        ("out.all of an add-on that only acts, asked by a cable", jack (addon "actor") FC.Out_all, Rings);
        ("out.all of an add-on that only acts, asked by no cable", jack (addon "idle-actor") FC.Out_all, Silent);
        ("out.all of an add-on that only acts, asked by another running patch", jack (addon "far") FC.Out_all, Rings);
        ("out.all of an add-on the server does not run", jack (addon "missing") FC.Out_all, Silent);
      ]
  | FC.Out_turn_closed ->
      [ observer "keeper turn_closed" (FC.Mod_keeper "k") FC.Out_turn_closed ]
  | FC.Out_approval_requested ->
      [
        observer "keeper approval_requested" (FC.Mod_keeper "k")
          FC.Out_approval_requested;
      ]
  | FC.Out_approval_approved ->
      [
        observer "keeper approval_approved" (FC.Mod_keeper "k")
          FC.Out_approval_approved;
      ]
  | FC.Out_approval_rejected ->
      [
        observer "keeper approval_rejected" (FC.Mod_keeper "k")
          FC.Out_approval_rejected;
      ]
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
  | FC.Out_verdict_stopped ->
      [ observer "verifier verdict_stopped" FC.Mod_verifier FC.Out_verdict_stopped ]
  | FC.Out_group_all_idle ->
      [ observer "group all_idle" (FC.Mod_group (slug "g")) FC.Out_group_all_idle ]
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
  | FC.Out_goal_measured ->
      [ observer "goal measured" (FC.Mod_goal FC.All_goals) FC.Out_goal_measured ]
  | FC.Out_goal_criterion_reviewed ->
      [
        observer "goal criterion_reviewed" (FC.Mod_goal FC.All_goals)
          FC.Out_goal_criterion_reviewed;
      ]
  | FC.Out_panel_settled ->
      [ ("an undeclared panel's answer", jack (FC.Mod_panel (slug "f")) FC.Out_panel_settled, Silent) ]
  | FC.Out_panel_degraded ->
      [ ("an undeclared panel's failure", jack (FC.Mod_panel (slug "f")) FC.Out_panel_degraded, Silent) ]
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
      [ observer "schedule tick" (FC.Mod_schedule "daily-radio") FC.Out_schedule_tick ]
  | FC.Out_addon_output _ ->
      [
        ("an output the add-on announces", jack (addon "reports") (FC.Out_addon_output "rows"), Rings);
        ("an output the add-on does not announce", jack (addon "reports") (FC.Out_addon_output "other"), Silent);
        ("an output of an add-on that announces none", jack (addon "actor") (FC.Out_addon_output "rows"), Silent);
        ("an output named under another add-on's run id", jack (addon ~run_id:(run_of "quiet") "reports") (FC.Out_addon_output "rows"), Silent);
        ("an output of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_output "rows"), Silent);
      ]
  | FC.Out_addon_exact _ ->
      [
        ("a request no lane table answers", jack (addon "reports") (FC.Out_addon_exact "rows"), Rings);
        ("a request a lane table answers", jack (addon "quiet") (FC.Out_addon_exact "rows"), Silent);
        ("a request of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_exact "rows"), Silent);
      ]
  | FC.Out_addon_action_completed _ ->
      [
        (* The id is the one an in.act cable sends, not a tool name. *)
        ("an action a ringing cable asks of an add-on that acts", jack (addon "reports") (FC.Out_addon_action_completed "publish_card"), Rings);
        ("an action a utility's output asks for", jack (addon "actor") (FC.Out_addon_action_completed "go"), Rings);
        ("an action id no cable asks for", jack (addon "reports") (FC.Out_addon_action_completed "other"), Silent);
        (* Whether the asking cable carries anything is not asked. *)
        ("an action asked through a gate its constants keep shut", jack (addon "reports") (FC.Out_addon_action_completed "shut_off"), Rings);
        ("an action asked only by a jack that never rings", jack (addon "reports") (FC.Out_addon_action_completed "from_silence"), Rings);
        ("an action only another running patch asks for", jack (addon "far") (FC.Out_addon_action_completed "go"), Rings);
        ("an action only a patch that is off asks for", jack (addon "far") (FC.Out_addon_action_completed "halt"), Silent);
        ("an action only a stored copy of the rack asks for", jack (addon "far") (FC.Out_addon_action_completed "stale"), Silent);
        ("an action asked of an add-on that takes none", jack (addon "quiet") (FC.Out_addon_action_completed "publish_card"), Silent);
        ("an action of an add-on the server does not run", jack (addon "missing") (FC.Out_addon_action_completed "publish_card"), Silent);
      ]
  | FC.Out_tool_called -> [ observer "tool called" (FC.Mod_tool "t") FC.Out_tool_called ]
  | FC.Out_tool_succeeded ->
      [ observer "tool succeeded" (FC.Mod_tool "t") FC.Out_tool_succeeded ]
  | FC.Out_tool_failed -> [ observer "tool failed" (FC.Mod_tool "t") FC.Out_tool_failed ]
  | FC.Out_utility_fire ->
      [
        ("a Gate a ringing cable triggers", fire "still-counting", Rings);
        ("a Gate another Gate's out.fire triggers", fire "after-gate", Rings);
        ("a Gate whose constants keep it shut", fire "shut", Silent);
        ("a Gate all(true, false) keeps shut", fire "all-shut", Silent);
        ("a Gate not(all(true, false)) lets through", fire "not-all-shut", Rings);
        ("a Gate no cable triggers", fire "unfed", Silent);
        ("a Gate a ringing jack triggers through a shut cable", fire "behind-shut-cable", Silent);
        ("a Gate a Gate triggers through a shut cable", fire "after-shut-cable", Silent);
        ("a Gate an action another patch asks for triggers", fire "after-far", Rings);
        ("out.fire of a utility the patch does not declare", fire "ghost", Silent);
      ]
  | FC.Out_switch_branch _ ->
      [
        ("a branch of a Switch a ringing cable triggers", jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "hot"), Rings);
        ("a branch the Switch does not declare", jack (FC.Mod_utility (slug "route")) (FC.Out_switch_branch "cold"), Silent);
        ("a branch of a Switch no cable triggers", jack (FC.Mod_utility (slug "idle-route")) (FC.Out_switch_branch "hot"), Silent);
      ]
  (* A check's end is heard at its group and at the Keeper that ran it. *)
  | FC.Out_check_passed ->
      [
        observer "group check_passed" (FC.Mod_group (slug "g")) FC.Out_check_passed;
        observer "keeper check_passed" (FC.Mod_keeper "k") FC.Out_check_passed;
      ]
  | FC.Out_check_failed ->
      [
        observer "group check_failed" (FC.Mod_group (slug "g")) FC.Out_check_failed;
        observer "keeper check_failed" (FC.Mod_keeper "k") FC.Out_check_failed;
      ]
  | FC.Out_check_stopped ->
      [
        observer "group check_stopped" (FC.Mod_group (slug "g")) FC.Out_check_stopped;
        observer "keeper check_stopped" (FC.Mod_keeper "k") FC.Out_check_stopped;
      ]
  | FC.Out_check_invalid ->
      [
        observer "group check_invalid" (FC.Mod_group (slug "g")) FC.Out_check_invalid;
        observer "keeper check_invalid" (FC.Mod_keeper "k") FC.Out_check_invalid;
      ]
  | FC.Out_walk_answered ->
      [
        ("an answer of a walk the patch declares", jack (FC.Mod_walk (slug "imp-guest")) FC.Out_walk_answered, Rings);
        ("an answer of a walk no patch declares", jack (FC.Mod_walk (slug "ghost")) FC.Out_walk_answered, Silent);
      ]
  | FC.Out_walk_blocked ->
      [ ("a block of a walk the patch declares", jack (FC.Mod_walk (slug "imp-guest")) FC.Out_walk_blocked, Rings) ]
  | FC.Out_walk_failed ->
      [ ("a failure of a walk the patch declares", jack (FC.Mod_walk (slug "imp-guest")) FC.Out_walk_failed, Rings) ]
  | FC.Out_connector_message ->
      [ ("a Keeper's Slack guests, whom no producer rings for", jack (FC.Mod_keeper "k") FC.Out_connector_message, Rings) ]
  | FC.Out_owner_mention ->
      [ ("channel posts that call a Keeper's owner, which the host follows", jack (FC.Mod_keeper "k") FC.Out_owner_mention, Rings) ]
  | FC.Out_connector_answer _ ->
      [ ("a Keeper's answers to its guests, which the host follows", jack (FC.Mod_keeper "k") (FC.Out_connector_answer { review = None }), Rings) ]
  | FC.Out_tool_input _ ->
      [ ("a Keeper's tool calls, which the Gate follows itself", jack (FC.Mod_keeper "k") (FC.Out_tool_input { judge = None }), Rings) ]

(* One constructor per out port, without its argument. A new port stops
   [kind_of_port] from compiling until it has a kind, then [sample_of_kind]
   until the kind has a sample; [all_of_kind] then lists it, so [ports]
   cannot leave it out. *)
type kind =
  | K_all
  | K_turn_closed
  | K_approval_requested
  | K_approval_approved
  | K_approval_rejected
  | K_task_submitted
  | K_task_created
  | K_task_claimed
  | K_task_started
  | K_task_done
  | K_task_cancelled
  | K_verdict_approved
  | K_verdict_rejected
  | K_verdict_stopped
  | K_group_all_idle
  | K_goal_phase_changed
  | K_goal_executing
  | K_goal_verifying
  | K_goal_awaiting_confirmation
  | K_goal_completed
  | K_goal_blocked
  | K_goal_paused
  | K_goal_dropped
  | K_goal_measured
  | K_goal_criterion_reviewed
  | K_panel_settled
  | K_panel_degraded
  | K_board_post_published
  | K_board_comment_published
  | K_board_upvoted
  | K_schedule_tick
  | K_addon_output
  | K_addon_exact
  | K_addon_action_completed
  | K_tool_called
  | K_tool_succeeded
  | K_tool_failed
  | K_utility_fire
  | K_switch_branch
  | K_walk_answered
  | K_walk_blocked
  | K_walk_failed
  | K_check_passed
  | K_check_failed
  | K_check_stopped
  | K_check_invalid
  | K_connector_message
  | K_owner_mention
  | K_connector_answer
  | K_tool_input
[@@deriving enumerate]

let kind_of_port : FC.out_port -> kind = function
  | FC.Out_all -> K_all
  | FC.Out_turn_closed -> K_turn_closed
  | FC.Out_approval_requested -> K_approval_requested
  | FC.Out_approval_approved -> K_approval_approved
  | FC.Out_approval_rejected -> K_approval_rejected
  | FC.Out_task_submitted -> K_task_submitted
  | FC.Out_task_created -> K_task_created
  | FC.Out_task_claimed -> K_task_claimed
  | FC.Out_task_started -> K_task_started
  | FC.Out_task_done -> K_task_done
  | FC.Out_task_cancelled -> K_task_cancelled
  | FC.Out_verdict_approved -> K_verdict_approved
  | FC.Out_verdict_rejected -> K_verdict_rejected
  | FC.Out_verdict_stopped -> K_verdict_stopped
  | FC.Out_group_all_idle -> K_group_all_idle
  | FC.Out_goal_phase_changed -> K_goal_phase_changed
  | FC.Out_goal_executing -> K_goal_executing
  | FC.Out_goal_verifying -> K_goal_verifying
  | FC.Out_goal_awaiting_confirmation -> K_goal_awaiting_confirmation
  | FC.Out_goal_completed -> K_goal_completed
  | FC.Out_goal_blocked -> K_goal_blocked
  | FC.Out_goal_paused -> K_goal_paused
  | FC.Out_goal_dropped -> K_goal_dropped
  | FC.Out_goal_measured -> K_goal_measured
  | FC.Out_goal_criterion_reviewed -> K_goal_criterion_reviewed
  | FC.Out_panel_settled -> K_panel_settled
  | FC.Out_panel_degraded -> K_panel_degraded
  | FC.Out_board_post_published -> K_board_post_published
  | FC.Out_board_comment_published -> K_board_comment_published
  | FC.Out_board_upvoted -> K_board_upvoted
  | FC.Out_schedule_tick -> K_schedule_tick
  | FC.Out_addon_output _ -> K_addon_output
  | FC.Out_addon_exact _ -> K_addon_exact
  | FC.Out_addon_action_completed _ -> K_addon_action_completed
  | FC.Out_tool_called -> K_tool_called
  | FC.Out_tool_succeeded -> K_tool_succeeded
  | FC.Out_tool_failed -> K_tool_failed
  | FC.Out_utility_fire -> K_utility_fire
  | FC.Out_switch_branch _ -> K_switch_branch
  | FC.Out_walk_answered -> K_walk_answered
  | FC.Out_walk_blocked -> K_walk_blocked
  | FC.Out_walk_failed -> K_walk_failed
  | FC.Out_check_passed -> K_check_passed
  | FC.Out_check_failed -> K_check_failed
  | FC.Out_check_stopped -> K_check_stopped
  | FC.Out_check_invalid -> K_check_invalid
  | FC.Out_connector_message -> K_connector_message
  | FC.Out_owner_mention -> K_owner_mention
  | FC.Out_connector_answer _ -> K_connector_answer
  | FC.Out_tool_input _ -> K_tool_input

let sample_of_kind : kind -> FC.out_port = function
  | K_all -> FC.Out_all
  | K_turn_closed -> FC.Out_turn_closed
  | K_approval_requested -> FC.Out_approval_requested
  | K_approval_approved -> FC.Out_approval_approved
  | K_approval_rejected -> FC.Out_approval_rejected
  | K_task_submitted -> FC.Out_task_submitted
  | K_task_created -> FC.Out_task_created
  | K_task_claimed -> FC.Out_task_claimed
  | K_task_started -> FC.Out_task_started
  | K_task_done -> FC.Out_task_done
  | K_task_cancelled -> FC.Out_task_cancelled
  | K_verdict_approved -> FC.Out_verdict_approved
  | K_verdict_rejected -> FC.Out_verdict_rejected
  | K_verdict_stopped -> FC.Out_verdict_stopped
  | K_group_all_idle -> FC.Out_group_all_idle
  | K_goal_phase_changed -> FC.Out_goal_phase_changed
  | K_goal_executing -> FC.Out_goal_executing
  | K_goal_verifying -> FC.Out_goal_verifying
  | K_goal_awaiting_confirmation -> FC.Out_goal_awaiting_confirmation
  | K_goal_completed -> FC.Out_goal_completed
  | K_goal_blocked -> FC.Out_goal_blocked
  | K_goal_paused -> FC.Out_goal_paused
  | K_goal_dropped -> FC.Out_goal_dropped
  | K_goal_measured -> FC.Out_goal_measured
  | K_goal_criterion_reviewed -> FC.Out_goal_criterion_reviewed
  | K_panel_settled -> FC.Out_panel_settled
  | K_panel_degraded -> FC.Out_panel_degraded
  | K_board_post_published -> FC.Out_board_post_published
  | K_board_comment_published -> FC.Out_board_comment_published
  | K_board_upvoted -> FC.Out_board_upvoted
  | K_schedule_tick -> FC.Out_schedule_tick
  | K_addon_output -> FC.Out_addon_output "rows"
  | K_addon_exact -> FC.Out_addon_exact "rows"
  | K_addon_action_completed -> FC.Out_addon_action_completed "publish_card"
  | K_tool_called -> FC.Out_tool_called
  | K_tool_succeeded -> FC.Out_tool_succeeded
  | K_tool_failed -> FC.Out_tool_failed
  | K_utility_fire -> FC.Out_utility_fire
  | K_switch_branch -> FC.Out_switch_branch "hot"
  | K_walk_answered -> FC.Out_walk_answered
  | K_walk_blocked -> FC.Out_walk_blocked
  | K_walk_failed -> FC.Out_walk_failed
  | K_check_passed -> FC.Out_check_passed
  | K_check_failed -> FC.Out_check_failed
  | K_check_stopped -> FC.Out_check_stopped
  | K_check_invalid -> FC.Out_check_invalid
  | K_connector_message -> FC.Out_connector_message
  | K_owner_mention -> FC.Out_owner_mention
  | K_connector_answer -> FC.Out_connector_answer { review = None }
  | K_tool_input -> FC.Out_tool_input { judge = None }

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

let test_panel_scope () =
  let toml = {|
[patch]
name = "review"
operator_authority = true

[[utilities]]
id = "input"
kind = "panel_input"
preset = "review"

[[utilities]]
id = "speaker"
kind = "model"
preset = "review"
instructions = "Answer the question."

[[utilities]]
id = "output"
kind = "panel_output"
preset = "review"

[[cables]]
id = "ask"
from = "utility:input.out.fire"
to = "utility:speaker.in.trigger"

[[cables]]
id = "reply"
from = "utility:speaker.out.fire"
to = "utility:output.in.trigger"

[[cables]]
id = "notify"
from = "panel:review.out.all"
to = "keeper:reader.in.inbox"
|} in
  let patch =
    match Patchbay_toml.parse_toml ~id:"local" toml with
    | Ok patch -> patch
    | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)
  in
  let here = R.can_ring ~installed (R.In_patch { patch; others = [] }) in
  let beside = R.can_ring ~installed (R.In_patch { patch = rack_doc; others = [patch] }) in
  let outside = R.can_ring ~installed R.Outside_patch in
  List.iter
    (fun port ->
      let output = jack (FC.Mod_panel (slug "review")) port in
      let label where = FC.out_jack_to_string output ^ " " ^ where in
      Alcotest.(check bool) (label "in its own patch") true (here output);
      Alcotest.(check bool) (label "in a neighboring patch") false (beside output);
      Alcotest.(check bool) (label "outside a patch") false (outside output);
      Alcotest.(check bool) (label "under another name") false
        (here (jack (FC.Mod_panel (slug "other")) port)))
    [ FC.Out_panel_settled; FC.Out_panel_degraded; FC.Out_all ]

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
      ("a host-bound plugin export can complete", jack (addon "export-only") (FC.Out_addon_action_completed "send"), true);
      ("a different export cannot complete through the host", jack (addon "export-only") (FC.Out_addon_action_completed "other"), false);
      ("out.all includes the declared host port", jack (addon "export-only") FC.Out_all, true);
      ("out.all of an add-on that only acts", jack (addon "idle-actor") FC.Out_all, true);
      ("an output the add-on announces", jack (addon "reports") (FC.Out_addon_output "rows"), true);
      ("a utility's out.fire", fire "still-counting", false);
      ("a walk's out.answered", jack (FC.Mod_walk (slug "imp-guest")) FC.Out_walk_answered, false);
    ]

(* Events run through [step_trigger]. A Keeper submits a Task and the
   submission rings a cable; a verdict on the same Task rings another. Another
   patch asks the add-on [far] to act on the submission, and the completion
   the add-on sends back rings a cable of this patch. *)

let approved_by_verifier = jack FC.Mod_verifier FC.Out_verdict_approved

let engine_patch =
  patch_doc "engine-signals"
    ~cables:
      [
        cable "to-x" submitted_by_k (inbox "x");
        cable "to-y" approved_by_verifier (inbox "y");
        cable "far-done"
          (jack (addon "far") (FC.Out_addon_action_completed "go"))
          (inbox "after-act");
      ]

let engine_asker =
  patch_doc ~operator_authority:true "engine-asker"
    ~cables:[ cable "ask-far" submitted_by_k (act_on "far" "go") ]

let submission =
  P.Task_moved
    {
      event_id = "ev-submit";
      task_id = "task-1";
      move = P.Submitted None;
      goals = P.Goals_linked [];
      revision_digest = "rev-1";
      actor = Some "k";
    }

let far_completed =
  P.Addon_action_completed
    {
      event_id = "ev-far-go";
      run_id = run_of "far";
      installation_id = "far";
      action_id = "go";
      subject_key = "task-1";
      output_ref =
        { FC.kind = FC.Addon_output_ref; id = "far-go-result"; revision_digest = "rev-1" };
    }

let approval =
  P.Verdict_given
    {
      event_id = "ev-verdict";
      task_id = "task-1";
      verification_id = "ver-1";
      verdict = S.Verdict_approved;
      flaw_progress = None;
      goals = P.Goals_linked [];
      producer = Some "k";
      actor = Some "run-1";
    }

(* The jacks of the cables that woke a Keeper while the events ran, each
   once, and the add-on acts the engine asked for. *)
let rung_jacks () =
  let step (rung, acts) producer =
    let effects =
      Patchbay_engine.step_trigger ~patches:[ engine_patch; engine_asker ]
        ~rosters:[]
        ~owner_of_subject:(fun ~subject_key:_ -> None)
        ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> Patchbay_engine.Gate_opens)
        (P.envelope producer)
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
          | Patchbay_engine.Withheld_from_keeper _
          | Patchbay_engine.Withheld_goal_links_unread _
          | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
          | Patchbay_engine.Withheld_loop _
          | Patchbay_engine.Withheld_quorum_short _
          | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
          | Patchbay_engine.Trigger_addon_refresh _
          | Patchbay_engine.Trigger_addon_act _
          | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
              None)
        effects
    in
    let asked =
      List.filter_map
        (function
          | Patchbay_engine.Trigger_addon_act { installation_id; action_id; _ } ->
              Some (installation_id, action_id)
          | Patchbay_engine.Wake_keeper _
          | Patchbay_engine.Withheld_from_keeper _
          | Patchbay_engine.Withheld_goal_links_unread _
          | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
          | Patchbay_engine.Withheld_loop _
          | Patchbay_engine.Withheld_quorum_short _
          | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
          | Patchbay_engine.Trigger_addon_refresh _
          | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
              None)
        effects
    in
    (rung @ woke, acts @ asked)
  in
  let rung, acts =
    List.fold_left step ([], []) [ submission; approval; far_completed ]
  in
  ( List.sort_uniq
      (fun a b ->
        String.compare (FC.out_jack_to_string a) (FC.out_jack_to_string b))
      rung,
    acts )

let test_every_jack_the_engine_rings_can_ring () =
  let rung, acts = rung_jacks () in
  let rings =
    R.can_ring ~installed
      (R.In_patch { patch = engine_patch; others = [ engine_asker ] })
  in
  List.iter
    (fun jack ->
      Alcotest.(check bool)
        (Printf.sprintf "the engine rang %s" (FC.out_jack_to_string jack))
        true (rings jack))
    rung;
  (* Each event is checked on its own, so the list above cannot pass with
     one of them missing. *)
  let rang wanted =
    List.exists
      (fun (rung_jack : FC.out_jack) ->
        FC.equal_module_addr rung_jack.owner wanted.FC.owner
        && FC.equal_out_port rung_jack.port wanted.FC.port)
      rung
  in
  Alcotest.(check bool) "the submission rang its cable" true (rang submitted_by_k);
  Alcotest.(check bool)
    "the verdict rang its cable" true (rang approved_by_verifier);
  Alcotest.(check bool)
    "the other patch asked far for go" true
    (List.exists
       (fun (installation_id, action_id) ->
         String.equal installation_id "far" && String.equal action_id "go")
       acts);
  Alcotest.(check bool)
    "far's completion rang this patch's cable" true
    (rang (jack (addon "far") (FC.Out_addon_action_completed "go")))

let () =
  Alcotest.run "Patchbay_jack_rings"
    [
      ( "can_ring",
        [
          Alcotest.test_case "every kind of port has its sample" `Quick
            test_every_kind_has_its_sample;
          Alcotest.test_case "each row answers" `Quick test_each_row_answers;
          Alcotest.test_case "only the declaring patch offers panel outputs" `Quick
            test_panel_scope;
          Alcotest.test_case "a jack outside a patch" `Quick test_outside_a_patch;
          Alcotest.test_case "every jack the engine rings can ring" `Quick
            test_every_jack_the_engine_rings_can_ring;
        ] );
    ]
