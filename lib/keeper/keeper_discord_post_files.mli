(** The stored attachments a Discord post carries. The Keeper's post tool and
    the operator's reply both read them here, so both accept the same files. *)

val prepare :
  base_path:string ->
  Keeper_surface_post.discord_files ->
  (Channel_gate_discord_state.post_attachments option, string) result
(** Reads the files and builds what the post uploads: [Ok None] for
    [Text_only]. A voice message's source is transcoded here. [Error] names the
    attachment that is absent, unreadable, refused as an upload, or, for a voice
    message, not audio MASC can transcode. Nothing is sent. *)

val with_figures :
  content:string ->
  Channel_gate_discord_state.post_attachments option ->
  string * Channel_gate_discord_state.post_attachments option
(** Resolve the same figures as on streamed replies, taking account of the
    explicit file selection. A Discord voice message must stand alone. *)

val attachment_ids : Keeper_surface_post.discord_files -> string list
(** Ids of explicit, untransformed uploads in wire order. *)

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
  base_path:string -> Keeper_surface_post.discord_files -> (unit, string) result
(** Makes every named attachment durable. *)
