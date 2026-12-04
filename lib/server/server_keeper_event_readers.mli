(** The reader function a hub session or an external subscriber holds (RFC
    keeper-events-reach-their-readers D2).

    A stream keeps the request it was admitted with and judges it again on
    every call, against the authorization zone as it is then. A credential
    revoked or a role lowered after the stream connected stops the next
    [Keeper] and [Operators] event; the role the request had when it
    connected is never reused. *)

type admission
(** The request a route admitted, with the route access it was admitted
    under. *)

val admission : route_access:Route_access.t -> Auth_gate.request -> admission

val may_read : admission -> Sse.About.t -> bool
(** - [Keeper k]: the request, judged again under its route access, is an
      authenticated caller who may read [k] privately
      ({!Server_auth_context.can_read_keeper_private}).
    - [Operators]: the request, judged again, holds [CanAdmin].
    - [Workspace]: true. The hub never asks about it.

    An unpublished or uncertain zone, a refusal and an anonymous answer are
    all false. It reads the published zone, an atomic value, so it does not
    block, read a file or raise. *)

val with_admission : admission -> (unit -> 'a) -> 'a
(** Runs the function with [admission] bound to the current fiber, as
    [Server_request_authority] binds a request's authority.
    {!Server_auth_gate_wrappers.authorize_on_zone} binds the request it
    judged, because a route handler receives the request without its
    credentials and so cannot build the reader from it. *)

val current : unit -> admission option
(** The admission bound to the current fiber. [None] outside a request a
    zone gate admitted. *)
