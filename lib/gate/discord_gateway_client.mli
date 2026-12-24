(** Discord_gateway_client — I/O layer that drives
    {!Discord_gateway_state}.

    Opens WSS, drives {!Discord_gateway_state.step}, and delivers the
    resulting dispatches in order on a separate fiber. *)

(** Re-export the public-facing types so callers don't reach into
    the state machine module directly. *)

type intent = Discord_gateway_state.intent =
  | Guilds
  | Guild_messages
  | Message_content
  | Guild_message_reactions
  | Direct_messages
  | Direct_message_reactions

type mention_kind = Discord_gateway_state.mention_kind =
  | User_mention
  | Role_mention
  | Channel_mention

type resolved_mention = Discord_gateway_state.resolved_mention =
  { mention_id : string
  ; mention_name : string option
  ; mention_kind : mention_kind
  ; raw_mention : string
  }

type gateway_event = Discord_gateway_state.dispatched_event =
  | Ready of
      { session_id : string
      ; resume_gateway_url : string
      ; bot_user_id : string
      ; bot_user_name : string option
      ; guild_ids : string list
      }
  | Message_create of
      { channel_id : string
      ; guild_id : string option
      ; message_id : string
      ; author_id : string
      ; author_name : string option
      ; guild_nickname : string option
      ; attachments : Discord_gateway_state.inbound_attachment list
      ; rich_content : Discord_message_body.t
      ; raw_content : string
      ; resolved_mentions : resolved_mention list
      ; bot_user_id : string option
      ; mention_user_ids : string list
      ; mentions_bot : bool
      ; explicit_mentions_bot : bool
      ; replies_to_bot_with_ping : bool
      ; author_is_bot : bool
      ; author_is_user_message : bool
      ; message_reference_channel_id : string option
      ; message_reference_message_id : string option
      ; referenced_message_author_id : string option
      }
  | Reaction_add of
      { channel_id : string
      ; message_id : string
      ; guild_id : string option
      ; user_id : string
      ; reactor_name : string option
      ; emoji : string
      ; message_author_id : string option
      ; bot_user_id : string option
      }
  | Thread_tracked of
      { thread_id : string
      ; parent_channel_id : string
      }
  | Threads_bulk_tracked of
      { threads : (string * string) list
      }
  | Thread_removed of
      { thread_id : string
      }
  | Ignored of string

type trigger_policy = Discord_gateway_state.trigger_policy =
  | Mention_only
  | Mention_or_thread
  | User_only of string
  | All

val intents_bitmask : intent list -> int

(** {1 Run loop} *)

val run :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  token:string ->
  intents:intent list ->
  trigger_policy:(unit -> trigger_policy) ->
  on_event:(gateway_event -> unit) ->
  on_interaction:(Discord_interaction.t -> unit) ->
  on_ambient:(gateway_event -> unit) ->
  on_phase_change:(unit -> unit) ->
  unit ->
  unit
(** Connect to Discord Gateway, identify with [intents], dispatch
    events that pass [trigger_policy] to [on_event]. Blocks until
    [sw] is closed or the state machine enters a terminal {!Discord_gateway_state.Failed}
    state (fatal Discord close code).

    [on_ambient] receives [Message_create] events that fail [trigger_policy]
    and all [Reaction_add] events, excluding the bot's own. The consumer
    applies the channel binding. Reactions are record-only.

    A single dispatch fiber invokes [on_event] and [on_ambient] in Gateway
    order, independently of the socket drive and heartbeat. If its bounded
    queue fills, the socket is closed before the next dispatch is applied.
    A reconnect waits for admitted dispatches to finish, then uses the last
    sequence accepted by the drive when the session supports resuming.

    [on_phase_change] runs when the published connection state moves to
    another phase ({!Discord_gateway_state.same_phase}), including release.
    A sequence update within the same phase leaves it idle. The callback
    must return synchronously and without raising.

    Internally:
    1. Create {!Discord_gateway_state.t} with [trigger_policy]. [trigger_policy] is read
       again before every step, so an operator changing it takes effect on the
       next inbound message rather than at the next reconnect.
    2. Open WSS, fork heartbeat fiber, read loop.
    3. Parse frames, step the state machine, and reserve dispatch capacity
       before publishing the next state and running the socket effects.
    4. On [Close_wss] effect: tear down, reschedule per backoff.

    Run on a fiber owned by [sw]. Cancelling that fiber tears down the
    sockets, dispatcher and heartbeat owned by this call. *)

(** {1 Connection state} *)

val connection_state : unit -> Discord_gateway_state.connection_state
(** Last connection state published by the {!run} loop's state machine.
    [Disconnected] until [run] has started. One gateway per process
    (single bot token); written only by [run], safe to read from any
    fiber. Feeds connector presence ([Channel_gate_discord_state]). *)

val set_presence : Discord_gateway_state.presence_status -> unit
(** [set_presence status] pushes a [Status_change] input into the
    gateway's drive loop. When connected, the bot's Discord presence
    updates immediately (online/idle/dnd/invisible). When disconnected,
    the request is logged and dropped.

    Thread-safe: may be called from any fiber. *)

module For_testing : sig
  type 'conn transport =
    { connect : sw:Eio.Switch.t -> url:string -> 'conn
    ; read : 'conn -> Discord_wss_connection.inbound
    ; send_text : 'conn -> string -> unit
    ; close : 'conn -> unit
    ; spawn : 'conn -> (unit -> unit) -> unit
    }

  val run_with_transport :
    ?hello_timeout_s:float ->
    transport:'conn transport ->
    dispatch_capacity:int ->
    sw:Eio.Switch.t ->
    env:Eio_unix.Stdenv.base ->
    token:string ->
    intents:intent list ->
    trigger_policy:(unit -> trigger_policy) ->
    on_event:(gateway_event -> unit) ->
    on_interaction:(Discord_interaction.t -> unit) ->
    on_ambient:(gateway_event -> unit) ->
    on_phase_change:(unit -> unit) ->
    unit ->
    unit
  (** The production drive with a replaceable socket and dispatch capacity. *)

  val reader_should_continue_after_input :
    Discord_gateway_state.input -> bool

  val step_with_current_policy :
    Discord_gateway_state.t ->
    trigger_policy:(unit -> Discord_gateway_state.trigger_policy) ->
    now_mono:float ->
    Discord_gateway_state.input ->
    Discord_gateway_state.t * Discord_gateway_state.gateway_effect list
  (** The step the run loop takes: the current policy is applied to the state
      immediately before the transition. Held by a test so the re-read cannot
      be dropped without something going red. *)
end
