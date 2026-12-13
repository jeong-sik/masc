(** Runtime signal algebra for the MASC patchbay: trigger facts and
    envelopes, cable routing options, inserts, gates, and patch graph
    validation ([RFC-a-patch-cable-connects-named-jacks-across-modules]).

    Module addresses, ports, jacks, payload references, wake modes and
    turnless-cycle validation are {!Patchbay_first_class}
    ([RFC-patchbay-stages-first-class-modules-across-bays] §2). This module
    adds what a cable carries at run time and never restates them. *)

type verdict =
  | Verdict_approved
  | Verdict_rejected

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

type fusion_result = Fusion_settled | Fusion_degraded

type trigger_fact =
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Task_submitted
  | Task_created
  | Task_transitioned of task_transition
  | Goal_phase_changed of goal_phase
  | Goal_criterion_reviewed
  | Verification_verdict of {
      verdict : verdict;
      producer : string option;
    }
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Fusion_finished of { result : fusion_result; subject : Patchbay_first_class.payload_ref option }
  | Schedule_tick of { keeper_name : string; message : string }
  | Group_all_idle
  | Patch_stalled of Patchbay_first_class.payload_ref option
  | Barrier_released of Patchbay_first_class.payload_ref option

val schedule_tick_of_fact : trigger_fact -> (string * string) option
(** [(keeper_name, message)] of a schedule tick; [None] for every other fact. *)

val trigger_fact_to_string : trigger_fact -> string
(** One label per fact for logs and projections; a tool, output or action
    name follows a [':']. *)

val trigger_fact_of_string : string -> trigger_fact option
(** Reads back a label {!trigger_fact_to_string} wrote. The label leaves out
    a verdict's producer and a derived event's typed subject, so these read
    back with [None]. Schedule ticks read back with empty target and message.
    Durable envelopes use the full typed codec. Any other
    string is [None]. *)

type visit_recipient = Patchbay_task_input.visit_recipient = Keeper_visit of string | Stall_visit of string
type cable_visit = Patchbay_task_input.cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient }
type causal_root = Patchbay_task_input.causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list }
(** The committed upstream occurrence and revision. A traversal names a
    cable and its admitted Keeper or its stalled destination. Carry creates
    no active Keeper visit. Distinct input paths may share the same root. *)

type trigger_envelope = {
  event_id : string;
  source : Patchbay_first_class.module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : Patchbay_first_class.payload_ref list;
  actor : string option;
  causes : causal_root list;
  (** Inputs actually admitted to the producing turn. An empty list means no
      upstream cause was observed. Business payload references stay separate. *)
}

val is_webhook_event_id : string -> bool
(** Recognize a canonical webhook event identifier. Evidence access still requires its own grant. *)

val is_addon_action_terminal : trigger_envelope -> bool
val is_fusion_terminal : trigger_envelope -> bool

val is_native_terminal : trigger_envelope -> bool
(** A native producer can retain this output until its downstream receivers acknowledge. *)

type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : goal_phase }
  | Gate_group_has_idle of Patchbay_first_class.slug
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

type insert_point =
  | Before_turn
  | Before_tool of { tool_filter : string option }
  | After_tool of { tool_filter : string option }
  | Before_transition

type insert_decision =
  | Insert_continue
  | Insert_inject_context of Patchbay_first_class.payload_ref list
  | Insert_refuse of { reason : string }
  | Insert_require_approval of { reason : string }

type cable_filter =
  | Filter_any
  | Filter_verdict of verdict
  | Filter_tool_name of string
  | Filter_goal_id of string
  | Filter_has_ref of Patchbay_first_class.payload_ref_kind

type cable = {
  id : string;
  from_jack : Patchbay_first_class.out_jack;
  to_jack : Patchbay_first_class.in_jack;
  wake : Patchbay_first_class.wake_mode;
  filter : cable_filter;
  exclude_actor : bool;
  gate : gate_condition option;
}

type addon_tool_ref = {
  run_id : string;
  installation_id : string;
  tool_name : string;
}

type insert_scope =
  [ `All_keepers
  | `Group of Patchbay_first_class.slug
  | `Keeper of string
  ]

type insert_binding = {
  id : string;
  target_scope : insert_scope;
  point : insert_point;
  handler_addon : addon_tool_ref option;
  gate : gate_condition option;
}

type fusion_seat_role =
  | Fusion_input | Fusion_panel of string | Fusion_first_judge of string
  | Fusion_final_judge | Fusion_output

type fusion_seat = private {
  preset : Patchbay_first_class.slug;
  node : Fusion_seat_graph.node;
  role : fusion_seat_role;
}

val fusion_seat : preset:Patchbay_first_class.slug -> Fusion_seat_graph.node -> (fusion_seat, string) result
val fusion_seat_fields : fusion_seat_role -> string * string option

type utility_spec =
  [ `Join of string list
  | `Fusion_seat of fusion_seat
  | `Gate of gate_condition
  | `Switch of (string * cable_filter) list
  ]

val utility_kind_of_spec : utility_spec -> Patchbay_first_class.utility_kind
(** The jack shape of a utility: its slots or branch names, without the gate
    condition or the branch filters. *)

val utility_out_ports : utility_spec -> Patchbay_first_class.out_port list
(** The ports a utility passes things on from: [out.fire] of a Join or a
    Gate, and [out.branch:<name>] for each branch of a Switch. *)

val out_ports_of_fact : trigger_fact -> Patchbay_first_class.out_port list
(** The dedicated ports a fact fires, [Out_all] apart. A Goal moving to
    [Goal_verifying] fires [Out_goal_phase_changed] and [Out_goal_verifying];
    every Goal phase has its port. [Goal_criterion_reviewed] fires
    [Out_goal_criterion_reviewed]. *)

val out_port_matches_fact : Patchbay_first_class.out_port -> trigger_fact -> bool
(** [Out_all] matches every fact except [Patch_stalled], which matches
    [Out_stalled] alone. Any other port matches the facts whose
    {!out_ports_of_fact} name it. [Out_switch_branch _] matches none:
    [Patchbay_engine] forwards a switch branch itself. *)

val heard_at :
  groups_of_keeper:(string -> Patchbay_first_class.slug list) ->
  trigger_envelope ->
  Patchbay_first_class.module_addr list
(** Ordered deduplicated module addresses where [trigger_envelope] is heard
    ([RFC-patchbay-stages-first-class-modules-across-bays] §2.2). *)

val filter_matches_envelope : cable_filter -> trigger_envelope -> bool

val payload_ref_digest : Patchbay_first_class.payload_ref -> string
(** Deterministic, length-prefixed digest segment for a single payload
    reference (collision-free across [':'], ['@'], and ['|']), shared by
    {!envelope_revision_digest} and causal root matching. *)

val envelope_revision_digest : trigger_envelope -> string
(** Deterministic, length-prefixed digest representing the committed revisions
    an envelope carries (collision-free across [':'], ['@'], and ['|']), used
    for Sample & Hold feedback loop progression. Uses committed [refs] when
    present; otherwise, for ref-less envelopes with causal ancestors, uses the
    unique [(root_event_id, revision_digest)] identities in [causes] (ignoring
    traversal visits) so repeated ref-less deliveries of the same causal work
    into turnless targets or carry cables engage Sample & Hold; for independent
    ref-less occurrences with empty [causes], falls back to the occurrence
    [event_id]. *)

val cable_edge : cable -> Patchbay_bay_layout.cable_edge
(** The cable as the layout and the turnless-cycle check read it. *)

val patch_edges :
  patch_id:string -> cable list -> Patchbay_first_class.patch_edges
(** One [(owner, target)] edge per cable, for
    {!Patchbay_first_class.validate_turnless_cycles}. *)

type validation_error =
  | Empty_cable_id
  | Duplicate_cable_id of string
  | Invalid_steer_route of string
  | Duplicate_utility_id of string
  | Invalid_join_slots of { utility_id : string; reason : string }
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
  | Turnless_cycle of Patchbay_first_class.cycle_error

val validation_error_to_string : validation_error -> string

val validate_graph :
  patch_id:string ->
  utilities:(Patchbay_first_class.slug * utility_spec) list ->
  cables:cable list ->
  (unit, validation_error list) result
(** Validate the patch [patch_id]: utility declarations, each cable's jacks against its
    module and the declared utilities, the payload references the receiving
    port and the cable filter need, [Mod_tool] against [Filter_tool_name], and
    turnless cycles inside the patch. Jack, payload and cycle rules are
    {!Patchbay_first_class}'s; this function adds the cable id and the filter.
    Cycles across patches are {!Patchbay_first_class.validate_turnless_cycles}
    over {!patch_edges} of every enabled patch. *)

val merge_causal_roots : causal_root list -> causal_root list
(** One value per event id and revision, with the union of its visited edges.
    An unvisited copy never erases a path an existing copy already traversed. *)

val derived_output_causes : parents:causal_root list -> event_id:string -> revision_digest:string -> causal_root list
(** Preserve each input root and give the new output their combined cable visits. *)
