(** Discord_gateway_state — pure state machine for the Discord
    Gateway v10 lifecycle.

    The caller supplies a state, a monotonic timestamp and a typed
    event (a parsed frame, clock tick or supervision signal).
    Discord_gateway_client interprets the returned {!gateway_effect} list.

    Rationale:

    - Unit tests feed recorded frames to the state machine.
    - Reconnect, resume and heartbeat decisions depend only on the
      state, [now_mono] and the event passed to {!step}.
    - The I/O layer reads a frame, calls {!step} and executes each
      returned {!gateway_effect} in order.

    Closed sums everywhere. New opcode / state / effect must be added
    explicitly; warning [-w +4] (fragile match) blocks catch-all
    [_ -> Ok ()] anti-patterns.

    See also:
    - Discord Developer Docs — Gateway v10 opcodes and lifecycle *)

(** {1 Opcodes — closed sum of the ones we handle} *)

(** Discord Gateway opcodes. Closed sum: only the opcodes this client
    speaks or interprets are listed. For an unknown opcode,
    {!parse_frame} returns [Error] and the caller supplies [Frame_parse_error]. *)
type opcode =
  | Op_dispatch          (** 0 — server → client event. *)
  | Op_heartbeat         (** 1 — bidirectional liveness ping. *)
  | Op_identify          (** 2 — client → server authentication. *)
  | Op_status_update     (** 3 — client → server presence update. *)
  | Op_resume            (** 6 — client → server replay request. *)
  | Op_reconnect         (** 7 — server tells us to disconnect+resume. *)
  | Op_invalid_session   (** 9 — server rejects our session; may be resumable. *)
  | Op_hello             (** 10 — server → client on connect, carries [heartbeat_interval]. *)
  | Op_heartbeat_ack     (** 11 — server acknowledges our heartbeat. *)

val opcode_to_int : opcode -> int
val opcode_of_int : int -> (opcode, string) result
(** Total inverse. [Error] for any unknown opcode (decoded but
    rejected). *)

(** {1 Intents} *)

(** Re-exported from Discord_gateway_client. Closed sum. *)
type intent =
  | Guilds
  | Guild_messages
  | Message_content
  | Guild_message_reactions
  | Direct_messages
  | Direct_message_reactions

val intents_bitmask : intent list -> int

(** {1 Mention resolution metadata} *)

type mention_kind =
  | User_mention
  | Role_mention
  | Channel_mention

(** Structured mention discovered in message content. [mention_name] is
    [Some] for user mentions when Discord's [mentions] array supplied a
    display name; role and channel mentions are currently recorded with
    [None] until a guild cache is wired in. *)
type inbound_attachment = Discord_attachment.metadata =
  { ia_id : string
  ; ia_filename : string
  ; ia_size : int option
  ; ia_content_type : string option
  }
(** Metadata carried into a turn. Discord CDN URLs expire. The
    attachment ID lets a bound turn fetch a fresh URL from the original
    message without putting the signed URL in the prompt or the ledger.
    Components may omit a size or a media type, represented as [None]. *)

(* The readable body of a message: its text, plus one line per attachment.
   Discord sends [content] empty when a file is posted with no caption, so
   the files are the whole message and dropping them drops it entirely.
   Nonblank content is preserved verbatim before the file lines. *)
val content_with_attachments :
  content:string -> attachments:inbound_attachment list -> string

type inbound_body =
  { text : string
  ; content : string
  ; rich_omitted : bool
  }

val inbound_body :
  max_bytes:int -> authored_content:string -> rich_content:Discord_message_body.t ->
  attachments:inbound_attachment list -> inbound_body
(** Reserve the authored text and file lines first. Only the intervening
    display data can be shortened. [text] omits the file lines for the
    timeline. [rich_omitted] survives even when no marker can fit.
    A mandatory body over budget still reaches the caller's validation. *)

type resolved_mention =
  { mention_id : string
  ; mention_name : string option
  ; mention_kind : mention_kind
  ; raw_mention : string
  }

val user_display_name : Yojson.Safe.t -> string option
(** A Discord user object's [global_name], else its [username]. *)

val resolved_mentions_of_message : Yojson.Safe.t -> resolved_mention list
(** The mentions in a Discord message object's [content], user mentions named
    from its [mentions] array. *)

val name_place_mentions :
  channel_name:(string -> string option) ->
  role_name:(string -> string option) ->
  resolved_mention list ->
  resolved_mention list
(** Name each role and channel mention with the given lookups; user mentions
    keep the names Discord supplied. A name containing [@] or a backtick is
    left out, so it keeps its wire form. *)

val render_content :
  self:Connector_self_mention.t ->
  resolved_mentions:resolved_mention list ->
  string ->
  string
(** Renders a message's [raw_content] for the Keeper bound to its channel.
    A user mention whose id equals [self]'s [bot_user_id] becomes
    [@keeper_name]. Every other mention takes the name in [resolved_mentions]:
    a user becomes [@name], a channel [#name] and a role [[role: name]]. A
    mention without a name keeps its wire form. *)

(** {1 Dispatched events surfaced to caller} *)

(** Re-exported from Discord_gateway_client. Closed sum. *)
type dispatched_event =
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
        (** Guild snowflake when Discord includes one. Direct messages and
            some partial payloads omit it. *)
      ; message_id : string
      ; author_id : string
      ; author_name : string option
        (** Display name: [author.global_name] when set, else
            [author.username]; [None] only when the payload carries
            neither. *)
      ; guild_nickname : string option
        (** Nonblank [member.nick] observed in this guild. It is a label for
            this message's author in this guild. [author_id] is unchanged. *)
      ; attachments : inbound_attachment list
        (** Visible files, excluding spoilers and unreferenced V2 uploads.
            Required fields per the
            Attachment object are [id], [filename], [size], [url] and
            [proxy_url]; [content_type] is optional and stays [None] rather
            than being guessed from the name.

            An app without the [MESSAGE_CONTENT] intent is served an empty
            array rather than an error, so "no files" and "not allowed to see
            files" look the same here. MASC asks for that intent in
            [default_intents], which is what makes this field mean what it
            says. *)
      ; rich_content : Discord_message_body.t
      ; raw_content : string
        (** The message text as Discord sent it, mentions still
            [<@snowflake>]. {!render_content} names them once the channel
            binding says who the bot is. *)
      ; resolved_mentions : resolved_mention list
        (** Structured mentions found in [raw_content]. *)
      ; bot_user_id : string option
        (** The bot identity this message was decoded against; [mentions_bot]
            and [explicit_mentions_bot] were judged with it. *)
      ; mention_user_ids : string list
            (* The structured [mentions] member ids are
               kept at decode instead of being reduced to a bot bool;
               the gate maps what its bindings can resolve. *)
      ; mentions_bot : bool
      ; explicit_mentions_bot : bool
        (** [true] only when message [content] contains a literal
            Discord user mention for the bot, e.g. [<@123>] /
            [<@!123>]. Discord may also include the bot in
            [mentions] for reply-pings; those do not set this
            field. See [replies_to_bot_with_ping]. *)
      ; replies_to_bot_with_ping : bool
        (** [true] when the message is a reply ([type] 19) to a message
            this bot wrote ([referenced_message.author]) and [mentions]
            name the bot. Such a reply calls the bot as a typed mention
            does. [mentions] is read as the sign that the reply ping is
            on: Discord documents [type] and [referenced_message], not
            what [mentions] holds for a reply. A reply whose replied-to
            message was not sent with the event is [false]. With a typed
            mention in the same reply it is [true] whatever the ping. *)
      ; author_is_bot : bool
        (** [true] when the author is another automated account —
            [author.bot] is set or the message was generated by a
            webhook ([webhook_id] present). Suppresses turn-starts
            under the ambient policies ([All] / [Mention_only] /
            [Mention_or_thread]) so two bots cannot drive a reply loop;
            [User_only id] still honors an explicit per-snowflake opt-in. *)
      ; author_is_user_message : bool
        (** The original payload proves a user-authored default message or
            reply from its original channel. This proof is withheld for
            forwarded snapshots, crosspost copies, webhooks, bot or system
            authors, other message kinds and malformed authorship fields. *)
      ; message_reference_channel_id : string option
      ; message_reference_message_id : string option
      ; referenced_message_author_id : string option
      }
  | Reaction_add of
      { channel_id : string
      ; message_id : string  (** The message the reaction was put on. *)
      ; guild_id : string option  (** [None] in a direct message. *)
      ; user_id : string  (** The account that reacted. *)
      ; reactor_name : string option
        (** The server nickname, else the display name, from [member]. [None]
            when Discord sends no [member], as for a direct message. *)
      ; emoji : string  (** One Unicode emoji, or a server emoji as [name:id]. *)
      ; message_author_id : string option
        (** Who wrote the reacted-to message, when Discord says. *)
      ; bot_user_id : string option
        (** The bot identity the event was decoded against. *)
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
      (** A Discord thread was deleted or archived. The state machine
          removes it from [thread_parents]; the I/O layer should clean
          its mutable registries accordingly. *)
  | Ignored of string  (** Known dispatch type we deliberately don't surface. *)

(** {1 Inbound frame — what comes off the wire} *)

(** A Discord Gateway frame after JSON parse. Opcode-tagged.
    Sequence number [s] is only present for dispatch frames. *)
type frame =
  { op : opcode
  ; s : int option       (** Sequence number (op 0 dispatches only). *)
  ; t : string option    (** Dispatch event name (op 0 dispatches only). *)
  ; d : Yojson.Safe.t    (** Payload. *)
  }

(** {1 Connection lifecycle states} *)

(** Where we are in the connection's life. Closed sum.

    Transition diagram (only legal transitions exist):
    {v
        Disconnected --[connect_requested]--> Awaiting_hello
        Awaiting_hello --[Op_hello]--> Identifying | Resuming
        Identifying --[READY dispatch]--> Connected
        Resuming --[RESUMED dispatch]--> Connected
        Resuming --[Op_invalid_session resumable=false]--> Identifying
        Connected --[Op_reconnect]--> Reconnect_pending
        Connected --[heartbeat ack timeout]--> Reconnect_pending
        Reconnect_pending --[backoff elapsed]--> Awaiting_hello
        any --[fatal]--> Failed
    v} *)
type connection_state =
  | Disconnected
  | Awaiting_hello       (** WSS connected, waiting for op 10. *)
  | Identifying          (** Sent op 2, waiting for READY. *)
  | Resuming             (** Sent op 6, waiting for RESUMED or op 9. *)
  | Connected of { session_id : string; last_seq : int option }
  | Reconnect_pending of { backoff_until_mono : float; resumable : bool }
  | Failed of string     (** Non-recoverable. Supervisor escalates. *)

val same_phase : connection_state -> connection_state -> bool
(** Whether two states are the same phase for a reader: the same constructor,
    and the same reason when both failed. A new sequence number in
    [Connected], or a new backoff in [Reconnect_pending], is the same phase. *)

(** {1 Input — what feeds the state machine} *)

(** Discord presence status values for STATUS_UPDATE (opcode 3).
    Used to control the bot's visual status in the member list. *)
type presence_status =
  | Online    (** Green circle — bot is active. *)
  | Idle      (** Yellow moon — bot has been inactive. *)
  | Dnd        (** Red circle — bot should not be disturbed. *)
  | Invisible  (** Appears offline but can still receive events. *)

val presence_status_to_string : presence_status -> string

(** All events the state machine consumes. Closed sum. *)
type input =
  | Connect_requested          (** External: start a connection. *)
  | Frame_received of frame    (** Parsed inbound frame. *)
  | Frame_parse_error of string (** Decoded JSON, failed schema. *)
  | Wss_closed of { code : int; reason : string }
  | Connect_failed of { reason : string }
      (** Socket never came up (DNS / connect / TLS handshake failure), as
          opposed to [Wss_closed] where an established session ended. Drives
          the same backoff reconnect path. *)
  | Heartbeat_tick             (** Clock fired heartbeat interval. *)
  | Heartbeat_ack_timeout      (** No ack within 2x interval. *)
  | Hello_timeout
      (** Dedicated [Awaiting_hello] handshake deadline elapsed before [Op_hello]. *)
  | Backoff_elapsed            (** Reconnect timer fired. *)
  | Status_change of presence_status
      (** External: update bot presence. Only effective in [Connected] state. *)

(** {1 Output — what the state machine asks the I/O layer to do} *)

(** Side effects the I/O layer must perform. Closed sum.

    Named [gateway_effect] (not [effect]) because [effect] is a
    reserved keyword in OCaml 5 (algebraic effect handlers). *)
type gateway_effect =
  | Open_wss of { url : string }
  | Close_wss of { code : int; reason : string }
  | Send_frame of frame
  | Schedule_heartbeat of { interval_ms : int }
  | Schedule_backoff of { delay_ms : int }
  | Respond_to_interaction of Discord_interaction.t
  | Emit_event of dispatched_event   (** Surface to caller's on_event. *)
  | Emit_ambient of dispatched_event
      (** Record-only delivery of what the bot did not do itself: a
          [Message_create] that failed [trigger_policy], or a
          [Reaction_add] under any policy. The I/O layer persists it to the
          bound keeper's lane history as the binding's stance says; it must
          not start a turn. *)
  | Log of { level : [ `Info | `Warn | `Error ]; message : string }

(** {1 Configuration} *)

type config =
  { token : string
  ; intents : intent list
  ; bot_user_id : string option
      (** Filled in after first READY. While [None], MESSAGE_CREATE and
          MESSAGE_REACTION_ADD dispatches are held in {!t} and routed, in
          arrival order, once READY names the bot — the self-echo guard never
          judges an event without the bot's identity. *)
  ; trigger_policy : trigger_policy
  }

and trigger_policy =
  | Mention_only
  | Mention_or_thread
      (** Mention in regular channels, auto-respond in Discord threads. *)
  | User_only of string  (** A stored invalid ID never matches an author. *)
  | All

val parse_trigger_policy : string -> (trigger_policy, string) result
(** Validates new settings and bindings. Accepts exactly
    ["mention_only"], ["mention_or_thread"], ["user_only:<snowflake>"], ["all"]. Anything
    else returns [Error] — no string-classifier inference. *)

val parse_stored_trigger_policy : string -> (trigger_policy, string) result
(** Read runtime.toml, a binding or a saved override. Keep a nonempty [user_only]
    ID verbatim even if malformed so the restriction can be seen and removed. *)

val validate_trigger_policy : trigger_policy -> (unit, string) result
(** Require a Discord user snowflake when writing a [User_only] policy. *)

val message_starts_turn :
  trigger_policy ->
  author_id:string ->
  author_is_bot:bool ->
  explicit_mentions_bot:bool ->
  replies_to_bot_with_ping:bool ->
  is_thread:bool ->
  bool
(** Whether a message someone else wrote starts a turn under [policy]. Bot
    and webhook authors start one only under [User_only] naming them. The
    state machine judges the connector policy with it; the ingress judges
    again when the channel's binding sets its own. *)

val trigger_policy_to_string : trigger_policy -> string
(** Serialize the policy for storage, diagnostics and API exposure. *)

(** {1 The state machine itself} *)

type t
(** Opaque state. Carries [connection_state], [config], last sequence,
    reconnect backoff history (for exponential growth), bot identity,
    dispatches deferred until READY. *)

val create : config:config -> t

val awaiting_hello_timeout_seconds : float
(** Maximum time to remain in {!Awaiting_hello} before timing out and
    reconnecting. Used by both the state machine's [Heartbeat_tick]
    safety net and {!Discord_gateway_client}'s explicit handshake timer. *)

val state : t -> connection_state
val config : t -> config
val resume_context : t -> (string * int option) option

val with_trigger_policy : t -> trigger_policy -> t
(** Replace the trigger policy carried in [config], leaving every other field
    of the state alone. The I/O layer applies this immediately before each
    {!step} so a policy an operator changes takes effect on the next inbound
    message without a restart. *)

(** {2 Transition function} *)

val step : t -> now_mono:float -> input -> t * gateway_effect list
(** Pure transition. Given the state, timestamp and input, returns the
    new state and the effects the I/O layer must run, in order.

    - [now_mono] is the monotonic clock at input arrival, used to
      compute heartbeat intervals and reconnect backoff deadlines.
    - The effect list may be empty; never [None].
    - Reentrant. No global state.

    This is the SUT for Phase 1.6 unit tests. *)

(** {1 Frame parsing — what the I/O layer calls before [step]} *)

val parse_frame : Yojson.Safe.t -> (frame, string) result
(** Parse a Discord Gateway JSON envelope into a typed {!frame}.
    Rejects unknown opcodes (caller should pass the result through
    [step] as either [Frame_received] on [Ok] or [Frame_parse_error]
    on [Error]). *)

val encode_frame : frame -> Yojson.Safe.t
(** Serialize a typed frame back to JSON for outbound writes. *)

(** {1 Decoding dispatch payloads} *)

val decode_dispatch :
  bot_user_id:string option ->
  event_name:string ->
  payload:Yojson.Safe.t ->
  (dispatched_event, string) result
(** Decode an op 0 dispatch by event name (Discord's frame.t field,
    renamed [event_name] here to avoid clashing with our opaque
    [type t]). Unknown event names return [Ok (Ignored name)] —
    known unknowns, not a silent swallow. JSON shape errors return
    [Error]. *)
