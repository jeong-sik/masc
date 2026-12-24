(** How far an overlay, an inspector or a Keeper tab can scroll. *)

val json_card_max_scroll : bp:Masc_tui_ui.Layout.breakpoint -> max_depth:int -> Masc_tui_core.Rect.t -> Yojson.Safe.t -> int

val help_max_scroll : Model.t -> int

val queue_context_max_scroll : Model.t -> Masc_tui_core.Nav.queue_context_tab -> int

val keeper_tab_max_scroll : embedded:bool -> Model.t -> name:String.t -> tab:Masc_tui_core.Nav.keeper_tab -> int

val memory_reading_max_scroll : Model.t -> int

val memory_diagram_max_scroll : Model.t -> int

val dive_max_scroll : Model.t -> Masc_tui_core.Nav.inspector -> int
