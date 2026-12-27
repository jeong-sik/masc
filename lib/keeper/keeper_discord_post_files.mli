(** The stored attachments a Discord post carries. The Keeper's post tool and
    the operator's reply both read them here, so both accept the same files. *)

val validate_uploads :
  approved:Keeper_post_uploads.t -> base_path:string -> content:string -> ?reply_to_message_id:string ->
  mention_user_ids:string list -> Keeper_surface_post.discord_files -> (unit, string) result
(** Check the complete caption and ordinary file metadata before promotion.
    A voice clip is checked against the request limit after transcoding and
    before any text is sent. *)

val validate_document :
  base_path:string -> channel_id:string -> ?reply_to_message_id:string ->
  files:Keeper_surface_post.discord_files -> Discord_document.t -> (unit, string) result
(** Check placement and encoded size from stored metadata before making
    attachments durable. [files] are the ones the layout was made for. The
    caller checks that the Keeper may read them. *)

val prepare_document :
  base_path:string -> channel_id:string -> ?reply_to_message_id:string ->
  files:Keeper_surface_post.discord_files -> Discord_document.t ->
  ( Discord_rest_client.document * (Agent_core_sha256.t * Discord_rest_client.upload) list
  , string )
  result
(** Re-read files in approved order after the approval. Return the complete V2
    request and every file with its upload, also one behind a spoiler. Local
    history keeps only those that {!Discord_document.shows}. *)

val prepare :
  approved:Keeper_post_uploads.t -> base_path:string ->
  Keeper_surface_post.discord_files ->
  (Channel_gate_discord_state.post_attachments option, string) result
(** Read the bytes and check metadata against the approval. The wire names
    come from [approved], including on a later Gate replay. [Ok None] for
    [Text_only]. A voice message's source is transcoded here. [Error] names the
    attachment that is absent, unreadable, refused as an upload, or, for a voice
    message, not audio MASC can transcode. Nothing is sent. *)

val with_figures :
  ?reply_to_message_id:string -> ?mention_user_ids:string list ->
  content:string ->
  Channel_gate_discord_state.post_attachments option ->
  string * Channel_gate_discord_state.post_attachments option
(** Resolve the same figures as on streamed replies, taking account of the
    explicit file selection. If inline formatting or additional figures would
    overflow a request, preserve the source and the explicit uploads.
    A voice message must stand alone. *)

val sent_files :
  Channel_gate_discord_state.post_attachments -> Discord_rest_client.upload list
(** The files the post uploads, in order, as Discord receives them: a voice
    message is its transcoded Ogg file. *)

val held :
  base_path:string ->
  keeper:string ->
  Keeper_surface_post.discord_files ->
  (unit, string) result
(** [Ok ()] when [keeper] may read every named attachment and a voice message's
    bytes are audio MASC can transcode. It changes no file. *)

val promoted :
  base_path:string ->
  keeper:string ->
  Keeper_surface_post.discord_files ->
  (unit, string) result
(** Makes every named attachment durable, or none when [keeper] may not read
    one of them ({!Attachment_store.promote_to_durable}). *)
