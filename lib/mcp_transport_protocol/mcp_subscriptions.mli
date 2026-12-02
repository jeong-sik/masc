(** Live [subscriptions/listen] streams (MCP 2026-07-28).

    One entry per open stream, keyed by the JSON-RPC id of the request that
    opened it. That revision removed sessions, so the request is the only
    identity a subscription has.

    Every delivery is filtered before it is sent: the specification says a
    server {b MUST NOT} send a notification type the client did not request,
    so the filter is consulted here rather than at each emitter.

    Concurrent registry operations require [Eio_guard] to remain enabled and
    callers to run in Eio fibers. Before enablement, operations bypass locks
    and are safe only when there is no concurrent access, such as serial
    initialization. *)

type delivery =
  | Notification of Yojson.Safe.t
      (** One message on the subscription. The stream goes on. *)
  | Closing of Yojson.Safe.t list
      (** The server ends the subscription: the transport writes these
          messages in order and then closes the stream. *)
(** What the registry hands a transport's [send]. *)

type token
(** Handle for one open stream. The transport keeps it and returns it on
    close. *)

type retired
(** A removed stream whose already-started delivery may still be finishing. *)

val retire : token -> retired
(** Remove a stream from discovery immediately. A delivery that acquired its
    send lock before retirement may still be in flight; [await_retired] drains
    it. Nothing is sent to the stream after retirement, {!shut_down}'s
    closing included. The token retains its entry even if another publisher
    already removed it; repeated retirement is safe and returns the same drain
    authority. *)

val await_retired : retired -> unit
(** Wait until the retired stream's in-flight delivery has left its send lock. *)

val register :
  subscription_id:Yojson.Safe.t ->
  filter:Mcp_transport_protocol.subscription_filter ->
  send:(delivery -> bool) ->
  token
(** [send] returns whether the message reached the peer. A [false] retires the
    entry, so a closed stream is not retried on every later notification.

    The closure is supplied by the transport instead of this module reaching
    for a writer: masc_server depends on masc, and the reverse edge would
    point the notification vocabulary at the transport. *)

val register_after_ack :
  subscription_id:Yojson.Safe.t ->
  filter:Mcp_transport_protocol.subscription_filter ->
  send:(delivery -> bool) ->
  acknowledge:(unit -> bool) ->
  token option
(** Register before acknowledging while serializing delivery for this one
    subscription. The acknowledgement is first and no event can slip through
    the gap; a failed acknowledgement leaves no registration. The registry's
    shared mutex is not held while writing to a transport. A blocked write
    remains cancellable and cleanup removes the pending entry. Callbacks must
    not synchronously unregister their own subscription. After {!shut_down}
    the subscription is ended right after the acknowledgement. *)

val unregister : token -> unit
(** Idempotent: the transport unregisters on close and a failed send retires
    the same entry, and neither needs to know about the other. Waits for any
    in-flight delivery even if another caller already retired the entry. *)

val count : unit -> int
(** Open streams. For operator surfaces and tests. *)

val notify_tools_list_changed : Yojson.Safe.t -> unit
(** No sibling for [promptsListChanged] or [resourcesListChanged]: masc emits
    neither, {!honoured_filter} therefore clears both, and nothing can
    subscribe to a type this server never sends. Adding the notifier before
    the emitter would leave a function no path can reach. *)

val subscribed_resource_uris : unit -> string list
(** Every URI any open stream named, deduplicated. The caller decides which of
    them a change touched: this module does not know which resources are
    dynamic or how a URI maps to a resource id. *)

val notify_resource_updated : uri:string -> Yojson.Safe.t -> unit
(** Reaches only streams that named [uri] in [resourceSubscriptions]. *)

val honoured_filter :
  Mcp_transport_protocol.subscription_filter ->
  Mcp_transport_protocol.subscription_filter
(** The subset this server can serve. [promptsListChanged] and
    [resourcesListChanged] come back off because masc emits neither. *)

val acknowledgement :
  subscription_id:Yojson.Safe.t ->
  Mcp_transport_protocol.subscription_filter ->
  Yojson.Safe.t
(** The first message on a subscription, which no notification may precede —
    use it with {!register_after_ack}. *)

val cancellation : subscription_id:Yojson.Safe.t -> reason:string -> Yojson.Safe.t
(** [notifications/cancelled] naming the [subscriptions/listen] request
    [subscription_id], tagged with that subscription. The specification makes
    a server that tears a subscription down send it. *)

val completion : subscription_id:Yojson.Safe.t -> Yojson.Safe.t
(** The completion result of the [subscriptions/listen] request
    [subscription_id]: [resultType] ["complete"] and the subscription id in
    [_meta]. It tells the client the server ended the subscription on purpose;
    a stream that closes without it is an unexpected disconnect. *)

type ended = { closed : int; refused : int; failed : exn list }
(** What {!shut_down} found. [closed] streams took the closing messages to
    write; [refused] ones had a peer that was already gone or too far behind
    to take them; [failed] holds what a transport's [send] raised. *)

val shut_down : reason:string -> ended
(** The server ends every open subscription on its own initiative, at
    shutdown. Each stream leaves the registry at once, then gets a [Closing]
    with {!cancellation} and {!completion}, after any delivery already being
    written to it. A subscription registered afterwards through
    {!register_after_ack}, as every transport does, gets the same [Closing]
    right after its acknowledgement. Cancellation is re-raised. *)

val reset_for_test : unit -> unit
