(* Cookie-authenticated observer SSE endpoint and RBAC helper predicates for
   multi-account operational dashboard requests. Operational HTTP routes
   themselves live directly on {!Server_routes_http} under unified
   {!Auth_gate.decide} wrappers ({!Server_auth_gate_wrappers}). *)

(** Multi-account observer SSE endpoint ({!observer_events_path}) and shared
    RBAC projection helpers ({!Server_accounts}).

    {!add_routes} registers [GET /api/v1/auth/events] as
    [Server_route.Self_authenticated Route_access.Multi_account_dashboard],
    authorizing every request via {!authorize} with {!Browser_observer_sse}:
    - Judged as {!Route_access.Read_auth} via {!Auth_gate.decide}, restricted
      strictly to browser session bindings ({!Auth_gate.Session}) with no
      query-string credentials ({!Auth_gate.Query_credential} yields 401) and
      no cross-origin requests.
    - Requires a live engine state (returns a 503 [server_booting] refusal
      while [engine_state ()] is [None]) so every subscription binds the
      admitted workspace's [observer_instance_id] and never opens a stream that
      silently misses [Instance_observers] events.
    - Every replayed and live frame passes through {!project_observer_event}
      against a fresh trusted {!Authz_zone.read} snapshot so private Keeper
      chat/turn streams never leak to non-owners, raw [notifications/board]
      payloads are redacted into an opaque [board_changed] invalidation frame,
      and signed-out, disabled, or deleted principals are disconnected promptly.
    - Reconnects carrying [Last-Event-ID] replay projected visible deliveries
      and emit an explicit [observer_resync_required] event on replay gaps. *)

(** [/api/v1/auth/events]: cookie-authenticated observer SSE endpoint for the
    unified web dashboard in multi-account mode. *)
val observer_events_path : string

(** [/api/v1/keeper-relationships/direct-request-peers]: the member's private
    Keeper engine names, read from the authorization snapshot. *)
val direct_request_peers_path : string

type access_tier =
  | Workspace_read
  | Member_read
  | Admin_only
  | Browser_observer_sse

type authorized =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

(** Pure authorization judgment for a multi-account route tier on one trusted
    snapshot of the authorization zone. Returns [Ok authorized] when the caller
    satisfies [access_tier], or [Error answer] with a [cache-control: no-store]
    JSON error response (401 or 403). *)
val authorize
  :  Authz_zone.trusted
  -> now_ms:int
  -> access_tier
  -> Auth_gate.request
  -> (authorized, Login_routes.answer) result

(** Derives the privacy-preserving {!Masc_board_handlers.Board_access.reader}
    for an authorized multi-account caller: always [Workspace_member] scoped
    to the caller's principal id and visible Keepers in [state], never
    [Operator]. *)
val board_reader_of
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> Masc_board_handlers.Board_access.reader

(** Whether [caller] may read Keeper-scoped memory diffs for [keeper]:
    for [Operator] Keepers requires an active [Admin] session; for [Person]
    Keepers strictly requires that [caller] owns [keeper] in [state] (even
    [Admin] is denied); for unregistered names returns [false]. *)
val can_read_keeper_memory
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> keeper:string
  -> bool

(** Whether [caller] may read Keeper-scoped sandbox telemetry for [keeper]:
    for [Operator] Keepers requires an active [Admin] session; for [Person]
    Keepers permits an active [Admin] session or the owner of [keeper] in
    [state]; for unregistered names returns [false]. *)
val can_read_keeper_sandbox
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> keeper:string
  -> bool

(** Per-principal SSE visibility predicate for {!observer_events_path}.
    An event [about] one Keeper or the operator view passes by
    {!Server_keeper_event_readers.reads}, the rule the hub sessions use: a
    Keeper's events reach that Keeper's readers in [state], operator view
    events an active [Admin] session. A [Workspace] event passes only when its
    [type] is on the list of workspace events the stream shows; [lane_addons]
    visibility fields are enforced fail-closed;
    [internal_agent_runs_changed] reaches only an [Admin] session, the
    reader of the Exact lane run list (CanAdmin) that re-reads on it; the
    task and Goal verification reads are CanReadState, and their other
    readers do not receive it; raw [notifications/board]
    payloads (anything richer than opaque [board_changed]) return [false]
    fail-closed so [Direct] titles and previews can never pass verbatim. *)
val observer_event_visible_to
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> about:Sse.About.t
  -> Yojson.Safe.t
  -> bool

(** Projects a single replayed or live SSE delivery for [caller] on
    {!observer_events_path}. Any [notifications/board] payload is redacted to
    an opaque [board_changed] invalidation frame preserving [event_id] with
    zero title, content preview, author, or post-id fields so clients refetch
    through {!board_reader_of}. All other events return [Some frame] iff
    {!observer_event_visible_to} permits them, else [None]. *)
val project_observer_event
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> about:Sse.About.t
  -> event_id:int
  -> frame:string
  -> payload:Yojson.Safe.t
  -> string option

(** Strips single-user auth headers ([Authorization], [Cookie],
    [X-Masc-Internal-Token], [X-Masc-Agent], [X-Masc-Agent-Name],
    [X-Gate-Agent]) and spoofable actor/token query parameters ([agent],
    [agent_name], [me], [token], [access_token]) before passing an already
    {!Auth_gate}-authorized request to shared projections. *)
val strip_single_user_auth_headers : Httpun.Request.t -> Httpun.Request.t

(** The position the dashboard resumes its first observer stream
    ({!observer_events_path}) from: the instance that stream binds and the
    newest event id. Only a request that may open that stream gets it, judged
    by {!authorize} at {!Browser_observer_sse} as the stream judges it.
    [None] otherwise, and while [engine_state ()] is [None]. A signed-in
    [GET /api/v1/auth/whoami] answer carries it
    ({!Server_login_http.add_person_routes}). *)
val observer_cursor
  :  engine_state:(unit -> Mcp_server.server_state option)
  -> Server_login_http.observer_position

(** Registers the observer and direct request peer routes on the account
    server router. The peer route requires {!Member_read} and only inspects
    the authorization snapshot. The observer route checks {!authorize} before inspecting
    [engine_state]; an authorized request while [engine_state ()] is [None]
    answers with a 503 [server_booting] refusal and the current startup step. *)
val add_routes
  :  sw:Eio.Switch.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> login:Login_routes.t
  -> engine_state:(unit -> Mcp_server.server_state option)
  -> Http_server_eio.Router.t
  -> Http_server_eio.Router.t
