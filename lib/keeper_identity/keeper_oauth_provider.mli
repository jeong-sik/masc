(** An OAuth provider a Keeper can hold an identity with, as declared in
    [config/identity/<id>.toml].

    Everything the flow needs is in the declaration. Adding a provider is a
    file; there is no place in this module for a per-provider branch, and if
    one appears the declaration was missing something instead.

    This does not cover every way a Keeper reaches a service. A long-lived
    token needs no flow at all -- it goes straight into the Keeper's secret
    projection -- and GitHub's CLI keeps its own account store under
    [keepers/<keeper>/github-cli/]. This is only for the services that issue
    a short-lived token and expect an authorization exchange for it. *)

type error =
  | Missing_field of string
  | Empty_field of string
  | Wrong_type of { field : string; expected : string }
  | Unknown_field of string
  | Name_mismatch of { declared : string; file : string }
  | Malformed_toml of string
      (** Why one declaration could not be read. Each says which field and
          what was wrong with it, because the operator who has to fix it is
          looking at a file, not a stack trace. *)

val error_to_string : error -> string

type credential_source =
  | Oauth_exchange
      (** The access token is what an OAuth exchange produced, and it lives
          in this Keeper's secret projection under {!access_token_env}. *)
  | Github_cli of { hostname : string }
      (** The access token is the one this Keeper's [gh] CLI already holds
          for [hostname], and masc reads it there rather than keeping a
          copy. A provider says this when its authorization server has no
          registration endpoint but a working credential already exists:
          GitHub is the case this was written for. The credential's
          lifecycle belongs to [gh], so masc never renews it. *)
  | No_credential
      (** The server takes no credential: masc sends no [Authorization] and
          holds nothing to renew. A desktop app's MCP server on this host is
          the case this was written for. Its [mcp_url] may be [https://], or
          [http://] on [127.0.0.1], [localhost] or [[::1]], alone or with a
          port: plain http only where nothing sits on the wire between masc
          and the server. The token, expiry and refresh-token places are
          still declared, as for [github_cli], and stay empty. *)
  | Operator_bearer
      (** The operator files the server's bearer in the Keeper's secrets at
          [access_token_env] (or the account's place derived from it), and
          masc sends it as [Authorization: Bearer]. masc never mints, renews,
          revokes or deletes it: no expiry is read and a 401 asks the
          operator to replace it. [mcp_url] is [https://] only. *)

type callback =
  | Server_callback
      (** The provider sends the browser back to the authority the request
          arrived on (so a local loopback request stays on that loopback
          listener even when [transport.http_base_url] names a public host), or
          to [transport.http_base_url] / the bound loopback address when no
          request authority is bound. *)
  | Loopback_callback
      (** The provider accepts only an RFC 8252 loopback redirect URI,
          [http://127.0.0.1:<port>/...], and refuses one on a public host.
          Declared as [callback = "loopback"]; measured per provider. *)
  | Https_callback
      (** The provider refuses plain [http://] loopback redirects and
          requires an [https://] redirect URI. Declared as
          [callback = "https"]; uses an [https://] request authority on the
          public host or [transport.http_base_url] when that is [https://] (with
          a local [Https] request authority as last resort). *)
  | Https_or_loopback_callback
      (** Prefer the same HTTPS callback as {!Https_callback}. Only when
          none exists, allow the local HTTP server at [127.0.0.1] or
          [localhost]. Declared as [callback = "https_or_loopback"]. *)

(** What goes into a field of the provider's page. *)
type entry =
  | Text of string  (** Written as is. *)
  | Callback_url
      (** This masc's callback address, which only the server knows. Declared
          as [value_from = "callback_url"]. *)

(** One thing the operator does on the provider's page, in the shape the
    page shows it, so a screen can draw that shape. [field] is the page's
    own label, spelled as the page spells it; [say] is the instruction in
    the operator's words. Declared as [look = "type_in"], ["tick"],
    ["press"] or ["copy_back"]. *)
type setup_step =
  | Type_in of { field : string; button : string option; entry : entry; say : string }
      (** A text field, reached by [button] when the page adds one per click. *)
  | Tick of { field : string; say : string }  (** A checkbox. *)
  | Press of { field : string; say : string }  (** A button. *)
  | Copy_back of { fields : string list; say : string }
      (** Values the page shows that the operator copies into masc. *)

type client_setup = {
  url : string;
      (** Where the operator makes the app, an https:// page of the
          provider's console. *)
  steps : setup_step list;  (** In the order the operator meets them on that page. *)
  limits : string list;
      (** What an app made this way cannot do, which no step reveals. *)
}
(** How to make the app a provider with no registration endpoint needs.
    Declared, like everything else here, because the screen that asks for
    the client id is the one place an operator looks for it. *)

type token_endpoint_auth_method =
  | Public_client
  | Client_secret_post
  | Client_secret_basic

type app_requirement =
  | Optional_app
  | App_id
  | App_id_and_secret
(** With [oauth.pre_registered = true] a login requires a saved app.
    Its declared token authentication method decides whether a secret
    is mandatory. Otherwise a server can offer dynamic registration or
    accept a client metadata document. *)

val app_requirement_fields : app_requirement -> (string * Yojson.Safe.t) list
(** Public prerequisites for the dashboard and [keeper_identity_link].
    These describe the provider, independently of any stored app. *)

type oauth = private {
  app_requirement : app_requirement;
  client_name : string option;
      (** Display name for dynamic registration. Absent uses the workspace's
          [keeper_oauth.registration_name]. *)
  alternative_client_names : string list;
      (** Additional names for a single login. Never tried in sequence. *)
  token_endpoint_auth_method : token_endpoint_auth_method;
      (** [Public_client] requests [none]. [Client_secret_post] requires a
          secret from registration and sends it in the token form.
          [Client_secret_basic] requires a secret and sends HTTP Basic auth
          at the token endpoint (RFC 6749 §2.3.1). *)
  scopes : string list;
      (** Scopes for registration and consent. Empty requests no explicit
          registration scope and uses the resource's scopes for consent.
          Pre-registered apps supply their own scopes. *)
  allow_missing_callback_iss : bool;
      (** RFC 9207 compatibility flag for providers that advertise
          [authorization_response_iss_parameter_supported = true] yet omit
          [iss] from callback redirects. A present-but-mismatched [iss] is
          still strictly rejected. *)
}

(** What a person looks for a service under. A screen that offers many services
    groups them by it. *)
type category =
  | Communication  (** Chat, mail, contacts and meeting notes. *)
  | Planning  (** Calendars, tasks and issues. *)
  | Documents  (** Documents, sheets and files. *)
  | Design  (** Drawing tools, and tools that make a site and its content. *)
  | Development  (** Code, builds and hosting. *)
  | Monitoring  (** Errors, metrics and incidents. *)
  | Data  (** Databases, search and product analytics. *)
  | Customers  (** Sales, support, marketing and hiring. *)
  | Payments
  | Ai  (** Models, search for agents and automation. *)

val category_id : category -> string
(** The spelling in a declaration and on the wire. *)

type t = private {
  id : string;
      (** One path component, checked when the declaration is read. The
          record is private, so anything built from an id -- a file
          recording the client a login used, for one -- can rely on that
          without checking again. *)
  client_group : string;
      (** Which operator app this provider uses, one path component like
          {!id} and defaulting to it.

          A client belongs to an authorization server, not to a resource, so
          providers behind the same one can share it. The Google Workspace
          resources use one Cloud project's app per account. *)
  label : string;  (** what a screen calls this provider *)
  category : category option;
      (** Absent when the declaration names none, such as an operator's own. *)
  oauth : oauth;
  keywords : string list;
      (** Other words a person types when looking for this provider: its
          name in another language, or what it holds ("캘린더" for Google
          Calendar). A search screen matches them as well as [id] and
          {!label}. Absent is the empty list. *)
  mcp_url : string;
      (** The only endpoint declared: an {!Https_address.t}, or the loopback
          address of a {!No_credential} server. Everything else about the exchange --
          where to authorize, where to redeem, what scopes exist, whether a
          client has to be registered by hand -- is what this server's
          well-known documents answer, and asking beats shipping a copy that
          can go stale. *)
  access_token_env : string;
      (** Env entry in [secrets/<keeper>/env/] the access token is written
          to. A tool call reads it from there. *)
  expires_at_env : string;
      (** Env entry the access token's expiry is written to, as unix
          seconds. Declared rather than derived from
          [access_token_env]: a name built by gluing a suffix onto another
          name is a name nobody can search for. *)
  refresh_token_file : string;
      (** File entry in [secrets/<keeper>/files/] the refresh token is
          written to, as the absolute container path the Keeper would read
          it at. Not an env entry: a refresh token outlives the access
          tokens it mints, and an environment is read by everything a Keeper
          runs. *)
  renew_before_sec : int;
      (** How long before the stated expiry to exchange again. A turn that
          starts inside this window gets a fresh token rather than one that
          expires mid-call. *)
  credential_source : credential_source;
      (** Where the access token comes from. Declared rather than inferred
          from whether one happens to be on file: a provider with no token
          yet and a provider whose token lives elsewhere are different
          states, and reading the second as the first is how a working
          credential gets asked for again. *)
  callback : callback;
      (** Where this provider will send the browser back to. Absent in the
          declaration means {!Server_callback}. *)
  client_setup : client_setup option;
      (** The provider's inline instructions, or the embedded guide from
          [identity-client-setup/<client_group>.toml] for [client_setup = "group"].
          Absent when there is no guide. A missing referenced guide is an error. *)
  authorize_params : (string * string) list;
      (** Parameters this server wants on the authorize call beyond what the
          specs define, in declaration order.

          Atlassian wants [audience]. Rather than a branch that knows that,
          the declaration says it -- so the next server that wants something
          of its own is a line in a file. [resource] is not one of these: it
          is RFC 8707 and comes from discovery, so every provider gets it
          without asking. *)
  rest : Keeper_rest_surface.t option;
      (** The GET reads the service offers over REST, with the entry of the
          Keeper's secrets that holds the key for them. Absent when the
          service declares none. Nothing in the OAuth exchange reads it. *)
  works_on : Keeper_call_subject.declared list;
      (** Which arguments of a call to this service name the thing the call
          worked on: a pull request, a ticket, a mail conversation. Empty when
          the service declares none. Only screens that put one piece of work
          together read it. *)
  read_tools : string list;
      (** The service's own names of the tools that only read. A Patchbay
          [outside_text] rule takes a tool named here for one that sends a
          request ([sends_to_network]) and any other tool of the service for
          one that writes ([writes_outside]). Declared in the file, because
          what the service says of its tools while it runs is not the
          operator's word. Empty when the
          service declares none. *)
}

val load : file_name:string -> contents:string -> (t, error) result
(** [load ~file_name ~contents] reads one declaration using the embedded
    [identity-client-setup/] guides.

    [file_name] is the basename minus [.toml]; the file's own [id] must equal
    it, so a renamed file cannot quietly become a different provider. *)

val load_with_setup_reader :
  read_client_setup:(string -> (string option, string) result) ->
  file_name:string ->
  contents:string ->
  (t, error) result
(** Like {!load}, reading referenced [identity-client-setup/<group>.toml]
    guides through [read_client_setup] so runtime declarations can honor synced
    or overridden guides before falling back to embedded assets and surface
    disk read errors explicitly. *)

val registration_names : t -> string list
(** Declared names in display order, default first. Empty when there is
    no name to choose in the operator UI. *)

val public_mcp_url : t -> string option
(** A plain, public HTTPS endpoint for the client's own remote MCP setup.
    Omits [github_cli], loopback http addresses, and URLs carrying
    additional parameters. *)

val registration_name : t -> default:string -> requested:string option -> (string, string) result
(** Resolve a new registration. An explicit choice must be one of this
    provider's declared names. *)

(** Where one account's login at this provider keeps its credential: the
    declared places for {!Keeper_oauth_account.default}, and places derived
    from them for any other account, so two accounts never share one. *)
type places = {
  token_env : string;
  expiry_env : string;
  refresh_file : string;
}

val places : t -> account:Keeper_oauth_account.t -> places

val takes_several_accounts : t -> bool
(** Whether logins under several account names can be kept apart. A
    [github_cli] provider reads the Keeper's one gh login for the host, and a
    [no_credential] provider has no login at all, so neither does. An
    [oauth_exchange] or [operator_bearer] provider does: each account's
    credential has its own place. *)

val accepts_account : t -> Keeper_oauth_account.t -> (unit, string) result
(** Whether a login under this account can be kept apart from the others.
    [github_cli] and [no_credential] providers take
    {!Keeper_oauth_account.default} only; [oauth_exchange] and
    [operator_bearer] providers take any account. *)
