(** What a Discord turn tells its Keeper about where its messages arrived and
    which messages they answer.

    The location comes from the coordinates recorded with the operation and the
    names already seen on the connector, so it needs no request. The message is
    read back from Discord, since only the original says which message it
    answers. *)

type unread =
  | Binding_changed
  | Binding_unreadable
  | Discord_unconfigured
  | Original_unavailable
  | Original_mismatch
  | Original_untyped
  | Deadline_exceeded

type reply =
  | Not_a_reply
  | Reply of
      { message_id : string
      ; author_id : string
      ; author_name : string option
      ; from_this_bot : bool option
          (** Whether this bot account posted it; [None] while the bot's own
              user id is not known. The account posts for every Keeper bound
              to it, for operator replies and for notices. *)
      ; content : string
      ; attachment_names : string list
      }
  | Reply_target_unnamed
      (** A reply that does not say which message it answers. *)
  | Reply_target_deleted of { message_id : string }
  | Reply_target_not_returned of { message_id : string }
      (** Discord did not include the target, so its state is unknown. *)
  | Reply_unchecked of unread
      (** The original message could not be read, so whether it replies to
          another message is unknown. *)

type t =
  { location : (string * string) list
  ; reply : (string * reply) option
      (** The turn's message id and what it replies to; [None] when the
          operation recorded no message id. *)
  }

val location :
  recall:(Keeper_connector_names.scope -> id:string -> string option) ->
  guild_id:string option ->
  channel_id:string ->
  channel_name:string option ->
  parent_channel_id:string option ->
  message_id:string option ->
  (string * string) list
(** Metadata lines naming the server, channel, thread parent and message. A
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
    one line each. Quoted text is prefixed with ["> "] after every line break,
    so it cannot be read as a header of the envelope. *)

val load :
  base_path:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_name:string ->
  Keeper_chat_operation_payload.decoded_source ->
  t option
(** [None] for a source that is not a Discord message. *)
