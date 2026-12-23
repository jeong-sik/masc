(** The JSON line of one chat row: writing a row, the ids it gets, and reading
    its lifecycle fields back.

    [encode_line] writes a row as one JSON line. A row that comes without a
    [message_id] gets one from [mint_message_id], which joins the timestamp in
    microseconds to a counter ([message_id_counter]) that counts up in this
    process.
    [validate_row_fields] returns [Error] naming the first field of a stored
    row that the store does not know.
    [parse_stream_lifecycle] and [parse_approval_lifecycle] read the
    [stream_lifecycle] and [approval_lifecycle] fields of a stored row. A
    value that does not decode is reported through
    [report_persistence_read_drop] and read as [None].
    [Keeper_chat_store] includes this module. *)
open Keeper_chat_types

val parse_stream_lifecycle :
  path:string ->
  Yojson.Safe.t ->
  stream_lifecycle_event list option

val parse_approval_lifecycle :
  path:string ->
  Yojson.Safe.t ->
  approval_lifecycle option

val nonblank_string_of_json : Yojson.Safe.t option -> string option
(** The text of a field that is present, is a string and is not only
    whitespace. The text is returned as stored. *)

val mint_message_id : ts:float -> string

val validate_row_fields : (string * 'a) list -> (unit, string) result

val encode_line :
  role:Role.t ->
  content:string ->
  ts:float ->
  ?message_id:string ->
  ?attachments:attachment list ->
  ?tool_call_id:string ->
  ?execution_id:Ids.Execution_id.t ->
  ?tool_call_name:string ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?external_message_id:string ->
  ?workspace_id:string ->
  ?sender_workspace_id:string ->
  ?dashboard_sender:Authz_types.User_id.t ->
  ?speaker:speaker ->
  ?audio:audio_clip ->
  ?blocks:chat_block list ->
  ?mentions:Keeper_identity.Keeper_id.t list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?reply_capture:Keeper_reply_capture.availability ->
  ?failure_kind:Keeper_request_failure.Failure_kind.t ->
  ?stream_lifecycle:stream_lifecycle_event list ->
  ?approval_lifecycle:approval_lifecycle ->
  ?provenance:Keeper_chat_delivery_identity.delivery_provenance ->
  ?disposition:disposition ->
  ?passive_quote:passive_quote ->
  unit -> string

val reaction_of_json : Yojson.Safe.t -> (reaction, string) result
(** The ["disposition"] object of a reaction row. Exactly [kind]
    ["reaction"], a nonblank [emoji] and a nonblank [message_id]; anything else
    is [Error]. *)

val check_reaction : reaction -> (unit, string) result
(** The rule {!reaction_of_json} reads by, for a writer to apply before it
    appends. *)

val passive_quote_of_json : Yojson.Safe.t -> (passive_quote, string) result

val check_passive_quote : passive_quote -> (unit, string) result
(** The rule {!passive_quote_of_json} reads by, for a writer to apply before it
    appends: a row the strict reader refuses must not reach the file. *)
(** The ["passive_quote"] field of a row. Exactly [through_row_id],
    [earlier_row_ids] and a non-negative [omitted_older], with nonblank row
    ids that do not repeat; anything else is [Error]. *)
