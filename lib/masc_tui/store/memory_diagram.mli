(** Pure adapter from {!Masc_tui_protocol.Wire_knowledge} memory activity and
    facts into {!Masc_tui_ui.Memory_lineage.chart}, PNG IHDR dimension parser,
    pure Mermaid/Tree fallback renderers, and exact diagram layout geometry
    shared by store scroll bounds, [Memory_explorer], and [App] graphics
    placement.

    Pure module: zero terminal, filesystem, or Eio I/O. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

val min_graphic_cols : int
(** Minimum diagram body width in terminal cells required to place Kitty/iTerm2
    pixel graphics ([12]). Narrower viewports fall back cleanly to text. *)

val min_graphic_rows : int
(** Minimum diagram body height in terminal rows required to place Kitty/iTerm2
    pixel graphics ([4]). Shorter viewports fall back cleanly to text. *)

val lineage_kind_of_wire :
  Wire_knowledge.memory_activity_kind -> Memory_lineage.event_kind
(** Exhaustive mapping of all 8 wire activity kinds into {!Memory_lineage}.
    [Activity_relation_unavailable] always stays [Relation_unavailable] and is
    never promoted. *)

val chart_of_activity :
  keeper:string ->
  activity:Wire_knowledge.keeper_memory_activity ->
  facts:Wire_knowledge.keeper_memory_facts option ->
  selected:Wire_knowledge.memory_activity_event ->
  Memory_lineage.chart option
(** Convert a Keeper's wire activity log, optional ordinary memory facts
    snapshot (used strictly to resolve unreported claim text when [facts.keeper]
    matches [keeper]), and [selected] event into a read-only connected
    {!Memory_lineage.chart}. Returns [None] when [activity.keeper <> keeper] or
    [selected.identity] is absent from [activity.events]. *)

val snapshot_of_ordinary_fact :
  revision:int ->
  activity:Wire_knowledge.keeper_memory_activity option ->
  Wire_knowledge.keeper_ordinary_fact ->
  Memory_lineage.snapshot
(** Observe the selected ordinary fact and the available activity count. *)

val category_graph_of_facts :
  keeper:string ->
  facts:Wire_knowledge.keeper_memory_facts ->
  ?internals:Wire_knowledge.memory_os_internals ->
  ?focus_id:string ->
  unit ->
  Memory_lineage.category_graph option
(** Build a multi-node {!Memory_lineage.category_graph} across all ordinary
    facts of [keeper], preserving [pending_molt_categories], [basis],
    [revised_from], [merged_from], and [support_invalidations]. Returns [None]
    when [facts.keeper <> keeper] or no ordinary facts are present. *)

val merge_pipeline_of_activity :
  keeper:string ->
  activity:Wire_knowledge.keeper_memory_activity ->
  ?facts:Wire_knowledge.keeper_memory_facts ->
  ?selected_event_id:string ->
  unit ->
  Memory_lineage.merge_graph option
(** Build a multi-event {!Memory_lineage.merge_graph} across all events of
    [activity], enriching claim text and category tags from [facts] when
    [facts.keeper = keeper]. Returns [None] when [activity.keeper <> keeper] or
    [activity.events] is empty. *)

val merge_metrics_of_keeper :
  keeper:string ->
  kind:Memory_lineage.merge_chart_kind ->
  facts:Wire_knowledge.keeper_memory_facts option ->
  activity:Wire_knowledge.keeper_memory_activity option ->
  Memory_lineage.merge_metrics_chart option
(** Aggregate category counts and per-revision consolidation velocity for Pele
    [Chart] rendering. Returns [None] when neither ordinary facts nor activity
    events exist for [keeper]. *)

val world_graph_of_world_memory :
  Wire_knowledge.world_memory -> Memory_lineage.world_graph option
(** Convert a workspace {!Wire_knowledge.world_memory} snapshot into a
    multi-node {!Memory_lineage.world_graph} with typed MVCC edges. Returns
    [None] when [world_memory.claims] is empty. *)

val category_buckets_of_facts :
  keeper:string ->
  facts:Wire_knowledge.keeper_memory_facts ->
  ?internals:Wire_knowledge.memory_os_internals ->
  unit ->
  Memory_charts.category_bucket list
(** Aggregate observed/derived counts and pending-molt flags per category for
    {!Memory_charts.draw_category_distribution}. *)

val merge_counts_of_activity :
  Wire_knowledge.keeper_memory_activity -> Memory_charts.merge_activity_counts
(** Fold all 8 activity event kinds into {!Memory_charts.merge_activity_counts}
    for {!Memory_charts.draw_merge_breakdown}. *)

val merge_velocity_of_activity :
  window:Knowledge_store.memory_diff_window ->
  Wire_knowledge.keeper_memory_activity ->
  Memory_flow.merge_velocity_input
(** Group observed Librarian merge/revision vs retraction/invalidation events
    by revision for {!Memory_flow.draw_merge_velocity}. *)

val find_latest_event_for_fact :
  memory_id:string ->
  Wire_knowledge.keeper_memory_activity ->
  Wire_knowledge.memory_activity_event option
(** Find the latest event in [activity.events] whose [before] or [after]
    endpoints reference [memory_id], ordered by [(recorded_at_unix, revision)]. *)

val parse_png_dimensions : string -> (int * int) option
(** Safely extract [(width_px, height_px)] from PNG bytes by validating the
    exact 8-byte PNG signature, an [IHDR] chunk of exact length [13], complete
    33-byte header + IHDR data + CRC presence, and strictly positive 31-bit
    PNG dimensions. *)

val mermaid_source :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  kind:Knowledge_store.memory_diagram_kind ->
  Memory_lineage.diagram ->
  string
(** Generate Mermaid source for [kind]: {!Memory_lineage.transition_mermaid}
    for [Diagram_pele_card] or {!Memory_lineage.mermaid} for
    [Diagram_formation_tree]. *)

val render_mermaid_fallback :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  max_width:int ->
  kind:Knowledge_store.memory_diagram_kind ->
  Memory_lineage.diagram ->
  string list * string option
(** Render [chart] via {!Mermaid.render_adaptive} bounded to [max_width]
    (automatically retrying horizontal [LR]/[RL] flowcharts as [TD] on
    [Too_wide]). If Mermaid cannot render a current snapshot, show its fact and
    metadata at the available width. For a lineage diagram, return its wrapped
    Mermaid source and diagnostic. *)

val render_tree_lines :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  ?keeper_name:string ->
  max_width:int ->
  Memory_lineage.diagram ->
  Memory_tree.line list
(** Render [chart] into semantic {!Memory_tree.line} rows bounded by
    [max_width]. *)

val copy_source_of_chart :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  ?keeper_name:string ->
  max_width:int ->
  kind:Knowledge_store.memory_diagram_kind ->
  mode:Knowledge_store.memory_diagram_mode ->
  Memory_lineage.diagram ->
  string
(** Build the plain-text clipboard payload ([y]) for the active diagram
    (Mermaid source or rendered formation tree text). *)

val active_memory_keeper : Model.t -> string option
(** Resolve the Keeper currently in scope for a Memory diagram across all
    keeper-scoped Memory surfaces and subviews ([3 -> 기억], [4 -> Keeper -> 기억]
    dive, and [4 Keepers] on the Memory tab at any non-Micro width including
    compact [< 104] cols), derived directly from {!active_memory_content_rect}.
    Returns [None] on too-small/Micro viewports, open overlays, or non-memory
    surfaces. *)

val active_diagram : Model.t -> Knowledge_store.memory_diagram_state option
(** Return [Some d] iff [m.knowledge.memory_diagram] is open and strictly
    matches the visibly rendered {!active_memory_keeper} (never hijacking keys
    when the Memory Explorer surface is hidden). *)

val active_memory_scope_rect : Model.t -> (string option * Rect.t) option
(** Exact terminal-grid screen [Rect.t] passed to
    [Memory_explorer.render_memory_diagram] for the active Memory surface,
    returning [Some (Some keeper, rect)] for Keeper-scoped Memory surfaces and
    [Some (None, rect)] for World Memory ([3 Knowledge > Memory] when
    [memory_diff_keeper = None]). Returns [None] on too-small/Micro viewports,
    open overlays, or non-memory surfaces. *)

val active_memory_content_rect : Model.t -> (string * Rect.t) option
(** Keeper-scoped projection of {!active_memory_scope_rect}. Returns [None] on
    World Memory scope, too-small/Micro viewports, open overlays, or non-memory
    surfaces. *)

val can_render_png_in_rect :
  content_rect:Rect.t -> Knowledge_store.memory_diagram_state -> bool
(** [true] iff [d] holds [Diagram_pele_png] in [Diagram_mode_auto] and the
    diagram body area below the 1-row header is at least
    [min_graphic_cols x min_graphic_rows]. *)

val diagram_body_rect :
  content_rect:Rect.t ->
  Knowledge_store.memory_diagram_state ->
  Rect.t * bool
(** Compute [(body_rect, has_note_row)] inside [content_rect], reserving 1 row
    for the diagram header and an optional 1 row for any note banner. Shared as
    a single SSOT by [Memory_explorer], [Update_nav], and [App]. *)

val active_diagram_body_rect : Model.t -> Rect.t option
(** Exact terminal-grid [Rect.t] of the currently open diagram's inner body
    area, or [None] when no scoped diagram is visibly rendered. *)
