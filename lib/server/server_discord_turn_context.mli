(** What a Discord turn tells its Keeper about where its messages arrived and
    which messages they answer.

    The location comes from the coordinates recorded with the operation and the
    names already seen on the connector, so it needs no request. Each message is
    read back from Discord, since only the original says which message it
    answers. *)

type unread =
  | Binding_changed
  | Discord_unconfigured
  | Original_unavailable
  | Original_mismatch
  | Deadline_exceeded

type reply =
  | Not_a_reply
  | Reply of
      { message_id : string
      ; author_id : string
      ; author_name : string option
      ; by_this_keeper : bool
      ; content : string
      ; attachment_names : string list
      }
  | Reply_target_deleted of { message_id : string }
  | Reply_target_not_returned of { message_id : string }
      (** Discord did not include the target, so its state is unknown. *)
  | Reply_unchecked of unread
      (** The original message could not be read, so whether it replies to
          another message is unknown. *)

type t =
  { location : (string * string) list
  ; replies : (string * reply) list
      (** Each of the turn's message ids, with what it replies to. *)
  }

val location :
  recall:(Keeper_connector_names.scope -> id:string -> string option) ->
  guild_id:string option ->
  channel_id:string ->
  channel_name:string option ->
  parent_channel_id:string option ->
  message_ids:string list ->
  (string * string) list
(** Metadata lines naming the server, channel, thread parent and messages. A
    name nobody has seen is left out; the id stands alone. *)

val reply_of_message :
  channel_id:string ->
  message_id:string ->
  bot_user_id:string option ->
  keeper_name:string ->
  Yojson.Safe.t ->
  (reply, unread) result
(** Read a Discord message object for the message it replies to. The object
    must be the message [message_id] in [channel_id]. *)

val reply_lines : message_id:string -> reply -> string list
(** What message [message_id] replies to, rendered for the invocation prompt,
    one line each. Quoted text is prefixed with ["> "] so it cannot be read as a
    header of the envelope. *)

val load :
  base_path:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_name:string ->
  batch_message_ids:string list ->
  Keeper_chat_operation_payload.decoded_source ->
  t option
(** [None] for a source that is not a Discord message. [batch_message_ids]
    names every message of a turn that answers more than one; empty means the
    source's own message. *)
