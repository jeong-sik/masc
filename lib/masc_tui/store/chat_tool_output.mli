(** Lines a tool call's output takes in a transcript. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_ui

val rewrite_masc_links_for_markdown : string -> string

val wrap_plain_lines : width:int -> string -> string list
(** Word-boundary wrapping for literal diagnostics and payloads. *)

val wrap_prefixed_lines : width:int -> prefix:string -> string -> string list
(** Sanitize controls and wrap a prefixed payload while retaining its indentation. *)

val tool_output_display_lines :
  theme:Theme.t -> tools_mode:Slash.tools_mode -> width:int -> string ->
  Markdown.rendered_line list * int
(** [(shown_lines, hidden_count)] for a tool output payload using
    {!Json_tree.flatten} or a literal rendering. Blob references with a
    declared Markdown preview also render the preview. The cap is 12 lines
    (depth 3) in [Tools_results] and 200 lines (depth 6) in [Tools_full]. *)

val thinking_body_lines :
  theme:Theme.t -> width:int -> string -> Markdown.rendered_line list
(** Wrapped reasoning body shared by paint and scroll geometry. *)

val flattened_tool_call_lines :
  Keeper_context_store.keeper_state ->
  Wire_keeper_tool_calls.tool_call_entry ->
  Masc_tui_ui.Json_tree.line list
(** Cached unfolded + secret-scrubbed + flattened {!Masc_tui_ui.Json_tree.line}
    rows for the selected tool call, shared between scroll clamping and frame
    rendering so large tool payloads are not re-parsed on every keypress or
    frame. *)
