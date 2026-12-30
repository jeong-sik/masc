(** Slack_gateway_state — pure state machine for the Slack Socket Mode lifecycle.

    Zero I/O. All inputs are typed (parsed envelopes + supervision signals); all
    outputs are typed [gateway_effect]s that the I/O layer ([Slack_socket_client])
    interprets.

    This mirrors {!Discord_gateway_state} but is simpler: Slack Socket Mode has no
    client-sent heartbeat opcode (the ws-direct endpoint auto-replies to RFC 6455
    Ping frames), no resume (reconnect is always a fresh [apps.connections.open]
    → new WSS URL), and no identify frame (the WSS URL from
    [apps.connections.open] already carries the app-level token). What Slack adds
    is a per-envelope ack: each envelope received must be answered with a
    [Send_ack of {envelope_id}] or Slack will retransmit and eventually drop the
    connection.

    See: lib/gate/discord_gateway_state.mli, the Discord state machine
    this module is modeled on. *)

(** {1 Envelope — what comes off the wire} *)

(** The Slack Socket Mode envelope [{type}] field. Closed sum of what we handle;
    unknown types surface as {!Envelope_parse_error}, never a catch-all. *)
type envelope_kind =
  | Hello_env of { app_id : string option }
      (** [type: "hello"] — sent once on connect. [app_id] is
          [connection_info.app_id]: the app the app-level token belongs to
          (RFC a-keeper-has-its-own-slack-app §3.3). [None] when the hello
          names none. The state machine carries it; the I/O layer compares
          it with the other apps. *)
  | Events_api_env         (** [type: "events_api"] — [payload.event] is the real event. *)
  | Disconnect_env of { reason : string }  (** [type: "disconnect"] — must reconnect. *)
  | Reconnect_env          (** [type: "reconnect"] — Slack asks for a fresh connection. *)
  | Interactive_env
      (** [type: "interactive"] — a person used a block element, such as the
          feedback buttons. *)
  | Ignored_env of string  (** Known envelope type we don't act on (slash_commands). *)

(** {!Slack_file_object.access}. *)
type file_access = Slack_file_object.access =
  | Visible
  | Check_file_info
  | Unknown_access of string
  | Malformed_access

(** A file on an inbound message: {!Slack_file_object.t}. *)
type inbound_file = Slack_file_object.t =
  { if_id : string
  ; if_creator : Slack_file_object.creator option
  ; if_name : string option
  ; if_mimetype : string option
  ; if_size : int option
  ; if_permalink : string option
  ; if_access : file_access option
  ; if_url_private : string option
  ; if_url_private_download : string option
  ; if_preview_url : string option
  }

(** The readable body of a message: its text, plus one line per file. A file
    posted with no message arrives with [text] empty, so the files are the whole
    message and dropping them drops it entirely. Nonblank text is preserved
    verbatim before the file lines. *)
val text_with_files : text:string -> files:inbound_file list -> string

(** Where a message was written, from the event's [channel_type]. Slack names
    five values for message events: [channel], [group], [im], [mpim] and
    [app_home]. A direct message to the app is [Direct_message]; under Slack's
    [agent_view] every such DM is the agent conversation. *)
type conversation_kind =
  | Public_channel
  | Private_channel
  | Direct_message
  | Group_direct_message
  | App_home_messages

val channel_type_of_conversation_kind : conversation_kind -> string
val conversation_kind_of_channel_type : string -> conversation_kind option
(** Slack's [channel_type] vocabulary shared by wire events and recorded
    admissions. [None] means the supplied word is unknown. *)

(** Whether a person wrote a [message] event or history row, from its
    [subtype]: none, [file_share], [thread_broadcast] or [me_message] is
    [Written_by_person]. Every other subtype (an edit, a deletion, a join, a
    bot or integration post) is [Room_change] with the subtype's name. The
    Socket Mode decoder and the history poll ask this one question. *)
type message_authorship =
  | Written_by_person
  | Room_change of string

val message_authorship : string option -> message_authorship

(** One context entity Slack sends inside [context.entities[]] /
    [app_context.entities[]] on [app_context_changed], [app_home_opened], and
    [message.im] (https://docs.slack.dev/reference/events/app_context_changed). *)
type app_context_entity =
  | Channel_context of { channel_id : string; team_id : string option }
  | Message_context of { channel_id : string; message_ts : string; team_id : string option }
  | Other_context of { entity_type : string }

val format_app_context_entity : app_context_entity -> string

type message_coordinates = { channel_id : string; ts : string }
(** Ephemeral inputs to the existing receipt key. Never log their values. *)

type skipped_event =
  | Unhandled of string
  | Invalid_bot_identity of message_coordinates option
      (** No message reference when either coordinate is absent or ambiguous. *)

(** A Slack event inside an [events_api] envelope ([payload.event]). Closed sum of
    the events this gateway surfaces to the caller; others are {!Ignored_event}.

    A [message] event becomes [Message_create] only when
    {!message_authorship} says a person wrote it. Every other subtype decodes
    to [Ignored_event (Unhandled "message.<subtype>")]. *)
type slack_event =
  | Message_create of
      { channel_id : string
      ; thread_ts : string option
      ; user_id : string
      ; user_name : string option
      ; text : string  (** Original wire text for sender controls and mentions. *)
      ; blocks : Slack_block_text.t
          (** What Slack shows in place of [text] ({!Slack_block_text.shown}). *)
      ; ts : string
      ; parent_user_id : string option
          (** Who wrote the thread's first message, for a reply in a thread.
              A person's thread keeps naming that person after the bot
              answers in it. *)
      ; mentioned_user_ids : string list
          (** The users the text mentions ({!Slack_wire_text.user_ids}), both
              [<@U…>] and [<@U…|label>]. *)
      ; mentions_bot : bool
          (** From {!decode_event}: [mentioned_user_ids] names the bot user
              id it was given. A turn the gateway rebuilds from stored
              attention carries the stored fact instead, which also counts
              an [app_mention] for the same message. *)
      ; bot_id : string option  (** App-authored messages never start turns on the message path. *)
      ; files : inbound_file list
      ; conversation : conversation_kind option
          (** [None] when the event carries no [channel_type], or one of no
              value above. *)
      ; team_id : string option
          (** The workspace the Events API wrapper names ([payload.team_id]).
              [None] when the wrapper names none, or the event was decoded
              without one. *)
      ; sender_team_id : string option
          (** The writer's own workspace ({!Slack_writer_team.of_message}). In a Slack
              Connect channel it differs from [team_id]. *)
      ; context_entities : app_context_entity list
          (** What the user is viewing in Slack when [app_context_changed] is
              subscribed, from [context.entities[]] or [app_context.entities[]]. *)
      }
  | App_mention of
      { channel_id : string
      ; conversation : conversation_kind option
          (** Slack may omit [channel_type]. Membership in an allowlisted
              channel then requires an explicit conversation lookup. *)
      ; thread_ts : string option
      ; user_id : string
      ; user_name : string option
          (** The writer's name, as on [Message_create]: what the event
              names, then the user directory and the names written down
              before. *)
      ; text : string  (** Original wire text for sender controls. *)
      ; blocks : Slack_block_text.t  (** As on [Message_create]. *)
      ; ts : string
      ; bot_id : string option
          (** The bot that wrote the mention; [None] for a person. *)
      ; files : inbound_file list
      ; team_id : string option
          (** The workspace the Events API wrapper names ([payload.team_id]),
              as on the [message] event of the same mention. *)
      ; sender_team_id : string option
          (** The writer's own workspace ({!Slack_writer_team.of_message}). *)
      }
  | Reaction_added of
      { channel_id : string
      ; message_ts : string  (** The message reacted to. *)
      ; user_id : string  (** Who reacted. *)
      ; reaction : string  (** The emoji's Slack name, without colons. *)
      ; message_author_id : string option
          (** Who wrote the message ([item_user]). Slack leaves it out for a
              message no user wrote, such as an incoming webhook's. *)
      ; conversation : conversation_kind option
          (** From [item.channel_type], as on [message]. *)
      ; event_ts : string
          (** When they reacted. It tells a reaction taken off and put on
              again from the first one. *)
      ; team_id : string option
          (** The workspace the Events API wrapper names, not the reactor's:
              the event carries none of theirs. *)
      }
      (** An emoji a person or a bot put on a message. A reaction on a file
          is an {!Ignored_event}. *)
  | Agent_session_stopped of
      { user_id : string  (** [event.user], the person who pressed stop. *)
      ; channel_id : string
      ; thread_ts : string
          (** The session's thread: the message the turn answers. *)
      ; event_ts : string
          (** When the button was pressed, on Slack's clock. A stop that
              arrives late still reaches only messages posted before it. *)
      ; team_id : string option
          (** The workspace the Events API wrapper names ([payload.team_id]). *)
      }
      (** A person pressed the stop button of an agent session
          ([agent_session_stopped]). The button shows only while the session
          is [processing]. Slack keeps accepting writes to the stopped thread,
          so stopping the turn is the host's work (RFC
          a-slack-app-is-one-keepers-agent §3.3). *)
  | Feedback_given of
      { feedback : Slack_feedback.t
      ; user_id : string
      ; user_team_id : string option  (** [user.team_id], independent of [team.id]. *)
      ; channel_id : string
      ; message_ts : string  (** The answer the buttons sit under. *)
      ; team_id : string option
          (** The workspace the payload names ([team.id]); [None] for an
              org-wide install. *)
      }
      (** A person pressed masc's feedback button under a Keeper's answer
          ([block_actions] with a [feedback_buttons] action carrying
          {!Slack_feedback.action_id}). The click starts no turn; the host
          counts a rating from the registered owner on the Keeper's current app. *)
  | Question_submitted of Slack_ask_choice.press
  | Tool_approval_action of
      { channel_id : string
      ; message_ts : string  (** The approval prompt message's [ts]. *)
      ; thread_ts : string option
          (** Thread containing the prompt, when present in [container] or
              [message]. *)
      ; user_id : string  (** Clicking Slack user id ([user.id]). *)
      ; keeper_name : string
      ; approval_id : string
      ; decision : Slack_tool_approval.decision
      ; team_id : string option
          (** The workspace the payload names ([team.id]); [None] for an
              org-wide install. *)
      ; user_team_id : string option
          (** The clicking user's own workspace ([user.team_id] of the
              block_actions payload,
              https://docs.slack.dev/reference/interaction-payloads/block_actions-payload).
              [team] is "the workspace the app is installed on", which in a
              Slack Connect channel is not the user's. *)
      }
      (** A person clicked an Approve or Deny button on a Keeper's tool
          approval prompt ([block_actions] with a [button] carrying
          {!Slack_tool_approval.approve_action_id} or
          {!Slack_tool_approval.deny_action_id}). Starts no turn; the host
          verifies app ownership, prompt binding, and user authorization before
          settling the pending wait. *)
  | App_home_opened of
      { channel_id : string
      ; user_id : string
      ; tab : string
      ; context_entities : app_context_entity list
      ; team_id : string option
      }
      (** A user opened the app's Messages or Home tab ([app_home_opened]).
          Observational: logged and counted, starts no turn. *)
  | App_context_changed of
      { user_id : string option
          (** The viewer from [event.user]. [None] when omitted or blank.
              The wrapper's authorizations identify installations. *)
      ; context_entities : app_context_entity list
      ; team_id : string option
      }
      (** The user's active viewing context changed ([app_context_changed]).
          Only an identified owner can update the viewing-context cache.
          Starts no turn. *)
  | Agent_session_title_changed of
      { channel_id : string
      ; thread_ts : string
      ; title : string
      ; team_id : string option
      }
      (** A user renamed an agent session thread ([agent_session_title_changed]).
          Observational: logged and counted, starts no turn. *)
  | Ignored_event of skipped_event

(** An envelope after JSON parse. [envelope_id] is present on every envelope that
    needs an ack (everything except [Hello_env]). [event] is [Some] only for
    [Events_api_env]. *)
type envelope =
  { kind : envelope_kind
  ; envelope_id : string option
  ; event : slack_event option
  }

(** {1 Connection lifecycle states} *)

(** Where we are in the connection's life. Closed sum.

    Transition diagram (only legal transitions exist):
    {v
        Disconnected --[connect_requested]--> Awaiting_hello
        Awaiting_hello --[hello envelope]--> Connected
        Awaiting_hello --[hello_timeout]--> Reconnect_pending
        Connected --[disconnect/reconnect/wss_closed]--> Reconnect_pending
        Reconnect_pending --[backoff_elapsed]--> Awaiting_hello
        Awaiting_hello --[apps.connections.open refused for good]--> Failed
        Awaiting_hello | Connected | Reconnect_pending --[identity_rejected]--> Failed
    v}

    [Failed] is final: nothing leaves it, and an envelope that arrives there
    is neither delivered nor ACKed.

    No [Resuming]/[Identifying]: Slack reconnect is always a fresh
    [apps.connections.open] → new WSS → new [hello], never a resume of a prior
    session. *)
type connection_state =
  | Disconnected
  | Awaiting_hello     (** WSS connected, waiting for [hello] envelope. *)
  | Connected
  | Reconnect_pending of { backoff_until_mono : float; reason : string }
  | Failed of Slack_app.close_reason  (** The app is closed; it does not reconnect. *)

val same_phase : connection_state -> connection_state -> bool
(** Whether two states are the same phase for a reader: the same constructor,
    and the same reason when both failed ({!Slack_app.close_reason_equal}). A
    new backoff or retry reason in [Reconnect_pending] is the same phase. *)

(** {1 Input — what feeds the state machine} *)

type input =
  | Connect_requested             (** External: start a connection. *)
  | Apps_connections_open_succeeded of { url : string }
      (** [POST apps.connections.open] returned a fresh WSS URL — open it. *)
  | Apps_connections_open_failed of { error : Slack_app.slack_call_error }
      (** The URL-fetch call failed. A failure that may pass
          ({!Slack_app.retryable}) reconnects with backoff; any other closes
          the app (RFC a-keeper-has-its-own-slack-app §3.3), so a wrong or
          revoked app-level token is not retried forever. *)
  | Envelope_received of envelope
  | Envelope_parse_error of string
      (** Decoded JSON, failed schema — log and continue, do not crash the reader. *)
  | Wss_closed of { reason : string }
  | Hello_timeout
      (** Dedicated [Awaiting_hello] handshake deadline elapsed without a [hello]
          envelope, independent of WebSocket Ping/Pong liveness. *)
  | Backoff_elapsed                (** Reconnect timer fired. *)
  | Identity_rejected of Slack_app.identity_rejection
      (** The I/O layer found the [hello]'s app id wrong for this app, or
          another app closed this one (RFC a-keeper-has-its-own-slack-app
          §3.3). Closes the app from [Awaiting_hello], [Connected] or
          [Reconnect_pending]. *)

(** A host ingress decision for one original event. A transport ACK is permitted
    only after this receipt. Refusal is retryable by the platform and never
    enters a process-local seen set. *)
type ignored_reason =
  | Bot_echo
  | Bot_thread_reserved
      (** A different bot mention already reserved this thread. Retrying
          the original event is still permitted. No new input was saved. *)
  | Observational_event
  | Empty_message
  | Oversized_message
  | Sender_not_linked
      (** Accounts are in force and no live link names the writer's Slack
          account, which is no guest of the Keeper: the writer was told
          whom to ask to be let in, and no turn ran. *)
  | Sender_not_allowed
      (** The writer's Slack account is linked, and its masc person may not
          send this Keeper a turn. *)
  | Sender_unjudged
      (** The process published no access to judge the writer with, or
          Slack did not say who put a reaction on. *)
  | Link_code_sent
      (** A writer whose Slack account had no live link sent a live link
          code by direct message (RFC a-keeper-app-links-its-owners-slack-account,
          D6). The account was linked to the code's person, or the link
          failed; the writer was told which, and no turn ran. *)
  | Owner_code_sent
      (** An owner code came (user decision 2026-12-22). A live one of that
          Keeper, sent by direct message, registered the account as the
          Keeper's owner, or the registration failed; any other registered
          nobody. The writer was told which, and no turn ran. *)
  | Guest_code_sent
      (** A writer the Keeper does not answer sent a live guest code of
          that Keeper by direct message (user decision 2026-12-18). The
          account was granted as the Keeper's guest, or the grant failed;
          the writer was told which, and no turn ran. *)

type ingress_receipt = Durable_accepted | Intentionally_ignored of ignored_reason
type ingress_refusal = Retryable_refusal of string

type delivery = { envelope_id : string option; event : slack_event }
(** Original transport envelope and original event identity travel together.
    [None] means the incoming envelope carried no ID; it never invents an ACK. *)

(** {1 Output — what the state machine asks the I/O layer to do} *)

(** Side effects the I/O layer must perform. Closed sum.

    Named [gateway_effect] (not [effect]) because [effect] is reserved in OCaml 5. *)
type gateway_effect =
  | Apps_connections_open          (** Fetch a fresh WSS URL (app-level token, [get_sync]). *)
  | Open_wss of { url : string }
  | Close_wss
  | Send_ack of { envelope_id : string }
      (** Ack an envelope — Slack retransmits + eventually drops without it. *)
  | Report_invalid_bot_identity of message_coordinates option
      (** After ACK. No host delivery, retention or invitation. *)
  | Emit_event of delivery      (** Obtain host acceptance before ACK. *)
  | Emit_ambient of delivery
      (** Record-only delivery (parity with the Discord FSM): a
          [Message_create] from a human author that failed [trigger_policy],
          or a [Reaction_added] from someone other than the bot that
          [trigger_policy] does not take as a turn: one on a message the bot
          did not write, and any under [Mention_only]. The I/O layer routes it
          to the caller's [on_ambient]; it must not start a turn. *)
  | Emit_thread_message of delivery
      (** Under [Mention_or_thread], a person's reply in a channel thread
          that does not mention the bot. The host decides: a turn when the
          Keeper has joined that thread, ambient otherwise (RFC
          a-keeper-has-its-own-slack-app §3.5). The state machine keeps no
          record of who joined which thread. *)
  | Schedule_backoff of { delay_sec : float }
  | Log of { level : [ `Info | `Warn | `Error ]; message : string }

(** {1 Configuration} *)

(** Which messages start a turn. A {!Direct_message} or {!App_home_messages}
    from a person is written to the app itself and goes to the sender gate under
    every policy. The app's own replies in that DM ([bot_id] set) start nothing.
    The policy decides channel messages. It names no person: who may talk to a
    Keeper is its owner and the guests its owner invited, which the sender gate
    reads per app, and a Patchbay cable narrows further by writer. *)
type trigger_policy =
  | Mention_only
      (** Only a mention starts a turn in channels. A reaction, even on the
          app's own message, starts none and is only counted. *)
  | Mention_or_thread
      (** A mention starts a turn in channels. A person's reply in a channel
          thread without a mention goes to the host as
          {!Emit_thread_message}: a turn only in a thread the Keeper has
          joined. *)
  | All

val parse_trigger_policy : string -> (trigger_policy, string) result
(** Decodes a configured [slack.trigger_policy] value. Accepts exactly
    ["mention_only"], ["mention_or_thread"], ["all"]. *)

val trigger_policy_to_string : trigger_policy -> string

(** How long to wait before the connection is opened again: the first wait,
    then double the one before, up to the longest. From [slack_socket] in
    runtime.toml. *)
type reconnect_waits =
  { first_wait_sec : float
  ; max_wait_sec : float
  }

type config =
  { trigger_policy : trigger_policy
  ; bot_user_id : string option   (** The bot's own Slack user id, for [mentions_bot]. *)
  ; reconnect_waits : reconnect_waits
  }

(** {1 The state machine itself} *)

val next_wait_sec : reconnect_waits -> int -> float
(** The wait before try number [attempts + 1], in seconds: the first wait,
    doubled once per earlier try, at most the longest. Reconnects use it,
    and so does a call the host retries before the socket opens. *)

type t

val awaiting_hello_timeout_seconds : float
(** Maximum time to remain in {!Awaiting_hello} waiting for Slack's [hello]
    envelope before closing the socket and reconnecting. *)

val create : config:config -> t
val state : t -> connection_state
val config : t -> config

val with_trigger_policy : t -> trigger_policy -> t
(** Replace the trigger policy carried in [config], leaving every other field
    of the state alone. The I/O layer applies this immediately before each
    {!step} so a policy an operator changes takes effect on the next inbound
    message without a restart. *)

val step : t -> now_mono:float -> input -> t * gateway_effect list
(** Pure transition. Given the current state and an input, returns the new state
    and the effects the I/O layer must run, in order.

    - [now_mono] is the monotonic clock at input arrival, used for reconnect
      backoff deadlines.
    - The effect list may be empty; never raises.
    - Reentrant. No global state.

    An emitted event carries its original [envelope_id] in one delivery
    effect. The I/O layer ACKs it only after host durable acceptance. Control
    and intentionally unsurfaced envelopes may produce [Send_ack] directly.
    Question and feedback ACKs acknowledge receipt only. The subsequent edit or
    private notice reports the result of durable answer admission.
    Refused event delivery has no volatile seen state; a retry is emitted again. *)

(** {1 Envelope parsing — what the I/O layer calls before [step]} *)

val parse_envelope : bot_user_id:string option -> Yojson.Safe.t -> (envelope, string) result
(** Parse a Slack Socket Mode JSON envelope into a typed {!envelope}. Rejects
    unknown [{type}] values as [Error] (caller feeds [Envelope_parse_error] to
    [step]). For [events_api], decodes [payload.event] into a {!slack_event};
    [bot_user_id] drives [Message_create.mentions_bot]. *)

(** {1 Decoding events — exposed for unit tests} *)

val decode_event :
  bot_user_id:string option -> team_id:string option -> event_type:string ->
  payload:Yojson.Safe.t -> (slack_event, string) result
(** Decode an [events_api] event by [event.type]. Unknown types return
    [Ok (Ignored_event (Unhandled name))]. *)

val decode_interactive : Yojson.Safe.t -> slack_event
(** Decode an [interactive] [block_actions] payload into {!Feedback_given},
    {!Tool_approval_action}, {!Question_submitted}, or {!Ignored_event}. Unknown or malformed payloads
    become {!Ignored_event} so the gateway ACKs them cleanly. *)
