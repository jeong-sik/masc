(** The reader function a hub session or an external subscriber holds (RFC
    keeper-events-reach-their-readers D2).

    A stream keeps the request it was admitted with and judges it again on
    every call, against the authorization zone as it is then. A credential
    revoked or a role lowered after the stream connected stops the next
    restricted event it can no longer read; the role the request had when it
    connected is never reused. {!may_read} answers for one topic, and
    {!still_admitted} for the stream itself, which ends when it is false. *)

type admission
(** The request a route admitted, with the route access that admitted it and
    the Keepers a gate then judged it on. *)

val admission : Route_access.t -> Auth_gate.request -> admission
(** The request as {!Auth_gate.decide} admitted it under this route access,
    judged on no Keeper yet. *)

val on_keeper
  :  admission
  -> scope:Server_auth_context.keeper_access_scope
  -> keeper:string
  -> admission
(** The admission of a request that a gate also judged for [scope] on
    [keeper], so that {!still_admitted} asks that again too. *)

val still_admitted : admission -> bool
(** Whether the request would be admitted now: {!Auth_gate.decide} answers it
    under the same route access, and the caller passes every {!on_keeper}
    judgement, all in one snapshot of the zone. It is false after the session
    was signed out or expired, the person was disabled or lost the role, the
    PAT was revoked, or the caller lost the Keeper. An unpublished or
    uncertain zone is false. A request the route admits without a credential
    stays admitted.

    A response or a socket that outlives its request asks this before it
    writes ({!Server_sse_response}, {!Server_ide_lsp_proxy}). It does not
    block, read a file, raise or log. *)

val reads : state:Authz_state.t -> Auth_gate.authenticated -> Sse.About.t -> bool
(** The topic rule for a caller already judged under [Route_access.Read_auth]
    against [state].
    - [State_readers]: the caller holds [CanReadState].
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
(** [State_readers], [Keeper k] and [Operators]: the request, judged again under
    [Route_access.Read_auth] against the zone as it is now, is an
    authenticated caller that {!reads} the topic. That is how a REST private
    read is judged, whatever route access the stream itself was admitted
    under: a play token or a PAT without [Read_state] passes a
    [CanPlayMachine] route and still reads no Keeper. [Workspace]: true; the
    hub never asks about it.

    An unpublished or uncertain zone, a refusal and an anonymous answer are
    all false. It reads the published zone, an atomic value, so it does not
    block, read a file or raise. *)

val private_mutation_subject : admission -> keeper:string -> string option
(** Revalidate a browser session against the current zone for [Private_mutate].
    Return the immutable Keeper principal from that same snapshot. A reader
    of a shared Keeper, a PAT or an expired browser session is insufficient. *)

val gate_reviewer :
  Keeper_approval_reviewer.route -> admission option -> Keeper_approval_reviewer.t
(** The signed-in human authorized to decide a Gate request. Recheck the
    original browser request and [Private_mutate] for the stored Keeper.
    The dashboard Gate additionally requires [CanAdmin]. The queue
    enforces the operation and Slack owner from its own entry. *)

val manages_operator : admission -> keeper:string -> bool
(** Judge the initiating request again against the current admin and
    operator Keeper rules in a single published snapshot. *)

val with_admission : admission -> (unit -> 'a) -> 'a
(** Runs the function with [admission] bound to the current fiber and to the
    request's deferred callbacks, as [Server_request_authority.with_current]
    binds a request's authority.
    {!Server_auth_gate_wrappers.authorize_on_zone} and
    {!Server_auth_gate_wrappers.authorize_keeper_subpath} bind the request
    they judged, because a route handler receives the request without its
    credentials and so cannot build the reader from it. A route that judges
    its request itself and answers with a stream binds it too. *)

val current : unit -> admission option
(** The admission bound to the current fiber. [None] outside a request a
    zone gate admitted. *)
