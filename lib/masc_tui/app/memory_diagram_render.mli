(** Draws a memory diagram with Pele when the terminal can show it, and as text when it cannot. *)

open Masc_tui_store

val render_memory_diagram_payload :
  ?run_pele:(Pele.scene -> (string, string) result) ->
  ?theme_preset:Masc_tui_core.Theme.preset ->
  probe:Masc_tui_term.Probe.observation ->
  term_program:string option ->
  palette:Masc_tui_term.Palette.t option ->
  keeper:string ->
  kind:Knowledge_state.memory_diagram_kind ->
  mode:Knowledge_state.memory_diagram_mode ->
  ko:bool ->
  tz_offset_sec:int ->
  now_unix:float ->
  max_width:int ->
  chart:Masc_tui_ui.Memory_lineage.multi_diagram ->
  unit ->
  Knowledge_state.memory_diagram_payload
(** Resolve a memory diagram render request according to [kind], [mode],
    observed terminal graphics capabilities, and observed terminal palette (with
    automatic {!Masc_tui_term.Palette.of_theme} fallback from [theme_preset]
    when OSC 10/11 palette replies were not observed). Forced
    [Diagram_mode_mermaid] and [Diagram_mode_tree] render purely in memory
    without calling [run_pele]. [Diagram_mode_auto] invokes Pele SVG
    ([Single_lineage] + [Diagram_pele_card]), Pele Graph ([Single_lineage]
    formation tree, [Category_graph], [Merge_pipeline], [World_graph]), or Pele
    Chart ([Merge_metrics_chart]) when graphics are available, automatically
    falling back to Mermaid or Formation Tree text with a 1-line diagnostic note
    on any capability gap or Pele failure. *)

val cancel_active_memory_diagram : Executor_state.t -> unit

val execute_render_memory_diagram : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> request_id:int -> keeper:string -> event_identity:string -> kind:Masc_tui_store.Knowledge_state.memory_diagram_kind -> mode:Masc_tui_store.Knowledge_state.memory_diagram_mode -> theme_preset:Masc_tui_core.Theme.preset -> ko:bool -> tz_offset_sec:int -> now_unix:float -> max_width:int -> pele_timeout_s:float -> chart:Masc_tui_ui.Memory_lineage.multi_diagram -> unit
