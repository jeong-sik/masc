(** The question and the optional open book share a scrollable area.
    Drawing and navigation use the same line wrapping and visible height. *)
open Masc_tui_core

type t = private {
  lines : Masc_tui_ui.Markdown.rendered_line list;
  height : int;
  max_scroll : int;
  offset : int;
}

val layout :
  theme:Theme.t -> lang:Say.lang -> width:int -> available:int -> rows:int ->
  Model.ask_modal -> Masc_tui_protocol.Wire_approvals.ask_question -> t
(** [available] is the space for the prompt and the [rows] answer rows.
    Notes and quotations stay literal, even inside an indented excerpt. *)

val for_viewport : Model.t -> Model.ask_modal -> t
(** The current prompt as seen by keyboard navigation. *)
