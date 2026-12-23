(** Official-client login adapters. The caller owns and reaps the login process
    before calling [observe]; authentication and invocation are
    separate observations. No operation changes the host process environment. *)
type client = Codex | Claude | Mistral_vibe | Kimi_code | Antigravity_acp

(** Whether a person registers an API key of their own for an official-client
    provider of this client: the keys of Claude Code (RFC
    a-persons-api-key-is-their-own-provider-account 3.8). *)
val takes_key : client -> bool

type native = Runtime_account_home_layout.client = Codex_home | Claude_home
(** A client that signs in to an account home. *)
type t
(** A login, with the {!browser} that was decided for its sign-in. *)
type observation = Authenticated | Login_completed

(** What a sign-in child is handed for the browser it would start. *)
type browser

val host_browser : browser
(** No command: the environment of the child carries no [BROWSER], and the
    client does what it does without one. *)

val no_host_browser : ?getenv:(string -> string option) -> unit -> (browser, string) result
(** A command that does nothing, for a sign-in that someone at another machine
    started: they open the link the client prints. The command is the [true]
    utility that an absolute directory of [PATH] holds, and the result is an
    error when [PATH] holds none. [getenv] reads [PATH]; it is the environment
    of this process unless given. {!prepare} takes the answer, so a refusal
    leaves no home behind. *)

val browser_command : browser -> string option
(** The command a child is handed in place of the browser of this machine, and
    [None] for {!host_browser}. *)

(** Which account a login signs in to. *)
type account =
  | New_home
      (** Codex or Claude Code: a home made for the login under the runtime
          root, as the layout spells it. *)
  | Declared_home of string
      (** Codex or Claude Code: the [account-home] a provider of runtime.toml
          declares, in its exact spelling. *)
  | Host_store
      (** An ACP client: the one sign-in the host OS keyring or CLI store
          keeps. *)

val installation : client -> Runtime_official_cli_install.client
val native_client : native -> client
val login_arguments : Runtime_official_cli_install.client -> string list
(** The arguments following the resolved executable for a foreground sign-in.
    The installer's path lookup and the server login child use these together. *)

val terminal_command : Runtime_official_cli_install.client -> string
(** What a person types at a terminal of this computer to sign in to the
    client. *)

val of_choice : Runtime_setup_spec.choice -> client option
(** The supported sign-in adapter for a setup choice. *)

val of_service : Runtime_service.t -> client option
(** The client masc signs in to for the service. [None] for one a person signs
    in to at a terminal, and for a service that takes a key. *)

val official_client : Runtime_service.t -> Runtime_official_cli_install.client option
(** The client that answers for the service, whoever signs in to it. [None] for
    a service called over HTTP. *)

type operator_refusal = Inherited_home | Unsupported_connection

val operator_account :
  declared:Runtime_schema.provider option -> client -> (account, operator_refusal) result
(** Decide where an operator login may write. The setup inventory projects
    this decision without exposing the selected account's directory. *)

val terminal_sign_in : Runtime_schema.provider -> string option
(** The {!terminal_command} of an account masc opens no login window for:
    {!operator_account} answers [Inherited_home], or {!of_service} has no client
    for its service. [None] for every other account, and for one called over
    HTTP. *)

val prepare : account_request:Runtime_account_access.request -> browser:browser ->
  runtime_root:string -> account_id:string -> client:client ->
  account:account -> (t, string) result
(** The login of a sign-in whose browser is [browser]. [New_home] makes the
    home the login runs in; [Declared_home] must name an owned directory. A
    Codex or Claude Code login is refused [Host_store], and an ACP login is
    refused a home. A client that signs in on an account of the host (an ACP
    keyring) asks {!Runtime_account_access.authorize_host_for}
    [account_request] first: the operator's sign-in is allowed, a person's is
    refused. *)
val selected_native : browser:browser -> native -> account_home:string -> (t, string) result
(** A login on an account home the operator already declared, as the
    installer's sign-in has it: the exact spelling, which must name an owned
    directory. *)
val account_home : runtime_root:string -> account_id:string -> client:client ->
  (string, string) result
(** The home that {!prepare} made for a new account [account_id] of [client]
    under [runtime_root]. It must still be there, an owned, protected
    directory. An ACP keyring login keeps no such home. *)
val account_home_path : runtime_root:string -> account_id:string -> client:client ->
  (string, string) result
(** Where {!account_home} looks: the home of [account_id] of [client] under
    [runtime_root], as the layout spells it. It reads the real path of the
    runtime root, looks at no home and makes nothing. *)
val home_dir : t -> string
val argv : cli_path:string -> t -> string list
val environment : t -> (string array, string) result
(** The environment of the login child. A command of the login's browser is
    bound once, as [BROWSER]. Claude Code hands the browser of the machine a
    link whose approval returns to a port of that machine, so an approval
    there signs the approver's account in to the home of the login. *)
val is_pty : t -> bool
type home_account =
  | Signed_in
  | Not_signed_in of string
(** What a native client answered about the account on a home: one it runs
    on, or none, with what the client reported instead. *)

val observe_home : mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t -> cli_path:string ->
  account_request:Runtime_account_access.request -> native -> account_home:string ->
  (home_account, string) result
(** What {!observe} asks a native client, on an account home with no login
    running. A client that reports no account, or only an account it does not
    sign in to on the home (a provider-managed Codex, a third-party Claude),
    answers [Not_signed_in]. [Error] is a client that could not be asked:
    access refused, not started, or no answer the server reads. *)
val observe : mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t -> cli_path:string ->
  account_request:Runtime_account_access.request -> t -> (observation, string) result
(** Claude/Codex query native authentication, on the home only when
    {!Runtime_account_access.authorize} allows [account_request] there. An ACP
    keyring login reports the CLI's [--version] after setup, which is not
    network authentication or model invocation proof. *)
val publish : workspace:string -> integration_id:string -> cli_path:string ->
  t -> (Runtime_setup_accounts.reference, string) result
(** Native references may be published before login for recovery; they prove
    only account selection and retain the exact selected account path. An ACP
    keyring login publishes no reference. *)
