(** The inventory is keyed by installation. A run that has no matching
    installation is still visible, with its own instance id. *)

open Masc_tui_protocol

type row =
  | Installation of Wire_lane_addons.addon_declaration * Wire_lane_addons.addon_instance option
  | Worker of Wire_lane_addons.addon_instance
  | Record of Wire_lane_addons.addon_instance
  | Issue of Wire_lane_addons.lane_addons_issue

val rows : Runtime_state.t -> row list
val selected : Runtime_state.t -> row option
val cursor : Runtime_state.t -> Runtime_state.addon_cursor option
val restore : Runtime_state.addon_cursor option -> Runtime_state.t -> Runtime_state.t
val selection_after : before:Runtime_state.t -> Runtime_state.t -> Runtime_state.t
val worker : row -> Wire_lane_addons.addon_instance option
val id : row -> string
val declaration : Runtime_state.t -> Wire_lane_addons.addon_declaration option
val log_target : Runtime_state.t -> Wire_addon_impact.log_target option
val target : Runtime_state.t -> Wire_addon_impact.target option
