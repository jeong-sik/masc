(** What a Keeper's card says around its tab: the title, the line under it, the
    badge and the keys. *)

open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

val live_keeper : Model.t -> name:string -> Wire_keepers_roster.keeper_summary option
(** The Keeper from the roster, with the turn that the newer reading of the
    turns gives. *)

val spec :
  embedded:bool ->
  tab:Nav.keeper_tab ->
  activity:(Glyph.t * Theme.status_token * Say.t) option ->
  model:Model.t ->
  name:string ->
  Wire_keepers_roster.keeper_summary option ->
  Card.spec
(** [activity] is what the chat is doing now. The badge shows it for a healthy
    Keeper; a wait for a person and a failing Keeper come first. *)
