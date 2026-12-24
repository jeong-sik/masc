(** The reader function a hub session or an external subscriber holds (RFC
    keeper-events-reach-their-readers D2).

    A stream keeps the request it was admitted with and judges it again on
    every call, against the authorization zone as it is then. A credential
    revoked or a role lowered after the stream connected stops the next
    [Keeper] and [Operators] event; the role the request had when it
    connected is never reused. *)

type admission
(** The request a route admitted. *)

val admission : Auth_gate.request -> admission

val reads : state:Authz_state.t -> Auth_gate.authenticated -> Sse.About.t -> bool
(** The topic rule for a caller already judged under [Route_access.Read_auth]
    against [state].
    - [Keeper k]: the caller may read [k] privately
      ({!Server_auth_context.can_read_keeper_private}).
    - [Operators]: the caller is an Admin session
      ({!Server_auth_context.is_admin_session}), the only credential that
      holds [CanAdmin].
    - [Workspace]: true.

    {!may_read} judges a stream's request again and asks this. The account
    observer bridge judges its own request on every frame and asks it
    directly, so the hub sessions and the bridge share one rule. *)

val may_read : admission -> Sse.About.t -> bool
(** [Keeper k] and [Operators]: the request, judged again under
    [Route_access.Read_auth] against the zone as it is now, is an
    authenticated caller that {!reads} the topic. That is how a REST private
    read is judged, whatever route access the stream itself was admitted
    under: a play token or a PAT without [Read_state] passes a
    [CanPlayMachine] route and still reads no Keeper. [Workspace]: true; the
    hub never asks about it.

    An unpublished or uncertain zone, a refusal and an anonymous answer are
    all false. It reads the published zone, an atomic value, so it does not
    block, read a file or raise. *)

val reads_keeper : admission -> keeper:string -> bool
(** {!may_read} for the Keeper whose engine name is [keeper]. A stream that
    sends a Keeper's private records asks it before every frame, because
    who reads a Keeper can change while the stream is open: its owner takes
    a Person Keeper out of the shared pool, runtime.toml changes
    [operator_keepers], or the credential is revoked (RFC
    keeper-events-reach-their-readers D6). A name that is not an engine
    name reads nothing. *)

val private_mutation_subject : admission -> keeper:string -> string option
(** Revalidate a browser session against the current zone for [Private_mutate].
    Return the immutable Keeper principal from that same snapshot. A reader
    of a shared Keeper, a PAT or an expired browser session is insufficient. *)

val gate_reviewer : admission -> keeper:string -> Authz_types.User_id.t option
(** The signed-in human authorized to decide a Gate request. Recheck the
    original browser request, [CanAdmin] and [Private_mutate] against one
    current zone snapshot for the Keeper named by the stored request. *)

val manages_operator : admission -> keeper:string -> bool
(** Judge the initiating request again against the current admin and
    operator Keeper rules in a single published snapshot. *)

val with_admission : admission -> (unit -> 'a) -> 'a
(** Runs the function with [admission] bound to the current fiber and to the
    request's deferred callbacks, as [Server_request_authority.with_current]
    binds a request's authority.
    {!Server_auth_gate_wrappers.authorize_on_zone} binds the request it
    judged, because a route handler receives the request without its
    credentials and so cannot build the reader from it. *)

val current : unit -> admission option
(** The admission bound to the current fiber. [None] outside a request a
    zone gate admitted. *)
