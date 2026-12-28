(** The sections of a transcript, the rows they take, and how far it scrolls. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

val markdown_body_lines :
  theme:Theme.t ->
  width:int ->
  rail_present:bool ->
  prefix:string ->
  ?embeds:Markdown.embed list ->
  string ->
  Markdown.rendered_line list
(** Render chat message body through {!Markdown.render_lines} with the exact
    rail and prefix width subtraction used by [Keeper_history_rows]. *)

type stream_projection = {
  buf : Fleet_state.chat_stream_buffer;
  show_runtime_meta : string option;
  show_retry : string option;
  show_checkpoint : string option;
  show_protocol_warning : string option;
  show_thinking : bool;
  show_tools : bool;
  show_text : bool;
  show_attachments : bool;
  show_error : string option;
}

type pending_tx_projection = {
  tx : Drafts.pending_message;
  notice_only : bool;
}

type transcript_section =
  | Section_history of Wire_chat_history.chat_message list
  | Section_active_turn of Wire_keeper_turns.active_turn
  | Section_pending of pending_tx_projection list
  | Section_stream of stream_projection

val row_margin_cells : int
(** The rail and the mark in front of the text of a row. *)

val unsent_notice_lines :
  model:Model.t -> width:int -> pending_tx_projection -> string list
(** {!Drafts.unsent_notice} in full, one row a line. They stand under the
    message. With [notice_only] they stand alone, and the first of them leaves
    room at its right for the keys. *)

val project_transcript :
  model:Model.t -> keeper:string -> transcript_section list
(** Single-source-of-truth chronological transcript projection consumed
    identically by {!count_transcript_rows} and [Keeper_chat_view.render_chat_tab]:
    persisted history -> unpersisted pre-stream & active user txs -> active
    stream buffer -> queued / newer pending txs. *)

type viewport_geometry = {
  body_h : int;
  prose_w : int;
}

val keeper_content_rect_size : embedded:bool -> model:Model.t -> int * int
(** Exact [(content_w, content_h)] of the tab content rect inside
    [Keeper_dive.render_tabs_body] for both Dive ([embedded = false]) and
    [4 Keepers] Split [pane 1] ([embedded = true]). *)

val prose_width : content_w:int -> int
(** Width the chat transcript wraps at inside a content rect [content_w]
    cells wide: the whole rect, never below 16 cells. Row counting and
    [Keeper_chat_view.render_chat_tab] both use it, so scroll bounds match what
    is drawn. *)

val chat_viewport_geometry : model:Model.t -> viewport_geometry
(** Exact Keeper Dive chat transcript viewport height and prose column width
    matching [Chrome.compute_layout], [Layout.inset_body], [Card.draw], and
    [Keeper_chat_view.render_chat_tab]. *)

val count_transcript_rows : model:Model.t -> keeper:string -> width:int -> int
(** Exact rendered transcript row count (history + active/unpersisted stream +
    visible pending transmissions + inter-section blank separators) for
    [keeper] at prose column [width]. *)

val max_scroll_for_model : model:Model.t -> keeper:string -> int
(** Exact upper bound [max 0 (total_rows - body_h)] for [chat_scroll_offset]
    matching [Keeper_transcript_rows.draw_transcript_rows_arr]. *)

val max_scroll_for_model_in :
  embedded:bool -> model:Model.t -> keeper:string -> int
(** Parameterized {!max_scroll_for_model} for both Dive ([embedded = false])
    and [4 Keepers] Split [pane 1] ([embedded = true]). *)
