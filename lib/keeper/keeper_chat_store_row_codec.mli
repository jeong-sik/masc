(** The JSON line of one chat row: writing a row, the ids it gets, and the names
    a stored row may have.

    [encode_line] writes a row as one JSON line. A row that comes without a
    [message_id] gets one from [mint_message_id], which joins the timestamp in
    microseconds to a counter ([message_id_counter]) that counts up in this
    process.
    [validate_row_fields] returns [Error] naming the first field of a stored
    row that the store does not know.
    [Keeper_chat_store] includes this module. *)
open Keeper_chat_types

val mint_message_id : ts:float -> string

val validate_row_fields : (string * 'a) list -> (unit, string) result

val slack_bot_id_of_surface :
  Yojson.Safe.t -> (Authz_types.Slack_bot_id.t option, string) result
(** Chat-only provenance on a Slack message. It does not change the
    location in {!Surface_ref.t} or the speaker's member ID. *)

val check_slack_bot :
  role:Role.t option -> surface:Surface_ref.t option -> speaker:speaker option ->
  external_message_id:string option -> Authz_types.Slack_bot_id.t option -> (unit, string) result
(** Bot evidence belongs only to an external Slack user message. *)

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
  ?slack_bot_id:Authz_types.Slack_bot_id.t ->
  ?slack_secondary_content:bool ->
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
