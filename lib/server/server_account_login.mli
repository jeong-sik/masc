(* Builds the clients that log a person in. A client
   holds the secret a login provider gave this installation. *)

(** What the login routes of a multi-account installation share
    ({!Login_routes.t}), made once for a zone (plan S1a-3).

    The account server makes it at boot from the login clients of the
    [config.json] that the boot judged, and the localhost preview makes it
    from the loopback client of its command line. Both go through {!routes},
    so the seal of a login in flight, the transport to a provider, the wall
    clock and the random source of the two are made the same way. *)

(** The provider a client of [config.json] is registered at. Google and
    GitHub sign a person in ({!Login_routes.provider}); Slack links a Slack
    account to a person who signed in ({!Slack_link_routes}). *)
type provider =
  | Google
  | Github
  | Slack

(** ["google"], ["github"] or ["slack"], the member of [config.json]. *)
val provider_name : provider -> string

type refusal =
  | Google_client_refused of Login_client.environment_error
  | Github_client_refused of Login_client.environment_error
  | Slack_client_refused of Login_client.environment_error
  | Client_secret_file_refused of
      { provider : provider
      ; path : string  (** The [client_secret_file] of the member. *)
      ; error : Runtime_api_key_file.file_error
      }
      (** The file that the member names fails the check of every credential
          file ({!Runtime_api_key_file.read_file}). *)
  | Redirect_not_the_callback of
      { provider : provider
      ; callback_path : string  (** The path this server answers the callback on. *)
      ; redirect_path : string  (** The path of the [redirect_uri] of the member. *)
      }
      (** The provider would send the browser back to a path this server
          does not answer the callback on. *)
  | Redirect_not_on_the_base_url of
      { provider : provider
      ; base_url_origin : string  (** The origin of the base URL of the server. *)
      ; redirect_origin : string  (** The origin of the [redirect_uri] of the member. *)
      }
      (** The provider would send the browser back to an origin that is not
          the one the operator configured as the base URL of this server. *)
  | Redirect_not_read of
      { provider : provider
      ; redirect_uri : string  (** The [redirect_uri] of the member, as written. *)
      }
      (** What stands before the path of the [redirect_uri] is not an origin
          {!Server_request_authority.parse_serialized_origin} reads: it holds
          a userinfo, an empty port or one above 65535, or a byte no host
          holds. *)

(** Names the provider, structured reason code, and the variable, the field or
    the path that was refused. The value of a secret is in no refusal. *)
val refusal_to_string : refusal -> string

(** Structured, secret-free startup/preflight reason a Google or GitHub OAuth
    login client is disabled or refused. *)
type disabled_reason =
  | Not_configured
  | Secret_env_missing of { env_var : string }
  | Secret_file_unreadable of
      { path : string
      ; error : Runtime_api_key_file.file_error
      }
  | Client_id_empty
  | Client_secret_empty of { env_var : string option }
  | Redirect_uri_not_https
  | Redirect_uri_malformed
  | Redirect_uri_callback_mismatch of
      { expected_path : string
      ; actual_path : string
      }
  | Redirect_uri_origin_mismatch of
      { base_url_origin : string
      ; redirect_origin : string
      }

(** Stable snake_case code for structured diagnostics and logs:
    ["not_configured"], ["secret_env_missing"], ["secret_file_unreadable"],
    ["client_id_empty"],
    ["client_secret_empty"], ["redirect_uri_not_https"],
    ["redirect_uri_malformed"], ["redirect_uri_callback_mismatch"], or
    ["redirect_uri_origin_mismatch"]. *)
val disabled_reason_code : disabled_reason -> string

(** Human-readable, secret-free explanation of {!disabled_reason}. *)
val disabled_reason_detail : disabled_reason -> string

(** Structured JSON object carrying ["code"], ["detail"], and non-secret
    context fields. Secret values never appear. *)
val disabled_reason_to_json : disabled_reason -> Yojson.Safe.t

(** Maps any startup {!refusal} to its provider and structured
    {!disabled_reason}. *)
val disabled_reason_of_refusal : refusal -> provider * disabled_reason

type provider_preflight =
  | Enabled
  | Disabled of disabled_reason

type preflight =
  { google : provider_preflight
  ; github : provider_preflight
  }

(** Evaluates both Google and GitHub login clients independently against
    [getenv] and [base_url] without stopping at the first error, surfacing why
    each provider is enabled or disabled (never leaking secret values). *)
val preflight_of_config
  :  getenv:(string -> string option)
  -> base_url:Server_request_authority.authority option
  -> Authz_boot_mode_read.login_clients
  -> preflight

val preflight_to_json : preflight -> Yojson.Safe.t

(** The clients of a server. *)
type clients =
  { google : Login_routes.google_login option
  ; github : Login_client.t option
  ; slack : Slack_link_routes.slack option
  }

(** The clients that [config.json] names. The secret of a member is read at
    this call: through [getenv] from the variable of a [client_secret_env]
    ({!Login_client.of_environment}), or from the file of a
    [client_secret_file] ({!Runtime_api_key_file.read_file}). The redirect
    has to be an [https]
    URL whose path is the callback of its provider
    ({!Server_login_http.google_callback_path},
    {!Server_login_http.github_callback_path},
    {!Slack_link_routes.callback_path}). The origin of the redirect is
    compared by {!redirects_on_the_server}, once the server knows its own
    address.

    The redirect is read as the operator wrote it, an
    origin and a path, because the provider is sent that text and the router
    of this server finds a route by the bytes of the path of a request. Of
    the equivalences of RFC 3986 section 6, the origin takes the case of the
    scheme and of the host (6.2.2.1) and the default port, [:443] for
    [https] (6.2.3); an empty port ([host:]) is refused and not read as the
    default one. The path takes none: a percent-encoded octet, in either
    case of its digits (6.2.2.1, 6.2.2.2), a dot segment (6.2.2.3), another
    case of a letter, a doubled or a trailing [/] and an empty path are each
    another path than the callback, and a percent-encoded octet of the host
    is another host. A member that is there and whose client is refused stops the boot:
    a server that left it out would answer 404 on a login the operator
    configured. A member that is not there gives [None], and its routes
    answer 404 ({!Login_routes.t}, {!Slack_link_routes.t}). The Google client
    gets an empty cache of the provider's endpoints and keys, and the Slack
    client an empty cache of Slack's keys. *)
val clients_of_config
  :  getenv:(string -> string option)
  -> Authz_boot_mode_read.login_clients
  -> (clients, refusal) result

(** Whether the redirects were compared with the address of the server. *)
type redirect_check =
  | Compared_with_the_base_url
  | No_base_url
      (** The operator configured no base URL, so the server knows no public
          address of its own and compares nothing. It does not take the
          address it binds for one: a server behind a proxy or a tunnel binds
          another. *)

(** Compares the origin (scheme, host and effective port) of the redirect of
    every client with [base_url], the identity of the base URL the operator
    configured; [None] when they configured none. A redirect on another
    origin is refused: the provider would send the browser of every login to
    a server that is not this one. The caller gives [None] and not the
    address the listener binds, which {!Server_bootstrap_http.make_http_config}
    writes into the variable of the base URL when the operator left it
    unset. *)
val redirects_on_the_server
  :  base_url:Server_request_authority.authority option
  -> clients
  -> (redirect_check, refusal) result

(** {!redirects_on_the_server} with the base URL as the boot holds it:
    [operator_base_url] is the value the operator set, read before
    {!Server_bootstrap_http.make_http_config} writes the bound address into
    its variable, and [trust_policy] is the policy built over it. With a
    base URL, the redirects are compared with the identity the policy
    projects from it ({!Server_request_authority.projection_context}). *)
val redirects_on_the_operator_base_url
  :  operator_base_url:string option
  -> trust_policy:Server_request_authority.trust_policy
  -> clients
  -> (redirect_check, refusal) result

(** Why the login clients of a workspace stop its boot. *)
type boot_refusal =
  | Config_refused of Authz_boot_mode.refusal
      (** [config.json] is not one the boot reads
          ({!Authz_boot_mode_read.read_login_clients}). *)
  | Login_refused of refusal
  | Trust_policy_refused of Server_request_authority.trust_policy_error
      (** The base URL, or the address the server binds, is not an
          authority ({!Server_request_authority.make_trust_policy}). *)

(** The login clients of the workspace at [base_path], judged as its boot
    judges them, by the same functions: built from [config.json] with
    [getenv] ({!clients_of_config}), then compared with [operator_base_url]
    over a policy of [bind_host] and [bind_port]
    ({!redirects_on_the_operator_base_url}). The built clients are dropped.
    A process asks this before it replaces a server, so a replacement that
    would stop on its login clients is not started. The policy has no TLS
    listener: the boot builds its own with the port of the listener that
    bound, and an explicit base URL wins over both. *)
val judge_boot
  :  base_path:string
  -> getenv:(string -> string option)
  -> operator_base_url:string option
  -> bind_host:string
  -> bind_port:int
  -> (unit, boot_refusal) result

(** The shared value of the routes over [zone]: a new key that seals the
    logins in flight ({!Oidc_login_transaction.create}), the transport of
    {!Server_login_http.get} and {!Server_login_http.post} on [clock], the
    wall clock, and 32 random bytes per draw ({!Random_id.hex}). The
    transport needs the environment and the switch of the process
    ([Eio_context.set_env], [Eio_context.set_switch]) when a login reaches
    its provider; without them a login that reaches its provider answers
    502. *)
val routes
  :  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> zone:Authz_zone.t
  -> clients
  -> Login_routes.t
