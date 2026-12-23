module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

type point2d = {
  x : float;
  y : float;
}

type snap_thresholds = {
  acquire_radius : float;
  release_radius : float;
  switch_margin : float;
}

let validate_thresholds ~acquire_radius ~release_radius ~switch_margin =
  if
    not
      (Float.is_finite acquire_radius
      && Float.is_finite release_radius
      && Float.is_finite switch_margin)
  then
    Error "snap thresholds must be finite floats"
  else if acquire_radius <= 0.0 then
    Error "acquire_radius must be strictly positive"
  else if release_radius < acquire_radius then
    Error "release_radius must be >= acquire_radius"
  else if switch_margin <= 0.0 then
    Error "switch_margin must be strictly positive"
  else if switch_margin > release_radius then
    Error "switch_margin must be <= release_radius"
  else
    Ok { acquire_radius; release_radius; switch_margin }

let distance_2d (a : point2d) (b : point2d) =
  Float.hypot (a.x -. b.x) (a.y -. b.y)

type utility_decl = {
  id : FC.slug;
  kind : FC.utility_kind;
  gate_expr : string option;
}

type walk_decl = { walk_id : FC.slug }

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
  mounted : FC.module_addr list;
  bays : BL.bay_pin list;
  cables : BL.cable_edge list;
  peer_patches : FC.patch_edges list;
  addon_catalog : addon_catalog_entry list;
  known_keepers : string list;
  known_groups : FC.slug list;
  known_goals : string list;
  known_fusions : FC.slug list;
  known_sub_boards : FC.slug list;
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

let module_template_to_string = function
  | Tpl_keeper -> "keeper"
  | Tpl_group -> "group"
  | Tpl_goal -> "goal"
  | Tpl_fusion -> "fusion"
  | Tpl_board -> "board"
  | Tpl_schedule -> "schedule"
  | Tpl_addon -> "addon"
  | Tpl_tool -> "tool"
  | Tpl_utility_gate -> "utility_gate"
  | Tpl_utility_switch -> "utility_switch"

let template_is_output_only = function
  | Tpl_goal | Tpl_board | Tpl_schedule | Tpl_tool -> true
  | Tpl_keeper
  | Tpl_group
  | Tpl_fusion
  | Tpl_addon
  | Tpl_utility_gate
  | Tpl_utility_switch ->
      false

type drag_subject =
  | Drag_module_bound of FC.module_addr
  | Drag_module_template of module_template
  | Drag_cable_from_jack of FC.out_jack
  | Drag_cable_from_card of FC.module_addr

type snap_target =
  | Snap_bay_gap of { insert_index : int }
  | Snap_bay_slot of { bay_index : int; slot_index : int }
  | Snap_cable_splice of { cable_id : string }
  | Snap_in_jack of FC.in_jack
  | Snap_in_card of FC.module_addr

let snap_target_key = function
  | Snap_bay_gap { insert_index } -> Printf.sprintf "gap:%d" insert_index
  | Snap_bay_slot { bay_index; slot_index } ->
      Printf.sprintf "slot:%d:%d" bay_index slot_index
  | Snap_cable_splice { cable_id } ->
      Printf.sprintf "splice:%d:%s" (String.length cable_id) cable_id
  | Snap_in_jack j -> "in_jack:" ^ FC.in_jack_to_string j
  | Snap_in_card a -> "in_card:" ^ FC.module_addr_to_string a

let equal_snap_target a b =
  String.equal (snap_target_key a) (snap_target_key b)

type refusal_reason =
  | Refuse_output_only_target of string
  | Refuse_no_compatible_ports of string
  | Refuse_incompatible_payload_refs of string
  | Refuse_operator_authority_required of string
  | Refuse_turnless_cycle of FC.cycle_error list
  | Refuse_out_of_bounds_dock of string
  | Refuse_invalid_patch_layout of BL.layout_error
  | Refuse_cable_not_found of string
  | Refuse_duplicate_cable of string
  | Refuse_invalid_subject_target_pair of string

let refusal_reason_to_string = function
  | Refuse_output_only_target detail -> "output-only target: " ^ detail
  | Refuse_no_compatible_ports detail -> "no compatible ports: " ^ detail
  | Refuse_incompatible_payload_refs detail ->
      "incompatible payload refs: " ^ detail
  | Refuse_operator_authority_required detail ->
      "operator authority required: " ^ detail
  | Refuse_turnless_cycle errs ->
      "turnless cycle: "
      ^ String.concat "; " (List.map FC.cycle_error_to_string errs)
  | Refuse_out_of_bounds_dock detail -> "out-of-bounds dock: " ^ detail
  | Refuse_invalid_patch_layout err ->
      "invalid patch layout: " ^ BL.layout_error_to_string err
  | Refuse_cable_not_found id -> Printf.sprintf "cable '%s' not found" id
  | Refuse_duplicate_cable detail -> "duplicate cable: " ^ detail
  | Refuse_invalid_subject_target_pair detail ->
      "invalid drag target: " ^ detail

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

(* ------------------------------------------------------------------------- *)
(* Internal catalog, cycle, feedback & port option helpers                   *)
(* ------------------------------------------------------------------------- *)

let utility_pairs_of (utilities : utility_decl list) =
  List.map (fun (u : utility_decl) -> (u.id, u.kind)) utilities

let find_utility_decl (utilities : utility_decl list) (uid : FC.slug) =
  List.find_opt (fun (u : utility_decl) -> FC.equal_slug u.id uid) utilities

let walk_ids_of (walks : walk_decl list) =
  List.map (fun (w : walk_decl) -> w.walk_id) walks

let declares_walk (ctx : patch_context) (wid : FC.slug) =
  List.exists (fun (w : walk_decl) -> FC.equal_slug w.walk_id wid) ctx.walks

let find_addon_entry (ctx : patch_context) ~run_id ~installation_id =
  List.find_opt
    (fun (e : addon_catalog_entry) ->
      String.equal e.run_id run_id
      && String.equal e.installation_id installation_id)
    ctx.addon_catalog

let find_cable (cables : BL.cable_edge list) cable_id =
  List.find_opt
    (fun (c : BL.cable_edge) -> String.equal c.BL.id cable_id)
    cables

let can_use_operator_ports (ctx : patch_context) = ctx.is_admin

(* The dock does not know whose Keeper a card is, so a port that takes a
   vouching patch is an operator port here: an operator's patch vouches for
   every Keeper. *)
let is_operator_port port =
  match FC.port_authority port with
  | FC.Vouching_patch | FC.Operator_patch -> true
  | FC.Any_patch -> false
