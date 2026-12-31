(** Who may read or move a Keeper (RFC keeper-events-reach-their-readers D4,
    D6, D7). HTTP routes, GraphQL fields, hub events, MCP calls and Keeper
    turns ask this one judgment. It reads the caller, the authorization state, and the
    runtime configuration the server published; nothing of the HTTP layer. *)

(** Who asks. *)
type caller =
  | Caller of Auth_gate.authenticated
      (** A request the gate authenticated: an HTTP route, an MCP call, or
          stdio. *)
  | Person_keeper_turn of Authz_types.Engine_name.t
      (** A turn of the Person Keeper of this engine name. Its owner asks, as
          a person: neither a session nor a PAT. *)
  | Operator_keeper_turn
      (** A turn of an Operator Keeper. Judged by Admin-session rules (RFC
          keeper-events-reach-their-readers §6-7). *)
  | Unresolved_turn
      (** A turn whose Keeper resolved to no acting owner. Always false. *)
  | Slack_linked_person of Authz_types.User_id.t
      (** A person named without a credential: one a live Slack link names
          ({!Authz_slack_link.owner}), asking through a Slack app (user
          decision 2026-12-14), or one a stored record names
          ({!caller_of_person}). Neither a session nor a PAT: judged as that
          person's browser session would be. *)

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
    - [Operator_keeper_turn]: every scope on an Operator Keeper; on a Person
      Keeper, [Private_read] only when in the shared pool with an acting owner,
      [Sandbox_or_stop] always, and never [Private_mutate] or [Operator_admin].
    - [Slack_linked_person p]: what a browser session of [p] gets in [state].
      Nothing unless [p] acts (active, and not held by a revocation the store
      gave up), as a session of a person who does not act is refused. Then
      the [Caller] rules above decide, run on the role and narrowing of [p]
      read in [state] and no PAT.
    - An unregistered Keeper is false for every caller ([masc_schedule_create]
      with [allow_unregistered_keeper] goes through {!judge_named_keeper}). *)
val check
  :  state:Authz_state.t
  -> caller:caller
  -> scope:Keeper_access_scope.t
  -> keeper:string
  -> bool

(** The tool whose permission a person needs to send a Keeper a turn. The
    dashboard's turn routes ([/api/v1/keepers/chat/stream] and the AG-UI
    run) are registered with it, and a Slack app asks it of a linked person
    ({!Slack_sender_access}), so all read one catalog entry. *)
val turn_tool_name : string

(** [true] ONLY for an active [Admin] principal authenticating with a
    non-PAT binding (browser session). Admin PATs always return [false]. *)
val is_admin_session : Auth_gate.authenticated -> bool

(** The signed-in person who may decide a Gate request of [keeper] in [state]: a
    browser session that holds [CanAdmin] and may do [Private_mutate] to the
    Keeper. An administrator does not decide what another person's own Keeper
    asks. The route that resolves a request and every reader that sends an
    original input ask this. *)
val gate_decider
  :  state:Authz_state.t
  -> caller:Auth_gate.authenticated
  -> keeper:string
  -> Authz_types.User_id.t option

(** Whether [caller] may change a Keeper with its credential: a browser
    session always may, a PAT only when its scope holds [Manage_own_keeper]
    ([Effect_scope.mem]). The HTTP Keeper subpaths ask it for unsafe methods,
    and {!check} asks it on an Operator Keeper for every scope but
    [Private_read]. *)
val pat_allows_keeper_mutation : Auth_gate.authenticated -> bool

(** Whether [caller] is a [Caller] PAT lacking [Manage_own_keeper] for a
    non-[Private_read] [scope]. Browser sessions, turns, and [Private_read]
    always return [false]. *)
val caller_lacks_own_keeper_pat
  :  caller:caller
  -> scope:Keeper_access_scope.t
  -> bool

(** Whether [caller] holds [CanAdmin], for what no Keeper's owner answers: a
    Keeper that is not registered yet ([masc_schedule_create] with
    [allow_unregistered_keeper = true], and the schedule that makes), or what
    waits for an operator to confirm. An Admin browser session or
    [Operator_keeper_turn] does. Never a PAT, never a [Person_keeper_turn],
    never a [Slack_linked_person]: without a state to read the person's role
    in, a Slack person names no unregistered Keeper. *)
val holds_admin : caller:caller -> bool

(** Whether [caller] may do [scope] to [keeper] under the process's published
    {!Runtime_account_access.keeper_access_environment}. Fails closed when the
    zone is uncertain or unpublished; under [Test_operator_access], every
    Keeper name is treated as an Operator Keeper, and a [Slack_linked_person]
    is refused there, as no state holds their role. *)
val check_in_process
  :  caller:caller
  -> scope:Keeper_access_scope.t
  -> keeper:string
  -> bool

(** Whether [caller] acts for the operator now: an Admin session, a PAT whose
    scope names [Manage_operator_keeper] while its owner is an Admin, or a
    [Slack_linked_person] who acts as an Admin in the published authorization
    state. A Keeper's turn does not, an Operator Keeper's included. What only
    the operator may reach, and no Keeper owns, asks this
    ({!Lane_addon_visibility}). *)
val operates_in_process : caller:caller -> bool

(** Engine names owned by this human, including when they are also an
    administrator. Excludes operator and shared-by-others Keepers. *)
val owned_keeper_names : state:Authz_state.t -> Auth_gate.authenticated -> string list

(** Human-owned Person Keeper engine names plus, for an Admin session,
    registered Operator Keeper engine names. Never includes another person's
    Keepers. *)
val visible_keeper_names : state:Authz_state.t -> Auth_gate.authenticated -> string list

(** Who reads the Board for a request, an administrator's included: of the
    [Direct] posts, the caller reads those they wrote and those that address
    them or a Keeper of {!visible_keeper_names}. Always [Workspace_member],
    never [Operator]. *)
val board_reader
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> Masc_board_handlers.Board_access.reader

(** {!board_reader} in the published authorization state, for a door that
    holds no state of its own (MCP). While that state cannot be read, a post
    that addresses only a Keeper does not open. *)
val board_reader_in_process
  :  Auth_gate.authenticated
  -> Masc_board_handlers.Board_access.reader

(** Why a caller may not act on a Keeper. *)
type denial =
  | Denied_access
      (** The caller has no such right on the Keeper. A Person Keeper of
          somebody else and a name nobody registered are both answered with
          this one. *)
  | Denied_pat_lacks_operator_keeper
      (** The Keeper is an Operator Keeper, the owner of the PAT is an Admin,
          and the scope of the PAT does not name [Manage_operator_keeper]. A
          scope of [All] does not name it. *)
  | Denied_pat_lacks_own_keeper
      (** The PAT would reach the Keeper, its owner's own or an Operator
          Keeper, but its scope does not carry [Manage_own_keeper]. *)
  | Denied_pat_lacks_operator_and_own_keeper
      (** As {!Denied_pat_lacks_operator_keeper}, and the call needs
          [Manage_own_keeper] too, which the scope does not carry either. *)

(** The sentence every surface answers a denial with. *)
val denial_to_string : denial -> string

(** {!check} is whether this is [Ok]; here with why it refuses. *)
val checked
  :  state:Authz_state.t
  -> caller:caller
  -> scope:Keeper_access_scope.t
  -> keeper:string
  -> (unit, denial) result

(** {!checked}, and for every scope but [Private_read] of a [Caller] also
    {!pat_allows_keeper_mutation}. *)
val judge
  :  state:Authz_state.t
  -> caller:caller
  -> scope:Keeper_access_scope.t
  -> keeper:string
  -> (unit, denial) result

(** Why a call inside the process is refused a Keeper. *)
type refusal =
  | Denied of denial
  | Unjudged of Authz_zone.uncertain
      (** Nobody's access was judged, because the zone cannot be trusted. It is
          the same for every caller and every Keeper name, so it says nothing
          about whether the Keeper is there. *)

(** One sentence, without a final period, for the caller. It names no file:
    the operator reads those in the log of the commit that failed. *)
val refusal_to_string : refusal -> string

(** The refusal of a caller that is turned away before a Keeper is judged, such
    as an {!Unresolved_turn}: {!caller_of_keeper_turn} answers that also while
    the zone cannot be trusted, and then the reason is the zone. *)
val refusal_without_judgment : unit -> refusal

(** Judges [caller] for [scope] on [keeper] against a single read of the
    published authorization zone. When [allow_unregistered_for_admin] is [true]
    and [keeper] is absent from the authorization state, admits only callers
    satisfying {!holds_admin}. For every non-[Private_read] scope called by a
    [Caller] PAT, also enforces {!pat_allows_keeper_mutation}. *)
val judge_named_keeper
  :  caller:caller
  -> scope:Keeper_access_scope.t
  -> allow_unregistered_for_admin:bool
  -> keeper:string
  -> (unit, refusal) result

(** The {!caller} for the person a stored record names by user id, such as the
    one who made a schedule or owns a patch: what the record asks for is judged
    by what that person may do now. {!Unresolved_turn} when [id] is not a user
    id; one that names nobody is refused like a person who does not act. *)
val caller_of_person : string -> caller

(** Resolve the {!caller} representing a running turn of the Keeper whose
    engine name is [keeper_name].
    - Under [Test_operator_access]: {!Operator_keeper_turn}.
    - Under [No_keeper_access] or an uncertain zone read: {!Unresolved_turn}.
    - Under [Multi_account_zone]: {!Operator_keeper_turn} for an Operator
      Keeper; {!Person_keeper_turn} for a Person Keeper with an acting owner
      and valid {!Authz_types.Engine_name.t}; {!Unresolved_turn} otherwise. *)
val caller_of_keeper_turn : string -> caller

(** [reads_in_turn_of turn_keeper keeper] is whether a running turn of
    [turn_keeper] may read [keeper]: {!check_in_process} with [Private_read] for
    the caller {!caller_of_keeper_turn} resolves. What a turn is told of the
    memory that Keepers share asks it for each Keeper a fact came from. *)
val reads_in_turn_of : string -> string -> bool

val turn_reader : string -> ((string -> bool), string) result
(** Snapshot the active turn's reader and all of its private-read decisions
    from one authorization state. An unresolved Keeper cannot open a view.
    Only for one read. Resolve again before publishing the result. *)

(** One synchronous read of the common operator Keeper scope for a scheduled
    job. Uses [Private_read] for [Operator_keeper_turn], independent of any
    administrator's personal Keepers. An uncertain zone returns an error.
    Discard the reader after projection and ask again before dispatch. *)
val operator_reader : unit -> (string -> bool, string) result

val caller_reader : Auth_gate.authenticated -> (string -> bool, string) result
(** The private-read decisions for the caller of one request, all from one
    authorization state. They are those of {!check_in_process} with
    [Private_read]; an authorization state that cannot be read is an error
    here, and not a caller who may read nothing. *)

(** Why an operator's editor does not open a Keeper's definition. *)
type definition_refusal =
  | Persons_keeper  (** Only the owner sets the definition of a Person Keeper. *)
  | Authorization_unread
      (** The authorization records could not be read, so whose Keeper it is
          is not known. *)

(** Whether an operator's editor opens the definition file of the Keeper of
    engine name [keeper]: the configuration schema and patch, the group
    assignment, the configuration export and the purge. Their gate admits an
    Admin and knows no Keeper, and [Operator_admin] on a Person Keeper is
    nobody's ({!check}), so they ask here. The waiting inventory asks too: it
    gives everyone who may read a Keeper the same row, so it quotes a patch's
    sentence only in the row of a Keeper whose definition is open here. A
    definition the log names no Keeper for stays open: an operator may have to
    repair it before it is registered. *)
val operator_edits_definition : keeper:string -> (unit, definition_refusal) result

(** One sentence, without a final period, that names [keeper]. *)
val definition_refusal_to_string : keeper:string -> definition_refusal -> string
