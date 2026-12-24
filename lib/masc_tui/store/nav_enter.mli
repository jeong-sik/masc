(** What Enter does on the surface in front, and the hint that says so. *)

open Masc_tui_core

val keeper_enter_action :
  name:string -> tab:Nav.keeper_tab -> Model.t -> Model.t * Cmd.t list

val dive_selected : Model.t -> Model.t * Cmd.t list

type enter_hint =
  | Enter_hint_hidden  (** Enter does nothing here. *)
  | Enter_hint_machine_stream
  | Enter_hint_dive  (** Enter dives, toggles, or fetches ([dive_selected]). *)
  | Enter_hint_memory_reading  (** Enter opens the selected memory record. *)
  | Enter_hint_edit_field  (** Keeper config: Enter edits the selected field. *)
  | Enter_hint_confirm_field
      (** Keeper config: Enter confirms the field being edited. *)

val enter_hint : Model.t -> enter_hint
(** What the footer's Enter hint says. It reads the plan [dive_selected] runs,
    and the Keeper config condition that takes Enter before the keymap, so the
    footer offers Enter only where the key acts and names what it does. *)

val unzoom_view : Model.t -> Model.t

val toggle_zoom_view : Model.t -> Model.t * bool * Cmd.t list
