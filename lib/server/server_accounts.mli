(* The server of a multi-account installation. Every
   route of its table can be called by anyone who reaches the listener, so a
   route that is added here is open to every person of the installation and to
   everyone else on the network. *)

(** The server of an active multi-account installation (multi-account plan,
    S1a).

    A boot that judges a base path [Multi_account]
    ({!Authz_boot_mode_read.boot}) runs this server and not the server of a
    single user. This server builds no [Mcp_server.server_state] and starts no
    Keeper itself: once it published its access, it hands the access to the
    function that starts the engine (RFC a-persons-keeper-runs-on-the-engine,
    S1). It registers none of the routes whose wrappers read the credentials
    of a single user ([Server_auth]). A request for one of those routes is
    the 404 of the router.

    What the two servers share: the listener code ({!Server_bootstrap_http}),
    the admission of the Host and of the Origin of a request and the limit
    per client address ({!Server_http_ingress}), whose state is one per
    process, and the HTTP configuration of the environment (the HTTP mode,
    the HTTPS port, the base URL).

    {b The table.} The routes this module registers are everything the
    server answers. Public routes such as liveness dispatch directly. Protected
    routes use [Server_auth_gate_wrappers] to call [Auth_gate.decide].
    Self-authenticated routes apply their own protocol checks in the handler.
    {!run} makes the table with {!Server_account_table.make} before it
    listens, and the table tells {!Server_credential_use.note} of each request.

    The table holds the three health probes, the login routes
    ({!Server_login_http.add_routes}): the start and the callback of a
    Google and of a GitHub login, the logout, the session, the allowlist,
    invitations, member management, and personal access tokens, the pages and
    routes of a person ({!Server_login_http.add_person_routes}), the unified
    dashboard SPA and [/accounts/console] redirect
    ({!Server_account_console.add_routes}), and the RBAC-gated operational
    dashboard and cookie-authenticated observer SSE bridge
    ({!Server_account_dashboard_bridge.add_routes}).

    When the bundle cannot give the dashboard page, [/dashboard] is a 503, the
    boot says why in the log, and every other route answers as it does without
    it.

    {b The login clients.} They are the [google], the [github] and the
    [slack] member of the [config.json] that the boot judged
    ({!Authz_boot_mode_read.multi_account_login_clients}); the file is not
    read again. A client is built by
    {!Server_account_login.clients_of_config}: its secret is read from the
    environment variable or the file the member names, and its redirect is
    an [https] URL. A member whose client is refused stops the
    boot ({!Login_client_refused}). A provider with no member is not
    configured, and its start and its callback answer 404; with neither
    member nobody logs in, and the boot says so in the log. A redirect whose
    path is not the callback of its provider stops the boot too
    ({!Server_account_login.Redirect_not_the_callback}). When the operator
    configured the base URL of the server ([transport.http_base_url] of
    runtime.toml), a redirect
    whose origin (scheme, host and port) is not that of the base URL stops
    the boot as well ({!Server_account_login.Redirect_not_on_the_base_url}).
    Without a base URL the server knows no public address of its own: it
    compares nothing and says so in the log, and a redirect that names
    another host fails at the provider or at the callback of the first
    login.

    {b The probes.} They are answered with no credential, to a request whose
    Host is an identity of the server ({!Server_http_ingress.serve_table}),
    and say nothing of the host or of the process.
    - [GET /health]: the server name, the release version, the account
      mode, and [auth_methods] ([google], [github], [local_operator]).
    - [GET /health/live]: [{"live": true}] once the listener answers.
    - [GET /health/ready]: [{"ready": true}] once the engine is ready and
      while a decision can rest on the authorization zone
      ({!Authz_zone.read}), and a 503 with [{"ready": false}] otherwise.
      While the engine starts, the 503 includes [Retry-After].
      While the engine starts the routes of a person answer; while the zone
      cannot be trusted each of them that reads it is a 503 too, and the
      home and invitation pages, which do not read it, answer.

    {b The zone.} {!run} opens the authorization zone over the log of the base
    path and the external store that the boot judgment read, and reads it
    once more: a file that changed between the judgment and the opening
    leaves a zone that cannot be trusted or a log in another mode, and the
    boot stops ({!Zone_not_trusted}, {!Zone_not_multi_account}). A store that
    is gone is not opened ({!Zone_not_opened}). The install record and
    [config.json] are not read again: the zone is opened over the store path
    the judgment read, and the mode is the mode of the log. It publishes
    the access of the process ({!Runtime_account_access.Multi_account}) before
    it accepts a connection, so no CLI starts on an account without the
    decision of the log. *)

type refusal =
  | Http_mode_refused of string
      (** The HTTP mode of the environment is not in its vocabulary
          ({!Env_config.Transport.configure_h2_from_env}). *)
  | Access_change_ring_refused of string
      (** The size of the ring of access changes is not a number of at least
          one ([dashboard.access_change_ring_entries]). The boot stops before
          it opens a file. *)
  | Zone_not_opened of Authz_zone.open_error
  | Zone_not_trusted of Authz_zone.uncertain
      (** The zone that opened cannot be trusted: the store or the log changed
          after the boot judged them. *)
  | Zone_not_multi_account of Authz_mode_state.t
      (** The log that opened is not in the mode the boot judged. *)
  | Keeper_definitions_not_read of
      { folder : string
      ; detail : string
      }
      (** The folder the engine reads Keeper definitions from
          ([Config_dir_resolver.keepers_dir_for_base_path]) could not be
          stat-ed or listed, or is not a directory, so whether it holds a
          definition is not known. A missing path holds no definitions. *)
  | Keeper_configuration_change_left of { journal : string }
      (** A change of a Keeper configuration did not finish, and [journal]
          ([Keeper_config_journal.journal_path_for_base_path]) records it.
          The boot does not read it. The first step of the engine would roll
          the change back by writing or removing a Keeper definition when the
          journal decodes and passes its target check
          ([Keeper_config_journal.recover_interrupted]). It
          would not start on any other journal, nor when the rollback fails,
          possibly after part of it. Removing the journal leaves the
          definition and runtime.toml as they are. *)
  | Keeper_configuration_journal_not_read of
      { journal : string
      ; detail : string
      }
      (** Whether that journal is there could not be read. *)
  | Login_client_refused of Server_account_login.refusal
      (** A login client that [config.json] names was refused. The refusal
          names the provider and what was refused
          ({!Server_account_login.refusal}). *)
  | Https_listener_refused of string
      (** {!Server_bootstrap_http.https_listener_of_env} refused. *)
  | Listener_not_bound of
      { host : string
      ; port : int
      ; reason : string
      }  (** The cleartext listener did not bind, for example a port in use. *)
  | Trust_policy_refused of Server_request_authority.trust_policy_error
  | Port_not_announced of Server_startup_takeover.base_path_lock_rejection
      (** The port that bound could not be announced to the host
          ({!Server_startup_takeover.announce_account_server}). No command
          could replace a server whose port the host cannot read. *)
  | Access_not_published of Runtime_account_access.publish_error
      (** This process published its access before. A boot publishes once,
          so no boot of [masc start] meets it. *)

val refusal_to_string : refusal -> string

type keeper_migration_refusal =
  | Boot_check_refused of refusal
  | Invalid_definition of { path : string; detail : string }

val keeper_migration_refusal_to_string : keeper_migration_refusal -> string

val keeper_definition_paths : base_path:string -> (string list, refusal) result
(** The declaration paths inspected at boot. A missing folder has no declarations.
    A folder that exists but cannot be listed is a refusal. Reads no TOML contents. *)

(** Lists and validates the existing Keeper TOMLs before an operator migration.
    Uses the folder and journal checks of account boot
    ({!validate_keepers_for_boot}) and the materialization validator for
    each definition. The result
    contains engine names only and makes no registration or Runtime change.
    A definition the server wrote for a person's Keeper
    ([keeper.owned_by_person]) is validated and left out: it outlives a log
    that was started over, and is not enrolled with the operator's. An Admin
    who then brings it up by its name takes it over: no log says whose it is.
    The caller must hold the workspace lease. *)
val preflight_operator_keepers
  :  base_path:string
  -> (Authz_types.Engine_name.t list, keeper_migration_refusal) result

(** Validates that the folder of Keeper definitions can be listed
    ([Keeper_definitions_not_read] when it cannot) and that no interrupted
    Keeper configuration journal remains. Shared between HTTP and stdio
    boots.

    A TOML under [keepers/] that the authorization log names neither as a
    Person Keeper nor as an Operator Keeper does not stop the boot. The
    engine admits each Keeper by its owner
    ({!Runtime_account_access.engine_keeper_admission}): it does not start
    one without an owner, a Runtime is resolved only for an owned one, and a
    Patchbay group does not count it as a member. Among the actions of the
    Keeper lifecycle, only [up] registers it as an Operator Keeper, and only
    when an Admin asks. The host operator registers definitions too: the
    first boot of a multi-account installation registers every definition
    {!preflight_operator_keepers} lists, and [masc auth register-operator-keepers] the ones it names
    ({!register_operator_keepers}). *)
val validate_keepers_for_boot : base_path:string -> (unit, refusal) result

type operator_registration =
  | Registered of Authz_types.Engine_name.t
  | Already_registered of Authz_types.Engine_name.t

type operator_registration_error =
  | Migration_preflight_refused of keeper_migration_refusal
  | Registration_zone_refused of refusal
  | Definition_not_found of Authz_types.Engine_name.t
  | Name_owned_by_person of Authz_types.Engine_name.t
  | Registration_body_refused of Authz_body.error
  | Registration_write_failed of
      { engine_name : Authz_types.Engine_name.t
      ; registered_before_failure : Authz_types.Engine_name.t list
      ; error : Authz_zone.error
      }

val operator_registration_error_to_string : operator_registration_error -> string

(** Registers explicitly selected, validated definitions as operator Keepers.
    The host caller must hold the workspace lease and open this workspace's
    active authorization zone. All selections are checked before any record
    is appended. Each append is durable independently, so the same selection
    can be retried if a later append fails. *)
val register_operator_keepers
  :  base_path:string
  -> zone:Authz_zone.t
  -> Authz_types.Engine_name.t list
  -> (operator_registration list, operator_registration_error) result

(** Registers what a person reaches from a browser or an MCP client: the
    login routes of [login] ({!Server_login_http.add_routes}), the routes of
    a person ({!Server_login_http.add_person_routes}), the page at [/] among
    them, the Slack links of a person with the client [slack]
    ({!Server_login_http.add_slack_link_routes}), the Slack guests of a
    Keeper ({!Server_login_http.add_slack_guest_routes}), and the dashboard
    ({!Server_account_console.add_routes}). The account server registers
    them, and so does [masc auth preview]. [observer_cursor] gives the position
    a signed-in who-am-I answer carries for the dashboard's first observer
    stream; [masc auth preview] has no observer stream and gives [None].
    [sw] is the root switch of the server, whose domain runs the handlers
    of these routes. *)
val add_routes_of_people
  :  Login_routes.t
  -> slack:Slack_link_routes.slack option
  -> sw:Eio.Switch.t
  -> env:Eio_unix.Stdenv.base
  -> base_path:string
  -> observer_cursor:Server_login_http.observer_position
  -> Http_server_eio.Router.t
  -> Http_server_eio.Router.t

val health_version : string -> string option
(** The release version in a body that [GET /health] of this server answered,
    for a command line that names the server it is about to replace. [None]
    for any other body. It identifies nothing: which workspace a port belongs
    to is read from the kernel
    ({!Server_startup_takeover.account_server_port_holder}). *)

(** Reads the HTTP mode, opens the zone and reads it again, lists the
    folder of Keeper definitions and looks for a Keeper configuration journal, builds the login clients, judges the shared source, makes the table, binds [address]:[port], binds the HTTPS listener of the environment,
    makes the trust policy, announces the port to the host under [lease]
    ({!Server_startup_takeover.announce_account_server}), publishes the
    access, gives the environment and [sw] to the transport of a login
    ([Eio_context]), hands the access to [start_engine] and does not wait
    for the engine it starts, records the port for the CLI of the workspace
    ([Workspace_connection]), starts one fiber that ends what a stopped
    server left ({!Server_stopped_work.start}), calls [on_ready], and serves
    until [sw] is
    cancelled. A refused boot has not set the two and has not called
    [start_engine]. The two are one value
    each for the process: a process runs one account server, and a second
    [run] in it would replace what the first one set. The cleartext listener follows the HTTP mode of the
    environment, as the single-user server does. [lease] is the BasePath
    lease of the base path that was judged.

    [person_keeper_routes] adds the routes whose subject is a Keeper of the
    engine. It is called once, with the base path this boot judged, while the
    table is made and before the listener binds. The caller supplies it so that
    this module composes those routes without naming [Mcp_server.server_state]:
    the router it hands over already fixes that type. Omitted, the table holds
    the routes of this module alone, as it did before the parameter existed.

    The routes serve while the engine initializes. The readiness probe
    ({!Server_health_paths.readiness}) answers 503 until the promise that
    [start_engine] returned is resolved, and after it whenever the zone
    cannot be trusted: an engine that fails before it is ready ends the
    process, so [masc restart] takes the server for ready only once its
    engine is. Only the 503 of a boot carries [Retry-After]. [masc setup]
    stops waiting at one without it, because only a restart ends that.

    An [Error] comes before a connection is accepted and before the port is
    recorded, and the refusals come in the order of the constructors of
    {!refusal} but one: a redirect of a login client that is not on the
    base URL of the server is a {!Login_client_refused} that comes after
    {!Trust_policy_refused}, since the base URL it is compared with comes
    from the trust policy. {!Trust_policy_refused}, that
    {!Login_client_refused}, {!Port_not_announced} and
    {!Access_not_published} come with the port bound: the trust policy names
    the HTTPS port that bound.

    The announcement comes after every check that can stop the boot of
    [masc start], so a command that reads it reads a server that goes on to
    serve ([masc restart] takes a replacement for ready on it). The one
    refusal after it, {!Access_not_published}, needs a process that
    published before.

    On disk a refused boot leaves two things. After the table check,
    {!Server_bootstrap_http.https_listener_of_env} makes a self-signed
    certificate under the base path ([.masc/tls]) when the HTTPS listener is
    on, no certificate file is configured, and the pair there is missing,
    unreadable or due for renewal. From {!Port_not_announced} on, the empty
    file the announcement lock is taken on may be there, beside the lease:
    the first announcement makes it, nothing removes it, and it holds no
    lock once the process ends. In the process a refused boot leaves the
    host, the port and the URLs that
    {!Server_bootstrap_http.make_http_config} writes to the environment, the
    metrics of the HTTPS listener, the sockets that bound until [sw] ends,
    and, at {!Access_not_published}, the announcement of the port, which
    ends with the lease or with the process. The caller ends the process on
    a refusal.

    The accept loop and the record of the port are the steps of the
    single-user boot ([run_serving] in [Server_runtime_bootstrap]), written a
    second time here.

    [on_listening] is called once, after both listeners are bound and the
    port is recorded and before [on_ready], with the listener config and
    the HTTPS listener that bound ([None] when HTTPS is off or did not
    bind). A refused boot does not call it. *)
val run
  :  sw:Eio.Switch.t
  -> env:Eio_unix.Stdenv.base
  -> address:Ipaddr.t
  -> port:int
  -> lease:Server_startup_takeover.base_path_lease
  -> ?on_ready:(unit -> unit)
  -> ?on_listening:
       (config:Http_server_eio.config
        -> https:Server_bootstrap_http.https_listener option
        -> unit)
  -> ?person_keeper_routes:
       (base_path:string -> Http_server_eio.Router.t -> Http_server_eio.Router.t)
  -> ?dashboard_state:(unit -> Mcp_server.server_state option)
  -> start_engine:(Runtime_account_access.published -> 'engine Eio.Promise.t)
  -> Authz_boot_mode_read.multi_account
  -> (unit, refusal) result
