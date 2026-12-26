(** The page of the Ctrl+T drawer: where it stands, and the rows on it.

    The screen draws the rows, and how far they scroll is read from the same
    list. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

val card : Rect.t -> Rect.t
(** The drawer over this part of the screen, at most 24 rows high. *)

type inside = {
  tabs : Rect.t;  (** One row, for the names of the tabs. *)
  body : Rect.t;  (** Below the line under the tabs. *)
  pad_x : int;
}

val inside : Rect.t -> inside
(** Inside the drawer's card. *)

val body_on_screen : Model.t -> Rect.t

type tone =
  | Heading
  | Body
  | Label
  | Quiet
  | Accent
  | Status of Theme.status_token

type row =
  | Blank
  | Text of tone * string
  | Activity of (Glyph.t * Theme.status_token * Say.t)
      (** What the Keeper is doing now. *)
  | Turn of { title : string; keys : string }
      (** A recorded turn, with the keys that choose another at the right. *)
  | Chart of { rows : int; spec : Chart.Spec.t }
  | Fills of Chart.Series.sample array
      (** How full the context was, one sample for each turn. *)
  | Schedule of Wire_schedules.schedule_row

val height : row -> int
val total_height : row list -> int
