(** Where the windows of {!Masc_tui_core.Nav.System_gate} lie. *)

open Masc_tui_core
open Masc_tui_protocol

val window : outer:Rect.t -> Rect.t
(** At most 78 columns by 15 rows, in the middle of [outer]. *)

val content : ?pad_y:int -> Rect.t -> Rect.t
(** The inside of a window without the space at its sides, and without [pad_y]
    rows (default 0) at its top and bottom. *)

type viewer = {
  window : Rect.t;
  header : Rect.t;  (** Title, facts and a line under them. *)
  body : Rect.t;
}

val viewer : outer:Rect.t -> viewer
(** The window that shows an artifact. *)

val viewer_rows :
  theme:Theme.t -> viewer -> Model.t -> Wire_artifacts.artifact_entry ->
  Artifact_body.row list

val viewer_max_scroll : Model.t -> int
(** How far the shown artifact scrolls on this screen. *)
