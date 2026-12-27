(** Keeper_multimodal_input — MASC-side semantic user input blocks.

    This module owns the dashboard/connector input contract before it crosses
    into AGENT_CORE.  It is intentionally distinct from dashboard rich-render blocks
    and from AGENT_CORE provider blocks. *)

type user_media_block = {
  attachment_id : string;
  name : string;
  mime_type : string;
  size : int option;
}

type user_image_reference = {
  value : string;  (** The URL or Files-API id, verbatim. *)
  mime_type : string option;  (** Advisory; the chat wire carries it for a reference only on the anthropic source object. *)
}

(** The carrier of a user image: bytes this server already holds (an
    [attachments] entry), or a reference the provider resolves itself — an
    external http(s) URL or a Files-API id minted by an upload tool (#33728).
    The reference forms ride the wire in their native shapes (#33669); this
    server never fetches them. *)
type user_image_source =
  | Attached of user_media_block
  | Url_ref of user_image_reference
  | File_id_ref of user_image_reference

type user_input_block =
  | User_text of string
  | User_image of user_image_source
  | User_document of user_media_block
  | User_audio of user_media_block
  | User_attachment of user_media_block

val attachments_to_yojson : Keeper_chat_store.attachment list -> Yojson.Safe.t

val parse_attachments :
  Yojson.Safe.t -> (Keeper_chat_store.attachment list, string) result
(** Parse optional [attachments] from a request object. Where
    {!Attachment_store.mime_of_string} names the media type, it decides the
    kind before the sender's [type]; a video type leaves the sender's word, as
    its container may hold sound alone. Accepts both upload-first
    canonical [att_<64hex>] references (where [data] may be omitted) and legacy
    inline base64 attachments. An attachment address in [data] is refused unless
    it is the address of the attachment's own id. *)

val user_blocks_to_yojson : user_input_block list -> Yojson.Safe.t

val parse_user_blocks : Yojson.Safe.t -> (user_input_block list, string) result
(** Parse the optional [user_blocks] request field. Accepts [text], [image],
    [document], [audio], and upload-first [attachment] blocks carrying
    [attachment_id]. *)

val normalize_user_blocks :
  attachments:Keeper_chat_store.attachment list ->
  user_input_block list ->
  user_input_block list
(** Auto-synthesize trailing media blocks for any [attachments] entry not
    already referenced in [user_blocks], preventing silent drops and HTTP 400
    rejections when a client supplies [attachments] without matching
    [user_blocks]. *)

val hydrate_attachments :
  base_path:string ->
  readers:string list ->
  attachments:Keeper_chat_store.attachment list ->
  user_input_block list ->
  (Keeper_chat_store.attachment list, string) result
(** Resolve any upload-first [att_<64hex>] ids referenced in [user_blocks] or
    [attachments] against {!Attachment_store}, promoting them to [Durable] and
    filling canonical metadata so persisted chat history rows carry complete
    [attachments] arrays without inline base64. [readers] are the names the
    sender goes by: an id the sender may not read is refused like an absent
    one, and then no file is changed ({!Attachment_store.promote_to_durable}). *)

val fallback_message :
  attachments:Keeper_chat_store.attachment list -> user_input_block list -> string
(** Text fallback for the existing string-only keeper turn path. Nonblank text
    blocks retain their original bytes, joined by paragraph separators.
    Raw media data is never included. *)

(** [Invalid_input]: the blocks or an attachment payload are malformed,
    including base64 that does not decode. [Media_store_unavailable]: a
    canonical attachment could not be read or history could not keep the
    payload. The public message excludes storage diagnostics. *)
type input_error =
  | Invalid_input of string
  | Media_store_unavailable of Agent_core.History.media_error

val input_error_to_string : input_error -> string

val to_agent_core_blocks :
  ?base_path:string ->
  media_store:Agent_core.History.media_store ->
  attachments:Keeper_chat_store.attachment list ->
  user_input_block list ->
  (Agent_core.Types.content_block list, input_error) result
(** Convert semantic MASC input blocks to AGENT_CORE history blocks.  Media
    blocks resolve their payload through [attachments] by [attachment_id] and
    are put in [media_store]; the block holds the [Stored] reference.
    Data URLs are normalized to raw base64 payloads before they are decoded,
    and declared MIME types must match any MIME embedded in a data URL.
    An image reference crosses as the native carrier form (a [Url] or
    [File_id] source holding the URL or file id) so the serializers emit it
    as-is; nothing is fetched here.

    A picture that this server holds is preceded by a [Text] block naming its
    file, attachment id, MIME type and size: the pixels do not say how a tool
    can be given the picture. An image reference has no such block.

    A text attachment ({!Text_format}) is base64-decoded and checked as
    UTF-8 without binary control bytes at this MASC boundary. It stays a
    [Document] block, preceded by the same [Text] block;
    {!Keeper_media_reading} reads it into the turn within its inline bound.
    Other documents remain [Document] blocks. *)
