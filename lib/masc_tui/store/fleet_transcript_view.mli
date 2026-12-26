(** How a Keeper's transcript is shown: display modes, scroll, turn records, cut replies, and document pages. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val cycle_origin_mode : Fleet_state.t -> Fleet_state.t
val set_tools_mode : Slash.tools_mode -> Fleet_state.t -> Fleet_state.t
val cycle_tools_mode : Fleet_state.t -> Fleet_state.t
val cycle_thinking_mode : Fleet_state.t -> Fleet_state.t
val toggle_turn_details : Fleet_state.t -> Fleet_state.t
val move_chat_scroll : ?max_scroll:int -> delta:int -> Fleet_state.t -> Fleet_state.t
val reset_chat_scroll : Fleet_state.t -> Fleet_state.t

val mark_stale_all : Fleet_state.t -> Fleet_state.t
(** Every answer of a read may be old. The fleet's reading stays as it is: no
    read asks for it ({!Fleet_turns.mark_fleet_reading_stale}). *)

val turn_records_for :
  keeper:string -> Fleet_state.t -> Wire_turn_context_fill.keeper_turn_records Observed.t
(** [Unreported] when the keeper's turn records were never read. *)

val set_turn_records :
  keeper:string -> Wire_turn_context_fill.keeper_turn_records Observed.t -> Fleet_state.t -> Fleet_state.t

val cut_reply_for :
  keeper:string -> operation_id:string -> Fleet_state.t -> Cut_reply.t Observed.t
(** [Unreported] when the operation's journal was never read. *)

val set_cut_reply :
  keeper:string -> operation_id:string -> Cut_reply.t Observed.t -> Fleet_state.t -> Fleet_state.t

val cut_reply_rows : keeper:string -> Fleet_state.t -> (string * string) list
(** [(row id, operation_id)] of each failure row in [keeper]'s loaded history
    that stands for a cut reply: the first failure row of its operation, when
    no assistant row of that operation is in the history. An assistant row of
    an operation is its delivered reply, and a failure settled after it is
    not a cut. *)

val cut_replies_by_row : keeper:string -> Fleet_state.t -> string Fleet_state.String_map.t
(** The rebuilt text to draw under each {!cut_reply_rows} row, keyed by the
    row id: only rows whose journal was read to the end and left text. *)

val mark_chat_history_failed :
  keeper:string -> failure:Observed.failure -> Fleet_state.t -> Fleet_state.t
val mark_chat_history_stale : keeper:string -> Fleet_state.t -> Fleet_state.t

val document_page_in_map : url:string -> int Fleet_state.String_map.t -> int
(** Active 1-based page for [url] in a [document_pages] map (default [1]). *)

val document_page_for : url:string -> Fleet_state.t -> int
(** Active 1-based page for [url] in [t.document_pages] (default [1]). *)

val set_document_page : url:string -> page:int -> Fleet_state.t -> Fleet_state.t
(** Set the active 1-based page for [url] (clamped to at least [1]; page [1]
    removes the entry so the map stays compact). *)

val equal_document_pages : int Fleet_state.String_map.t -> int Fleet_state.String_map.t -> bool
