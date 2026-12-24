(** Slack_socket_client — I/O layer that drives {!Slack_gateway_state}.

    Thin wrapper, mirroring {!Discord_gateway_client}: fetch a WSS URL via
    [apps.connections.open], open it with {!Discord_wss_connection} (the same
    ws-direct+TLS transport Discord uses — Slack WSS URLs are the same shape),
    parse envelopes, feed them to {!Slack_gateway_state.step}, and run the
    returned effects (ack each envelope, emit events, reconnect on backoff). *)

(** Re-export the caller-facing types so callers don't reach into the state
    machine module directly. *)
type slack_event = Slack_gateway_state.slack_event
type trigger_policy = Slack_gateway_state.trigger_policy

(** Which Keeper's app a connection belongs to, and the bot it speaks as. An
    app opens only once [auth.test] and [bots.info] named its bot (RFC
    a-keeper-has-its-own-slack-app §3.3 step 2). *)
type identity = { keeper_name : string; bot : Slack_app.bot_identity }

type opening
(** A single-use Socket Mode URL from [apps.connections.open]. *)

val opening : string -> opening
(** Wrap the URL for the first connection attempt only. *)

val run :
  ?initial:opening ->
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  identity:identity ->
  app_token:string ->
  ping_every_s:float ->
  reconnect_waits:Slack_gateway_state.reconnect_waits ->
  trigger_policy:(unit -> trigger_policy) ->
  on_event:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
  on_ambient:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
  on_thread_message:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
  unit ->
  unit
(** Connect to Slack Socket Mode and dispatch events that pass
    [trigger_policy] to [on_event]. Blocks until [sw] is closed or the
    state machine enters a terminal {!Slack_gateway_state.Failed} state.

    - [identity] names the Slack app this connection belongs to. Each state
      machine step writes its connection state into that app's
      {!Slack_apps} entry, which connector presence reads; a move to another
      phase announces the change there ({!Slack_apps.set_connection}).
    - Each [hello] is compared with the app table
      ({!Slack_apps.claim_keeper_hello}),
      and before each input the loop asks whether another app's [hello]
      closed this one ({!Slack_apps.closed_by_other}); see
      {!For_testing.input_to_step}.
    - [app_token] is the Slack app-level token ([xapp-...]) used for
      [apps.connections.open] (the WSS URL fetch). It is never sent over the
      wire to Slack after that — the URL itself carries the credential.
    - [ping_every_s] (more than zero) is how often each connection sends a
      WebSocket Ping. When that long passes after a Ping with no frame from
      Slack, the connection counts as closed and the app reconnects
      ({!Discord_wss_connection.Ping_every}).
    - [reconnect_waits] is how long the app waits before it opens the
      connection again ({!Slack_gateway_state.next_wait_sec}); each wait is
      then drawn at random between 75% and 125% of itself.
    - The bot's own Slack user id from [identity] gates [mentions_bot] on
      inbound [message] events. The bot token ([xoxb-...]) for outbound REST
      is the senders' concern, not this loop's.
    - [on_event] receives [Message_create] / [App_mention] events that pass the
      trigger policy, and a [Reaction_added] on a message the bot wrote that
      the policy takes as a turn (none under [Mention_only]).
      Ignored events do not start a turn.
    - [on_ambient] receives the record-only lane (parity with the Discord gateway): human
      [Message_create] events that failed the trigger policy and
      [Reaction_added] events from users other than the bot itself that the
      policy does not take as a turn. It must
      not start a turn.
    - [on_thread_message] receives a person's thread reply that the trigger
      policy left to the host ({!Slack_gateway_state.Emit_thread_message}).
      The host decides whether it is a turn or ambient.

    Event callbacks must return actual durable host acceptance (or a deliberate
    typed ignore), never an asynchronous handoff receipt. A refusal or callback
    exception withholds ACK; cancellation propagates. Duplicate delivery keeps
    the original event ID and reaches the host again. Control envelopes retain
    their ordinary transport ACK. The network ACK is not a domain completion.

    Reactions and session stops ask Slack about the actor. These reads
    and already acknowledged questions run on [sw] with bounded
    concurrency. A reaction or stop is acknowledged only on its original
    connection, after admission. Other events run in arrival order.

    Internally:
    1. Create {!Slack_gateway_state.t} with [trigger_policy]. [trigger_policy] is read
       again before every step, so an operator changing it takes effect on the
       next inbound message rather than at the next reconnect.
    2. [Apps_connections_open] consumes the single-use URL supplied by a
       live save for the first connection. Startup from disk and every
       subsequent attempt call {!Slack_rest_client.send} with the app token
       for a fresh WSS URL before {!Discord_wss_connection.connect}. A
       non-retryable failure ({!Slack_app.retryable}) closes the app.
    3. Reader fiber on the connection's session switch: [read] →
       [Slack_gateway_state.parse_envelope] → [Envelope_received] → [step] →
       run effects ([Send_ack] via [send_text], [Emit_event] via [on_event]).
    4. On [Close_wss]/[Schedule_backoff]: tear down, sleep, re-open.

    No-ops (logs a warning, returns immediately) when [app_token] is empty, so a
    server without Slack configured is unaffected. *)

val fetch_wss_url :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  app_token:string ->
  unit ->
  (string, Slack_app.slack_call_error) result
(** [apps.connections.open] asked once with the app-level token: the WSS URL
    Slack answers, or the typed failure. {!run} consumes [initial] once
    if present and always asks for a fresh URL on reconnect. *)

module For_testing : sig
  type 'conn transport =
    { connect : sw:Eio.Switch.t -> url:string -> 'conn
    ; read : 'conn -> Discord_wss_connection.inbound
    ; send_text : 'conn -> string -> unit
    ; close : 'conn -> unit
    ; spawn : 'conn -> (unit -> unit) -> unit
    }

  val run_with_transport :
    ?initial:opening ->
    ?hello_timeout_s:float ->
    transport:'conn transport ->
    fetch_url:(unit -> (string, Slack_app.slack_call_error) result) ->
    claim_hello:(app_id:string option -> (unit, Slack_app.identity_rejection) result) ->
    closed_by_other:(unit -> Slack_app.identity_rejection option) ->
    on_connection_state:(Slack_gateway_state.connection_state -> unit) ->
    sw:Eio.Switch.t ->
    env:Eio_unix.Stdenv.base ->
    bot_user_id:string option ->
    reconnect_waits:Slack_gateway_state.reconnect_waits ->
    trigger_policy:(unit -> trigger_policy) ->
    on_event:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    on_ambient:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    on_thread_message:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    unit ->
    unit
  (** The production drive with replaceable WSS transport, URL fetcher,
      app-table hooks, and handshake deadline. *)

  val reader_should_continue_after_input : Slack_gateway_state.input -> bool

  val next_url :
    opening option ->
    fetch:(unit -> (string, Slack_app.slack_call_error) result) ->
    (string, Slack_app.slack_call_error) result

  val deliver :
    admit:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    send_ack:(string -> unit) ->
    Slack_gateway_state.delivery ->
    (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
  (** The actual delivery boundary used by the socket loop. No ACK on host
      refusal/exception; the ACK function runs only after the host receipt.
      An ACK exception propagates: the durable original remains replayable. *)

  val hand_over :
    sw:Eio.Switch.t ->
    slots:Eio.Semaphore.t ->
    admit:(slack_event -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
    send_ack:(string -> unit) ->
    refused:(string -> unit) ->
    Slack_gateway_state.delivery ->
    unit
  (** [deliver] as the loop calls it. Reactions, session stops and questions
      take a shared slot before forking on [sw]. Other callbacks run before
      return. [refused] hears host refusals and failed asynchronous ACKs. *)

  val input_to_step :
    closed_by_other:(unit -> Slack_app.identity_rejection option) ->
    claim_hello:(app_id:string option -> (unit, Slack_app.identity_rejection) result) ->
    Slack_gateway_state.t ->
    Slack_gateway_state.input ->
    Slack_gateway_state.input
  (** The input the loop steps on (RFC a-keeper-has-its-own-slack-app §3.3
      step 6). Unless the app is closed: another app's closing replaces any
      input with [Identity_rejected]; in [Awaiting_hello] a [hello] whose
      claim is refused becomes [Identity_rejected]. *)

  val wss_url_of_response :
    status:int -> body:string -> (string, Slack_app.slack_call_error) result
  (** Reads an [apps.connections.open] answer. *)

  val step_with_current_policy :
    Slack_gateway_state.t ->
    trigger_policy:(unit -> Slack_gateway_state.trigger_policy) ->
    now_mono:float ->
    Slack_gateway_state.input ->
    Slack_gateway_state.t * Slack_gateway_state.gateway_effect list
  (** The step the run loop takes: the current policy is applied to the state
      immediately before the transition. Held by a test so the re-read cannot
      be dropped without something going red. *)
end
