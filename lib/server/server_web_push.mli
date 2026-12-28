(** Pushes what begins to wait for the operator to the browsers saved for
    them (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
    section 3.3).

    A wait that begins is pushed once to every saved browser at the same time.
    A wait that ends is not pushed: a push the browser shows nothing for makes
    Safari take the permission back. Nothing is sent twice; a wait whose push
    failed is still in the Inbox and on the server's desktop. *)

(** Whether the person who saved a subscription is still an administrator. *)
type admin =
  | Admin
  | Not_admin
  | Unknown of string
      (** The authorization zone could not be read, or it holds a change that
          ends this administrator's access and has not reached the log. The
          subscription is kept and nothing is sent to it. *)

type response =
  | Status of int
  | Refused_host of Outbound_address.host_refusal
      (** The endpoint's host is local, private or does not resolve: nothing
          was connected to. *)
  | No_response of string  (** the request failed or was not answered in time *)

type post =
  endpoint:Web_push_subscription.endpoint -> headers:(string * string) list -> body:string -> response
(** One HTTP POST to a push service. *)

type outcome =
  | Delivered  (** 2xx *)
  | Gone  (** 404 or 410: the browser dropped the subscription *)
  | Refused_signature of int  (** 401 or 403: the server's token was refused *)
  | Failed of string  (** any other answer, or none *)

val outcome_of_response : response -> outcome

val ttl_seconds : int
(** How long a push service keeps a push for a browser that is offline: one
    day. *)

val plaintext :
  Server_operator_waiting.item -> (Web_push_encryption.plaintext, string) result
(** The JSON the service worker reads: [source] (the dashboard's list name),
    [path], [title] and [body]. Add [labels] for the worker to localize
    the notice only when the original text still fits. Keep the longest
    prefix of whole grapheme clusters after JSON escaping.
    [Error] if the notice cannot
    fit with an empty body or the sampled text contains invalid UTF-8. *)

val teller :
  dir:string ->
  post:post ->
  admin_of:(string -> admin) ->
  now:(unit -> float) ->
  Server_operator_waiting.change ->
  unit
(** A teller for {!Server_operator_waiting.install}. On [Began] it reads the
    subscriptions in [dir], removes those of a person who is no longer an
    administrator and those made for another server key, and sends the rest
    at once. A subscription whose push service answers {!Gone} is removed.
    Each push service origin's token is signed once and used until it has
    less than an hour left. [Ended] sends nothing. Every failure is logged
    with the push service's origin and never the endpoint. *)

val request_timeout_seconds : float
(** Ten: a push service that does not answer in time is a [No_response]. *)

val http_post : net:Eio_context.eio_net -> clock:float Eio.Time.clock_ty Eio.Resource.t -> post
(** Connects only to the addresses {!Outbound_address.resolve_allowed_host}
    admits: an endpoint on loopback or a private network is
    [Refused_host] without a connection. Each request ends within
    {!request_timeout_seconds} on [clock]. The response body is not kept. *)

val zone_admin_of : string -> admin
(** Reads the published authorization zone: [Admin] when the user acts as an
    administrator in it now ({!Authz_state.acts_as_admin}). *)
