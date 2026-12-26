(** What a Goal confirmation shows in place of fields: the proof, why there is
    none to confirm, or that it is still being read. A person confirms what
    these rows say, so the rows that do not fit are reached by moving. *)

open Masc_tui_core

type tone = [ `Broken | `Hint | `Text | `Waiting | `Warning ]

type t = {
  card_h : int;
  text_h : int;  (** The rows of text a card this tall holds. *)
  rows : (tone * string) list;
}

val lay_out :
  lang:Say.lang -> overlay:Rect.t -> Model.inline_modal_state -> t

val shown : lang:Say.lang -> scroll:int -> t -> (tone * string) list
(** The rows from [scroll] on. When they do not all fit, the last one says which
    rows these are. *)

val max_scroll : t -> int

val rows_on_a_page : t -> int
(** How many rows are seen at once of a text that does not fit. A page key moves
    by as many, so that it passes over no row. *)
