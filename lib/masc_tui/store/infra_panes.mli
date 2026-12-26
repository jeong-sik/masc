(** Where the panes of the Infra tabs are. {!Activity_log_layout} has those of
    Activity & Logs.

    What draws a tab, what says how far its detail scrolls and what finds the
    pane under the mouse all read the split here. *)

open Masc_tui_core

val sandbox_cards_fit_beside : width:int -> bool
(** Whether a line this wide holds the Keepers and the inspector. A narrower
    one shows the inspector only when zoomed. *)

type sandboxes = {
  summary : Rect.t;
  list : Rect.t;
  detail : Rect.t;
}

val sandboxes :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> sandboxes

type repos = {
  repositories : Rect.t;
  changes : Rect.t;
  change : Rect.t;  (** What the selected change did. *)
}

val repos : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> repos

val code : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t

val code_text : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t * Rect.t
(** The heading row and the text inside the Code tab's detail card. *)
