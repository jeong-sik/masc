(** Channel_gate_discord_state — Discord connector state.

    Implements the {!Channel_gate_connector.ROWS} module signature so it
    can be registered at server startup via
    [Channel_gate_connector.register_rows (module Channel_gate_discord_state)].

    Internal helpers (the [U] / [Store] aliases, the [binding] record,
    the [default_*_path] resolvers, the shared binding-store wrappers, and
    binding transaction helpers) are hidden — only the {!Channel_gate_connector.ROWS} surface
    is public.  The status label comes from
    {!Channel_gate_connector.connector_state_label}. *)

(** {1 Connector identity} *)

val connector_id : string
(** ["discord"]. *)

val display_name : string
(** ["Discord"]. *)

val channel : string
(** ["discord"]. *)

(** {1 Connector status} *)

val read :
  ?audit_limit:int -> unit -> Channel_gate_connector.snapshot * Channel_gate_connector.rows
(** Read gateway liveness, bindings, and recent audit events into one immutable
    observation for the status projection. [audit_limit] caps the audit-history
    slice (default [10]). *)

val snapshot : unit -> Channel_gate_connector.snapshot
(** The transport half of {!read}. *)

val status_json : unit -> Yojson.Safe.t
(** Runtime status snapshot — bindings, recent audit events, and
    connector liveness from the gateway state machine. Captures the
    effective runtime trigger policy on each read, including while
    disconnected; transport lifecycle is reported independently. *)

(** {1 Binding lifecycle} *)

val bind :
  channel_id:string ->
  keeper_name:string ->
  actor_name:string ->
  (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
(** Create or update a channel→keeper binding, append an audit
    event, and return the resulting binding row as JSON. *)

val unbind :
  channel_id:string ->
  actor_name:string ->
  (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
(** Remove a channel→keeper binding, append an audit event, and
    return the removed binding row as JSON. *)

val unbind_if_keeper :
  channel_id:string ->
  expected_keeper_name:string ->
  actor_name:string ->
  (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
(** Atomically remove a binding only while it still belongs to the expected
    Keeper. *)

val bind_target :
  target:Channel_gate_discord_binding.target ->
  keeper_name:string ->
  stance:Channel_gate_discord_binding.stance ->
  actor_name:string ->
  (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
(** Create or replace the row of a channel or a server with its stance, append
    an audit event, and return the connector status. {!bind} is this with a
    channel target and the default stance. *)

val bind_target_if :
  still:(Channel_gate_discord_binding.row option -> bool) ->
  target:Channel_gate_discord_binding.target ->
  keeper_name:string ->
  stance:Channel_gate_discord_binding.stance ->
  actor_name:string ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** {!bind_target} when [still] holds for the target's row, as
    {!Channel_gate_discord_binding.bind} asks it. *)

val unbind_target :
  ?expected_keeper_name:string ->
  target:Channel_gate_discord_binding.target ->
  actor_name:string ->
  unit ->
  (Yojson.Safe.t, Channel_gate_binding_store.mutation_error) result
(** Remove the row of a channel or a server. With [expected_keeper_name] the
    row goes only while that Keeper still owns it. *)

(** {1 In-process gateway support}

    Used by {!Server_discord_in_process_gateway}, the OCaml gateway
    that is the only Discord transport. *)

type keeper_binding_resolution = {
  keeper_name : string;
  incoming_channel_id : string;
  bound : Channel_gate_discord_binding.target;
      (** The row that answered: this channel, its thread parent or its
          server. *)
  matched_by : Channel_gate_discord_binding.matched_by;
  stance : Channel_gate_discord_binding.stance;
  parent_channel_id : string option;
  (** The distinct parent observed at this lookup, if the registry knows it.
      Present even when the thread has its own exact binding. *)
}

type binding_lookup_error =
  | Binding_store_read_failed of Channel_gate_binding_store.binding_store_error
  | Workspace_read_failed of Unix.error

val pp_binding_lookup_error : Format.formatter -> binding_lookup_error -> unit
val binding_lookup_error_to_string : binding_lookup_error -> string

val keeper_for_channel_result :
  channel_id:string -> (string option, binding_lookup_error) result
(** Typed keeper lookup. A binding-store read failure is distinct from an
    unbound channel. *)

val resolve_keeper_for_channel_result :
  channel_id:string ->
  guild_id:string option ->
  (keeper_binding_resolution option, binding_lookup_error) result
(** Resolve the keeper for [channel_id]. Exact bindings win, then the thread
    parent's, then the server row for [guild_id]; [None] skips server rows.
    The same thread-registry observation supplies the parent fallback and the
    returned parent. *)

val resolve_keeper_for_recorded_channel_result :
  channel_id:string -> parent_channel_id:string option ->
  guild_id:string option ->
  (keeper_binding_resolution option, binding_lookup_error) result
(** Resolve a channel and parent verified by the recorded Discord ingress.
    Exact current bindings still win. The recorded parent covers archives
    and gateway restarts, when the live thread registry may be empty. A
    conflicting live parent refuses the resolution. *)

val current_installation : base_path:string -> token:string -> bool
(** The recorded workspace is still active with this bot token. *)

val current_binding :
  base_path:string -> channel_id:string -> parent_channel_id:string option ->
  guild_id:string option -> (keeper_binding_resolution option, binding_lookup_error) result
(** The current binding for the recorded route in the active workspace.
    A read error remains distinct from a revoked or incompatible route. *)

val check_recipient :
  base_path:string -> keeper_name:string -> channel_id:string ->
  parent_channel_id:string option -> guild_id:string option -> (unit, Discord_rest_client.denial) result

val current_recipient :
  base_path:string -> keeper_name:string -> channel_id:string ->
  parent_channel_id:string option -> guild_id:string option -> bool
(** Resolve a recorded route again, including a thread's original parent.
    A workspace change or an unreadable binding refuses this delivery. *)

type post_location = private {
  guild_id : string option;
  parent_channel_id : string option;
}

val check_post_location :
  base_path:string -> keeper_name:string -> channel_id:string ->
  (post_location, Discord_rest_client.denial) result

val current_post_location :
  base_path:string -> keeper_name:string -> channel_id:string -> post_location option
(** The destination of a new post, only while this Keeper is its current
    recipient. An exact channel binding can have no recorded guild. That
    alone does not identify the channel as a DM. *)

val current_post_target :
  base_path:string -> keeper_name:string -> channel_id:string -> bool
(** Resolve a new post by its exact channel, live parent and known guild,
    with the same precedence as a received message. *)

val bound_channels :
  keeper_name:string ->
  (string list, Channel_gate_binding_store.binding_store_error) result
(** Channel snowflakes bound to [keeper_name], freshly read from the
    binding store on each call. Store failure remains distinct from an empty
    binding set. *)

val bound_channels_result :
  keeper_name:string -> (string list, binding_lookup_error) result
(** Typed bound-channel lookup. Store failures use the same error contract as
single-channel lookup. *)

type bound_targets =
  { channels : string list  (** Channel rows: a channel, thread or DM id. *)
  ; servers : string list  (** Server rows: guild ids. *)
  }

val bound_targets :
  keeper_name:string ->
  (bound_targets, Channel_gate_binding_store.binding_store_error) result
(** Everything bound to [keeper_name], freshly read from one pass over the
    binding store. {!bound_channels} is its [channels]. *)

val bound_targets_result :
  keeper_name:string -> (bound_targets, binding_lookup_error) result

val bound_targets_of_keepers_result :
  keeper_names:string list ->
  ((string * bound_targets) list, binding_lookup_error) result
(** Everything bound to each of [keeper_names], in that order, all from one
    reading of the binding store. *)

val configured_channel_ids_result :
  unit -> (string list, binding_lookup_error) result
(** Every configured channel snowflake, freshly read from the authoritative
    binding store. Used to scope connector directory refresh to channels MASC
    actually routes. *)

val connected : unit -> bool
(** Whether the in-process gateway's run loop currently reports
    [Connected]. Reads {!Discord_gateway_client.connection_state};
    no file indirection. *)

val record_ready :
  bot_user_id:string ->
  bot_user_name:string option ->
  guild_ids:string list ->
  unit
(** Called by the in-process gateway's READY handler. Stores the bot
    identity and timestamp that {!status_json} reports as
    [bot_user_id] / [last_ready_at]. Atomic write — safe to call from
    the gateway fiber while HTTP handlers read. *)

val current_guild_ids : unit -> string list
(** Guild identities from the latest READY dispatch. *)

val current_bot_user_id : unit -> string option
(** The bot's own user id from the latest READY dispatch; [None] before one. *)

val record_startup_error : string -> unit
val clear_startup_error : unit -> unit
(** Record/clear a fail-closed gateway bootstrap error, so an invalid
    configuration does not present as an ordinary disconnected connector. *)

val clear_identity : unit -> unit
(** Clear the cached bot identity, guild list, and directory observation when
    bot credentials are rotated or removed so stale metadata from a previous
    bot never persists in {!status_json}. *)

val record_directory_refresh_started : unit -> unit

val record_directory_refresh_finished :
  server_count:int ->
  channel_count:int ->
  person_count:int ->
  authentication_failed:string list ->
  permission_denied:string list ->
  errors:string list ->
  unit
(** Publish one completed full-directory attempt. Permission denials remain
    distinct from other failures in connector status. *)

(** {2 Thread registry}

    Thread→parent channel mapping populated from THREAD_CREATE gateway
    events. Used by {!resolve_keeper_for_channel_result} to resolve bindings
    for messages in Discord threads (whose [channel_id] is the thread's
    snowflake, distinct from the parent channel). *)

(** {2 Channel guilds}

    Channel→guild relation kept from what Discord names: the guild of each
    message the gateway reads and each guild's channel list. A server row
    covers the channels of its guild. A restart reads the relations back from a
    cache file beside the binding store
    ({!Channel_gate_discord_guild_registry}); a file that cannot be read, or
    that a write failed on, shows in [error] of the connector status, and the
    relations registered since start still answer. *)

val register_channel_guild :
  channel_id:string ->
  guild_id:string ->
  (unit, Channel_gate_discord_guild_registry.error) result
(** The relation is known to this process whatever the result; [Error] says
    why the cache file does not hold it, and the write is tried again the next
    time the relation is named. The latest guild wins; blank ids are ignored. *)

val register_guild_channels :
  guild_id:string ->
  channel_ids:string list ->
  (unit, Channel_gate_discord_guild_registry.error) result
(** {!register_channel_guild} for the channels of one guild, written as one
    append. *)

val guild_of_channel : channel_id:string -> string option

val server_covers : servers:string list -> channel_id:string -> bool
(** [true] when the guild registered for [channel_id], or for its thread
    parent, is one of [servers]. A channel with no registered guild is not
    covered. *)

val register_thread : thread_id:string -> parent_channel_id:string -> unit
(** Register a Discord thread's parent channel. Called from the gateway's
    [Thread_tracked] event handler. Overwrites on duplicate. *)

val parent_channel_of_thread : channel_id:string -> string option
(** If [channel_id] is a known thread, return its parent channel ID. *)

val is_known_thread : channel_id:string -> bool
(** [true] when [channel_id] has been registered as a Discord thread. *)

val registered_thread_count : unit -> int
(** Number of threads currently in the registry. For diagnostics. *)

val unregister_thread : thread_id:string -> unit
(** Remove a Discord thread from the registry. Called when the gateway
    receives a THREAD_DELETE dispatch or a THREAD_UPDATE with
    [thread_metadata.archived = true]. No-op for blank or unknown ids. *)

(** Typed failure modes for Discord REST actions. Closed sum — adding
    a new variant forces every consumer to handle it. *)
type send_error =
  | Missing_token
    (** [DISCORD_BOT_TOKEN] is unset or empty. *)
  | Rest_error of Discord_rest_client.error
    (** Discord REST returned a typed failure and nothing was posted before
        it. *)
  | Partially_posted of
      { posted : string * string list
          (** The ids of the earlier chunks, in order; they are in the
              channel. *)
      ; error : Discord_rest_client.error
      }
    (** A later chunk of a long post failed. *)

val pp_send_error : Format.formatter -> send_error -> unit

(** Questions, sends, thread creation and reactions recheck the bot
    token and [authorize] before each part and each retry after a 429. *)
val send_question :
  authorize:Discord_rest_client.authorization ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:string -> ?reply_to_message_id:string -> Discord_question.t ->
  (string, send_error) result

val send_document :
  ?on_file_post:(string Connector_laws.upload_status -> unit) ->
  authorize:Discord_rest_client.authorization ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  Discord_rest_client.document -> (string, send_error) result
(** Send an approved presentation using the current bot. *)

val send_message :
  authorize:Discord_rest_client.authorization ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:string ->
  content:string ->
  ?reply_to_message_id:string ->
  ?mention_user_ids:string list ->
  ?on_posted:(string -> unit) ->
  unit ->
  (string, send_error) result
(** Post a single message to a Discord channel.  When
    [reply_to_message_id] is provided, the message is sent as a
    reply (Discord threads the conversation). [mention_user_ids] are prefixed
    as visible mentions and are the only user ids Discord is allowed to
    notify; absent means all mention kinds are suppressed. Returns the created
    message id on success. Bot token is resolved from
    [DISCORD_BOT_TOKEN] at call time so a token rotation doesn't
    require a server restart. [on_posted] gets the text of each chunk once
    Discord has created its message and before the next one is sent, so a
    caller stopped halfway still knows what is in the channel. With [clock], each request is bounded by the
    request timeout and a rate-limited one waits as Discord asks and is sent
    once more ({!Discord_rest_client.with_rate_limit_wait}).

    Must be called inside an Eio context (the underlying REST
    client uses the piaf-backed http pool). *)

val preflight_files :
  content:string -> ?reply_to_message_id:string -> mention_user_ids:string list ->
  files:Discord_rest_client.upload_metadata * Discord_rest_client.upload_metadata list ->
  unit -> (unit, string) result
(** Check the complete caption for valid UTF-8 and compute the same chunk
    split and file-bearing request as {!send_files}. Refuse an impossible
    final part before posting a prefix. *)

val send_files :
  ?on_file_post:(string Connector_laws.upload_status -> unit) ->
  authorize:Discord_rest_client.authorization ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:string ->
  content:string ->
  ?reply_to_message_id:string ->
  ?mention_user_ids:string list ->
  ?on_posted:(string -> unit) ->
  files:Discord_rest_client.upload * Discord_rest_client.upload list ->
  unit ->
  (string, send_error) result
(** Post [content] with [files] attached. [content] and [mention_user_ids]
    are split as {!send_message} splits them; the last chunk carries the
    files ({!Discord_rest_client.prepare_files}) and earlier chunks are plain
    messages, which [on_posted] hears about as in {!send_message}. Returns the
    id of the message that carries the files. A failure
    after an earlier chunk was sent returns [Partially_posted]. The final
    chunk uses the Discord file upload timeout. *)

(** How a post that sends its text before its voice message failed. *)
type post_error =
  | Send_failed of send_error
    (** A text chunk failed, or the voice message failed with no text
        before it. A failure after posted chunks is [Partially_posted]. *)
  | Voice_failed_after_text of
      { text_message_id : string
        (** The last text chunk's id: the whole text is in the channel. *)
      ; error : send_error
      }
    (** Every text chunk was posted and the voice message failed. *)

val pp_post_error : Format.formatter -> post_error -> unit

val send_voice_message :
  ?on_file_post:(string Connector_laws.upload_status -> unit) ->
  authorize:Discord_rest_client.authorization ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:string ->
  content:string ->
  ?reply_to_message_id:string ->
  ?mention_user_ids:string list ->
  ?on_posted:(string -> unit) ->
  clip:Discord_rest_client.voice_clip ->
  unit ->
  (string, post_error) result
(** Validate [content] as UTF-8 before posting any text, then post [content]
    as {!send_message} does and [clip] as a voice message of its own.
    Discord allows no content on a voice message. The reply
    reference goes on the first text chunk. Returns the voice message's id.
    A voice message that fails after the text returns
    [Voice_failed_after_text] with the text's id. *)

type post_attachments =
  | Uploads of Discord_rest_client.upload * Discord_rest_client.upload list
  | Voice of Discord_rest_client.voice_clip
(** What a Keeper's Discord post carries besides its text. *)

val start_thread :
  authorize:Discord_rest_client.authorization ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:Discord_rest_client.snowflake ->
  message_id:Discord_rest_client.snowflake ->
  name:Discord_rest_client.thread_name ->
  unit ->
  (Discord_rest_client.snowflake, send_error) result
(** Starts a thread from a message in [channel_id], records it as a thread of
    that channel and returns its id. *)

val add_reaction :
  authorize:Discord_rest_client.authorization ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  channel_id:Discord_rest_client.snowflake ->
  message_id:Discord_rest_client.snowflake ->
  emoji:Discord_rest_client.reaction_emoji ->
  unit ->
  (unit, send_error) result
(** {!Discord_rest_client.create_reaction} with the configured bot token. One
    resend after a rate limit's wait when [clock] is given. *)

val edit_message :
  channel_id:string ->
  message_id:string ->
  content:string ->
  unit ->
  (unit, send_error) result
(** Patch a previously-created Discord message. Used by the in-process
    gateway to project keeper streaming snapshots into one edited reply.
    Content exceeding Discord's message limit is truncated by
    {!Discord_rest_client.edit_message}; callers that need overflow delivery
    must send follow-up messages separately. *)

val trigger_typing :
  channel_id:string ->
  unit ->
  (unit, send_error) result
(** Trigger Discord's typing indicator for [channel_id]. Bot token is
    resolved from [DISCORD_BOT_TOKEN] at call time, matching
    {!send_message}. *)

module For_testing : sig
  type outbound_message =
    { content : string
    ; allowed_user_mentions : string list
    }

  val message_chunks_with_mentions :
    limit:int ->
    content:string ->
    mention_user_ids:string list ->
    outbound_message list

  (** {!send_voice_message}'s order over stand-in senders: each chunk with
      [~first] true on the first only, then the voice message. *)
  val post_text_then_voice :
    on_posted:(string -> unit) ->
    send_text:(first:bool -> outbound_message -> (string, send_error) result) ->
    send_voice:(unit -> (string, send_error) result) ->
    outbound_message list ->
    (string, post_error) result
end
