(** Which machine a Keeper's GitHub device-flow login is written to, and so
    which machine its status and its token are read from.

    A Docker or Micro_vm Keeper reads the host directory
    [<base>/.masc/keepers/<name>/github-cli] through a mount, so its login
    belongs on this host. A Remote_ssh Keeper's tree and its [gh] live on
    another machine. GitHub commands in that workspace use the login stored
    on the endpoint. *)

val for_keeper
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> hostname:string
  -> (Keeper_github_identity.login_lane, string) result
(** The lane for [meta]'s declared sandbox profile. [meta] has to come from
    {!Keeper_meta_store.read_effective_meta}: persisted meta omits
    [sandbox_profile], so a lane chosen from a persisted read sends every
    Keeper to this host. A Remote_ssh Keeper whose endpoint cannot be resolved
    is an error rather than a host login. *)

val observe
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> hostname:string
  -> (Keeper_github_identity.observation, string) result
(** The identity on the machine {!for_keeper} would log [meta] into. Docker and
    Micro_vm read this host's directory ({!Keeper_github_identity.observe}); a
    Remote_ssh Keeper runs one [gh] probe on its endpoint and creates nothing
    there. A probe the transport could not deliver is an error
    ([remote_ssh_github_endpoint_unreachable]) rather than an unauthenticated
    reading. [meta] comes from {!Keeper_meta_store.read_effective_meta}, for the
    reason {!for_keeper} gives. *)

val logout
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> hostname:string
  -> user:string option
  -> (Keeper_github_identity.observation, string) result
(** Remove a saved login on the same machine as {!observe}, then observe that
    same location. No bootstrap, host fallback or token revocation. [user]
    selects one account when the Keeper has several saved on this host.
    An unknown version refuses the operation before any change. If the login
    was removed but the remaining state cannot be confirmed, the error calls
    for a status check. *)

type account = { host : string; login : string }
(** Public account identity observed by the caller. The host is compared
    with the declared provider. It never chooses a destination. *)

type endpoint
(** A Remote_ssh Keeper's resolved endpoint, holding its GitHub login for one
    hostname. Only {!credential} makes one. *)

val bind_endpoint_login :
  config:Workspace.config -> expected:account -> endpoint -> (endpoint * (unit -> bool)) option
(** Check this route's current account and bind every MCP request to it.
    The returned check observes the route and active identity again. *)

val watch_endpoint_login : config:Workspace.config -> endpoint -> (unit -> bool) option
(** Capture one read-only account observation. The returned function checks
    the same route, GitHub login and reported scopes on the endpoint again.
    An unidentified login cannot start a check. No token leaves the endpoint. *)

type github_credential =
  | Host_token of string
      (** The token the Keeper's gh CLI holds on this host, which a caller
          here sends itself. *)
  | Endpoint_login of endpoint
      (** The login stays on the endpoint; a request that needs it is sent
          from there ({!endpoint_post}). *)

type credential_error =
  | Keeper_meta_unreadable of string
      (** The Keeper has a meta file and it could not be read. A Keeper with
          no meta at all declares no endpoint and is read on this host. *)
  | Endpoint_unresolved of string
      (** The meta says Remote_ssh and its endpoint could not be resolved. *)
  | Host_identity_unavailable of string
      (** {!Keeper_github_identity.stored_token}'s own refusal. *)

val credential_error_to_string : credential_error -> string

val credential
  :  config:Workspace.config
  -> keeper_name:string
  -> hostname:string
  -> (github_credential, credential_error) result
(** Where the Keeper's GitHub login for [hostname] lives, for the GitHub MCP
    identity. Reads the Keeper's effective meta to find the profile. Docker,
    Micro_vm and a Keeper with no meta get the token from the host directory;
    a Remote_ssh Keeper gets its resolved endpoint, and no token crosses to
    this host. *)

val endpoint_post : endpoint -> deadline_s:float -> Mcp_client.post
(** An MCP transport that sends each request from the endpoint with the login
    gh holds there ({!Keeper_github_endpoint_mcp.post}). Endpoint text in its
    failures goes through the Keeper's secret redaction. *)
