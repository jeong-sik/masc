(* This module decides whether a CLI may start on an
   official account. A wrong answer starts a CLI on the subscription of
   another person. Read it against plan D2. *)

(** Whether a CLI may start on an official account (multi-account plan D2,
    and D3 for host clients).

    A captured account ({!Runtime_official_account.t}) holds the environment
    its CLI starts with, and that environment can hold a credential. A CLI
    starts only on an {!authorized} account, and only {!authorize} makes one:
    from a {!sealed} account and the {!request} it serves, by the access the
    process {!publish}ed.

    {b Published once.} A process publishes its access once. The unified server,
    the stdio server, and the multi-account preview publish {!Multi_account}
    with the zone they opened, and a host tool publishes {!Host_tool} via
    {!publish_host_tool}. Until then every request is refused.

    {b Host tool.} A host CLI tool acts on behalf of the local host operator
    for non-Keeper host operations, while still enforcing person-home isolation
    for native tools.

    {b Multi-account.} A CLI starts only on a home of the person the request
    is for, as {!Runtime_account_home_layout} spells it under the namespace of
    their membership, and only on a home that was declared: an inherited home
    carries the credentials of the process environment. The configuration of
    a Codex home asks the environment of the process for nothing
    ({!Home_asks_for_environment}). For a Keeper turn
    that person is the owner of the Keeper, and the log decides the turn
    ({!Authz_keeper_turn.decide}) and names the Runtime and the account. No
    operator owns the account of a person, so an operator call is refused.
    Each request is judged on one snapshot that the zone could be trusted for
    ({!Authz_zone.read}); a zone whose files stopped or disagree refuses every
    request ({!Zone_uncertain}). *)

(** An account captured from a declaration. No CLI starts on it, and it
    gives no environment: the runtime table holds this, so a reader of the
    table cannot take the credentials of an account. *)
type 'client sealed

val seal : 'client Runtime_official_account.t -> 'client sealed

val seal_person
  :  client:'client Runtime_official_account.client
  -> provider_account_id:Authz_types.Provider_account_id.t
  -> integration_id:Authz_types.Integration_id.t
  -> account_home:string
  -> 'client sealed
(** Seal a person's account reference without reading any key file, home
    configuration, or process environment at table-build time (RFC §3.4).
    Inside {!authorize}, the account record and (when keyed) current-generation
    key file are resolved on demand from the active authorization zone. *)

(** Seal an account that gave nothing to start a client with. {!authorize}
    refuses it for every request, so no client starts on it: Claude Code
    without the key of its file would answer on the login of the same home, and
    another account would pay. [home_is_declared] is whether [home] is the one
    the provider names and not the one of the process. *)
val seal_unread
  :  client:'client Runtime_official_account.client
  -> provider_id:string
  -> home:string
  -> home_is_declared:bool
  -> key_file:string option
  -> Runtime_account_fault.unread
  -> 'client sealed

(** Why nothing can call the account. [None] for every other account: whether
    one may be used is what {!authorize} says. *)
val unread : 'client sealed -> Runtime_account_fault.unread option

(** The home of a sealed account. It carries no credential. *)
val home : 'client sealed -> string

val prompt_route_fingerprint : 'client sealed -> string
(** A SHA-256 fingerprint for reusing a refusal about prompt size. It
    covers the selected home and its source, and a fixed set of projected
    endpoint and model selectors. Home-declared key and header names are
    excluded even if they match a selector. It never reads credentials or the live
    process environment. It cannot authorize a dispatch or establish
    account equality for reload. *)

val claude_quota_scope :
  Runtime_official_account.claude_code sealed -> Runtime_quota_window.scope
(** The quota location of the selected Claude Code account. A person's
    account keeps its home through rotations of its key. A host account
    running on a declared key file shares the scope of that file. *)

val claude_quota_scope_of_location :
  home:string -> key_file:string option -> Runtime_quota_window.scope
(** Project a Claude Code declaration without reading its key.
    Homes in the reserved person namespace retain their private home scope. *)

(** Whether two sealed accounts represent the same capture or person account
    reference, for a reload of the table. It renders no credential. *)
val same : 'client sealed -> 'client sealed -> bool

(** An account a CLI may start on. Only {!authorize} makes one. *)
type 'client authorized

(** The account, for the client that starts the CLI. *)
val account : 'client authorized -> 'client Runtime_official_account.t

(** {1 Host accounts}

    Antigravity starts on an account of the host, not of a person. The
    credential of Antigravity is a copy in the setup registry, which has no
    owner. An API provider
    of the runtime table sends with the credential its operator declared, and
    so do the requests outside the table that {!host_client} names. The host
    shares its accounts only with a call of its operator: {!Operator_call}, or
    a turn of a Keeper the authorization log registers as the operator's
    ({!authorize_host_for}). A person's request, and a call that names no
    request in a multi-account process, are refused (plans D3b and D4). *)

(** A client that starts on an account of the host. *)
type host_client =
  | Acp_client of Runtime_acp_driver.driver
  | Api_provider
      (** An Agent_core Runtime of the runtime table: see {!api_sealed}. *)
  | Files_api
      (** The provider Files API of [masc_file_list], called with
          [DEEPSEEK_API_KEY] (plan D4b). *)
  | Web_search
      (** A provider of [masc_web_search] that needs a key: Brave, Tavily,
          Exa, Ollama or Z.AI (plan D4d). SearXNG needs none. *)
  | Voice_endpoint
      (** A voice endpoint whose adapter names a key variable, such as
          ElevenLabs (plan D4d). An endpoint that names none needs no key. *)

(** A start of a host client that the published access allows. Carries
    the original caller and, for an Operator Keeper, its runtime binding. *)
type host_account

(** The access of a process. *)
type t =
  | Host_tool of { base_path : string }
      (** A host-local CLI tool validated by {!Authz_boot_mode_read.tool}
          without opening [authz.jsonl]. Allows {!Operator_call} and host
          accounts outside [.masc/accounts], and refuses Keeper turns and
          person accounts. *)
  | Operator_keeper_process of
      { base_path : string
      ; keeper_name : string
      ; person_runtimes : unit -> Authz_types.Runtime_id.t list
            (** The Runtimes the log registers to a person, as the server last
                said them. *)
      }
      (** The process of one Operator Keeper. It opens no zone: the server
          judged in its own zone that the Keeper is the operator's before it
          started the process, and stops the process when that ends. It allows
          turns of that Keeper alone, on no person's home or Runtime. *)
  | Multi_account of
      { zone : Authz_zone.t  (** The authorization zone of [base_path]. *)
      ; base_path : string
      ; now : unit -> float  (** Seconds since the epoch, for the decision of a turn. *)
      }

type publish_error = Already_published  (** The process published its access before. *)

val publish_error_to_string : publish_error -> string

(** The access this process published. Only {!publish} makes one, so what
    takes one runs after the publication, under that access. *)
type published

(** Publishes the access of this process. The first call wins and gets the
    access it published. A later call is refused and changes nothing. *)
val publish : t -> (published, publish_error) result

(** The access that was published. *)
val published_access : published -> t

(** The base path of the published access. *)
val published_base_path : published -> string

(** Publishes {!Host_tool} access for a host-local CLI tool after
    {!Authz_boot_mode_read.tool} validates [base_path] without opening files a
    live server may be writing. *)
val publish_host_tool
  :  base_path:string
  -> config_dir:string option
  -> (unit, string * string list) result

(** The access this process published, if any. [None] before publication. *)
val current : unit -> t option

val is_multi_account : unit -> bool
(** Whether this process has published {!Multi_account} access. Diagnostics use
    this to know when operator tokens are intentionally kept out of process
    environment variables; authorization decisions still read the published
    witness directly. *)

val current_multi_account_zone : unit -> (Authz_zone.t * (unit -> int)) option
(** Returns [Some (zone, now_ms)] when this process has published
    {!Multi_account} access, and [None] otherwise. *)

(** How {!Keeper_access} resolves authorization state for the process. *)
type keeper_access_environment =
  | Multi_account_zone of Authz_zone.t
      (** Live or fixture multi-account process backed by an authorization zone. *)
  | Test_operator_access
      (** Non-HTTP unit test executable initialized with
          {!For_testing.publish_test_operator_access}; treats every Keeper name
          as an Operator Keeper. *)
  | No_keeper_access
      (** Unpublished process or host-local CLI tool; fails closed. *)

val keeper_access_environment : unit -> keeper_access_environment
(** Returns the process's Keeper authorization environment. *)

val is_own_operator_keeper : string -> bool
(** Whether this is the process of the Operator Keeper of that name. What
    another Keeper or a person may do is the server's to judge, so such a
    process reads {!No_keeper_access} above. *)

(** Whether [path] lies under the workspace's [.masc/accounts] directory.
    Returns [false] before publication. *)
val is_person_home : string -> bool

(** The provider account id of a person's sealed client context, or [None]
    for a single-user/captured seal. *)
val person_provider_account_id : _ sealed -> Authz_types.Provider_account_id.t option

(** What a CLI starts for. *)
type request =
  | Keeper_turn of
      { owner : Authz_types.User_id.t
            (** Whose Keeper it is: the person the request was authenticated
                as. A Keeper is named by its owner and its id
                ({!Authz_keeper_state}). *)
      ; keeper_id : Authz_types.Keeper_id.t
      ; channel : Authz_types.Channel.t  (** What started the turn. *)
      ; stored_scope : Authz_types.Authorization_scope.t
            (** The scope stored when durable work was admitted; checked on
                every attempt without re-checking the originating PAT. *)
      ; pat : Authz_types.Pat_binding.t
            (** The personal access token that authenticated the request the
                turn answers: its scope narrows the turn
                ({!Authz_keeper_turn.decide}). [Not_pat] for a session and
                for a turn the server starts itself. *)
      ; runtime_id : string  (** The Runtime of the runtime table that runs the turn. *)
      }
      (** A turn of a person's Keeper, which the log records. *)
  | Guest_turn of
      { owner : Authz_types.User_id.t  (** Whose Keeper the guest speaks to. *)
      ; keeper_id : Authz_types.Keeper_id.t
      ; runtime_id : string  (** The Runtime of the runtime table that runs the turn. *)
      }
      (** A turn of a person's Keeper that a Slack guest of its owner
          opened. The log judges it as a Slack turn of the Keeper: the
          [Direct] channel and no personal access token. It runs only on a Runtime of the owner's own: on one
          another person lent the owner it is {!Runtime_lent}. *)
  | Operator_keeper_turn of
      { keeper_name : string  (** The name of its TOML. *)
      ; runtime_id : string option
            (** The Runtime of the runtime table that runs the turn, or
                [None] for a tool of the turn, which asks for a host client
                and runs on no Runtime. *)
      }
      (** A turn of a Keeper of the operator, which a TOML of the
          installation names and a lane of the server runs. It is no Keeper
          of the log, whatever its name (issue #51073): a single user runs
          it, after the accounts were turned off too unless its Runtime or
          its home is a person's, and a multi-account process runs none. *)
  | Own_account of
      { user_id : Authz_types.User_id.t  (** The person who asked, as their session names them. *)
      ; provider_account_id : Authz_types.Provider_account_id.t
      }
      (** A person's own account: the check that follows their login and the
          verification they ask for. The log need not link the account yet,
          because the login checks the account before it links it. An
          account the log links is checked only while it is read: from the
          start of its purge on, no client starts on its home
          ({!Authz_state.provider_account_status}). *)
  | Operator_call
      (** A call on the authority of the person who runs the process, not of
          the owner of a Keeper: a probe, a verification run of the operator,
          a summary, and the one-shot answer of an exact-output lane (the
          Librarian's among them). An exact-output lane is a service the
          operator pays for every Keeper, a person's too, and starts its
          HTTP, Claude Code, Codex and ACP slots alike as this call. A Fusion
          seat, the vision tool and image generation start Claude Code and
          Codex as this call, and an ACP host as a call that names no request
          ({!authorize_host_without_request}). *)

type refusal =
  | Not_published  (** The process has not published its access. *)
  | No_operator  (** An operator call in a multi-account process. *)
  | No_operator_keeper of string
      (** A turn of a Keeper of the operator, by its name, that is not
          registered as an Operator Keeper in [authz.jsonl]. *)
  | Operator_cannot_use_person_home
      (** An operator Keeper or operator call tried to use a home or an API
          key file under [.masc/accounts]. *)
  | Operator_cannot_use_person_runtime of Authz_types.Runtime_id.t
      (** An operator Keeper tried to use a Runtime registered to a person in
          [authz.jsonl]. *)
  | Zone_uncertain of Authz_zone.uncertain
      (** A file of the authorization zone is stopped, or the files disagree
          ({!Authz_zone.read}): nothing is decided on its state, so no client
          starts for a person or for a turn. The text says which file it is
          and names no path ({!Authz_zone.uncertain_to_string}). *)
  | Turn_refused of Authz_keeper_turn.refusal
  | Not_the_assigned_runtime of
      { requested : string
      ; assigned : Authz_types.Runtime_id.t
      }  (** The turn runs on another Runtime than the one its owner gave the Keeper. *)
  | Runtime_lent
      (** A guest's turn of a person's Keeper whose Runtime another person
          lent the owner: a guest's turn runs only on the owner's own
          Runtime. *)
  | Not_active of Authz_types.User_id.t  (** The log has no active principal of this id. *)
  | No_membership of Authz_types.User_id.t
  | Home_unresolved of string  (** The home of the account could not be spelled. *)
  | Not_a_declared_home
      (** The account was captured from an inherited home. *)
  | Not_the_account_home of Authz_types.Provider_account_id.t
      (** The account was captured from another home than the one of this
          account of the person. *)
  | Not_the_account_integration of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; expected : Authz_types.Integration_id.t
      ; claimed : Authz_types.Integration_id.t
      }
      (** The sealed account names another integration than the one linked for
          this account in the authorization log. *)
  | Not_the_account_key of Authz_types.Provider_account_id.t
      (** The account does not carry the key the log gives this account of
          the person. A key account carries the key of the file of the
          generation its records say
          ({!Runtime_account_home_layout.key_file}), read by the capture
          itself ({!Runtime_official_account.capture_on_key}). A login
          account, and an account no record links yet, carries no key of a
          file. The file is spelled under the runtime root of the person
          the request is for. For an account asked for as one's own it
          comes after the check of the owner, so it says nothing of an
          account of another person. *)
  | Account_key_unusable of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; reason : Runtime_api_key_file.read_error
      }
      (** The key file of the account's current generation could not be read
          on demand at authorization time. *)
  | Home_asks_for_environment of Authz_types.Provider_account_id.t
      (** The configuration of the home of this account of the person names
          variables of the environment of the process
          ({!Runtime_official_account.names_asked_by_the_home}). The
          environment is the operator's and the client the person drives
          writes the home, so no client is authorized on it. A name is
          enough: whether the environment has it is not asked. It comes
          after the check of the home, so it says nothing of an account
          captured from another home.

          Two things are outside this judgment. The client of a login gets
          the environment of the capture without it
          ([Runtime_setup_login_client.environment]). The server gives a
          person only a home made for that login. A login at a terminal
          ([masc runtime-account-login]) starts on the home it is given,
          whoever the home is of, with the environment of whoever runs
          it. And only these names are read: what else the configuration
          of a home has its client do is not judged. *)
  | Account_unavailable of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; reason : Authz_provider_account.unavailable
      }
      (** An account the person asked for as their own and does not spend now
          ({!Authz_provider_account.availability}): the log links it to
          another person, its purge began, or the start of its purge or of
          a replacement of its key was given up. A turn on an account whose
          purge began is a [Turn_refused] with
          [Provider_account_unavailable] of the same defect, and one on an
          account a given-up start blocks is a [Turn_refused] with
          [Revocation_pending]. It comes after the check
          of the home, so it says nothing of an account captured from
          another home. *)
  | Account_unread of
      { provider_id : string
      ; why : Runtime_account_fault.unread
      }
      (** The account gave nothing to start a client with when the runtime
          table was built ({!seal_unread}). It comes after the judgment of who
          asks, so it says nothing of an account the request may not use. *)
  | Host_account of host_client
      (** A host client requested for a person turn or person account in
          multi-account mode, which never shares host accounts with persons. *)

val refusal_to_string : refusal -> string

(** What the authorization log gave one turn of a person's account: enough to
    read the account without the log. *)
type grant =
  { provider_account_id : Authz_types.Provider_account_id.t
  ; runtime_root : string  (** Of the person whose account it is. *)
  ; kind : Authz_provider_account_state.kind
  }

val grant_for
  :  request
  -> Authz_types.Provider_account_id.t
  -> (grant, refusal) result
(** Judge the request on the log, for a Keeper process that does not open it.
    The process of a Keeper takes the grant the server gives it with the call
    of the account; every process that opens the log judges for itself and
    ignores a grant. *)

(** Authorizes [sealed] for [request] by the access the process published.
    A key file under [.masc/accounts] is judged here, by who asks: the
    runtime of a person's Claude Code key account is captured on that file
    ({!Runtime_account_runtime.of_template}), and an operator request on an
    account captured there is [Operator_cannot_use_person_home] or
    [No_operator]. *)
val authorize
  :  ?grant:grant
  -> request
  -> 'client sealed
  -> ('client authorized, refusal) result

(** What the log says of a turn of a person's Keeper, judged before the
    account it would run on is read: the part of {!authorize} that looks at
    no account. A server asks it before it takes the call of the account, so
    a turn the log refuses here holds no call and is not told whether one
    runs. A turn it lets through and a record then takes back does take the
    call: {!authorize} refuses it inside. By then a server has read the key
    file of a key account to make its runtime; no client is started with
    the key. That order is the server's, not this module's:
    lib/server/server_preview_keeper_turn.ml, [run], and the RFC of the key
    accounts, 3.5, say it where it is decided.
    It gives nothing a client starts on: {!authorize} judges the request
    again inside the call, on the state of that time, with the account.

    [Error Not_published] for every request before the process published
    its access. After that, [Ok ()] for a request that is no [Keeper_turn]
    and no [Guest_turn],
    and in a single-user process: {!authorize} judges those whole. So
    [Ok ()] is no promise that {!authorize} lets the request through: in a
    multi-account process it refuses an operator's call and a turn of an
    operator's Keeper, which [admit] does not judge. *)
val admit : request -> (unit, refusal) result

(** Admits a person's Keeper turn addressed by [engine_name], verifying the
    recorded owner equals [owner] plus keeper record, assigned runtime,
    channel, and live PAT scope [pat] against one trusted authorization-zone
    snapshot before any queued operation or user row is recorded. Returns
    the effective [stored_scope] to persist with the queued operation
    (RFC §6.4). Fails closed with {!No_operator_keeper} when no person Keeper
    claims [engine_name] or when its recorded owner differs from [owner],
    avoiding any cross-person existence oracle. *)
val admit_by_engine_name
  :  engine_name:string
  -> owner:Authz_types.User_id.t
  -> channel:Authz_types.Channel.t
  -> pat:Authz_types.Pat_binding.t
  -> (Authz_types.Authorization_scope.t, refusal) result

(** Resolves a person Keeper's [(owner, keeper_id)] from [engine_name] using
    one trusted authorization-zone snapshot. Returns [Error No_operator_keeper]
    if no person Keeper claims that engine name, or [Error Zone_uncertain] /
    [Error Not_published] / [Error No_operator] if multi-account auth is not
    active or trustworthy. *)
val person_keeper_of_engine_name
  :  string
  -> (Authz_types.User_id.t * Authz_types.Keeper_id.t, refusal) result

type engine_keeper_admission =
  | Registered_operator_keeper
  | Active_person_keeper of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      ; runtime_assigned : Authz_types.Runtime_id.t option
      }
  | Owner_disabled of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      }
  | Unregistered_keeper
  | Authz_uncertain

val trusted_engine_keeper_admission : Authz_zone.trusted -> string -> engine_keeper_admission
(** Read each member of a group against the same authoritative owner snapshot. *)

val engine_keeper_admission : string -> engine_keeper_admission
(** Classify whether [engine_name] may boot/run keepalive/be driven by
    [keeper_up]. In [Multi_account] mode checks [Authz_keeper_state]:
    registered [Operator] Keepers yield [Registered_operator_keeper],
    [Person] Keepers require an active unheld owner in [Authz_principal_state],
    and unregistered names yield [Unregistered_keeper]. Under
    {!For_testing.publish_test_operator_access} returns
    [Registered_operator_keeper]; unpublished and [Host_tool] processes fail
    closed with [Unregistered_keeper]. *)

(** One reading of the published access: in [Multi_account] mode one read
    of the authorization zone. Everything a caller asks of one reading comes
    from the same records. *)
type reading

val read_once : unit -> reading

val reading_of_trusted : Authz_zone.trusted -> reading
(** The records a request was judged on, as one reading. *)

val engine_keeper_admission_of : reading -> string -> engine_keeper_admission
(** {!engine_keeper_admission} of [engine_name] in [reading]. *)

val names_persons_keeper : reading -> string -> bool
(** Whether [reading] holds the Keeper as a person's. Its runtime is the one
    its owner gave it there: no [\[runtime.assignments\]] row and no operator
    default reaches it. [false] while the records cannot be read. *)

(** Whether the person a patch names as its owner may still send rows. *)
type patch_owner_standing =
  | Patch_owner_active  (** An active person whose revocation is not pending. *)
  | Patch_owner_inactive
      (** No such person, a disabled or held one, text that is no user id, or a
          server that does not run people's Keepers. *)
  | Patch_owner_unread  (** The authorization zone could not be read. *)

val patch_owner_standing_of : reading -> string -> patch_owner_standing
(** The standing of the owner text of a patch in [reading]. In
    [Multi_account] mode only; any other publication answers
    [Patch_owner_inactive]. *)

val active_authz_keeper_names : unit -> string list
(** Engine names of Keepers registered in [Authz_keeper_state] that are
    currently admissible: active person keepers plus registered Operator
    Keepers. Empty outside [Multi_account] or when the zone is uncertain. *)

(** Why the accounts of the host are not allowed. *)
type host_refusal =
  | Host_unpublished  (** The process has not published its access. *)
  | Host_not_shared  (** The process cannot share host accounts for this caller. *)

(** Authorizes the accounts of the host for [request]. [Keeper_turn],
    [Guest_turn] and [Own_account] are ALWAYS refused with {!Host_not_shared}.
    [Operator_keeper_turn] requires the keeper to be registered as [Operator]
    in [authz.jsonl] and the runtime not to belong to a person.
    [Operator_call] succeeds in a host-tool, test-operator, or trusted
    multi-account process. *)
val host_access_for : request -> (host_account, host_refusal) result

(** Authorizes a host client for [request]. [Keeper_turn], [Guest_turn] and
    [Own_account] are ALWAYS refused with {!Host_account}. [Operator_keeper_turn] requires
    the keeper to be registered as [Operator] in [authz.jsonl] and the
    runtime not to belong to a person. [Operator_call] succeeds in a
    host-tool, test-operator, or trusted multi-account process. *)
val authorize_host_for : request -> host_client -> (host_account, refusal) result

(** The request a Keeper's turn makes for a host client outside its Runtime
    (a tool it calls, an attachment it reads): the turn of the Keeper the
    engine runs as [keeper_name], on no Runtime. Such a call holds no personal
    access token of a person, so every Keeper's turn asks this way, and
    {!authorize_host_for} shares the accounts of the host only with a Keeper
    the log registers as [Operator]. A person's Keeper is refused with
    {!No_operator_keeper}. *)
val keeper_tool_request : keeper_name:string -> request

(** Authorizes a host client for a call that names no request: an official
    client run that does not carry who started it (a fusion panelist and its
    web search, an image read, an image generation). Succeeds in a host-tool or
    test-operator process; a multi-account process refuses it with
    {!Host_account}, because it cannot tell the operator from a person. A
    caller that knows who asks uses {!authorize_host_for}. *)
val authorize_host_without_request : host_client -> (host_account, refusal) result

(** Recheck the admitted caller against current ownership before another
    attempt, including retries of the same client. The caller cannot replace
    the original principal by supplying a different request. *)
val recheck_host : host_account -> host_client -> (unit, refusal) result

(** {1 API providers}

    A host Agent_core Runtime sends with the credential that the operator
    declared for its provider: in the declaration, an environment variable,
    the setup registry or a file of the host (plan D4). A person's HTTP
    provider key account sends with the person's own key file
    ({!Runtime_api_key_file}), never carrying operator credentials from the
    template. *)

(** The provider configuration of an Agent_core Runtime, its credential or
    person-account binding included. The runtime table holds this, so a reader
    of the table cannot send with the credential. *)
type api_sealed

(** Seals a host/operator configuration. The seal keeps a reader of the
    runtime table from the credential. It does not vouch for where the
    configuration came from: any caller seals any configuration. *)
val seal_api : Llm_provider.Provider_config.t -> api_sealed

(** Seals an HTTP provider template configuration for a person's API key
    account [provider_account_id]. Strips [api_key], [headers], and any
    refreshable [credential_source] at seal time so operator credentials and
    headers and the host admission account never follow into person accounts. *)
val seal_person_api
  :  provider_account_id:Authz_types.Provider_account_id.t
  -> Llm_provider.Provider_config.t
  -> api_sealed

(** The account that owns a sealed personal API configuration. A host
    configuration has no personal call slot. *)
val api_provider_account_id : api_sealed -> Authz_types.Provider_account_id.t option

(** Whether [api_sealed] is sealed for a person's API key account rather than a
    host/operator account. *)
val is_person_api : api_sealed -> bool

(** Non-secret classification of the credential attached to an [api_sealed]
    runtime configuration. Never exposes secret values or headers. *)
type api_credential_kind =
  | Static_present
  | Static_absent
  | External_refreshable
  | Person_scoped

val api_credential_kind : api_sealed -> api_credential_kind

(** The configuration without its credential: [api_key] and [headers] are
    empty. A reader takes the capabilities, the shape of a request and the
    endpoint from it. *)
val api_declaration : api_sealed -> Llm_provider.Provider_config.t

(** Authorizes [api_sealed] for a specific [request]. A host configuration
    requires {!authorize_host_for} [request] [Api_provider]. A person
    configuration requires [Keeper_turn], [Guest_turn] or [Own_account] via
    {!Authz_zone.read},
    verifies owner, active principal, account availability and key-account kind,
    reads the current-generation key file ({!Runtime_api_key_file.read}), and
    injects the person's key and wire-default headers into the template. *)
val authorize_api_for
  :  ?grant:grant
  -> request
  -> api_sealed
  -> (Llm_provider.Provider_config.t, refusal) result

(** The configuration to send with, by {!authorize_host_for} {!Operator_call}
    [Api_provider] (for host-only callers). Refuses person-owned configurations via
    {!Operator_call}. *)
val authorize_api : api_sealed -> (Llm_provider.Provider_config.t, refusal) result

(** The binding identity of the configuration. It names the credential by a
    digest. *)
val api_binding_identity : api_sealed -> (Agent_core.Binding_identity.t, string) result

(** {!Llm_provider.Provider_admission.allowances_of_configs} of the
    configurations, with the endpoint identity a send of each one has. The last
    of each three is the account's own name when the key it needs is missing:
    nothing is sent then, and the name keeps two such accounts of one service
    apart. *)
val api_admission_allowances
  :  (string * api_sealed * string option) list
  -> ( Llm_provider.Provider_admission.published_allowances
     , Llm_provider.Provider_admission.allowance_disagreement list )
     result

(** The host binding's admission snapshot. A person template has no authorized key to query. *)
val api_admission_snapshot : api_sealed -> Llm_provider.Slot_scheduler.snapshot option

(** {1 Native tools}

    An official CLI runs as the server user. Its built-in tools can read
    other people's login files. After publication every caller can request
    a client without native tools. Read and full access require a host grant
    and a workspace where no person left a file under [.masc/accounts]:
    folders left empty, as a removed key leaves them, do not count. The
    layout is read on
    each check. The client starts after the check, so a later change is
    observed at the next check. Account-only operations such as a login
    check or model listing use no native tools. *)

type native_refusal =
  | Native_unpublished  (** The process has not published its access. *)
  | Native_tools_reach_other_homes of Runtime_native_tools.posture
      (** The caller has no host grant for native tools. *)
  | Native_tools_reach_person_homes of Runtime_native_tools.posture
      (** A host request in a workspace where persons left files under
          [.masc/accounts] ({!Runtime_account_home_layout.persons_remain}). *)
  | Person_homes_unread of
      { posture : Runtime_native_tools.posture
      ; unread : Unix.error
      }
      (** The host could not determine whether such files remain. *)

val native_refusal_to_string : native_refusal -> string

(** Checks the host grant of {!host_access_for} for [Native_read] and
    [Native_full], including both the Operator Keeper registration and
    the runtime owner, then {!Runtime_account_home_layout.persons_remain}.
    [Native_none] requires only publication here. *)
val authorize_native_for
  :  request
  -> Runtime_native_tools.posture
  -> (unit, native_refusal) result

(** Native-tool decision tied to an already-{!authorized} official account:
    person accounts always refuse [Native_read]/[Native_full]. Host accounts
    recheck the original caller and runtime under the current state. *)
val authorize_native_for_account
  :  _ authorized
  -> Runtime_native_tools.posture
  -> (unit, native_refusal) result

(** Request-blind native-tool decision. Fails closed with
    {!Native_tools_reach_other_homes} in [Multi_account] mode for
    [Native_read]/[Native_full]. *)
val authorize_native : Runtime_native_tools.posture -> (unit, native_refusal) result

(** Preflight before a Keeper has a captured account. A rejection carries
    the owner status established by this check, so a caller can distinguish
    isolation from uncertain ownership without a second zone read. A
    successful preflight grants no runtime or client access. *)
val authorize_native_for_keeper
  :  keeper_name:string
  -> Runtime_native_tools.posture
  -> (unit, engine_keeper_admission * native_refusal) result

(** What the operator of a single-user workspace is told before any turn
    runs, from the answer of {!Runtime_account_home_layout.persons_remain}:
    [None] when no file a person left remains, and otherwise that
    {!authorize_native} refuses the model turns with native tools, and what
    opens them again. [masc doctor] and the boot of the single-user server
    say it, so the state is known before a Keeper turn is refused. It reads
    nothing and judges no turn. *)
val person_homes_notice : (bool, Unix.error) result -> string option

(** Test-only helpers strictly guarded by {!Host_config.is_test_mode}.
    Calling either function in a production binary raises [Invalid_argument]. *)
module For_testing : sig
  (** Publishes an operator-only test access for non-HTTP unit test
      executables (allows operator keeper turns and host accounts, refuses
      person [Keeper_turn]/[Own_account] and [.masc/accounts] homes). *)
  val publish_test_operator_access : base_path:string -> (unit, publish_error) result

  (** Temporarily overrides the published process access for the dynamic
      extent of [f], restoring the previous state in [Fun.protect ~finally]. *)
  val with_published : t -> (unit -> 'a) -> 'a
end
