module FC = Patchbay_first_class
module Flaw_progress = Patchbay_task_input.Flaw_progress

type verdict =
  | Verdict_approved
  | Verdict_rejected

let verdict_to_string = function
  | Verdict_approved -> "approved"
  | Verdict_rejected -> "rejected"

let verdict_of_string = function
  | "approved" -> Some Verdict_approved
  | "rejected" -> Some Verdict_rejected
  | _ -> None

let equal_verdict a b =
  match (a, b) with
  | Verdict_approved, Verdict_approved -> true
  | Verdict_rejected, Verdict_rejected -> true
  | Verdict_approved, Verdict_rejected -> false
  | Verdict_rejected, Verdict_approved -> false

type task_transition =
  | Task_claimed
  | Task_started
  | Task_done
  | Task_cancelled
  | Task_released

let task_transition_to_string = function
  | Task_claimed -> "claimed"
  | Task_started -> "in_progress"
  | Task_done -> "done"
  | Task_cancelled -> "cancelled"
  | Task_released -> "todo"

let all_task_transitions =
  [ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]

let task_transition_of_string raw =
  List.find_opt
    (fun transition -> String.equal (task_transition_to_string transition) raw)
    all_task_transitions

type goal_phase =
  | Goal_executing
  | Goal_verifying
  | Goal_awaiting_confirmation
  | Goal_completed
  | Goal_dropped
  | Goal_paused
  | Goal_blocked
[@@deriving enumerate]

let goal_phase_to_string = function
  | Goal_executing -> "executing"
  | Goal_verifying -> "verifying"
  | Goal_awaiting_confirmation -> "awaiting_confirmation"
  | Goal_completed -> "completed"
  | Goal_dropped -> "dropped"
  | Goal_paused -> "paused"
  | Goal_blocked -> "blocked"

let goal_phase_of_string raw =
  List.find_opt
    (fun phase -> String.equal (goal_phase_to_string phase) raw)
    all_of_goal_phase

let equal_goal_phase a b =
  String.equal (goal_phase_to_string a) (goal_phase_to_string b)

type approval_moment =
  | Approval_requested
  | Approval_approved
  | Approval_rejected
[@@deriving enumerate]

let approval_moment_to_string = function
  | Approval_requested -> "requested"
  | Approval_approved -> "approved"
  | Approval_rejected -> "rejected"

let approval_moment_of_string raw =
  List.find_opt
    (fun moment -> String.equal (approval_moment_to_string moment) raw)
    all_of_approval_moment

type walk_ending =
  | Walk_answered
  | Walk_blocked of Patch_walk_laws.block_reason
  | Walk_failed of unit Patch_walk_laws.failure

let walk_ending_to_string = function
  | Walk_answered -> "answered"
  | Walk_blocked reason -> "blocked:" ^ Patch_walk_names.block_reason_name reason
  | Walk_failed failure -> "failed:" ^ Patch_walk_names.failure_name failure

type trigger_fact =
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Approval of { moment : approval_moment; tool_name : string }
  | Task_submitted
  | Task_created
  | Task_transitioned of task_transition
  | Goal_phase_changed of goal_phase
  | Goal_measured
  | Goal_criterion_reviewed
  | Verification_verdict of {
      verdict : verdict;
      producer : string option;
      flaw_progress : Flaw_progress.t option;
    }
  | Addon_output_committed of { output_id : string }
  | Addon_exact_requested of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Schedule_tick of { keeper_name : string; message : string }
  | Group_all_idle
  | Board_post_published
  | Board_comment_published
  | Board_upvoted
  | Panel_settled
  | Panel_degraded
  | Walk_ended of walk_ending
  | Check_ended of { check : FC.slug; ending : Keeper_check_ending.Event.t }
  | Connector_message of Outside_text_laws.standing
  | Connector_answer of Outside_text_laws.standing
  | Owner_mentioned of { channel_id : string }
  | Tool_input of { tool_name : string; does : Outside_text_laws.effect_kind }

let check_port : Keeper_check_ending.Event.t -> FC.out_port = function
  | Passed -> FC.Out_check_passed
  | Failed { steps = _; progress = _ } -> FC.Out_check_failed
  | Stopped_by_check | Not_shrinking { previous = _; current = _ } ->
      FC.Out_check_stopped
  | No_verdict | Timed_out { limit_sec = _ } -> FC.Out_check_invalid

let accepts_schedule_tick ~keeper_name (input : FC.in_jack) =
  FC.equal_in_port input.port FC.In_keeper_inbox
  && FC.equal_module_addr input.target (FC.Mod_keeper keeper_name)

let schedule_tick_of_fact = function
  | Schedule_tick { keeper_name; message } -> Some (keeper_name, message)
  | Tool_called _
  | Tool_succeeded _
  | Tool_failed _
  | Turn_closed
  | Approval _
  | Task_submitted
  | Task_created
  | Task_transitioned _
  | Goal_phase_changed _
  | Goal_measured
  | Goal_criterion_reviewed
  | Verification_verdict _
  | Addon_output_committed _
  | Addon_exact_requested _
  | Addon_action_completed _
  | Group_all_idle
  | Board_post_published
  | Board_comment_published
  | Board_upvoted
  | Panel_settled
  | Panel_degraded
  | Walk_ended _
  | Check_ended _
  | Connector_message _
  | Connector_answer _
  | Owner_mentioned _
  | Tool_input _ ->
      None

let trigger_fact_to_string = function
  | Tool_called { tool_name } -> "tool_called:" ^ tool_name
  | Tool_succeeded { tool_name } -> "tool_succeeded:" ^ tool_name
  | Tool_failed { tool_name } -> "tool_failed:" ^ tool_name
  | Turn_closed -> "turn_closed"
  | Approval { moment; tool_name } ->
      "approval_" ^ approval_moment_to_string moment ^ ":" ^ tool_name
  | Task_submitted -> "task_submitted"
  | Task_created -> "task_created"
  | Task_transitioned transition ->
      "task_transitioned:" ^ task_transition_to_string transition
  | Goal_phase_changed phase ->
      "goal_phase_changed:" ^ goal_phase_to_string phase
  | Goal_measured -> "goal_measured"
  | Goal_criterion_reviewed -> "goal_criterion_reviewed"
  | Verification_verdict { verdict; producer = _; flaw_progress = _ } ->
      "verification_verdict:" ^ verdict_to_string verdict
  | Addon_output_committed { output_id } ->
      "addon_output_committed:" ^ output_id
  | Addon_exact_requested { output_id } ->
      "addon_exact_requested:" ^ output_id
  | Addon_action_completed { action_id } ->
      "addon_action_completed:" ^ action_id
  | Schedule_tick _ -> "schedule_tick"
  | Group_all_idle -> "group_all_idle"
  | Board_post_published -> "board_post_published"
  | Board_comment_published -> "board_comment_published"
  | Board_upvoted -> "board_upvoted"
  | Panel_settled -> "panel_settled"
  | Panel_degraded -> "panel_degraded"
  | Walk_ended ending -> "walk_" ^ walk_ending_to_string ending
  | Check_ended { check; ending } ->
      FC.out_port_to_string (check_port ending) ^ ":" ^ FC.slug_to_string check
  | Connector_message _ -> "connector_message"
  | Connector_answer _ -> "connector_answer"
  | Owner_mentioned _ -> "owner_mentioned"
  | Tool_input { tool_name; does = _ } -> "tool_input:" ^ tool_name

type trigger_envelope = {
  event_id : string;
  source : FC.module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : FC.payload_ref list;
  actor : string option;
}

let verification_id (event : trigger_envelope) =
  List.find_map
    (fun (reference : FC.payload_ref) ->
      if FC.equal_payload_ref_kind reference.kind FC.Verification_ref then Some reference.id
      else None)
    event.refs

let is_webhook_event_id value =
  let prefix = "webhook:" in
  if not (String.starts_with ~prefix value) then false else
  let hex = String.sub value (String.length prefix) (String.length value - String.length prefix) in
  Result.is_ok (Agent_core_sha256.of_hex hex)
type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : goal_phase }
  | Gate_group_has_idle of FC.slug
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

let rec gate_always_opens = function
  | Gate_const open_ -> open_
  | Gate_not inner -> gate_never_opens inner
  | Gate_all conditions -> List.for_all gate_always_opens conditions
  | Gate_goal_phase_is _ | Gate_group_has_idle _ | Gate_approval_clear -> false

and gate_never_opens = function
  | Gate_const open_ -> not open_
  | Gate_not inner -> gate_always_opens inner
  | Gate_all conditions -> List.exists gate_never_opens conditions
  | Gate_goal_phase_is _ | Gate_group_has_idle _ | Gate_approval_clear -> false

type cable_filter =
  | Filter_any
  | Filter_writers of Outside_text_laws.standing list
  | Filter_slack_mentions of {
      writers : Outside_text_laws.standing list option;
      allow : Patchbay_slack_mentions.t;
    }
  | Filter_channels of string Connector_laws.channel_choice
  | Filter_effects of Outside_text_laws.effect_kind list
  | Filter_verdict of verdict
  | Filter_tool_name of string
  | Filter_goal_id of string
  | Filter_group_goals of FC.slug
  | Filter_has_ref of FC.payload_ref_kind

let connector_selection = function
  | Filter_any | Filter_slack_mentions { writers = None; _ } ->
      Outside_text_laws.All_channel_writers
  | Filter_writers writers | Filter_slack_mentions { writers = Some writers; _ } ->
      Outside_text_laws.Selected_writers writers
  | Filter_channels _ | Filter_effects _ | Filter_verdict _ | Filter_tool_name _
  | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ -> Outside_text_laws.No_connector_cable

let slack_mentions = function
  | Filter_slack_mentions { allow; _ } -> Some allow
  | Filter_any | Filter_writers _ | Filter_channels _ | Filter_effects _
  | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ -> None

let selects_writer filter writer =
  Outside_text_laws.choose_connector false (connector_selection filter) writer
  = Outside_text_laws.Test_gate

let tool_effects = function
  | Filter_any -> Outside_text_vocabulary.askable_effects
  | Filter_effects effects -> effects
  | Filter_channels _ | Filter_writers _ | Filter_slack_mentions _ | Filter_verdict _ | Filter_tool_name _
  | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ -> []

let selects_effect filter = Outside_text_laws.mem_effect (tool_effects filter)

type to_members =
  | Every_member
  | These_members of string list

type cable = {
  id : string;
  from_jack : FC.out_jack;
  to_jack : FC.in_jack;
  to_members : to_members;
  wake : FC.wake_mode;
  filter : cable_filter;
  exclude_actor : bool;
  gate : gate_condition option;
}

let takes_member (cable : cable) name =
  match cable.to_members with
  | Every_member -> true
  | These_members names -> List.exists (String.equal name) names

type utility_spec =
  [ `Panel_seat of Patchbay_panel.t
  | `Gate of gate_condition
  | `Switch of (string * cable_filter) list
  ]

let utility_kind_of_spec : utility_spec -> FC.utility_kind = function
  | `Panel_seat _ -> FC.Util_panel_seat
  | `Gate _ -> FC.Util_gate
  | `Switch branches -> FC.Util_switch (List.map fst branches)

let utility_out_ports : utility_spec -> FC.out_port list = function
  | `Panel_seat {Patchbay_panel.role=Output; _} -> []
  | `Panel_seat {Patchbay_panel.role=(Input | Model _ | Collect _ | Compare _); _}
  | `Gate (_ : gate_condition) -> [ FC.Out_utility_fire ]
  | `Switch branches ->
      List.map (fun (branch, (_ : cable_filter)) -> FC.Out_switch_branch branch)
        branches

type cable_ends = { from_end : FC.out_jack; to_end : FC.in_jack }

let ends_of_cable (cable : cable) =
  { from_end = cable.from_jack; to_end = cable.to_jack }

(* A passage line keeps its ends as jacks are written, without the reviewer or
   the judge a cable names (Patchbay_passage.to_yojson), so the ends are compared
   as written: a reviewed cable still owns the lines it wrote. *)
let equal_cable_ends (a : cable_ends) (b : cable_ends) =
  FC.equal_module_addr a.from_end.owner b.from_end.owner
  && FC.equal_out_port
       (FC.port_as_written a.from_end.port)
       (FC.port_as_written b.from_end.port)
  && FC.equal_module_addr a.to_end.target b.to_end.target
  && FC.equal_in_port a.to_end.port b.to_end.port

let out_port_of_goal_phase = function
  | Goal_executing -> FC.Out_goal_executing
  | Goal_verifying -> FC.Out_goal_verifying
  | Goal_awaiting_confirmation -> FC.Out_goal_awaiting_confirmation
  | Goal_completed -> FC.Out_goal_completed
  | Goal_dropped -> FC.Out_goal_dropped
  | Goal_paused -> FC.Out_goal_paused
  | Goal_blocked -> FC.Out_goal_blocked

let out_ports_of_fact = function
  | Tool_called _ -> [ FC.Out_tool_called ]
  | Tool_succeeded _ -> [ FC.Out_tool_succeeded ]
  | Tool_failed _ -> [ FC.Out_tool_failed ]
  | Turn_closed -> [ FC.Out_turn_closed ]
  | Approval { moment = Approval_requested; tool_name = _ } ->
      [ FC.Out_approval_requested ]
  | Approval { moment = Approval_approved; tool_name = _ } ->
      [ FC.Out_approval_approved ]
  | Approval { moment = Approval_rejected; tool_name = _ } ->
      [ FC.Out_approval_rejected ]
  | Task_submitted -> [ FC.Out_task_submitted ]
  | Task_created -> [ FC.Out_task_created ]
  | Task_transitioned Task_claimed -> [ FC.Out_task_claimed ]
  | Task_transitioned Task_started -> [ FC.Out_task_started ]
  | Task_transitioned Task_done -> [ FC.Out_task_done ]
  | Task_transitioned Task_cancelled -> [ FC.Out_task_cancelled ]
  | Task_transitioned Task_released -> []
  | Goal_phase_changed phase -> [ FC.Out_goal_phase_changed; out_port_of_goal_phase phase ]
  | Goal_measured -> [ FC.Out_goal_measured ]
  | Goal_criterion_reviewed -> [ FC.Out_goal_criterion_reviewed ]
  | Verification_verdict
      { verdict = Verdict_approved; producer = _; flaw_progress = _ } ->
      [ FC.Out_verdict_approved ]
  (* A rejection whose flaws did not shrink also rings [verdict_stopped], so
     a cable on [verdict_rejected] still hears it (RFC
     a-production-template-brings-qualified-desks-and-typed-checks D5). *)
  | Verification_verdict
      {
        verdict = Verdict_rejected;
        producer = _;
        flaw_progress = Some Flaw_progress.Not_shrinking;
      } ->
      [ FC.Out_verdict_rejected; FC.Out_verdict_stopped ]
  | Verification_verdict
      {
        verdict = Verdict_rejected;
        producer = _;
        flaw_progress = None | Some (Flaw_progress.First | Flaw_progress.Shrunk);
      } ->
      [ FC.Out_verdict_rejected ]
  | Addon_output_committed { output_id } -> [ FC.Out_addon_output output_id ]
  | Addon_exact_requested { output_id } -> [ FC.Out_addon_exact output_id ]
  | Addon_action_completed { action_id } ->
      [ FC.Out_addon_action_completed action_id ]
  | Schedule_tick _ -> [ FC.Out_schedule_tick ]
  | Group_all_idle -> [ FC.Out_group_all_idle ]
  | Board_post_published -> [ FC.Out_board_post_published ]
  | Board_comment_published -> [ FC.Out_board_comment_published ]
  | Board_upvoted -> [ FC.Out_board_upvoted ]
  | Panel_settled -> [ FC.Out_panel_settled ]
  | Panel_degraded -> [ FC.Out_panel_degraded ]
  | Walk_ended Walk_answered -> [ FC.Out_walk_answered ]
  | Walk_ended (Walk_blocked (_ : Patch_walk_laws.block_reason)) ->
      [ FC.Out_walk_blocked ]
  | Walk_ended (Walk_failed (_ : unit Patch_walk_laws.failure)) ->
      [ FC.Out_walk_failed ]
  | Check_ended { check = _; ending } -> [ check_port ending ]
  | Connector_message _ -> [ FC.Out_connector_message ]
  | Connector_answer _ -> [ FC.Out_connector_answer { review = None } ]
  | Owner_mentioned _ -> [ FC.Out_owner_mention ]
  | Tool_input _ -> [ FC.Out_tool_input { judge = None } ]

(* An exact request is a question, not something the add-on finished. Its text
   can hold what only the wired judge may read, such as a quiz's answer key, so
   the cable from its own jack is the only one that brings it. *)
let heard_on_all = function
  | Addon_exact_requested _ -> false
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed | Approval _
  | Task_submitted | Task_created | Task_transitioned _ | Goal_phase_changed _
  | Goal_measured | Goal_criterion_reviewed | Verification_verdict _
  | Addon_output_committed _ | Addon_action_completed _ | Schedule_tick _
  | Group_all_idle | Board_post_published | Board_comment_published
  | Board_upvoted | Panel_settled | Panel_degraded | Walk_ended _
  | Check_ended _ | Connector_message _ | Connector_answer _
  | Owner_mentioned _ | Tool_input _ ->
      true

(* [out.all] does not hear a fact of a connector jack, of [out.owner_mention]
   or of [out.tool_input], so what comes from a channel and what a call holds
   reach no cable but their own even when someone hands them to the engine. *)
let out_port_matches_fact port fact =
  let ports = out_ports_of_fact fact in
  let followed_by_the_host = List.exists FC.followed_by_host ports in
  (* The reviewer or the judge that a cable names is no part of its jack. *)
  List.exists (FC.equal_out_port (FC.port_as_written port)) ports
  || (FC.equal_out_port port FC.Out_all
      && (not followed_by_the_host)
      && heard_on_all fact)

let dedup_addrs addrs =
  let rec loop acc = function
    | [] -> List.rev acc
    | addr :: rest ->
        if List.exists (FC.equal_module_addr addr) acc then
          loop acc rest
        else
          loop (addr :: acc) rest
  in
  loop [] addrs

let keeper_and_group_addrs ~groups_of_keeper raw_keeper =
  match FC.parse_module_addr ("keeper:" ^ String.trim raw_keeper) with
  | Ok (FC.Mod_keeper keeper_name as keeper_addr) ->
      keeper_addr
      :: List.map (fun gid -> FC.Mod_group gid) (groups_of_keeper keeper_name)
  | Ok
      ( FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
      | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_addon _ | FC.Mod_tool _
      | FC.Mod_utility _ | FC.Mod_walk _ )
  | Error _ ->
      []

let heard_source_kind = function
  | FC.Mod_goal (FC.Specific_goal _) ->
      Patchbay_heard_at_laws.SK_Goal_specific
  | FC.Mod_goal FC.All_goals -> Patchbay_heard_at_laws.SK_Goal_all
  | FC.Mod_board (FC.Sub_board _) -> Patchbay_heard_at_laws.SK_Board_sub
  | FC.Mod_board FC.All_boards -> Patchbay_heard_at_laws.SK_Board_all
  | FC.Mod_tasks -> Patchbay_heard_at_laws.SK_Tasks
  | FC.Mod_verifier -> Patchbay_heard_at_laws.SK_Verifier
  | FC.Mod_keeper _ -> Patchbay_heard_at_laws.SK_Keeper
  | FC.Mod_group _ -> Patchbay_heard_at_laws.SK_Group
  | FC.Mod_panel _ | FC.Mod_schedule _
  | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_utility _ | FC.Mod_walk _ -> Patchbay_heard_at_laws.SK_Other
;;

let heard_fact_class = function
  | Task_submitted -> Patchbay_heard_at_laws.FK_Task_submitted
  | Task_created -> Patchbay_heard_at_laws.FK_Task_created
  | Verification_verdict _ ->
      Patchbay_heard_at_laws.FK_Verification_verdict
  | Turn_closed -> Patchbay_heard_at_laws.FK_Turn_closed
  | Approval _ -> Patchbay_heard_at_laws.FK_Approval
  | Check_ended _ -> Patchbay_heard_at_laws.FK_Check_ended
  | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Task_transitioned _ | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
  | Addon_output_committed _ | Addon_exact_requested _
  | Addon_action_completed _ | Schedule_tick _
  | Group_all_idle | Board_post_published | Board_comment_published
  | Board_upvoted | Panel_settled | Panel_degraded | Walk_ended _
  | Connector_message _ | Connector_answer _ | Owner_mentioned _ | Tool_input _ ->
      Patchbay_heard_at_laws.FK_Other
;;

let heard_keeper_ref (env : trigger_envelope) =
  match env.source with
  | FC.Mod_tasks -> env.actor
  | FC.Mod_verifier -> (
      match env.fact with
      | Verification_verdict { producer; _ } -> producer
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Approval _ | Task_submitted | Task_created
      | Task_transitioned _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
      | Addon_output_committed _
      | Addon_exact_requested _ | Addon_action_completed _ | Schedule_tick _
      | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
      | Connector_message _ | Connector_answer _ | Owner_mentioned _
      | Tool_input _ ->
          None)
  | FC.Mod_group _ -> (
      match env.fact with
      | Check_ended _ -> env.actor
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Approval _ | Task_submitted | Task_created
      | Task_transitioned _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
      | Verification_verdict _
      | Addon_output_committed _
      | Addon_exact_requested _ | Addon_action_completed _ | Schedule_tick _
      | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Connector_message _
      | Connector_answer _ | Owner_mentioned _ | Tool_input _ ->
          None)
  | FC.Mod_goal _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_keeper _
  | FC.Mod_panel _
  | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_utility _ | FC.Mod_walk _ -> None
;;

let heard_has_keeper (env : trigger_envelope) =
  Option.is_some (heard_keeper_ref env)
;;

let heard_at ~groups_of_keeper (env : trigger_envelope) =
  (match
     Patchbay_heard_at_laws.heard_decide
       (heard_source_kind env.source)
       (heard_fact_class env.fact)
       (heard_has_keeper env)
   with
  | Patchbay_heard_at_laws.HS_Source_only -> [ env.source ]
  | Patchbay_heard_at_laws.HS_Source_and_goal_wildcard ->
      dedup_addrs [ env.source; FC.Mod_goal FC.All_goals ]
  | Patchbay_heard_at_laws.HS_Source_and_board_wildcard ->
      dedup_addrs [ env.source; FC.Mod_board FC.All_boards ]
  | Patchbay_heard_at_laws.HS_Source_and_groups -> (
      match env.source with
      | FC.Mod_keeper keeper_name ->
          dedup_addrs
            (env.source
             :: List.map
                  (fun gid -> FC.Mod_group gid)
                  (groups_of_keeper keeper_name))
      | FC.Mod_goal _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_group _ | FC.Mod_panel _
  | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_utility _ | FC.Mod_walk _ -> [ env.source ])
  | Patchbay_heard_at_laws.HS_Source_and_keeper_groups -> (
      let keeper = heard_keeper_ref env in
      match keeper with
      | Some k ->
          dedup_addrs
            (env.source :: keeper_and_group_addrs ~groups_of_keeper k)
      | None -> [ env.source ])
  | Patchbay_heard_at_laws.HS_Source_and_keeper -> (
      (* The Keeper alone: which groups it is in now is not asked. *)
      match heard_keeper_ref env with
      | Some k ->
          dedup_addrs
            (env.source
             :: keeper_and_group_addrs
                  ~groups_of_keeper:(fun (_ : string) -> [])
                  k)
      | None -> [ env.source ]))
;;

type group_goals =
  | Declared_goals of string list
  | Group_absent
  | Group_goals_unread

type goal_links =
  | Goal_links_read
  | Goal_links_unread

type filter_reading =
  | Filter_passes
  | Filter_stops
  | Filter_needs_goal_links

let read_filter ?(group_goals = fun _ -> Group_goals_unread)
    ~goal_links filter (env : trigger_envelope) =
  let decide b = if b then Filter_passes else Filter_stops in
  let has_goal accepts =
    List.exists (fun (r : FC.payload_ref) ->
        FC.equal_payload_ref_kind r.kind FC.Goal_ref && accepts r.id) env.refs
  in
  let goal_match accepts =
    if has_goal accepts then Filter_passes
    else match goal_links with
      | Goal_links_read -> Filter_stops
      | Goal_links_unread -> Filter_needs_goal_links
  in
  match filter with
  | Filter_any -> Filter_passes
  | Filter_writers _ | Filter_slack_mentions _ -> decide (
      match env.fact with
      | Connector_message writer | Connector_answer writer ->
          selects_writer filter writer
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Approval _ | Task_submitted | Task_created
      | Task_transitioned _ | Verification_verdict _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
      | Addon_output_committed _ | Addon_exact_requested _
      | Addon_action_completed _ | Schedule_tick _ | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
      | Owner_mentioned _ | Tool_input _ -> false)
  | Filter_channels choice -> decide (
      match env.fact with
      | Owner_mentioned { channel_id } ->
          Connector_laws.channel_chosen String.equal choice channel_id
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Approval _ | Task_submitted | Task_created
      | Task_transitioned _ | Verification_verdict _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
      | Addon_output_committed _ | Addon_exact_requested _
      | Addon_action_completed _ | Schedule_tick _ | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
      | Connector_message _ | Connector_answer _ | Tool_input _ -> false)
  | Filter_effects _ -> decide (
      match env.fact with
      | Tool_input { tool_name = _; does } -> selects_effect filter does
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Approval _ | Task_submitted | Task_created
      | Task_transitioned _ | Verification_verdict _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
      | Addon_output_committed _ | Addon_exact_requested _
      | Addon_action_completed _ | Schedule_tick _ | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
      | Connector_message _ | Connector_answer _ | Owner_mentioned _ -> false)
  | Filter_verdict expected -> decide (
      match env.fact with
      | Verification_verdict { verdict = actual; producer = _; flaw_progress = _ } ->
          equal_verdict expected actual
      | Tool_called _ | Tool_succeeded _ | Tool_failed _
      | Turn_closed | Approval _ | Task_submitted | Task_created
      | Task_transitioned _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
      | Addon_output_committed _ | Addon_exact_requested _
      | Addon_action_completed _ | Schedule_tick _ | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
      | Connector_message _ | Connector_answer _ | Owner_mentioned _
      | Tool_input _ ->
          false)
  | Filter_tool_name expected -> decide (
      match env.fact with
      | Tool_called { tool_name }
      | Tool_succeeded { tool_name }
      | Tool_failed { tool_name }
      | Tool_input { tool_name; does = _ }
      | Approval { tool_name; moment = _ } ->
          String.equal expected tool_name
      | Turn_closed | Task_submitted | Task_created
      | Task_transitioned _
      | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed | Verification_verdict _
      | Addon_output_committed _
      | Addon_exact_requested _ | Addon_action_completed _ | Schedule_tick _
      | Group_all_idle
      | Board_post_published | Board_comment_published | Board_upvoted
      | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
      | Connector_message _ | Connector_answer _ | Owner_mentioned _ ->
          false)
  | Filter_goal_id expected -> goal_match (String.equal expected)
  | Filter_group_goals group -> (
      match group_goals group with
      | Group_absent | Declared_goals [] -> Filter_stops
      | Declared_goals ids -> goal_match (fun id -> List.exists (String.equal id) ids)
      | Group_goals_unread ->
          (* A known event without any Goal cannot match even if the group
             becomes readable later. *)
          if goal_links = Goal_links_read && not (has_goal (Fun.const true))
          then Filter_stops else Filter_needs_goal_links)
  | Filter_has_ref kind when FC.equal_payload_ref_kind kind FC.Goal_ref ->
      goal_match (Fun.const true)
  | Filter_has_ref expected ->
      decide (List.exists
        (fun (r : FC.payload_ref) -> FC.equal_payload_ref_kind r.kind expected)
        env.refs)

let filter_matches_envelope ?group_goals filter env =
  match read_filter ?group_goals ~goal_links:Goal_links_read filter env with
  | Filter_passes -> true
  | Filter_stops | Filter_needs_goal_links -> false

let envelope_revision_digest (env : trigger_envelope) =
  let parts =
    env.refs
    |> List.map (fun (r : FC.payload_ref) ->
           Printf.sprintf "%s:%d:%s@%d:%s"
             (FC.payload_ref_kind_to_string r.kind)
             (String.length r.id) r.id
             (String.length r.revision_digest) r.revision_digest)
    |> List.sort_uniq String.compare
  in
  match parts with
  | [] -> Printf.sprintf "event:%d:%s" (String.length env.event_id) env.event_id
  | [ single ] -> single
  | many -> String.concat "|" many

let patch_edges ~patch_id (cables : cable list) : FC.patch_edges =
  {
    patch_id;
    edges =
      List.map
        (fun (cable : cable) -> (cable.from_jack.owner, cable.to_jack.target))
        cables;
  }

type validation_error =
  | Empty_cable_id
  | Duplicate_cable_id of string
  | Invalid_steer_route of string
  | Duplicate_utility_id of string
  | Invalid_switch_branches of { utility_id : string; reason : string }
  | Invalid_jack of { cable_id : string; error : FC.jack_error }
  | Filter_ref_never_produced of {
      cable_id : string;
      required : FC.payload_ref_kind;
      produced : FC.payload_ref_kind list;
    }
  | Conflicting_tool_filter of {
      cable_id : string;
      source_tool : string;
      filter_tool : string;
    }
  | Incompatible_writer_filter of { cable_id : string }
  | Owner_mention_channels_missing of { cable_id : string }
  | Channels_on_another_jack of { cable_id : string }
  | Members_on_another_jack of { cable_id : string }
  | Invalid_members of { cable_id : string; reason : string }
  | Quorum_above_members of { cable_id : string; required : int; named : int }
  | Incompatible_effect_filter of { cable_id : string }
  | Effects_on_another_jack of { cable_id : string }
  | Turnless_cycle of FC.cycle_error

let validation_error_to_string = function
  | Empty_cable_id -> "cable id must not be empty"
  | Invalid_steer_route id ->
      Printf.sprintf "cable '%s': steer requires a direct add-on output to a Keeper inbox" id
  | Duplicate_cable_id id -> Printf.sprintf "duplicate cable id '%s'" id
  | Duplicate_utility_id id -> Printf.sprintf "duplicate utility id '%s'" id
  | Invalid_switch_branches { utility_id; reason } ->
      Printf.sprintf "utility '%s' has invalid switch branches: %s" utility_id
        reason
  | Invalid_jack { cable_id; error } ->
      Printf.sprintf "cable '%s': %s" cable_id (FC.jack_error_to_string error)
  | Filter_ref_never_produced { cable_id; required; produced } ->
      let produced_s =
        match produced with
        | [] -> "none"
        | kinds ->
            kinds |> List.map FC.payload_ref_kind_to_string |> String.concat ", "
      in
      Printf.sprintf
        "cable '%s' filters on payload ref '%s' which the source port never produces (produces: %s)"
        cable_id
        (FC.payload_ref_kind_to_string required)
        produced_s
  | Conflicting_tool_filter { cable_id; source_tool; filter_tool } ->
      Printf.sprintf
        "cable '%s' originates at tool '%s' but filters for tool '%s'"
        cable_id source_tool filter_tool
  | Incompatible_writer_filter { cable_id } ->
      Printf.sprintf
        "cable '%s': channel cables take any or a nonempty set of channel writers. Only channel cables carry a writer"
        cable_id
  | Owner_mention_channels_missing { cable_id } ->
      Printf.sprintf
        "cable '%s': a cable from out.owner_mention names its channels, as when = \"channel:C0123456789\" or \"channel:any\", and wakes with now"
        cable_id
  | Channels_on_another_jack { cable_id } ->
      Printf.sprintf
        "cable '%s': only a cable from out.owner_mention chooses channels" cable_id
  | Members_on_another_jack { cable_id } ->
      Printf.sprintf "cable '%s': only a cable into a group names members" cable_id
  | Invalid_members { cable_id; reason } ->
      Printf.sprintf "cable '%s' has invalid members: %s" cable_id reason
  | Quorum_above_members { cable_id; required; named } ->
      Printf.sprintf
        "cable '%s': the quorum asks for %d members and the cable names %d"
        cable_id required named
  | Incompatible_effect_filter { cable_id } ->
      Printf.sprintf
        "cable '%s': a cable from out.tool_input takes any or the kinds of call \
         it names, as when = \"effect:posts_elsewhere,writes_outside\", wakes \
         with now, and leaves out no actor"
        cable_id
  | Effects_on_another_jack { cable_id } ->
      Printf.sprintf "cable '%s': only a cable from out.tool_input chooses effects"
        cable_id
  | Turnless_cycle error -> FC.cycle_error_to_string error

let check_unique_non_blank names =
  if names = [] then
    Error "must declare at least one entry"
  else
    let rec loop seen = function
      | [] -> Ok ()
      | name :: rest ->
          if String_util.is_blank name then
            Error "entry name must not be blank"
          else if List.exists (String.equal name) seen then
            Error (Printf.sprintf "duplicate entry '%s'" name)
          else
            loop (name :: seen) rest
    in
    loop [] names

let validate_utility (utility_id, (spec : utility_spec)) =
  let utility_id = FC.slug_to_string utility_id in
  match spec with
  | `Gate _ | `Panel_seat _ -> []
  | `Switch branches -> (
      let reads_a_host_path = function
        | _, (Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_effects _) -> true
        | _, (Filter_any | Filter_verdict _ | Filter_tool_name _
             | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _) -> false
      in
      match check_unique_non_blank (List.map fst branches) with
      | Ok () when List.exists reads_a_host_path branches ->
          [ Invalid_switch_branches
              { utility_id;
                reason =
                  "only channel cables carry a writer or a channel, and only a \
                   cable from out.tool_input an effect" } ]
      | Ok () -> []
      | Error reason -> [ Invalid_switch_branches { utility_id; reason } ])

let validate_filter_refs ~event_references (cable : cable) =
  (* Existing filters were saved against the wider port contract. Tightening
     that contract on read could invalidate an entire stored patch. *)
  let legacy kind = Some (kind, FC.produced_ref_kinds cable.from_jack.port) in
  let required =
    match cable.filter with
    | Filter_has_ref kind -> legacy kind
    | Filter_goal_id _ -> legacy FC.Goal_ref
    | Filter_group_goals _ -> Some (FC.Goal_ref, event_references cable.from_jack)
    | Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_effects _
    | Filter_verdict _ | Filter_tool_name _ -> None
  in
  match required with
  | None -> []
  | Some (required, produced) ->
      if List.exists (FC.equal_payload_ref_kind required) produced then
        []
      else
        [ Filter_ref_never_produced { cable_id = cable.id; required; produced } ]

let validate_tool_filter (cable : cable) =
  match (cable.from_jack.owner, cable.filter) with
  | FC.Mod_tool source_tool, Filter_tool_name filter_tool ->
      if String.equal source_tool filter_tool then
        []
      else
        [ Conflicting_tool_filter { cable_id = cable.id; source_tool; filter_tool } ]
  | ( FC.Mod_tool _,
      (Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_effects _
      | Filter_verdict _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _) )
  | ( ( FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
      | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
 | FC.Mod_addon _
      | FC.Mod_utility _ | FC.Mod_walk _ ),
      ( Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_effects _
      | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _
      | Filter_has_ref _ ) ) ->
      []

(* Channel jacks have one source fact, with no tool, verdict, or payload.
   The host reads a gate independently of this writer selection. *)
let validate_connector_cable (cable : cable) =
  let channel =
    FC.is_connector_source cable.from_jack.port
    || FC.is_connector_target cable.to_jack.port
  in
  let valid_writers writers =
    List.for_all Outside_text_vocabulary.channel_writer writers
    && Result.is_ok
         (check_unique_non_blank (List.map Outside_text_vocabulary.standing writers))
  in
  let valid =
    match cable.filter with
    | Filter_any -> true
    | Filter_writers writers -> channel && valid_writers writers
    | Filter_slack_mentions { writers; _ } ->
        FC.equal_out_port cable.from_jack.port FC.Out_connector_message
        && FC.equal_in_port cable.to_jack.port FC.In_connector_turn
        && Option.fold ~none:true ~some:valid_writers writers
        && selects_writer cable.filter Outside_text_laws.Guest
    (* {!validate_owner_mention_cable} and {!validate_tool_input_cable} read
       these. *)
    | Filter_channels _ | Filter_effects _ -> true
    | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _
    | Filter_has_ref _ -> not channel
  in
  if valid then [] else [ Incompatible_writer_filter { cable_id = cable.id } ]

(* The channels are always written, so one line left out does not make the
   Keeper answer in every channel its app is in. The host delivers the post at
   once, so no other wake would be kept (RFC
   a-cable-brings-the-posts-that-call-the-owner D2). *)
let validate_owner_mention_cable (cable : cable) =
  let from_owner_mention = FC.requires_channel_filter cable.from_jack.port in
  match cable.filter with
  | Filter_channels _
    when from_owner_mention && FC.equal_wake_mode cable.wake FC.Wake_now ->
      []
  | Filter_channels _ when not from_owner_mention ->
      [ Channels_on_another_jack { cable_id = cable.id } ]
  | Filter_channels _ | Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_effects _
  | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ ->
      if from_owner_mention then
        [ Owner_mention_channels_missing { cable_id = cable.id } ]
      else []

let validate_members (cable : cable) =
  match cable.to_members with
  | Every_member -> []
  | These_members names -> (
      let named_well =
        match check_unique_non_blank names with
        | Ok () -> []
        | Error reason -> [ Invalid_members { cable_id = cable.id; reason } ]
      in
      match cable.to_jack.port with
      | FC.In_group_dispatch_one | FC.In_group_route_owner | FC.In_group_broadcast ->
          named_well
      | FC.In_group_quorum required ->
          let named = List.length names in
          named_well
          @ (if required > named then
               [ Quorum_above_members { cable_id = cable.id; required; named } ]
             else [])
      | FC.In_keeper_inbox | FC.In_addon_refresh | FC.In_addon_act _
      | FC.In_panel_deliberate | FC.In_utility_trigger | FC.In_walk_run
      | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
          [ Members_on_another_jack { cable_id = cable.id } ])

(* A call waits for its judgment where it was made, so there is no later moment
   a wake could name. The Keeper is the actor of each of its calls, so a cable
   that left its actor out would take none. [any] takes every kind of call the
   Gate asks about. *)
let validate_tool_input_cable (cable : cable) =
  let now =
    FC.equal_wake_mode cable.wake FC.Wake_now && not cable.exclude_actor
  in
  let names_kinds kinds =
    List.for_all Outside_text_laws.askable kinds
    && Result.is_ok
         (check_unique_non_blank (List.map Outside_text_vocabulary.effect_name kinds))
  in
  let sound =
    match cable.filter with
    | Filter_any -> now
    | Filter_effects kinds -> now && names_kinds kinds
    | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_verdict _ | Filter_tool_name _
    | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ ->
        false
  in
  let chooses_effects =
    match cable.filter with
    | Filter_effects _ -> true
    | Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_verdict _
    | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ ->
        false
  in
  if FC.is_tool_source cable.from_jack.port then
    if sound then [] else [ Incompatible_effect_filter { cable_id = cable.id } ]
  else if chooses_effects then [ Effects_on_another_jack { cable_id = cable.id } ]
  else []

let validate_cable ~event_references ~utilities ~walks (cable : cable) =
  let jack_errors = function
    | Ok () -> []
    | Error errors ->
        List.map (fun error -> Invalid_jack { cable_id = cable.id; error }) errors
  in
  let payload_errors =
    match FC.validate_cable_payload_refs cable.from_jack cable.to_jack with
    | Ok () -> []
    | Error error -> [ Invalid_jack { cable_id = cable.id; error } ]
  in
  jack_errors (FC.validate_out_jack ~utilities ~walks cable.from_jack)
  @ jack_errors (FC.validate_in_jack ~utilities ~walks cable.to_jack)
  @ payload_errors
  @ validate_filter_refs ~event_references cable
  @ validate_tool_filter cable
  @ validate_connector_cable cable
  @ validate_owner_mention_cable cable
  @ validate_tool_input_cable cable
  @ validate_members cable
  @ (if FC.equal_wake_mode cable.wake FC.Wake_steer
        && not (FC.allows_steer cable.from_jack cable.to_jack)
     then [Invalid_steer_route cable.id]
     else [])

let duplicates ~equal ids =
  let rec loop seen reported = function
    | [] -> List.rev reported
    | id :: rest ->
        if List.exists (equal id) seen then
          if List.exists (equal id) reported then
            loop seen reported rest
          else
            loop seen (id :: reported) rest
        else
          loop (id :: seen) reported rest
  in
  loop [] [] ids

type graph_check =
  patch_id:string ->
  utilities:(FC.slug * utility_spec) list ->
  walks:FC.slug list ->
  cables:cable list ->
  (unit, validation_error list) result

let validate_graph ~event_references ~patch_id ~utilities ~walks ~cables =
  let utility_errors =
    (duplicates ~equal:FC.equal_slug (List.map fst utilities)
    |> List.map (fun id -> Duplicate_utility_id (FC.slug_to_string id)))
    @ List.concat_map validate_utility utilities
  in
  let cable_ids = List.map (fun (cable : cable) -> cable.id) cables in
  let cable_id_errors =
    (if List.exists String_util.is_blank cable_ids then [ Empty_cable_id ] else [])
    @ (duplicates ~equal:String.equal
         (List.filter (fun id -> not (String_util.is_blank id)) cable_ids)
      |> List.map (fun id -> Duplicate_cable_id id))
  in
  let fc_utilities =
    List.map (fun (id, spec) -> (id, utility_kind_of_spec spec)) utilities
  in
  let cable_errors =
    List.concat_map (validate_cable ~event_references ~utilities:fc_utilities ~walks) cables
  in
  let cycle_errors =
    match FC.validate_turnless_cycles [ patch_edges ~patch_id cables ] with
    | Ok () -> []
    | Error errors -> List.map (fun error -> Turnless_cycle error) errors
  in
  match utility_errors @ cable_id_errors @ cable_errors @ cycle_errors with
  | [] -> Ok ()
  | errors -> Error errors
