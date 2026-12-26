(** Keeper_chat_media_store — where model-generated media is stored.

    AGENT_CORE streams model-generated media as [MediaDelta { media_type; source }];
    the keeper-chat bridge stores it in {!Attachment_store} (origin
    [Model_generated], retention [Durable]) and surfaces it by its
    [/api/v1/attachments/att_<sha256>] URL. What a media type is (picture,
    sound, document) is {!Attachment_store}'s table:
    [Attachment_store.mime_of_string] and [Attachment_store.media_kind_of_mime]. *)

type persist_error =
  | Unsupported_source_type of Agent_core.Types.media_source_kind
  | Invalid_base64 of string
  | Media_too_large of { size_bytes : int; max_bytes : int }
  | Write_failed of string

(** Encoded-carrier budget for live stream accumulation. Gives base64 expansion
    headroom over {!max_raw_bytes}. *)
val max_wire_bytes : unit -> int

(** [persist_result ~base_dir ~media_type ~data] writes raw [data] into
    {!Attachment_store} (origin [Model_generated], retention [Durable]) and
    returns [(sha256, url)] where [url] is [/api/v1/attachments/att_<sha256>].
    The write is idempotent and atomic. *)
val persist_result :
  base_dir:string -> media_type:string -> data:string ->
  (Agent_core_sha256.t * string, string) result

(** Human-readable error for logs. Does not include the media payload; callers
    exposing failures to clients should still mask [Write_failed] details because
    filesystem errors may carry internal paths. *)
val persist_error_to_string : persist_error -> string

(** [persist_media_source_meta] decodes the AGENT_CORE media source carrier and
    persists raw bytes durably into {!Attachment_store}, returning the verified
    {!Attachment_store.meta}. *)
val persist_media_source_meta :
  base_dir:string ->
  media_type:string ->
  source:Llm_provider.Types.media_source ->
  (Attachment_store.meta, persist_error) result

(** [persist_media_source_result] decodes the AGENT_CORE media source carrier first.
    [Base64] is decoded to raw bytes and persisted to {!Attachment_store};
    returns [(sha256, "/api/v1/attachments/att_<sha256>")]. *)
val persist_media_source_result :
  base_dir:string ->
  media_type:string ->
  source:Llm_provider.Types.media_source ->
  (Agent_core_sha256.t * string, persist_error) result
