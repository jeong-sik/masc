(** Patchbay_sticky_dock — deterministic drag, Schmitt-trigger magnetic sticky
    snapping, and contextual sticky intake-prompt state machine for un-bucketed
    MASC first-class patchbay modules and cables.

    Pure standalone engine aligned with
    [docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §6. *)

type point2d = {
  x : float;
  y : float;
}

type snap_thresholds = private {
  acquire_radius : float;
  release_radius : float;
  switch_margin : float;
}

val validate_thresholds :
  acquire_radius:float ->
  release_radius:float ->
  switch_margin:float ->
  (snap_thresholds, string) result
(** Construct validated hysteresis thresholds requiring all three values to be
    finite, [0.0 < acquire_radius <= release_radius], and
    [0.0 < switch_margin <= release_radius]. Because {!snap_thresholds} is a
    [private] record, {!resolve_pointer_snap} and {!move_drag} only accept
    validated values. *)

type utility_decl = {
  id : Patchbay_first_class.slug;
  kind : Patchbay_first_class.utility_kind;
  gate_expr : string option;
}

type walk_decl = {
  walk_id : Patchbay_first_class.slug;
  host_keeper : string;
      (** The Keeper whose persona and runtime the walk borrows. *)
}
(** A walk the patch declares in [[walks]]. The dock reads which walks exist
    and whose they are. Which cables a walk may hold is judged when the patch
    is saved (RFC a-patch-cable-runs-a-named-keeper-walk §3.9, §3.10): a
    wiring is drawn one cable at a time, and the rules hold only for the
    finished one. *)

type addon_catalog_entry = {
  run_id : string;
  installation_id : string;
  outputs : string list;
  actions : string list;
  supports_refresh : bool;
}

type patch_context = {
  patch_id : string;
  is_admin : bool;
  operator_authority : bool;
  utilities : utility_decl list;
  walks : walk_decl list;
  mounted : Patchbay_first_class.module_addr list;
  bays : Patchbay_bay_layout.bay_pin list;
  cables : Patchbay_bay_layout.cable_edge list;
  peer_patches : Patchbay_first_class.patch_edges list;
  addon_catalog : addon_catalog_entry list;
  known_keepers : string list;
  known_groups : Patchbay_first_class.slug list;
  known_goals : string list;
  known_fusions : Patchbay_first_class.slug list;
  known_sub_boards : Patchbay_first_class.slug list;
  known_schedules : string list;
  known_tools : string list;
}

type module_template =
  | Tpl_keeper
  | Tpl_group
  | Tpl_goal
  | Tpl_fusion
  | Tpl_board
  | Tpl_schedule
  | Tpl_addon
  | Tpl_tool
  | Tpl_utility_gate
  | Tpl_utility_switch

val module_template_to_string : module_template -> string

type drag_subject =
  | Drag_module_bound of Patchbay_first_class.module_addr
  | Drag_module_template of module_template
  | Drag_cable_from_jack of Patchbay_first_class.out_jack
  | Drag_cable_from_card of Patchbay_first_class.module_addr

type snap_target =
  | Snap_bay_gap of { insert_index : int }
  | Snap_bay_slot of { bay_index : int; slot_index : int }
  | Snap_cable_splice of { cable_id : string }
  | Snap_in_jack of Patchbay_first_class.in_jack
  | Snap_in_card of Patchbay_first_class.module_addr

val equal_snap_target : snap_target -> snap_target -> bool

type refusal_reason =
  | Refuse_output_only_target of string
  | Refuse_no_compatible_ports of string
  | Refuse_incompatible_payload_refs of string
  | Refuse_operator_authority_required of string
  | Refuse_turnless_cycle of Patchbay_first_class.cycle_error list
  | Refuse_out_of_bounds_dock of string
  | Refuse_invalid_patch_layout of Patchbay_bay_layout.layout_error
  | Refuse_cable_not_found of string
  | Refuse_duplicate_cable of string
  | Refuse_invalid_subject_target_pair of string

val refusal_reason_to_string : refusal_reason -> string

type snap_candidate = {
  target : snap_target;
  anchor : point2d;
}

type sticky_latch = {
  target : snap_target;
  anchor : point2d;
  distance : float;
}

type snap_resolution =
  | Snap_free
  | Snap_latched of sticky_latch
  | Snap_near_refused of {
      target : snap_target;
      distance : float;
      reason : refusal_reason;
    }

type intake_option = {
  key : string;
  label : string;
}

type intake_question_kind =
  | Q_ident of { placeholder : string; suggestions : string list }
  | Q_slug of { placeholder : string; suggestions : string list }
  | Q_select_one of { options : intake_option list; default_key : string option }
  | Q_positive_int of { min_value : int; default_value : int }
  | Q_string_list of { min_items : int; default_items : string list }
  | Q_bool of { default_value : bool }
  | Q_confirm_operator_authority of { detail : string }

type intake_question = {
  field_id : string;
  prompt_ko : string;
  required : bool;
  kind : intake_question_kind;
}

type intake_answer =
  | Ans_string of string
  | Ans_int of int
  | Ans_bool of bool
  | Ans_string_list of string list

type committed_cable_meta = {
  cable : Patchbay_bay_layout.cable_edge;
  wake : Patchbay_first_class.wake_mode;
  exclude_actor : bool;
}

type dock_commit = {
  operator_authority : bool;
  utilities : utility_decl list;
  mounted : Patchbay_first_class.module_addr list;
  bays : Patchbay_bay_layout.bay_pin list;
  cables : Patchbay_bay_layout.cable_edge list;
  added_cables : committed_cable_meta list;
  removed_cable_ids : string list;
  focus_module : Patchbay_first_class.module_addr option;
  layout : Patchbay_bay_layout.rack_layout;
}

type intake_error =
  | Missing_required_answer of string
  | Invalid_answer of { field_id : string; detail : string }
  | Commit_refused of refusal_reason
  | Layout_failed of Patchbay_bay_layout.layout_error
  | No_active_intake_session
  | No_latched_target

val intake_error_to_string : intake_error -> string

type session_state =
  | Session_idle
  | Session_dragging of {
      subject : drag_subject;
      latch : sticky_latch option;
      last_refused : (snap_target * float * refusal_reason) option;
    }
  | Session_awaiting_intake of {
      subject : drag_subject;
      latch : sticky_latch;
      questions : intake_question list;
      draft_answers : (string * intake_answer) list;
    }

type drop_outcome =
  | Drop_no_target
  | Drop_committed of dock_commit
  | Drop_awaiting_intake of {
      latch : sticky_latch;
      questions : intake_question list;
    }

val evaluate_target_compatibility :
  ctx:patch_context ->
  subject:drag_subject ->
  snap_target ->
  (unit, refusal_reason) result

val resolve_pointer_snap :
  ctx:patch_context ->
  thresholds:snap_thresholds ->
  subject:drag_subject ->
  current_latch:sticky_latch option ->
  pointer:point2d ->
  candidates:snap_candidate list ->
  snap_resolution

val start_drag : drag_subject -> session_state

val move_drag :
  ctx:patch_context ->
  thresholds:snap_thresholds ->
  pointer:point2d ->
  candidates:snap_candidate list ->
  session_state ->
  session_state
(** Updates magnetic sticky latch while dragging. In {!Session_awaiting_intake},
    the sticky latch stays frozen regardless of pointer movement. *)

val drop_drag :
  ctx:patch_context ->
  session_state ->
  (session_state * drop_outcome, intake_error) result

val submit_intake :
  ctx:patch_context ->
  answers:(string * intake_answer) list ->
  session_state ->
  (session_state * dock_commit, session_state * intake_error) result
(** Validates [answers] merged over [draft_answers]. On [Error], preserves
    {!Session_awaiting_intake}, its sticky latch, and merged [draft_answers]. *)

val cancel_session : session_state -> session_state
val session_to_yojson : session_state -> Yojson.Safe.t
