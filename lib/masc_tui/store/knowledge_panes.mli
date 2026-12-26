(** Where the panes of the Knowledge tabs are.

    What draws a tab, what says how far its detail scrolls and what finds the
    pane under the mouse all read the split here. *)

open Masc_tui_core

val board : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t

val memory : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t
(** An open diagram takes the place of both cards. *)

type artifacts = {
  doc_tabs : Rect.t;
      (** The documents that are open, on a row under the bar. Empty when none
          is or the screen is too short. *)
  panes : Pane_split.t;
}

val artifacts : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> artifacts

val wiki :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Wiki_card_layout.frame

val in_focus_order :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t list
(** The panes the keys and the mouse move between, by pane index, for the tab
    that is open and not zoomed. *)
