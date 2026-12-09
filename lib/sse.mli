(** Sse — Server-Sent Events hub for MASC.

    Manages SSE client sessions, event broadcasting, and external subscribers.
    Uses Atomic.t for lock-free session state and Eio.Stream for event delivery.

    @since 0.1.0 *)

(** {1 Types} *)

module SMap : Map.S with type key = string

type session_kind = Transport_metrics.sse_session_kind =
  | Observer
  | Agent_stream
  | Presence

(** A server process serves one workspace base path, so every session and
    subscriber of this hub belongs to it; a target selects by session kind
    and, for [Instance_observers], by the workspace instance an Observer
    registered with. *)
type broadcast_target =
  | All
  | Observers
  | Instance_observers of string
  (** Only Observers that registered for this workspace instance. Capture the
      instance from the source's admitted workspace before an operation;
      reading it later does not identify that operation's owner. *)
  | Presence_only

module About = Sse_about

(** A broadcast names what it is about; a delivery to one session does not,
    because its sender chose the reader already. *)
type delivery_audience =
  | Broadcast_audience of { target : broadcast_target; about : About.t }
  | Session_audience of string

type delivery =
  { event_id : int
  ; frame : string
  ; payload : Yojson.Safe.t
  ; emitted_at : float
  ; audience : delivery_audience
  }
(** Canonical occurrence shared by the replay store and live queues.
    Its id, typed payload, wire frame, producer timestamp, and exact audience
    are allocated once. Transport adapters consume [payload] rather than
    reparsing [frame]. *)

type delivery_stream
(** A registered client's queue, observed whenever a delivery is taken.

    It holds the session's reader function. A reader function answers whether
    the session may read a [Keeper] or [Operators] event; the hub never asks
    it about [Workspace]. It must not block or raise: the hub calls it in the
    fiber that takes for the session ({!take_delivery}), in the fiber that
    replays ({!replay_after_for_session}), and in the publisher's fiber before
    an external subscriber's callback ({!subscribe_external}), never under the
    fan-out lock (RFC keeper-events-reach-their-readers D2). *)

(** Why a client left the registry. Its [on_disconnect] receives the reason
    and closes only the connection that registered it, so a successor that
    reuses the session id is not stopped (#47514). *)
type removal =
  | Unregistered
      (** {!unregister} or {!unregister_if_current} removed it. A delivery its
          queue refused removes it the same way. *)
  | Replaced
      (** A newer registration of the same session took its place. The
          registry does not run this hook. A transport that needs the
          returned previous client's cleanup runs it with [Replaced]. *)
  | Evicted_at_cap
      (** A new session took the place of the oldest at {!max_clients}. *)
  | Idle_expired
      (** {!cleanup_stale} found no delivery or keepalive within its age. *)

type client = {
  id : int;
  kind : session_kind;
  agent_name : string;
  role : Masc_domain.agent_role;
  observer_instance_id : string option;
  event_stream : delivery_stream;
  last_event_id : int Atomic.t;
  created_at : float;
  last_seen_at : float Atomic.t;
  on_disconnect : removal -> unit;
}

type client_registry_state = {
  entries : client SMap.t;
  count : int;
  queue_inventory : Sse_queue_inventory.t;
}

(** {1 Constants} *)

val max_clients : int
val max_buffer_size : int
val buffer_ttl_seconds : float

(** {1 Registration} *)

(** Failure modes for SSE registration.  Transport callers translate these
    into typed HTTP responses and close the connection cleanly. The credential
    itself is the one the gate admitted; registration checks only the session
    it names. *)
type registration_error =
  | Unknown_session of { session_id : string }
  | Session_expired of { session_id : string }
  | Session_owner_mismatch of { session_agent : string; token_agent : string }
  | Registration_stale of { session_id : string }

val registration_error_to_string : registration_error -> string

(** {1 Session Management} *)

val fresh_client_id : unit -> int
(** Reserve a process-global connection generation. Dedicated SSE adapters
    share this allocator with registered MCP observers so presence replacement
    and disconnect compare generations from the same sequence. Reserving an
    id alone neither registers a client nor admits a credential. *)

val register :
  ?kind:session_kind -> on_disconnect:(removal -> unit) -> ?observer_instance_id:string ->
  may_read:(About.t -> bool) ->
  credential:Masc_domain.agent_credential -> string -> last_event_id:int ->
  (int * delivery_stream, registration_error) result
(** [register ~credential session_id ~last_event_id] checks that the MCP
    session exists, has not expired and belongs to [credential] before
    admitting the client. [credential] is the one the gate admitted.

    [may_read] is the session's reader function ({!delivery_stream}). The
    session still receives every delivery its target reaches; it reads a
    [Keeper] or [Operators] one only if [may_read] admits it.

    [last_event_id] is the client's delivery floor. One above {!current_id}
    was handed out by an earlier process, since ids only grow within one, and
    is registered as 0: every new event reaches the client.

    [on_disconnect] is part of the client published atomically in the
    registry, so a removal wakes that client even if its session is reused.
    Every removal except {!close_all_clients} (shutdown) calls it once the
    removal is committed, with the {!removal} reason. A cap eviction runs the
    evicted client's hook the same way; no session id is handed back to stop
    again.

    [?observer_instance_id] binds an Observer to its server-advertised
    workspace generation. The transport must derive the instance from the
    workspace it actually admitted.

    On validation failure a typed [registration_error] is returned so the
    transport layer can respond with an auth error and close the connection
    without leaking a half-registered SSE client. *)

val register_with_client :
  ?kind:session_kind -> on_disconnect:(removal -> unit) -> ?observer_instance_id:string ->
  may_read:(About.t -> bool) ->
  credential:Masc_domain.agent_credential -> string -> last_event_id:int ->
  (client * client option, registration_error) result
(** As {!register}, but returns the exact committed client and the replaced
    same-session client. An older registration cannot replace a newer
    same-session client and returns [Registration_stale]. *)

type 'admission_error standalone_observer_error =
  | Credential_refused of registration_error
  | Admission_refused of 'admission_error

val register_standalone_observer_with_client :
  on_disconnect:(removal -> unit) -> observer_instance_id:string ->
  may_read:(About.t -> bool) ->
  admit:(Masc_domain.agent_credential -> (unit, 'admission_error) result) ->
  credential:Masc_domain.agent_credential -> string -> last_event_id:int ->
  (client * client option, 'admission_error standalone_observer_error) result
(** Register a read-only Observer on a fresh server-generated connection id.
    The transport must authenticate and admit the workspace before calling
    this entrypoint, and must not pass a client-supplied session id. Role,
    workspace scope and client lifetime are the same as
    {!register_with_client}; no initialized MCP session is required or created.
    [admit] receives the credential once, before any client is published. A
    refusal creates no client, queue or cap eviction. On success that same
    credential is used for publication.
    Client-supplied ids and agent streams use {!register_with_client} or
    {!register_session_with_client}, which retain the existing session, expiry
    and owner checks. *)

val register_session_with_client :
  ?kind:session_kind -> on_disconnect:(removal -> unit) -> ?observer_instance_id:string ->
  may_read:(About.t -> bool) ->
  admit:(Masc_domain.agent_credential -> (unit, 'admission_error) result) ->
  credential:Masc_domain.agent_credential -> string -> last_event_id:int ->
  (client * client option, 'admission_error standalone_observer_error) result
(** As {!register_with_client}, but invokes [admit credential] only after
    verifying an existing, non-expired, owner-matching session, preventing unauthenticated or unknown session ids from consuming
    reconnect cooldown state. *)

val unregister : string -> unit
val unregister_if_current : string -> int -> unit

val exists : string -> bool
val touch : string -> unit
val client_count : unit -> int
val client_count_by_kind : session_kind -> int
val close_all_clients : unit -> int
val cleanup_stale : ?max_age_s:float -> unit -> unit
(** Remove the clients idle longer than [max_age_s] (default 30 minutes) and
    run each one's [on_disconnect] with [Idle_expired]. That hook closes the
    removed client's own connection, so nothing is left for the caller to
    stop by session id. *)

(** {1 Events} *)

type data_payload_error = Missing_data_payload

val data_payload_of_frame : string -> (string, data_payload_error) result
(** Payload of one complete data event. *)

val stream_capacity : int
(** The most events one client's stream holds. A client that leaves this many
    unread is closed and reconnects: the {!delivery_stream} of a
    {!register}ed client, and an MCP [subscriptions/listen] stream in
    [Server_mcp_listen_stream]. Read from
    [MASC_SSE_STREAM_CAPACITY], clamped to 8-1024, default 256. *)

val format_event : ?id:int -> ?event_type:string -> string -> string
(** [format_event] prefixes every logical line of [data] with [data:] so
    embedded newlines cannot escape the SSE field framing. An omitted [id]
    produces a transport-only frame and does not advance the replay cursor;
    only deliveries inside the ordered publication boundary may supply an
    [id]. *)

val format_event_yojson
  :  ?id:int
  -> ?event_type:string
  -> Yojson.Safe.t
  -> string
(** JSON counterpart of [format_event]. It writes the JSON value directly to
    the canonical SSE buffer without an intermediate string allocation. *)

val current_id : unit -> int

(** {1 Broadcast} *)

val broadcast : about:About.t -> Yojson.Safe.t -> unit
val broadcast_to : about:About.t -> broadcast_target -> Yojson.Safe.t -> unit
(** Every broadcast names what it is about. A [Keeper] or [Operators] event
    reaches a session only if its reader function admits it (RFC
    keeper-events-reach-their-readers D1). *)

val broadcast_to_sse_observers : about:About.t -> Yojson.Safe.t -> unit
(** Send to the observer sessions only, without external subscribers. It does
    not suspend: the fan-out holds a [Stdlib.Mutex], checks each session's
    queue capacity before adding to it, and disconnects a full session instead
    of waiting. A caller holding a lock may call it. Publication inputs
    ({!subscribe_publication_inputs}) still see the event. *)

val broadcast_to_with_commit
  : about:About.t -> broadcast_target -> on_committed:(unit -> unit) -> Yojson.Safe.t -> unit
(** The non-yielding callback runs once the replay buffer and live queues have
    accepted the delivery and failed sessions have been unregistered. A later
    diagnostic or external-subscriber exception does not undo that receipt.
    This callback is not a receipt for external subscribers. [Presence_only]
    is rejected because presence is not replayable. *)

val broadcast_encoded_to_with_receipts :
  about:About.t -> broadcast_target -> on_fanout:(int -> unit) -> on_committed:(int -> unit) ->
  Sse_wire.encoded_json -> unit
(** Send pre-encoded replayable data. [on_fanout] runs after replay insertion
    and queue attempts, before failed sessions are unregistered. [on_committed]
    has the stronger receipt documented by {!broadcast_to_with_commit}. Both
    callbacks receive the event ID and must not yield. *)

val broadcast_presence : about:About.t -> Yojson.Safe.t -> unit
(** Deliver an ephemeral presence event to the presence sessions. It is not
    replay-buffered and does not reach external subscribers. *)
val send_to : string -> Yojson.Safe.t -> unit
val take_delivery : delivery_stream -> delivery
(** The next delivery this session may read. A [Keeper] or [Operators]
    delivery its reader function refuses is dropped and the next one taken. *)

val take_delivery_nonblocking : delivery_stream -> delivery option
(** As {!take_delivery}, without suspending: [None] once no readable delivery
    is queued. *)
val pop : string -> string option
val try_pop : string -> string option

(** {1 External Subscribers} *)

type external_event = {
  ext_frame : string;
      (** The SSE wire framing of this event. For subscribers that forward the
          frame verbatim. *)
  ext_payload : Yojson.Safe.t;
      (** The value passed to [broadcast], before framing. A subscriber that
          wants the data reads this; recovering it by parsing [ext_frame] costs
          one [Yojson.Safe.from_string] per broadcast per transport. *)
  ext_event_id : int;
  ext_about : About.t;
      (** What the event is about. An external subscriber gets it only if its
          reader function admits it; a publication input gets every topic. *)
}

type event_visibility =
  | Unrestricted
  | Shared
  | Operator_only
  | Keeper_only of string
  | Invalid_visibility
(** The visibility a payload itself declares. [Invalid_visibility] is a
    deny: the payload claimed a restriction this build cannot read. *)

val event_visibility : Yojson.Safe.t -> event_visibility
(** Decode a payload's declared visibility. A [workspace_dataset_changed]
    frame naming the [lane_addons] dataset must carry exactly one
    well-formed visibility object, judged strictly (extra or missing
    fields are [Invalid_visibility]). A frame naming a dataset this build
    does not know is also [Invalid_visibility]: it may be a future private
    dataset, and delivering it as unrestricted would leak it. Every other
    payload is [Unrestricted]. This is the one decoder both delivery
    paths (hub replay and the account-dashboard observer bridge) judge
    by, so the two can never disagree about a payload. *)

val subscribe_publication_inputs :
  ?observer_instance_id:string ->
  (external_event -> unit) -> (unit -> unit)
(** Observe committed observer publications inside the server, including
    [broadcast_to_sse_observers] which bypasses external transports.
    This is a synchronous after-publication hook, with the same instance and
    visibility selection as external subscribers otherwise. It adds no
    queue, replay log or transport registration. Presence-only publications
    never call it. Subscribe before the initial authoritative read.

    A publication input is a consumer inside the server and holds no reader
    function: it receives every topic, and judges an event for a person or
    re-emits it under its own topic.

    Callbacks must not block or yield. Their exceptions, cancellation
    included, are logged without replacing the original publication outcome;
    the caller's next suspension still sees its own cancellation. The returned
    unsubscribe removes only this subscription and is idempotent. *)

val subscribe_external :
  ?observer_instance_id:string ->
  id:string
  -> may_read:(About.t -> bool)
  -> callback:(external_event -> unit)
  -> ?is_alive:(unit -> bool)
  -> unit
  -> unit
(** An [Instance_observers] event reaches only a subscriber with the matching
    Observer instance; subscribers must derive that instance from their
    admitted workspace. Every other target reaches every subscriber. A
    [Keeper] or [Operators] event reaches a
    subscriber only if [may_read] admits it; it is asked in the publisher's
    fiber, which may run outside Eio, so it must not block. *)
val unsubscribe_external : string -> unit
val external_subscriber_count : unit -> int
val external_subscriber_count_with_prefix : string -> int
val reap_dead_external_subscribers : unit -> int

(** {1 Event Buffer} *)

val clients : client_registry_state Atomic.t
val buffer_event : delivery -> unit
type replay_continuity =
  | Continuous  (** No event after the cursor has left the buffer. *)
  | After_gap of { missed_through : int }
      (** The buffer dropped events up to [missed_through], past the cursor,
          by count or by age. Any of them may have been for this session. *)

type replay = { deliveries : delivery list; continuity : replay_continuity }

val replay_after_for_session :
  ?observer_instance_id:string ->
  ?client_id:int ->
  may_read:(About.t -> bool) ->
  session_id:string -> kind:session_kind -> int -> replay
(** Replay-buffer lookup for one exact session, read from one snapshot.
    Targeted deliveries are visible only to their named agent-stream session;
    broadcasts use the same target and JSON-RPC filtering rules as live
    fan-out. An instance-scoped event requires its Observer instance.

    Private Add-on deliveries require the exact [client_id] returned by
    {!register}, still registered under this session and [kind]. An absent or
    stale id, or a session replaced by different credentials, receives only
    unrestricted/shared events.

    A [Keeper] or [Operators] delivery is replayed only if [may_read], the
    session's reader function, admits it. *)

val replay_after_for_account_observer :
  observer_instance_id:string -> may_read:(About.t -> bool) -> int -> replay
(** Replay-buffer lookup for the account observer stream, read from one
    snapshot: what its publication input of [observer_instance_id] received
    live, an Observer's broadcasts read without an identity, so only
    unrestricted/shared ones. A [Keeper] or [Operators] delivery is kept only
    if [may_read], the stream's reader function, admits it. *)

type replay_handoff

val create_replay_handoff : delivery list -> replay_handoff
val accept_live_delivery : replay_handoff -> delivery -> bool
(** [accept_live_delivery handoff delivery] returns [false] exactly once for
    each delivery already sent from the replay snapshot. This closes the
    register/replay/live overlap without assuming event ids commit in order. *)

val cleanup_expired_events : unit -> int
val get_events_after_for_test : int -> delivery list
val event_buffer_events_for_test : unit -> delivery list
val set_event_buffer_for_test : delivery list -> unit

(** {1 Snapshots} *)

val sync_transport_snapshot : unit -> unit
(** {1 Test Hooks} *)

val register_commit_test_hook : (unit -> unit) option Atomic.t
val buffer_commit_test_hook : (unit -> unit) option Atomic.t
