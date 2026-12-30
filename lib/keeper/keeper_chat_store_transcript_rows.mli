(** The rows of a transcript: the two row readers and the captured row.

    [parse_transcript_row] reads one line to a redacted message, and is [None]
    for a blank line and for one that does not decode, which it reports.
    [parse_transcript_row_strict] reads it to a message, a blank or an
    unreadable error at a [transcript_position].
    [parse_transcript_rows] reads the text of many rows the first way and
    [parse_transcript_rows_result] the second way, as an [Error] at the first
    unreadable row.
    A [captured_row] keeps the original line of a row, its redacted projection
    and the message read from it. [parse_transcript_captures_result] reads rows
    into the captured rows that [select] picks. [captured_row_to_json] stores
    one and [captured_row_of_json] restores it; the restore refuses a
    projection that changed more than the redacted fields.
    [Keeper_chat_store] includes this module. *)
open Keeper_chat_types
open Keeper_chat_store_line_decode

type transcript_position = Line_number of int | Byte_offset of int

val parse_transcript_json_strict :
  path:string ->
  redaction:Keeper_secret_redaction.t ->
  position:transcript_position ->
  Yojson.Safe.t ->
  [ `Message of chat_message | `Unreadable of strict_decode_error ]
(** Strict decoding and redaction of the original parsed row. A caller that
    also checks row identity can share that exact tree without parsing its
    text again. Errors retain the supplied source position. *)

val parse_transcript_row_strict :
  path:string ->
  redaction:Keeper_secret_redaction.t ->
  position:transcript_position ->
  string ->
  [> `Blank
   | `Message of chat_message
   | `Unreadable of strict_decode_error ]

val parse_transcript_row :
  path:string ->
  redaction:Keeper_secret_redaction.t ->
  string -> [ `Blank | `Unreadable | `Message of chat_message ]

val parse_transcript_rows :
  path:string ->
  redaction:Keeper_secret_redaction.t ->
  string -> chat_message list

type captured_row = { raw_line : string; projected_line : string; captured_message : chat_message }

val captured_row_message : captured_row -> chat_message

val captured_row_to_json : captured_row -> Yojson.Safe.t

val captured_row_of_json : Yojson.Safe.t -> (captured_row, string) result

val parse_transcript_captures_result :
  select:(chat_message -> bool) ->
  path:string ->
  redaction:Keeper_secret_redaction.t ->
  string ->
  (captured_row list,
   strict_decode_error)
  result

val parse_audit_rows :
  on_invalid:(strict_decode_error -> unit) ->
  path:string -> redaction:Keeper_secret_redaction.t -> string ->
  (chat_message list, strict_decode_error) result

val parse_transcript_rows_result :
  path:string ->
  redaction:Keeper_secret_redaction.t ->
  string ->
  (chat_message list,
   strict_decode_error)
  result
