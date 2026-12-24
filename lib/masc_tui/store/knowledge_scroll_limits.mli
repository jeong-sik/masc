(** How far a detail pane of Knowledge can scroll. *)

val knowledge_detail_max_scroll : Model.t -> int

val wiki_page_markdown_rect : 
  bp:Masc_tui_ui.Layout.breakpoint ->
  Wiki_card_layout.frame -> Masc_tui_core.Rect.t option

val code_right_pane_line_count : Model.t -> int

val wiki_preview_frame : Model.t -> Wiki_card_layout.frame
