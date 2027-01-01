(** Runtime signal algebra for the MASC patchbay: trigger facts and
    envelopes, cable routing options, gates, and patch graph
    validation ([RFC-a-patch-cable-connects-named-jacks-across-modules]).

    Module addresses, ports, jacks, payload references, wake modes and
    turnless-cycle validation belong to {!Patchbay_first_class}.
    This module adds what a cable carries at run time. *)

type verdict =
  | Verdict_approved
  | Verdict_rejected

(** How a rejection's flaws compare with its Task's earlier rejections that
    named flaws. *)
module Flaw_progress = Patchbay_task_input.Flaw_progress

val equal_verdict : verdict -> verdict -> bool
val verdict_to_string : verdict -> string
val verdict_of_string : string -> verdict option

(** Where a Task went, other than into verification ([Task_submitted] names
    that one). A new Task is [Task_created], not a transition. *)
type task_transition =
  | Task_claimed
  | Task_started
  | Task_done
  | Task_cancelled
  | Task_released

val task_transition_to_string : task_transition -> string
(** The Task status the transition lands on: ["claimed"], ["in_progress"],
    ["done"], ["cancelled"], ["todo"]. *)

val task_transition_of_string : string -> task_transition option

(** Payload-free Goal phase, one constructor per [Goal_phase.Kind.t]. This
    library sits below the Goal library, so the runtime maps the two. *)
type goal_phase =
  | Goal_executing
  | Goal_verifying
  | Goal_awaiting_confirmation
  | Goal_completed
  | Goal_dropped
  | Goal_paused
  | Goal_blocked

val all_of_goal_phase : goal_phase list
(** Every constructor once, in declaration order. *)

val equal_goal_phase : goal_phase -> goal_phase -> bool
val goal_phase_to_string : goal_phase -> string
val goal_phase_of_string : string -> goal_phase option

(** A moment of one approval request: a Keeper's call starts waiting for a
    decision, or the decision is made. *)
type approval_moment =
  | Approval_requested
  | Approval_approved
  | Approval_rejected

val all_of_approval_moment : approval_moment list
(** Every constructor once, in declaration order. *)

val approval_moment_to_string : approval_moment -> string
(** ["requested"], ["approved"], ["rejected"]. *)

val approval_moment_of_string : string -> approval_moment option

(** The outcome of a walk started by a cable. *)
type walk_ending =
  | Walk_answered
      (** The event's one [walk_result] pointer names the answer. *)
  | Walk_blocked of Patch_walk_laws.block_reason
      (** The walk's reviewer blocked the draft for this reason. *)
  | Walk_failed of unit Patch_walk_laws.failure
      (** Without the time a provider stated: the walk's receipt has it. *)

val walk_ending_to_string : walk_ending -> string
(** ["answered"], ["blocked:<reason>"], ["failed:<failure>"], with the
    names of {!Patch_walk_names}. A failure's name says no more than its tag. *)

type trigger_fact =
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Approval of { moment : approval_moment; tool_name : string }
      (** [tool_name] is the name the approval request carries for the call
          that waits, the one the approval list shows. For a call the Gate
          admits by operation it is the operation ([tool_execute],
          [filesystem_write], [network_read] and the like), not the name of
          the tool the model called; for a tool the Gate is asked about by
          name it is that name. A [tool:<name>] filter compares it as it
          compares a tool event's name. *)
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
          (** [Some] only on a rejection that named flaws (RFC
              a-production-template-brings-qualified-desks-and-typed-checks
              D5). A [Not_shrinking] rejection rings [verdict_stopped] beside
              [verdict_rejected]. *)
    }
  | Addon_output_committed of { output_id : string }
  | Addon_exact_requested of { output_id : string }
      (** The add-on waits for an answer to its exact output [output_id]. The
          envelope's subject is the request id and its one [exact_request]
          pointer names the retained request. *)
  | Addon_action_completed of { action_id : string }
  | Schedule_tick of { keeper_name : string; message : string }
      (** An occurrence of a schedule came due for [keeper_name], with the
          message the schedule holds for it. Only a cable into that Keeper's
          inbox takes it. *)
  | Group_all_idle
  | Board_post_published
  | Board_comment_published
  | Board_upvoted
      (** A Board post was written, a comment was added under one, a post
          got an upvote. A vote on a comment, a downvote, a reaction and an
          edit are no event. *)
  | Panel_settled
  | Panel_degraded
      (** A deliberation a cable started at [panel:<preset>.in.deliberate]
          ended with its selected output available or unavailable. *)
  | Walk_ended of walk_ending
      (** A walk a cable started at [walk:<id>.in.run] ended. Its source is
          [walk:<id>], a name that holds only in the patch that declares the
          walk. *)
  | Check_ended of {
      check : Patchbay_first_class.slug;
      ending : Keeper_check_ending.Event.t;
    }
      (** A run of the group check [check] ended, with a verdict or without
          one (RFC
          a-production-template-brings-qualified-desks-and-typed-checks D3).
          Its source is the group that defines the check and its actor the
          Keeper that started the run. A failure carries its progress, which
          masc worked out before the event was made. What the check wrote is
          not in the event ({!Keeper_check_ending.words}). *)
  | Connector_message of Outside_text_laws.standing
      (** A queued connector message reached its Keeper's turn.
          Its source is the Keeper, and its id and subject are the queue's
          operation. The host follows the connector path for it, so no event of
          this fact is routed; the passage record holds one line for it. *)
  | Connector_answer of Outside_text_laws.standing
      (** The answer of a Keeper's turn is about to leave for a channel
          conversation. Its source, id and subject are as
          [Connector_message]'s, and it is not routed either. *)
  | Owner_mentioned of { channel_id : string }
      (** Someone's post in the channel called the person the Keeper's app is
          registered to (RFC a-cable-brings-the-posts-that-call-the-owner
          D1). Its source is the Keeper, and its id and subject are the
          recorded post's. The host follows the cable for it and routes no
          event. *)
  | Tool_input of { tool_name : string; does : Outside_text_laws.effect_kind }
      (** A tool call reached the Gate and has not run (RFC
          a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). [does] is the
          kind the host gives the call. Its source is the Keeper, and it holds
          nothing of the arguments: every reader of the workspace sees the
          passage record. The host follows the cable for it and routes no
          event. *)

val schedule_tick_of_fact : trigger_fact -> (string * string) option
(** [(keeper_name, message)] of a schedule tick; [None] for every other fact. *)

val accepts_schedule_tick : keeper_name:string -> Patchbay_first_class.in_jack -> bool
(** A tick goes only to the inbox of the Keeper the schedule wakes. *)

val trigger_fact_to_string : trigger_fact -> string
(** One label per fact for logs and projections; a tool, output, action or
    check name follows a [':']. *)

type trigger_envelope = {
  event_id : string;
  source : Patchbay_first_class.module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : Patchbay_first_class.payload_ref list;
  actor : string option;
}

val verification_id : trigger_envelope -> string option
(** The verification opened by a submission or answered by a verdict. *)

val is_webhook_event_id : string -> bool
(** Recognize a canonical webhook event identifier. Evidence access still requires its own grant. *)

type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : goal_phase }
  | Gate_group_has_idle of Patchbay_first_class.slug
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

val gate_never_opens : gate_condition -> bool
(** [true] when the condition's constants alone shut it, whatever a Goal's
    phase, a group's idle members or the approval queue say. *)

type cable_filter =
  | Filter_any
  | Filter_writers of Outside_text_laws.standing list
  | Filter_slack_mentions of {
      writers : Outside_text_laws.standing list option;
      allow : Patchbay_slack_mentions.t;
    }
      (** Operator-only, on [out.connector_message]. The ordinary writer
          selection ([None] means all) must include guests. The additional
          list never restricts existing invitations. *)
  | Filter_channels of string Connector_laws.channel_choice
      (** The channels an [out.owner_mention] cable takes posts from, by the
          connector's channel id. No other cable takes this filter. *)
  | Filter_effects of Outside_text_laws.effect_kind list
      (** The kinds of tool call an [out.tool_input] cable takes, by the names
          an [[[outside_text]]] rule asks with. No other cable takes this
          filter. *)
  | Filter_verdict of verdict
  | Filter_tool_name of string
  | Filter_goal_id of string
  | Filter_group_goals of Patchbay_first_class.slug
      (** Any Goal pointer in the group's current [goals] declaration.
          Membership of the event's author or recipient is irrelevant. *)
  | Filter_has_ref of Patchbay_first_class.payload_ref_kind

val connector_selection : cable_filter -> Outside_text_laws.connector_selection
val slack_mentions : cable_filter -> Patchbay_slack_mentions.t option
val selects_writer : cable_filter -> Outside_text_laws.standing -> bool
val tool_effects : cable_filter -> Outside_text_laws.effect_kind list
val selects_effect : cable_filter -> Outside_text_laws.effect_kind -> bool
(** The filters of validated connector and tool paths. Saving and following a
    path use the same selections. A gate is tested only after selection. *)

(** Which members of the group at a cable's [to] end the cable reaches. *)
type to_members =
  | Every_member
  | These_members of string list
      (** Keeper names, each once and at least one. Every group jack then
          reads the group as these members alone: [dispatch_one],
          [route_owner] and [quorum:<n>] choose among them and [broadcast]
          tells each of them. A name the group does not have now is passed
          over, and counts again once that Keeper joins. The order of the
          names says nothing. *)

type cable = {
  id : string;
  from_jack : Patchbay_first_class.out_jack;
  to_jack : Patchbay_first_class.in_jack;
  to_members : to_members;
  wake : Patchbay_first_class.wake_mode;
  filter : cable_filter;
  exclude_actor : bool;
  gate : gate_condition option;
}

val takes_member : cable -> string -> bool
(** Whether the cable reaches the Keeper of this name as a member of the group
    it goes to. *)

type utility_spec =
  [ `Panel_seat of Patchbay_panel.t
  | `Gate of gate_condition
  | `Switch of (string * cable_filter) list
  ]

val utility_kind_of_spec : utility_spec -> Patchbay_first_class.utility_kind
(** The jack shape of a utility: its branch names, without the gate
    condition or the branch filters. *)

val utility_out_ports : utility_spec -> Patchbay_first_class.out_port list
(** The ports a utility passes things on from: [out.fire] of a Gate or a
    panel seat, and [out.branch:<name>] for each branch of a Switch. *)

(** The two jacks a cable joins. A cable id names whichever cable holds it
    in its patch: an end can be moved under the same id, and a removed
    cable's id can be given to a new one. The ends say which cable it was. *)
type cable_ends = {
  from_end : Patchbay_first_class.out_jack;
  to_end : Patchbay_first_class.in_jack;
}

val ends_of_cable : cable -> cable_ends
val equal_cable_ends : cable_ends -> cable_ends -> bool

val out_ports_of_fact : trigger_fact -> Patchbay_first_class.out_port list
(** The dedicated ports a fact fires, [Out_all] apart. A Goal moving to
    [Goal_verifying] fires [Out_goal_phase_changed] and [Out_goal_verifying];
    every Goal phase has its port. [Goal_criterion_reviewed] fires
    [Out_goal_criterion_reviewed]. [Goal_measured] fires [Out_goal_measured]. *)

val out_port_matches_fact : Patchbay_first_class.out_port -> trigger_fact -> bool
(** [Out_all] matches every fact but [Connector_message], [Connector_answer],
    [Owner_mentioned] and [Tool_input], which the host follows itself, and
    [Addon_exact_requested], which only its own port brings. Any other
    port matches the facts whose
    {!out_ports_of_fact} name it. [Out_switch_branch _] matches none:
    [Patchbay_engine] forwards a switch branch itself. *)

val heard_at :
  groups_of_keeper:(string -> Patchbay_first_class.slug list) ->
  trigger_envelope ->
  Patchbay_first_class.module_addr list
(** Ordered deduplicated module addresses where [trigger_envelope] is heard. *)

type group_goals =
  | Declared_goals of string list
  | Group_absent
  | Group_goals_unread
(** A confirmed absence or an empty declaration selects no event. A read
    failure cannot decide a match. No supplied lookup means unread. *)

val filter_matches_envelope :
  ?group_goals:(Patchbay_first_class.slug -> group_goals) ->
  cable_filter -> trigger_envelope -> bool

(** Whether an event's producer read the Goals its Task is linked to. A
    producer that could not read them sends the event with no Goal pointer
    and says so. *)
type goal_links =
  | Goal_links_read
  | Goal_links_unread

(** What a cable's filter says of an event. *)
type filter_reading =
  | Filter_passes
  | Filter_stops
  | Filter_needs_goal_links
      (** The event's Task links or the filter's group declaration could
          not be read, and the missing information can affect the result. *)

val read_filter :
  ?group_goals:(Patchbay_first_class.slug -> group_goals) ->
  goal_links:goal_links -> cable_filter -> trigger_envelope -> filter_reading
(** {!filter_matches_envelope}, distinguishing undecided events from events
    the filter stops. The lookup reads the snapshot of this routing step. *)

val envelope_revision_digest : trigger_envelope -> string
(** Deterministic, length-prefixed digest representing the committed revisions
    referenced by an envelope (collision-free across [':'], ['@'], and ['|']).
    It names the revision an Add-on action or a panel request was made for. *)

val patch_edges :
  patch_id:string -> cable list -> Patchbay_first_class.patch_edges
(** One [(owner, target)] edge per cable, for
    {!Patchbay_first_class.validate_turnless_cycles}. *)

type validation_error =
  | Empty_cable_id
  | Duplicate_cable_id of string
  | Invalid_steer_route of string
  | Duplicate_utility_id of string
  | Invalid_switch_branches of { utility_id : string; reason : string }
  | Invalid_jack of {
      cable_id : string;
      error : Patchbay_first_class.jack_error;
    }
  | Filter_ref_never_produced of {
      cable_id : string;
      required : Patchbay_first_class.payload_ref_kind;
      produced : Patchbay_first_class.payload_ref_kind list;
    }
  | Conflicting_tool_filter of {
      cable_id : string;
      source_tool : string;
      filter_tool : string;
    }
  | Incompatible_writer_filter of { cable_id : string }
      (** A cable from [out.connector_message] or [out.connector_answer], or into
          [in.connector_turn] or [in.connector_reply], with a filter other than
          [any] or a set of channel writers, or a writer filter on another jack. *)
  | Owner_mention_channels_missing of { cable_id : string }
      (** A cable from [out.owner_mention] without a channel filter, or with a
          wake other than [now]. *)
  | Channels_on_another_jack of { cable_id : string }
      (** A channel filter on a cable from any jack but [out.owner_mention]. *)
  | Members_on_another_jack of { cable_id : string }
      (** A cable that names members goes to a group. *)
  | Invalid_members of { cable_id : string; reason : string }
  | Quorum_above_members of { cable_id : string; required : int; named : int }
      (** The quorum asks for more members than the cable names, so no event
          could ever fill it. *)
  | Incompatible_effect_filter of { cable_id : string }
      (** A cable from [out.tool_input] with a filter other than [any] or a set of
          effects the Gate asks about, with a wake other than [now], or with
          [exclude_actor]: the Keeper is the actor of each of its calls. *)
  | Effects_on_another_jack of { cable_id : string }
      (** An effect filter on a cable from any jack but [out.tool_input]. *)
  | Turnless_cycle of Patchbay_first_class.cycle_error

val validation_error_to_string : validation_error -> string

type graph_check =
  patch_id:string ->
  utilities:(Patchbay_first_class.slug * utility_spec) list ->
  walks:Patchbay_first_class.slug list ->
  cables:cable list ->
  (unit, validation_error list) result
(** Validate the patch [patch_id]: utility declarations, each cable's jacks against its
    module and the declared utilities and [walks], the payload references the receiving
    port and the cable filter need, [Mod_tool] against [Filter_tool_name], and
    turnless cycles inside the patch. Jack, payload and cycle rules are
    {!Patchbay_first_class}'s; this function adds the cable id and the filter.
    Cycles across patches are {!Patchbay_first_class.validate_turnless_cycles}
    over {!patch_edges} of every enabled patch. *)

val validate_graph :
  event_references:(Patchbay_first_class.out_jack -> Patchbay_first_class.payload_ref_kind list) ->
  graph_check
(** Supply the observed source contract to avoid a dependency from the
    signal types back to their producers. Use {!Patchbay_producer.validate_graph}
    to check a patch. *)
