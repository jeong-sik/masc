(** How far a detail pane of Infra and the incident list can scroll. *)

val incidents_detail_max_scroll : Model.t -> int

val infra_detail_max_scroll : Model.t -> int
(** How far the detail of the Infra workspace scrolls. *)

val code_text_rect : Model.t -> Masc_tui_core.Rect.t
(** The text of the Code tab's detail, under its heading row. A review diff is
    laid out for this width, and [h] rows of it show at once. *)
