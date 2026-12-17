(** Keeper_chat_media_store — where model-generated media is stored.

    AGENT_CORE streams model-generated media as [MediaDelta { media_type; source }];
    the keeper-chat bridge stores it in {!Attachment_store} (origin
    [Model_generated], retention [Durable]) and surfaces it by its
    [/api/v1/attachments/att_<sha256>] URL. Nothing writes [<masc_dir>/media/]
    any more; files already there are still read by token through
    {!file_path_of_token} and served by [GET /api/v1/media/<token>]. *)

(** Directory name under [<masc_dir>/] holding legacy read-compatible generated
    media files served by [GET /api/v1/media/<token>]. *)
val media_subdir : string

type persist_error =
  | Unsupported_source_type of Agent_core.Types.media_source_kind
  | Invalid_base64 of string
  | Media_too_large of { size_bytes : int; max_bytes : int }
  | Write_failed of string

(** The type a file in the read-only [media/] folder is served as, by its
    extension (no leading dot); unknown -> ["application/octet-stream"]. What
    a media type is (picture, sound, document) is {!Attachment_store}'s
    table: [Attachment_store.mime_of_string] and
    [Attachment_store.media_kind_of_mime]. *)
val content_type_of_ext : string -> string

(** Content-type for an on-disk media file, derived from its extension. Used by
    the serve route. *)
val content_type_of_path : string -> string

(** [true] iff [token] is a well-formed store token (64-char lowercase hex).
    Guards the serve route path parameter; the token is not a bearer capability. *)
val valid_token : string -> bool

(** Encoded-carrier budget for live stream accumulation. Gives base64 expansion
    headroom over {!max_raw_bytes}. *)
val max_wire_bytes : unit -> int

(** [file_path_of_token ~base_dir ~token] is the on-disk path of the stored media
    for [token], or [None] if the token is malformed, absent, or reaped. *)
val file_path_of_token : base_dir:string -> token:string -> string option

(** [persist_result ~base_dir ~media_type ~data] writes raw [data] into
    {!Attachment_store} (origin [Model_generated], retention [Durable]) and
    returns [(sha256, url)] where [url] is [/api/v1/attachments/att_<sha256>].
    The write is idempotent and atomic. *)
val persist_result :
  base_dir:string -> media_type:string -> data:string -> (string * string, string) result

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
  (string * string, persist_error) result
