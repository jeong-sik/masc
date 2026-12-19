(** What a Discord turn tells its Keeper about where its messages arrived, who
    they mention and which messages they answer.

    The location comes from the coordinates recorded with the operation and the
    names already seen on the connector, so it needs no request. Each message is
    read back from Discord, since only the original says which message it
    answers and whom it mentions by id. *)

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

type mentioned =
  { kind : Discord_gateway_state.mention_kind
  ; id : string
  ; name : string option
  }

type message =
  { reply : reply
  ; mentioned : mentioned list
      (** Users, roles and channels the message names, apart from this Keeper.
          The stored text carries their names; the ids are only here. *)
  }

type t =
  { location : (string * string) list
  ; message : (string * message) option
      (** The turn's message id and what was read from it; [None] when the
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

val message_of_json :
  recall:(Keeper_connector_names.scope -> id:string -> string option) ->
  channel_id:string ->
  message_id:string ->
  bot_user_id:string option ->
  keeper_name:string ->
  Yojson.Safe.t ->
  (message, unread) result
(** Read a Discord message object for what it mentions and replies to. The
    object must be the message [message_id] in [channel_id]. *)

val message_lines : message_id:string -> message -> Keeper_input_entry.quoted list
(** Message [message_id]'s mentions and reply target, rendered for the
    invocation prompt, one line each. Quoted text is prefixed with ["> "] after
    every line break, so it cannot be read as a header of the envelope.
    - The mention line restates the speaker's text: it adds ids to the names
      the stored text already carries.
    - The reply target's lines are its author's: the Discord account, or the
      bot account as an app when this bot posted it. A reply whose target
      was not read is a host note. *)

val load :
  base_path:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_name:string ->
  Keeper_chat_operation_payload.decoded_source ->
  t option
(** [None] for a source that is neither a Discord nor a Slack message. A
    Slack source reads nothing back: its location names the channel, the
    thread and the message ts, the ids [keeper_surface_post] and
    [keeper_surface_react] take. *)

(** What a turn quotes from the passive rows of its conversation
    ({!Keeper_passive_context}). *)
type passive =
  | No_passive_rows
      (** The source is not a Discord message in a conversation, or there is
          nothing unread older than it. *)
  | Passive_rows of
      { quote : Keeper_chat_store.passive_quote
      ; lines : Keeper_passive_context.line list
      }
  | Passive_unread of string
      (** The interval could not be read, and this call yields no quote to
          record. A user row this delivery wrote earlier keeps the quote it
          recorded: if this run succeeds, that quote counts as read although
          this prompt did not carry it. A first run that ends here writes a
          user row with no quote, so a later run of the same delivery quotes
          nothing and does not repeat the notice. *)

val counts_as_read : Keeper_chat_operation.state -> bool
(** Whether the quote an operation in this state recorded counts as read. Only
    a succeeded operation's does. *)

val passive :
  base_path:string ->
  keeper_name:string ->
  succeeded:(Keeper_chat_delivery_identity.Request_id.t -> (bool, string) result) ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  Keeper_chat_operation_payload.decoded_source ->
  passive
(** For a Discord message it first replays the durable passive receipts
    for that conversation before the trigger. The transcript is then read
    as other conversation readers read it: a row that does not decode is left
    out. An unfinished eligible write or an unreadable file yields
    [Passive_unread] for a new delivery. A delivery whose user row is already
    written quotes what that row recorded, even when that is nothing, so a
    retry or a resumed turn sees the rows its first execution saw. *)

val passive_quote : passive -> Keeper_chat_store.passive_quote option
(** What the turn's user row records. *)

val passive_lines : passive -> Keeper_input_entry.quoted list
(** The quote rendered for the invocation prompt, one line each. Every quoted
    row starts with ["> "], then the author's account id when the row has one,
    and carries no line break, so it cannot be read as a header of the
    envelope. A row is written by its author's Discord account, or by
    [Unknown_writer] when it names none. The heading, the count of rows left
    out and the notice of an unread interval are host notes. *)
