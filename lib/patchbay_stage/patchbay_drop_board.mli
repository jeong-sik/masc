(** The board something is dropped on: its patch and add-ons, what can be dragged, where it can land, and why a drop is refused. *)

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

type walk_decl = { walk_id : Patchbay_first_class.slug }
(** A walk the patch declares in [[walks]]. The dock reads which walks
    exist. Which cables a walk may hold is judged when the patch is saved
    (RFC a-patch-cable-runs-a-named-keeper-walk §3.10): a wiring is drawn
    one cable at a time, and the rules hold only for the finished one. *)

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

val distance_2d : point2d -> point2d -> float

val template_is_output_only : module_template -> bool

val utility_pairs_of : utility_decl list -> (Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list

val find_utility_decl : utility_decl list -> Patchbay_first_class.slug -> utility_decl option

val walk_ids_of : walk_decl list -> Patchbay_first_class.slug list

val declares_walk : patch_context -> Patchbay_first_class.slug -> bool

val find_addon_entry : patch_context -> run_id:String.t -> installation_id:String.t -> addon_catalog_entry option

val find_cable : Patchbay_bay_layout.cable_edge list -> String.t -> Patchbay_bay_layout.cable_edge option

val can_use_operator_ports : patch_context -> bool

val is_operator_port : Patchbay_first_class.in_port -> bool
