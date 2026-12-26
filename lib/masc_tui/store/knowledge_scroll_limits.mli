(** How far a detail pane of Knowledge can scroll. *)

val knowledge_detail_max_scroll : Model.t -> int

(** {1 What is open over the memory of a Keeper}

    Here and in the memory tab of the Keepers workspace. *)

val memory_reading_max_scroll : Model.t -> int

val memory_diagram_max_scroll : Model.t -> int

val wiki_page_markdown_rect : 
  bp:Masc_tui_ui.Layout.breakpoint ->
  Wiki_card_layout.frame -> Masc_tui_core.Rect.t option
