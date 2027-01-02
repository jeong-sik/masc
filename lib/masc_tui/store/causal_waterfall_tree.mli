(** Pure, deterministic, cycle-safe causal waterfall tree projection for TUI
    rendering and scroll-limit calculation.

    Never implies or counts hidden Person Keepers; preserves the fixed
    count-independent [scope_notice], explicit [GAP] markers ([MISSING] vs
    [UNREADABLE]), and explicit [truncated] status. *)

open Masc_tui_core
open Masc_tui_protocol

type connector =
  | Pipe
  | Space
  | Tee
  | Corner

type row_kind =
  | Node_row of {
      node : Wire_causal_waterfall.node;
      is_root : bool;
    }
  | Cycle_ref of {
      target_id : string;
      target_keeper : string option;
    }
  | Shared_ref of {
      target_id : string;
      target_keeper : string option;
    }

type tree_row = {
  depth : int;
  connectors : connector list;
  incoming_edge : Wire_causal_waterfall.edge_kind option;
  kind : row_kind;
}

type rendered_tree = {
  scope_notice : string;
  truncated : bool;
  root_id : string;
  rows : tree_row list;
}

val build : Wire_causal_waterfall.waterfall -> rendered_tree
(** Build a deterministic, cycle-safe indented tree from a decoded causal
    waterfall. Handles pure trees, upstream ancestors of [root_id], DAG
    diamonds, and cycles without infinite recursion. *)

val row_count : Wire_causal_waterfall.waterfall -> int
(** Exact number of flattened tree rows for scroll-limit clamping. *)

val header_rows : Wire_causal_waterfall.waterfall -> int
(** Fixed number of non-scrolling header rows drawn above the tree viewport
    (summary line, privacy [scope_notice] banner, optional [truncated] banner,
    and hairline divider). Shared between scroll limits and the renderer. *)

val node_kind_tag : Wire_causal_waterfall.node_kind -> string
val edge_kind_label : Wire_causal_waterfall.edge_kind -> Say.t
val gap_reason_label : Wire_causal_waterfall.gap_reason -> Say.t

val format_connectors : ?ascii:bool -> connector list -> string
(** Render tree connectors strictly via {!Glyph.to_utf8} or
    {!Glyph.to_ascii_fallback}. *)

val format_row_text : ?ascii:bool -> lang:Say.lang -> tree_row -> string
(** Render one flattened tree row as a sanitized single-line string suitable
    for {!Grapheme.truncate_to_width} clamping. *)

val row_tone : row_kind -> Theme.status_token option
(** Semantic {!Theme.status_token} for a causal tree row, or [None] when
    plain/whisper styling applies. *)
