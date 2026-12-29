(** Give a model one verified historical upload. The reader gets a
    read-only view of this file, even when its store contains other files. *)
type source =
  | Slack of { sender : Outside_text_writer.identity }
  | Discord of { channel_id : string; route : Keeper_continuation_channel.t option }

type presentation =
  | As_uploaded
  | Video_poster of (Attachment_store.t -> meta:Attachment_store.meta -> raw_bytes:string ->
      (string * string, Attachment_store.derivative_error) result)
(** [As_uploaded] keeps a video as a reference. [Video_poster] explicitly
    requests one still image using the store's bounded poster renderer. *)

val presentation_of_fields :
  (string * Yojson.Safe.t) list -> (presentation, string) result
(** Select the renderer after the request has checked for duplicate and
    unexpected keys. Only an explicit boolean [true] requests a frame. *)

val respond :
  presentation:presentation ->
  source:source -> base_path:string -> keeper_name:string ->
  observe:(Agent_core.History.media_store -> Keeper_media_reading.source_reader) ->
  resolve:Keeper_media_reading.resolver ->
  standing:(unit -> Outside_text_writer.writer) ->
  bound:(unit -> bool) ->
  identity:Outside_text_writer.identity ->
  coordinates:(string * Yojson.Safe.t) list ->
  metadata:Yojson.Safe.t ->
  download:(authorize_writer:(unit -> bool) ->
    (Keeper_chat_store.attachment, Tool_args.error_code * string) result) ->
  Keeper_tool_execution.t
(** [identity] names the file creator. On Slack both the message sender
    and the uploader must be the principal's same verified account.
    Discord requires the user of
    this admitted Discord message and the very same channel. This does
    not change the writer's standing. Check access again before projecting
    and releasing bytes. During transfer the connector checks its own
    live binding and [authorize_writer] together before issuing a request
    and before retaining its response. Other authors get metadata only. *)
