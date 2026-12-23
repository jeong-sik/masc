(** Which account Claude Code signs in with, and the credentials its environment may carry. *)

type authentication = Claude_ai | Api_key | OAuth_token | Third_party

type api_provider = First_party | Bedrock | Vertex | Foundry | Mantle

type subscription = private
  { authentication : authentication
  ; subscription_type : string option
  ; api_provider : api_provider
  }

val authentication_to_string : authentication -> string

val api_provider_to_string : api_provider -> string

type account = Runtime_official_account.claude_code Runtime_official_account.selection

(** An account a CLI may start on ({!Runtime_account_access.authorize}). Every
    function that starts the CLI takes one; the config holds no account. *)
type authorized_account =
  Runtime_official_account.claude_code Runtime_account_access.authorized

val account_file : account -> string option
(** Prefer the legacy [.config.json] in the captured configuration directory
    while it exists. Otherwise directory modes use that directory's
    [.claude.json], and inherited user-HOME mode uses captured HOME/.claude.json.
    Current selections are observed at call time; an invalid one returns [None]. *)

val environment_credential_names : string list
(** The variables {!environment_credential} reads: the cloud provider
    switches, then ANTHROPIC_AUTH_TOKEN, ANTHROPIC_API_KEY and
    CLAUDE_CODE_OAUTH_TOKEN. *)

val environment_credential : account -> string option
(** The first of them that gives a child on this home a credential, in the
    order Claude Code takes them. *)

val runs_on_environment_credential : account -> bool
(** Whether a child on this home is given a credential Claude Code uses before
    its /login account: a cloud provider switch that Claude Code reads as on
    ("1", "true", "yes" or "on"), or a non-empty ANTHROPIC_AUTH_TOKEN,
    ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN. Captured selections inspect
    their private environment; Current selections observe the declaration now. *)

(** Whether a status a child of [account] reported says the provider refused
    the API key of the account (RFC
    a-persons-api-key-is-their-own-provider-account 3.5): HTTP 401, on an
    account that runs on a key of a file
    ({!Runtime_official_account.key_file}), whose child has that key as its
    one credential. [api_error_status] is the status of a terminal result
    ({!error}) or of a retry the client reported. The status is read as a
    value, and no sentence of the provider is read. On an account of a login
    it is [false] for every status. *)
val key_refused : authorized_account -> api_error_status:int option -> bool

val selected_account : Runtime_official_account.claude_code Runtime_official_account.selection -> (Runtime_official_account.claude_code Runtime_official_account.t, string) result
