(** A patch as the schema shows it: its modules on their stages, its cables with their routes, and the shipped templates. *)

type utility_kind =
  | Utility_gate
  | Utility_switch
  | Utility_fusion_input | Utility_fusion_panel | Utility_fusion_judge
  | Utility_fusion_final | Utility_fusion_output
[@@deriving enumerate]

val utility_kind_name : utility_kind -> string

type wake_mode =
  | Wake_steer
  | Wake_now
  | Wake_at_tick
  | Wake_carry
[@@deriving enumerate]

val wake_mode_name : wake_mode -> string

type lane_archetype =
  | Lane_goal
  | Lane_pipeline
  | Lane_watch
  | Lane_solo
[@@deriving enumerate]

val lane_archetype_name : lane_archetype -> string

type switch_branch_view = {
  branch : string;
  branch_filter : string;
}

type model_seat = {
  model : Patchbay_panel.model;
  min_answered : int option;
}

type utility_view = {
  utility_id : string;
  utility_kind : utility_kind;
  fusion_preset : string option;
  fusion_member : string option;
  model_seat : model_seat option;
  utility_gate : string option;
  branches : switch_branch_view list;
}

type cable_view = {
  cable_view_id : string;
  from_jack : Patchbay_first_class.out_jack;
  from_jack_produced : bool;
  to_jack : Patchbay_first_class.in_jack;
  cable_wake : wake_mode;
  when_filter : string;
  cable_exclude_actor : bool;
  cable_gate : string option;
  last_subject_key : string option;
  last_fired_at : float option;
  cable_passage : Graphql_cable_passages.cable_passage_view option;
      (* [None]: the passage record was not read. *)
}

type cable_geometry =
  | Geometry_forward
  | Geometry_intra_bay
  | Geometry_feedback
[@@deriving enumerate]

val cable_geometry_name : cable_geometry -> string

type module_kind =
  | Module_keeper
  | Module_group
  | Module_goal
  | Module_tasks
  | Module_verifier
  | Module_fusion
  | Module_board
  | Module_schedule
  | Module_addon
  | Module_tool
  | Module_utility
  | Module_walk
[@@deriving enumerate]

val module_kind_name : module_kind -> string

type bay_pin_view = {
  pin_id : string;
  pin_title : string;
  pin_modules : string list;
}

type placed_module_view = {
  address : string;
  module_kind : module_kind;
  slot_index : int;
}

type stage_bay_view = {
  bay_index : int;
  bay_id : string;
  bay_title : string;
  pinned : bool;
  bay_modules : placed_module_view list;
}

type routed_cable_view = {
  routed_cable_id : string;
  geometry : cable_geometry;
  from_bay : int;
  from_slot : int;
  to_bay : int;
  to_slot : int;
}

type rack_layout_view = {
  stage_bays : stage_bay_view list;
  routed_cables : routed_cable_view list;
}

type patch_view = {
  patch_id : string;
  patch_name : string;
  patch_description : string;
  patch_enabled : bool;
  patch_doc : Patchbay_toml.patch_doc;
      (* Whose patch it is and whether the reader may save it are read from
         the document when the field is resolved, with the reader's
         identity. *)
  toml : string;
  utilities : utility_view list;
  walks : Patchbay_walks.walk list;
  cables : cable_view list;
  archetype : lane_archetype option;
  cover : string option;
  mounted : string list;
  bays : bay_pin_view list;
  layout : (rack_layout_view, string) result;
  self_running_loop : Patchbay_loop.step list option;
      (* [None]: no cable of the patch is on a loop. *)
}

type template_view = {
  template_id : string;
  template_patch : patch_view;
  template_groups : Keeper_group_config.t list;
  template_card : Patchbay_template_card.t option;
}

val loops_among : config:Workspace_utils.config -> Patchbay_toml.patch_doc list -> Patchbay_toml.patch_doc -> Patchbay_loop.step list option

val project_patch : installed:Patchbay_jack_rings.installed_addon list -> all_patches:Patchbay_toml.patch_doc list -> passages:Graphql_cable_passages.passages -> loop_of:(Patchbay_toml.patch_doc -> Patchbay_loop.step list option) -> Patchbay_toml.patch_doc -> patch_view

val project_template : Patchbay_templates.template -> template_view

val shipped_template_refusals : Graphql_refused_files.refused_file_view list

val shipped_template_views : template_view list
