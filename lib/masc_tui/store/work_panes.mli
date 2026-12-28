(** Where the panes of the Work tabs are.

    What draws a tab, what says how far its detail scrolls and what finds the
    pane under the mouse all read the split here. *)

open Masc_tui_core

val has_linked_card : Rect.t -> Model.t -> bool
(** Whether the Goals tab drawn in this rect has room for the linked Tasks and
    verifications of the selected Goal. *)

type goals = {
  list : Rect.t;
  linked : Rect.t;  (** Empty unless {!has_linked_card}. *)
  notices : Rect.t;
      (** What is wrong with the verification read, over the detail when there
          is no linked card to say it. *)
  detail : Rect.t;
}

val goals : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> goals

type tasks = {
  chips : Rect.t;
  list : Rect.t;
  detail : Rect.t;
}

val tasks : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> tasks

(** The rest are a list and its detail. Zoomed, the detail has the whole rect. *)

val schedules :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t * Rect.t

val harness :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t * Rect.t

val inbox_rules :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t * Rect.t

val inbox_queue :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t * Rect.t
(** With an entry selected. Without one the list has the whole rect. *)

val inbox_empty : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t * Rect.t
(** With nothing waiting: a status line over the decisions made before. *)

val candle_stop_lines :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> string list
(** Why nothing is paid or sold, on rows as wide as a card across this rect,
    when candle.toml does not read. Empty when it does and when there is none. *)

type candle = {
  summary : Rect.t;
      (** Two rows of figures and, below them, the {!candle_stop_lines}. Empty on
          a short screen. *)
  balances : Rect.t;
  events : Rect.t;
  board : Rect.t;
}

val candle : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> candle

val in_focus_order :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t list
(** The panes the keys and the mouse move between, by pane index, for the tab
    that is open and not zoomed. *)
