(** The JSON array of messages, and the transcript of one turn.

    [to_json_array] renders messages as a JSON array through
    [Keeper_chat_projection.message_to_json]. It looks up the trace block of a
    message by its turn ([trace_block_for_turn]) and sets [expired] on the
    audio clip of a message. Internal input-binding rows remain stored and
    readable for idempotency, but are omitted from this presentation array.
    Physical page cursors belong to the caller and are not recalculated here.
    A [turn_transcript] holds the user rows and the assistant rows of one turn;
    [transcript_of_messages] and [turn_transcript_to_json] are those of
    [Keeper_chat_projection].
    [load_turn_transcript_result] reads the transcript of a turn page by page.
    Row identity and typed-field decoding share the original parsed JSON
    value. Invalid rows make the read an [Error].
    It scans the pages twice, from the same first page: once
    for the rows of the turn and once for the user rows that belong to it.
    [Keeper_chat_store] includes this module. *)
open Keeper_chat_types

val conversation_rows : chat_message list -> chat_message list
(** Every row but those in an internal transcript slot, in order. *)

val to_json_array :
  ?base_dir:string ->
  ?tool_made_attachments:(Ids.Execution_id.t -> Agent_core_sha256.t list) ->
  ?trace_block_by_turn_ref:(Ids.Turn_ref.t -> chat_block option) ->
  ?omit_stream_contract:bool ->
  chat_message list ->
  Yojson.Safe.t

type turn_transcript = Keeper_chat_projection.turn_transcript = {
  user : chat_message list;
  assistant : chat_message list;
}

val transcript_of_messages :
  chat_message list -> turn_ref:Ids.Turn_ref.t -> turn_transcript

val turn_transcript_to_json :
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  turn_transcript ->
  Yojson.Safe.t

val load_turn_replies_result :
  base_dir:string ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  (chat_message list, Keeper_chat_history_page.error) result
(** Redacted assistant rows of the exact turn, in one pass. A unique,
    canonical reference to another turn excludes a row before its content
    is decoded. Ambiguous row identities and unreadable input still fail. *)

val load_turn_transcript_result :
  base_dir:string ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  (turn_transcript, Keeper_chat_history_page.error) result
