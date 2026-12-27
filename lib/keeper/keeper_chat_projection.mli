(** Chat projections for persisted rows and HTTP responses. Audio expiry and
    trace lookup are resolved by the caller; when [base_dir] is supplied,
    connector location names are enriched from {!Keeper_connector_names}. *)

open Keeper_chat_types

type connector_location = {
  server_name : string option;
  channel_name : string option;
}
(** Optional sanitized display names for a connector surface.
    [server_name] holds the guild / workspace / Telegram group title;
    [channel_name] holds the channel name. Each field is [None] when unknown
    or empty after stripping control characters — never synthesized from IDs. *)

val resolve_connector_location :
  ?base_dir:string -> Surface_ref.t -> connector_location
(** Resolve sanitized connector location names from stored surface metadata
    first, falling back to {!Keeper_connector_names.recall} when [base_dir] is
    supplied. Non-connector surfaces yield [{ server_name = None; channel_name = None }]. *)

val surface_to_projected_json :
  ?base_dir:string -> Surface_ref.t -> Yojson.Safe.t
(** Serialize [Surface_ref.t] for HTTP read projections with optional sanitized
    [server_name] and [channel_name] fields. Persisted JSONL rows continue to
    use {!Surface_ref.to_json} unchanged. *)

val speaker_fields : speaker option -> (string * Yojson.Safe.t) list
val audio_fields : audio_clip option -> (string * Yojson.Safe.t) list
val blocks_fields : chat_block list option -> (string * Yojson.Safe.t) list
val stream_lifecycle_fields : stream_lifecycle_event list option -> (string * Yojson.Safe.t) list
val approval_lifecycle_fields : approval_lifecycle option -> (string * Yojson.Safe.t) list

(** A chat row as JSON. When [omit_stream_contract] is true the
    [stream_contract] object is left out: the keeper-chat page route serves
    only the TUI, which never reads that object, and it is about a quarter
    of a page's bytes (#42200). The transcript route keeps it -- the
    dashboard reads it there.

    With [base_dir] a row also lists the stored files it carries that it does
    not already name: the files its picture, voice and attachment blocks
    point at, and for a tool row the files [tool_made_attachments] says its
    call stored. Without that lookup a tool row lists none. *)
val message_to_json :
  ?base_dir:string ->
  ?tool_made_attachments:(Ids.Execution_id.t -> Agent_core_sha256.t list) ->
  ?omit_stream_contract:bool ->
  trace_lookup_available:bool -> trace_block:chat_block option ->
  chat_message -> Yojson.Safe.t

type turn_transcript = {
  user : chat_message list;
  assistant : chat_message list;
}

val transcript_of_messages :
  chat_message list -> turn_ref:Ids.Turn_ref.t -> turn_transcript
val user_matches_turn :
  messages:chat_message list -> turn_ref:Ids.Turn_ref.t -> (chat_message -> bool)
(** Capture the exact terminal delivery keys once, then select User rows by
    their own Turn_ref or those keys. Shared by list and streamed transcript
    reads; no text, timestamp or physical append-order inference. *)
val turn_transcript_to_json :
  keeper:string -> turn_ref:Ids.Turn_ref.t -> turn_transcript -> Yojson.Safe.t
