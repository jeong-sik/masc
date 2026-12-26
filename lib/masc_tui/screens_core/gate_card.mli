(** The card that every window of a system gate is drawn on. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui

type t = {
  grid : Cell_grid.t;
  cache : Card.Cache.t;
  theme : Theme.t;
  lang : Say.lang;
}

type tone =
  | Strong
  | Body
  | Muted
  | Quiet
  | Keys  (** What can be pressed. *)
  | Status of Theme.status_token

val bg : t -> Color.t

val badge : t -> ?glyph:Glyph.t -> tone:Theme.status_token -> Say.t -> Card.badge

val frame :
  t ->
  window:Rect.t ->
  ?badge:Card.badge ->
  ?hotkey:Say.t ->
  ?footer_hint:Say.t ->
  Say.t ->
  Rect.t
(** Draws the border with its title and answers what is inside it. *)

val line : t -> rect:Rect.t -> tone -> Say.t -> unit
(** On the first row of [rect], cut to its width. *)

val blank : tone * Say.t

val lines : t -> Rect.t -> rail:Theme.status_token -> (tone * Say.t) list -> unit
(** One under another inside a frame, beside a short rail, as many as fit. *)
