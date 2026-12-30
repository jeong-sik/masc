(** The readers of a transcript file: from its last row back, a page of it, or
    all of it.

    [open_transcript] notes where the file stands and [fold_back] hands its
    rows to [f], the last one first, until [f] stops. [find_back] is the newest
    row that answers a question. A reader whose answer lies near the end reads
    that far and no more. [continues] says that what was read of an earlier
    opening still holds.
    [load_all] returns every valid row in source order and leaves out one that
    does not decode. A missing file is empty.
    [load_all_using] hands the rows of the file to a parser.
    [load_all_result] (every message) and
    [load_captured_result] (the captured rows that [select] picks) are built on
    it: an unreadable row or an incomplete final row is a [strict_decode_error],
    never a shorter history.
    [load_result] returns the window of [load] from the strict reader,
    [load_selected_result] the window of the rows [select] picks, and
    [load_history_page_result] returns a [history_page] in file append order
    with the cursor of the next page, and [load_placed_page_result] the same
    rows with the byte each starts at.
    [select] and the parser run on a worker with the read, so they may ask only
    about the row. [fold_back]'s [f] and [on_unreadable] run in the
    caller's fiber. Without [on_unreadable] the read skips dropped rows.
    [purge_transcript] is
    {!Keeper_chat_store_transcript_index.purge_indexed_transcript}.
    [Keeper_chat_store] includes this module. *)
open Keeper_chat_types
open Keeper_chat_store_line_decode
open Keeper_chat_store_transcript_rows

val purge_transcript : string -> remove:(string -> 'a) -> 'a

type transcript = private
  { path : string
  ; first_row : string
  ; rows_end : int
  ; redaction : Keeper_secret_redaction.t
  }

val open_transcript :
  base_dir:string -> keeper_name:string -> (transcript option, string) result

val continues : transcript -> earlier:transcript -> bool

val fold_back :
  ?from:int ->
  ?on_unreadable:('acc -> at:int -> ('acc, 'stop) Private_jsonl_scan.step) ->
  transcript ->
  init:'acc ->
  f:('acc -> at:int -> chat_message -> ('acc, 'stop) Private_jsonl_scan.step) ->
  (('acc, 'stop) Private_jsonl_scan.folded, string) result

val find_back :
  base_dir:string -> keeper_name:string -> (chat_message -> 'a option) ->
  ('a option, string) result

val load_all :
  base_dir:string -> keeper_name:string -> chat_message list

val load_all_or_read_error :
  base_dir:string -> keeper_name:string -> (chat_message list, string) result
(** The rows [load_all] returns, or [Error] when the file is there and could not
    be read, which [load_all] shows as an empty transcript. *)

val load_captured_result : select:(chat_message -> bool) -> base_dir:string -> keeper_name:string ->
  (captured_row list, strict_decode_error) result

val load_captured_with_source_result :
  select:(chat_message -> bool) -> base_dir:string -> keeper_name:string ->
  (captured_row list * Keeper_chat_history_page.source option, strict_decode_error) result

val load_for_audit :
  base_dir:string -> keeper_name:string ->
  (chat_message list * (string * string) option, strict_decode_error) result
(** All readable complete rows and, if a row was rejected, its first
    location and the file fingerprint from that same read. Incomplete tails
    and file-level errors refuse the read. Only for non-mutating comparisons. *)

val load_all_result :
  base_dir:string -> keeper_name:string ->
  (chat_message list, strict_decode_error) result

type history_page =
  { history_messages : chat_message list
  ; next_cursor : Keeper_chat_history_page.cursor option
  }

val project_history_page_result :
  base_dir:string -> keeper_name:string -> Keeper_chat_history_page.page ->
  (history_page, Keeper_chat_history_page.error) result

val load_selected_result :
  select:(at:int -> chat_message -> bool) -> base_dir:string -> keeper_name:string ->
  (chat_message list, Keeper_chat_history_page.error) result

val load_result :
  base_dir:string -> keeper_name:string ->
  (chat_message list, Keeper_chat_history_page.error) result

val is_unaddressed_broadcast : chat_message -> bool

val load_history_page_result :
  base_dir:string -> keeper_name:string ->
  ?cursor:Keeper_chat_history_page.cursor -> ?max_total:int -> unit ->
  (history_page, Keeper_chat_history_page.error) result

val load_placed_page_result :
  base_dir:string -> keeper_name:string ->
  ?cursor:Keeper_chat_history_page.cursor -> ?max_total:int -> unit ->
  ((int * chat_message) list * Keeper_chat_history_page.cursor option,
   Keeper_chat_history_page.error) result
