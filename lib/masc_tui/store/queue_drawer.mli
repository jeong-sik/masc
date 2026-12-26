(** The Ctrl+T drawer of a Keeper: its queue, its context and the schedules.

    The screen draws {!rows}. How far they scroll is read from the same list. *)

open Masc_tui_core

val rows : Model.t -> Nav.queue_context_tab -> Queue_drawer_page.row list

val max_scroll : Rect.t -> Queue_drawer_page.row list -> int
(** How far the rows scroll in the drawer's body. *)

val max_scroll_on_screen : Model.t -> Nav.queue_context_tab -> int
