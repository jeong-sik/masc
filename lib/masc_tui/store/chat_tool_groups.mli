(** Groups of tool calls a transcript folds together, and their details. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

type tool_detail_section =
  | Tool_section_label of { text : Say.t; tone : Theme.status_token option }
  | Tool_section_payload of { raw : string; tools_mode : Slash.tools_mode }
  | Tool_section_notice of { text : Say.t; tone : Theme.status_token option }

val project_tool_details :
  tools_mode:Slash.tools_mode ->
  args:string option ->
  inline_result:string option ->
  execution_id:string option ->
  tool_running:bool ->
  keeper_state:Keeper_context_store.keeper_state ->
  tool_detail_section list
(** The body rows of an expanded tool card (Args +
    hydrated or inline Result + honest loading/pending/unavailable status +
    multi-page byte progress). [Keeper_history_rows] draws them and
    [Chat_transcript] counts them. *)

type delegate_kind =
  | Delegate_invoke
  | Delegate_status
  | Delegate_cancel

type delegate_summary = {
  kind : delegate_kind;
  target_keeper : string option;
  target_keepers : string list;
  operation_count : int;
  prompt_preview : string option;
  operation_id : string option;
  artifact_count : int;
}

val extract_delegate_summary :
  tool_name:string -> raw_json:string -> delegate_summary option
(** Secret-scrubbed Keeper Delegate extractor covering [masc_keeper_delegate],
    [masc_keeper_delegate_status], [masc_keeper_delegate_status_many], and
    [masc_keeper_delegate_cancel]. *)

val summarize_tool_histogram :
  lang:Say.lang -> ?max_unique:int -> (string * string) list -> string
(** Compact tool frequency histogram (e.g. ["Read ×2 · 위임(@worker-alpha)"]). *)

type 'a tool_group = Single of 'a | Grouped of 'a * 'a list

val tools_mode : Model.t -> Slash.tools_mode
val history_tool_groups :
  tools_mode:Slash.tools_mode ->
  Wire_chat_history.chat_message list ->
  Wire_chat_history.chat_message tool_group list
val stream_tool_groups :
  tools_mode:Slash.tools_mode ->
  Fleet_state.active_tool_call list ->
  Fleet_state.active_tool_call tool_group list

(** Open work of a running turn as the chat draws it: one activity, or the
    calls that run at once: a batch agent core planned, with its planned size,
    or the overlapping calls of a client that sends them one by one, with how
    many run now. *)
type progress_piece =
  | Progress_single of Wire_keeper_turns.turn_open_activity
  | Progress_batch of { size : int; members : Wire_keeper_turns.turn_open_activity list }

val progress_pieces : Wire_keeper_turns.turn_open_activity list -> progress_piece list

val count_history_thinking_rows : theme:Masc_tui_core.Theme.t -> mode:Fleet_state.thinking_display -> width:int -> Masc_tui_protocol.Wire_chat_history.history_thinking option -> int

val count_tool_detail_rows : theme:Masc_tui_core.Theme.t -> width:int -> tool_detail_section list -> int

val progress_row_count : Masc_tui_protocol.Wire_keeper_turns.active_turn -> int
