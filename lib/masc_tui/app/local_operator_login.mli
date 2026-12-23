(** The local operator's session, key and token on disk, when they may be read, and the sign-in on a loopback server. *)

open Masc_tui_net

val local_operator_session_path : base_path:string -> string
(** [<base_path>/.masc/auth/local-operator.session] derived via
    {!Common.auth_dir_from_base_path} (zero hardcoded paths). *)

val local_operator_key_path : base_path:string -> string
(** [<base_path>/.masc/auth/local-operator.key] derived via
    {!Common.auth_dir_from_base_path}. *)

val local_operator_pat_path : base_path:string -> string
(** [<base_path>/.masc/auth/local-operator.pat] derived via
    {!Common.auth_dir_from_base_path}. *)

val local_login_path : string
(** Loopback-only session refresh route ([/api/v1/auth/local-login]). *)

val load_local_credential :
  ?getenv:(string -> string option) ->
  base_path:string ->
  unit ->
  Http_client.credential
(** Resolve local startup credential with precedence:
    1. [$MASC_TOKEN] when non-blank -> {!Http_client.Bearer_token}
    2. {!local_operator_session_path} when valid -> {!Http_client.Session_cookie}
    3. {!local_operator_pat_path} when non-blank -> {!Http_client.Bearer_token}
    4. {!Http_client.No_credential}.
    Never raises on missing, symlinked, or unreadable files. *)

val allow_local_credential_discovery : Cli_args.config -> bool
(** [true] iff auto-discovering local credentials under
    [<base_path>/.masc/auth/] is permitted
    for [cli]: requires {!is_local_host} [cli.host], and refuses explicit
    [--url] targets unless [--base-path] was also explicitly supplied. Never
    gates explicit [--token] or [$MASC_TOKEN]. *)

val endpoint_of_cli :
  ?getenv:(string -> string option) ->
  ?credential:Http_client.credential ->
  ?bearer_token:string option ->
  Cli_args.config ->
  Http_client.endpoint

val try_local_login_refresh :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  base_path:string ->
  Http_client.endpoint ->
  (Http_client.credential, string) result
(** Exchange [<base_path>/.masc/auth/local-operator.key] on a loopback host via
    [POST /api/v1/auth/local-login], parse the [HttpOnly] [Set-Cookie]
    [__Host-masc_session] value (never reading a cookie from the JSON body),
    persist it atomically with mode [0600] to {!local_operator_session_path},
    and return the resulting {!Http_client.Session_cookie} credential.
    Refuses non-loopback hosts without reading disk or sending HTTP traffic. *)

val is_local_host : string -> bool
(** [true] iff [host] refers to the local loopback interface
    (["127.0.0.1"], ["localhost"], ["::1"], or ["[::1]"], case-insensitive
    after trimming). *)

val nonblank_trimmed : string -> string option

type credential_source =
  | Credential_explicit of Http_client.credential
  | Credential_discovered_local of Http_client.credential

val credential_value : credential_source -> Masc_tui_net.Http_client.credential

val credential_of_bearer_opt : string option -> Masc_tui_net.Http_client.credential

val resolve_startup_credential : ?getenv:(string -> string option) -> ?credential:Masc_tui_net.Http_client.credential -> ?bearer_token:string option -> Cli_args.config -> credential_source
