(** Who may read or move a Keeper (RFC keeper-events-reach-their-readers D4,
    D6, D7). HTTP routes and hub events ask this one judgment, through
    [Server_auth_context.check_keeper_access]; MCP calls and Keeper turns
    join it in layer 9. It reads the caller, the authorization state, and the
    runtime configuration the server published; nothing of the HTTP layer. *)

(** Who asks. *)
type caller =
  | Caller of Auth_gate.authenticated
      (** A request the gate authenticated: an HTTP route, an MCP call, or
          stdio. *)
  | Person_keeper_turn of Authz_types.Engine_name.t
      (** A turn of the Person Keeper of this engine name. Its owner asks, as
          a person: neither a session nor a PAT. *)
  | Operator_keeper_turn  (** A turn of an Operator Keeper. Always true. *)
  | Unresolved_turn
      (** A turn whose Keeper resolved to no acting owner. Always false. *)

(** Whether [caller] may do [scope] to the Keeper of engine name [keeper] in
    [state].
    - [Caller] on an Operator Keeper: an Admin session, or a PAT whose scope
      names [Manage_operator_keeper] while its owner is an Admin; for every
      scope but [Private_read] that PAT also needs {!pat_allows_keeper_mutation}.
      [Private_read] also admits every credential that holds [CanReadState]
      when runtime.toml says [operator_keepers = "everyone"].
    - [Caller] on a Person Keeper: its owner for [Private_read] and
      [Private_mutate], an Admin session or the owner for [Sandbox_or_stop],
      nobody for [Operator_admin]. [Private_read] also admits every credential
      that holds [CanReadState] while the owner put the Keeper in the shared
      pool and acts (active, and not held by a revocation the store gave up).
    - [Person_keeper_turn k]: the owner of [k], read in [state], must be a
      person who acts. The owner's own Keepers take [Private_read],
      [Private_mutate] and [Sandbox_or_stop]. A Keeper in the shared pool
      takes [Private_read] when the owner's role holds [CanReadState]. Nothing
      else, an Admin owner included.
    - An unregistered Keeper is false for every caller but
      [Operator_keeper_turn]. *)
val check
  :  state:Authz_state.t
  -> caller:caller
  -> scope:Keeper_access_scope.t
  -> keeper:string
  -> bool

(** [true] ONLY for an active [Admin] principal authenticating with a
    non-PAT binding (browser session). Admin PATs always return [false]. *)
val is_admin_session : Auth_gate.authenticated -> bool

(** Whether [caller] may change a Keeper with its credential: a browser
    session always may, a PAT only when its scope holds [Manage_own_keeper]
    ([Effect_scope.mem]). The HTTP Keeper subpaths ask it for unsafe methods,
    and {!check} asks it on an Operator Keeper for every scope but
    [Private_read]. *)
val pat_allows_keeper_mutation : Auth_gate.authenticated -> bool
