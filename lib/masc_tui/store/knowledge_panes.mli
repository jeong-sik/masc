(** Where the panes of the Knowledge tabs are.

    What draws a tab, what says how far its detail scrolls and what finds the
    pane under the mouse all read the split here. *)

open Masc_tui_core

val board : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t

type board_feed = {
  hearths : Rect.t;  (** Empty, like [rule], in a short card. *)
  rule : Rect.t;
  unread : Rect.t;  (** Empty when the server read the whole Board. *)
  posts : Rect.t;
}

val board_feed : Rect.t -> Knowledge_state.t -> board_feed
(** What stands inside the card of the posts, from the top down. *)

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

type wiki_tree = {
  pages : Rect.t;  (** A row to a topic and to each of its pages. *)
  lint : Rect.t;  (** Empty without a finding or room for it. So is [log]. *)
  log : Rect.t;
}

val wiki_tree : Rect.t -> Knowledge_state.t -> wiki_tree
(** What stands inside the card of the topic tree. *)

val in_focus_order :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t list
(** The panes the keys and the mouse move between, by pane index, for the tab
    that is open and not zoomed. *)
