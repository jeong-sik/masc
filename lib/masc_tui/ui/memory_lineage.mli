(** Pure memory transition & connected-lineage chart builder.

    Captures a read-only neighbourhood within one Keeper's retained memory
    history. Edges come exclusively from persisted event endpoints, never claim
    similarity. Unconfirmed relations ([Relation_unavailable]) remain explicit
    and are never upgraded even when an observed body exists for the same
    memory identity.

    Pure module: zero terminal, filesystem, or [Unix] I/O. *)

type fact = {
  memory_id : string;
  claim : string option;
}

type event_kind =
  | Created
  | Reobserved
  | Revised
  | Absorbed
  | Retracted
  | Removed
  | Invalidated
  | Relation_unavailable

type event = {
  identity : string;
  recorded_at : float;
  revision : int;
  kind : event_kind;
  before : fact list;
  after : fact list;
  reason : string option;
}

type activity = {
  events : event list;
  limit : int;
  journal_lines : int;
  notes : string list;
}

(** A captured, read-only connected neighbourhood around one selected event. *)
type chart = private {
  selected : event;
  events : event list;
  facts : fact list;
  journal_lines : int;
  limit : int;
  notes : string list;
}

type t = chart

type snapshot = {
  fact : fact;
  revision : int;
  category : string;
  origin : string;
  first_seen : float;
  last_seen : float;
  activity_entries : int option;
}

type diagram =
  | Lineage of chart
  | Current_snapshot of snapshot

val equal_event_kind : event_kind -> event_kind -> bool

val select : event_id:string -> activity -> chart option
(** Returns [None] when [event_id] is absent from [activity.events]. Otherwise
    retains the exact connected component of observed memory identities in
    original persisted event order. *)

val kind_label : ko:bool -> event_kind -> string
(** Shared change icon and word for tables, SVG cards, graphs, and trees. *)

val fact_claim_text : ko:bool -> chart -> fact -> string
(** Resolve the observed claim body for [fact.memory_id] within [chart], or an
    explicit unreported marker when no non-empty claim was observed. *)

val fact_status : ko:bool -> chart -> fact -> string * string
(** Returns [(machine_status, localized_badge)] where [machine_status] is one of
    ["retained"], ["consumed"], or ["unconfirmed"]. *)

val dedup_notes : string list -> string list
(** Sanitize and deduplicate observation notes while preserving first-seen order. *)

val wrap_full_lines : max_cells:int -> string -> string list
(** Word- and grapheme-cluster-aware line wrapper preserving 100% of text
    without ellipsis truncation, measured via
    {!Masc_tui_term.Grapheme.display_width}. *)

val format_instant : ?tz_offset_sec:int -> now:float -> float -> string
(** Pure calendar formatter matching same-day ([HH:MM]), same-year
    ([MM-DD HH:MM]), and cross-year ([YYYY-MM-DD HH:MM]) precision without
    calling [Unix]. *)

val snapshot_lines :
  ?tz_offset_sec:int -> ko:bool -> ?now:float -> max_width:int -> snapshot -> string list

val snapshot_mermaid :
  ?tz_offset_sec:int -> ko:bool -> ?now:float -> snapshot -> string
(** A current fact is one node with no transition and no journal edges. *)

val transition_svg :
  ?tz_offset_sec:int ->
  ko:bool ->
  now:float ->
  palette:Masc_tui_term.Palette.t ->
  chart ->
  string
(** 3-stage Before -> Change/Reason -> After SVG card for the selected
    transition with full wrapped claims, fact IDs, optional reason box,
    deduplicated notes, and observed terminal palette colors (RFC-0515 §2.5). *)

val formation_graph_json :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  ?palette:Masc_tui_term.Palette.t ->
  ?keeper_name:string ->
  chart ->
  string
(** Structured JSON scene for Pele [Graph] mode covering the connected memory-ID
    neighbourhood, marking the selected change with [★] and [Relation_unavailable]
    edges as dashed. *)

val mermaid : ?tz_offset_sec:int -> ko:bool -> ?now:float -> chart -> string
(** Styled Mermaid [flowchart TD] covering the connected lineage neighbourhood
    with full wrapped claims, selected-change star, deduplicated notes, and
    dotted edges for [Relation_unavailable]. *)

val transition_mermaid :
  ?tz_offset_sec:int -> ko:bool -> ?now:float -> chart -> string
(** Palette-independent Mermaid fallback with the same single-transition scope
    as {!transition_svg}. Never expands the default focus view to connected
    history. *)

val sanitize_single_line : string -> string
(** Replace control newlines/tabs with spaces and strip terminal control bytes. *)

(** {1 Multi-Node Category, Merge Process, Metrics & World Graphs} *)

type derivation_link = {
  rule_id : string;
  premise_ids : string list;
}

type fact_basis =
  | Basis_observed
  | Basis_observed_board of {
      post_id : string;
      comment_id : string option;
    }
  | Basis_derived of derivation_link list

type category_fact = {
  memory_id : string;
  claim : string;
  category : string;
  origin : string;
  first_seen : float;
  last_seen : float;
  retrieved_count : int;
  basis : fact_basis;
  revised_from : string list;
  merged_from : string list;
}

type support_invalidation = {
  memory_id : string;
  claim : string;
  missing_premise_ids : string list;
}

type category_cluster = {
  category : string;
  pending_molt : bool;
  facts : category_fact list;
}

type category_edge_kind =
  | Edge_derives of string
  | Edge_revises
  | Edge_merges
  | Edge_invalidated_premise

type category_edge = {
  from_id : string;
  to_id : string;
  kind : category_edge_kind;
}

type category_graph = {
  keeper : string;
  revision : int;
  focus_id : string option;
  clusters : category_cluster list;
  invalidations : support_invalidation list;
  edges : category_edge list;
}

type merge_graph = {
  keeper : string;
  events : event list;
  facts : fact list;
  fact_categories : (string * string) list;
  selected_event_id : string option;
  journal_lines : int;
  limit : int;
  notes : string list;
}

type merge_chart_kind =
  | Chart_categories
  | Chart_merge_velocity

type category_metric = {
  category : string;
  observed : int;
  derived : int;
}

type revision_merge_bucket = {
  label : string;
  created : int;
  merged_or_revised : int;
  removed_or_invalidated : int;
}

type merge_metrics_chart = {
  keeper : string;
  kind : merge_chart_kind;
  categories : category_metric list;
  event_counts : (event_kind * int) list;
  buckets : revision_merge_bucket list;
}

type world_edge_kind =
  | World_supersedes
  | World_refines
  | World_contradicts
  | World_synthesizes_from

type world_claim_stage =
  | World_canonical
  | World_consolidated
  | World_working
  | World_crystallized
  | World_observed
  | World_stage_unknown of string

type world_claim_node = {
  claim_id : string;
  claim : string;
  category : string;
  scope : string;
  stage : world_claim_stage;
  supporting_keepers : string list;
  support_count : int;
  has_source_bound : bool;
}

type world_graph_edge = {
  from_id : string;
  to_id : string;
  kind : world_edge_kind;
  reason : string;
}

type world_graph = {
  claims : world_claim_node list;
  edges : world_graph_edge list;
  conflict_count : int;
}

type multi_diagram =
  | Single_lineage of chart
  | Category_graph of category_graph
  | Merge_pipeline of merge_graph
  | Merge_metrics_chart of merge_metrics_chart
  | World_graph of world_graph

val equal_world_edge_kind : world_edge_kind -> world_edge_kind -> bool
val world_edge_kind_of_string : string -> world_edge_kind option
val world_edge_kind_label : ko:bool -> world_edge_kind -> string

val equal_world_claim_stage : world_claim_stage -> world_claim_stage -> bool
val world_claim_stage_of_string : string -> world_claim_stage option
val world_claim_stage_to_string : world_claim_stage -> string

val build_category_graph :
  keeper:string ->
  revision:int ->
  ?focus_id:string ->
  ?pending_molt_categories:string list ->
  ?invalidations:support_invalidation list ->
  category_fact list ->
  category_graph
(** Build a multi-node category cluster and derivation/revision/merge graph
    across all ordinary facts of a Keeper. Edges are derived strictly from
    persisted [basis], [revised_from], [merged_from], and [invalidations]. *)

val build_merge_pipeline :
  keeper:string ->
  ?selected_event_id:string ->
  ?fact_categories:(string * string) list ->
  activity ->
  merge_graph
(** Build a full multi-event merge, consolidation, evolution, and retraction
    graph spanning every observed event in [activity]. *)

val build_merge_metrics_chart :
  keeper:string ->
  kind:merge_chart_kind ->
  facts:category_fact list ->
  activity:activity option ->
  merge_metrics_chart
(** Aggregate category observed/derived counts, event-kind totals, and
    chronological per-revision consolidation buckets for Pele [Chart] mode. *)

val build_world_graph :
  claims:world_claim_node list ->
  edges:world_graph_edge list ->
  world_graph
(** Build a cross-Keeper World Memory synthesis and conflict graph, retaining
    only edges whose endpoints exist in [claims]. *)

val category_graph_json :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  ?palette:Masc_tui_term.Palette.t ->
  category_graph ->
  string
(** Pele [Graph] JSON with compound category clusters, fact cards, and typed
    derivation/revision/merge/invalidation edges. *)

val merge_pipeline_json :
  ?tz_offset_sec:int ->
  ko:bool ->
  ?now:float ->
  ?palette:Masc_tui_term.Palette.t ->
  merge_graph ->
  string
(** Pele [Graph] JSON covering the complete multi-event merge pipeline. *)

val world_graph_json :
  ko:bool ->
  ?palette:Masc_tui_term.Palette.t ->
  world_graph ->
  string
(** Pele [Graph] JSON for World Memory category clusters, Keeper-attributed
    claims, and typed MVCC edges. *)

val merge_metrics_chart_json : ko:bool -> merge_metrics_chart -> string
(** Pele [Chart] JSON ([bar] chart) for category breakdowns or per-revision
    merge/consolidation velocity. *)

val category_mermaid : ko:bool -> category_graph -> string
(** Adaptive-Mermaid-safe [flowchart TD] grouping facts into category
    [subgraph] boxes and connecting cross-category links at cluster boundaries
    so {!Mermaid.render_adaptive} always lays out cleanly. *)

val merge_pipeline_mermaid :
  ?tz_offset_sec:int -> ko:bool -> ?now:float -> merge_graph -> string
(** Layered [flowchart TD] covering all events and facts in [merge_graph]. *)

val world_graph_mermaid : ko:bool -> world_graph -> string
(** Layered [flowchart TD] for World Memory claims and typed MVCC edges. *)

val multi_mermaid :
  ?tz_offset_sec:int -> ko:bool -> ?now:float -> multi_diagram -> string
(** Exhaustive Mermaid renderer for all {!multi_diagram} variants. *)
