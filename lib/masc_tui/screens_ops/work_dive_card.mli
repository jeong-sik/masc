(** What the cards of a Goal, a Task and a verification open on the whole Work
    screen draw alike. Where it goes is in [Goal_dive_layout],
    [Task_dive_layout] and [Verification_dive_layout]. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

type pen = {
  grid : Cell_grid.t;
  theme : Theme.t;
  model : Model.t;
}

val background : pen -> Color.t
val say : pen -> ko:string -> en:string -> string

val focused_pane : pen -> Work_dive_panes.pane option
(** [None] while the keys go elsewhere. *)

val badge : pen -> Glyph.t * Theme.status_token * Say.t -> Card.badge
val title_of : pen -> ko:string -> en:string -> string -> string

val draw_card :
  pen ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  title:string ->
  ?subtitle:string ->
  ?badge:Card.badge ->
  hotkey:string ->
  unit ->
  Rect.t
(** Lit unless the focus is on the raw JSON. Returns its inside. *)

val draw_title :
  pen -> Rect.t -> title:string -> right_meta:string -> ?subtitle:string -> unit -> unit

val draw_heading : pen -> Rect.t -> ?focused:bool -> string -> unit

val no_listed_tasks : pen -> Wire_goals.goal option -> Say.t
(** What an empty list of the Goal's Tasks says: how many it leaves out, when
    the Goal has any. *)

val draw_notices : pen -> Rect.t -> unit
(** What is wrong with the verification read. *)

val position : ?unit:string -> shown:Rect.t -> total:int -> scroll:int -> unit -> string
(** " · L3-9/40 · ↓ +31" when the rows do not all fit. *)

val draw_rejection :
  pen -> Rect.t -> scroll:int -> Wire_verification.verification_request -> unit

type row = {
  status : Glyph.t * Theme.status_token * Say.t;
  text : string;
  who : string option;
}

val draw_rows :
  pen -> Rect.t -> focused:bool -> scroll:int -> selected:int -> row list -> unit

val key_hints : (string * string) list -> string
(** "[a] Approve · [x] Reject" *)

val draw_keys : pen -> Rect.t -> (string * string) list -> unit
