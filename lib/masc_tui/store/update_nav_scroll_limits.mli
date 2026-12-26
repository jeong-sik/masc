(** How far an overlay, an inspector or a Keeper tab can scroll. *)

val help_max_scroll : Model.t -> int

val queue_context_max_scroll : Model.t -> Masc_tui_core.Nav.queue_context_tab -> int

val keeper_tab_max_scroll : embedded:bool -> Model.t -> name:String.t -> tab:Masc_tui_core.Nav.keeper_tab -> int

val memory_reading_max_scroll : Model.t -> int

val memory_diagram_max_scroll : Model.t -> int

val tool_inspector_max_scroll : tool_name:string -> Model.t -> int

val skill_inspector_max_scroll : reference:string -> Model.t -> int

val exact_run_inspector_max_scroll : run_id:string -> Model.t -> int

val file_inspector_max_scroll : Masc_tui_core.Nav.file_peek -> Model.t -> int
