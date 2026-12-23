(** The email an official client reports for its signed-in account, shown
    beside that account so the operator can tell accounts apart. It is display
    text, read from the client's own login file each time a surface asks, so it
    follows a sign-in made inside or outside setup. It is never account
    identity, authentication, admission or routing input.

    Sources, confirmed on 2026-09-28 by reading key names and value types of
    the installed clients' files:
    - Codex: [auth.json] [tokens.id_token], OpenID claim [email]
    - Claude Code: [.claude.json] [oauthAccount.emailAddress]
    - Antigravity: the email {!Runtime_antigravity_oauth_credential.account_email}
      reads, the same value that selects the account generation: the agy
      1.2.x [id_token]'s OpenID claim [email] or the agy 1.5.x
      [id_token_email] (key names read on 2026-11-06). A login it refuses
      is [Source_unrecognized], except one naming no account or no email
      claim ([Not_reported]) and an email string that is not email text
      ([Invalid_email]). *)

type t = Runtime_account_email_text.t

val to_string : t -> string

type missing =
  | Source_unavailable  (** the login file could not be read *)
  | Source_unrecognized  (** not the document shape this reader knows *)
  | Not_reported  (** the document names no email for this account *)
  | Invalid_email  (** the reported value fails {!Runtime_account_email_text.of_string} *)
  | Environment_credential
      (** the client is given a credential it uses before its login file's
          account, so that file's email is not the account it runs on *)
[@@deriving enumerate]

val missing_to_string : missing -> string

val missing_to_wire : missing -> string
(** The spelling of each {!missing} case in the setup inventory. *)

val of_codex_auth : string -> (t, missing) result
val of_claude_account : string -> (t, missing) result
val of_google_oauth : string -> (t, missing) result
(** Each reads the bytes of one client's login file. A key that appears twice
    in one object is [Source_unrecognized]; [null] reads as absent. *)

type login_source
(** One resolved file and client-specific interpretation. A shared path alone
    cannot combine different clients' login formats. This is display metadata,
    not account identity, credentials, routing or admission authority. *)

val read_source : login_source -> (t, missing) result
(** Read and interpret that selected source once, with the existing regular-file
    restriction and IO/error/cancellation boundary. No process cache is used. *)

type login
(** Whom the client signs in as, for telling that two homes hold one login and
    so share its limits. The ids in it are compared and never shown. *)

val same_login : login -> login -> bool

type account = {
  email : t;
  plan : string list;
      (** The client's own plan labels, as reported, in a fixed order per
          client. Absent or invalid labels are omitted. Codex: the ID token's
          [https://api.openai.com/auth.chatgpt_plan_type]. Claude Code:
          [oauthAccount.organizationType], [organizationRateLimitTier],
          [userRateLimitTier] (key names read on 2026-11-25). Antigravity: none.
          The labels describe the account for display. *)
  login : login option;
      (** Codex: the ID token's [chatgpt_account_id] and [chatgpt_user_id].
          Claude Code: [oauthAccount.organizationUuid] and [accountUuid].
          Antigravity: the email. [None] when an id is missing. *)
}

val read_account : login_source -> (account, missing) result
(** {!read_source} plus the plan labels, from the same single read. *)

type 'a observation = {
  integration_id : string;
  email : ('a, missing) result;
}

val observe_providers :
  read:(login_source -> ('a, missing) result) ->
  Runtime_schema.provider list -> 'a observation list
(** Resolve all provider sources before reading their login contents, then read each
    distinct client/file once per invocation. Successes and missing results are
    shared only within that invocation. Provider order and separate rows remain.
    Providers with no client account remain absent; environment-credential and
    unavailable-source rows retain their own refusal without invoking [read].
    Reader exceptions, including cancellation, propagate without retry. *)

val of_provider : Runtime_schema.provider -> (t, missing) result option
(** Reads, now, the login file of the account a declared provider runs on. A
    Codex or Claude Code provider runs on its [account-home], or
    without one on the home it inherits from this server's environment; the
    file is found there the way that client finds it. An Antigravity provider
    has an account only with a file credential. [None] for a provider with no
    account: an HTTP provider, or Antigravity with an env or inline credential.
    A native client whose environment names no home is [Source_unavailable].
    Claude Code on the inherited home is [Environment_credential] while
    {!Runtime_claude_account.runs_on_environment_credential} holds, and so is
    Claude Code on a file credential, on any home: the key of the file is
    the credential its calls use. How Codex
    ranks an inherited OPENAI_API_KEY or CODEX_API_KEY against its ChatGPT
    login is not documented (checked 2026-09-28), so a Codex row names the
    login file's email whatever the environment holds. *)

val has_no_login_file : Runtime_schema.provider -> bool
(** Whether the file {!of_provider} reads is known not to exist. Both a missing
    file and one that cannot be read are [Source_unavailable] there; only the
    first says that nobody is signed in. *)

val read_home : Runtime_account_home_layout.client -> account_home:string -> (account, missing) result
(** {!read_account} of the login file a provider declaring [account_home]
    would read, as {!of_provider} finds it: Codex's [auth.json] in the home,
    Claude Code's account file there. A named home is given none of the
    server's CLI credentials, so it is never [Environment_credential]. *)

val account_json : (account, missing) result -> Yojson.Safe.t
(** [{"state": "read", "email", "plan"}], or [{"state": "not_read", "cause"}]
    with [cause] from {!missing_to_wire}. *)

val row_json : integration_id:string -> (account, missing) result -> Yojson.Safe.t
(** One setup-inventory row: [{"integration_id", "state": "read", "email", "plan"}],
    or [{"integration_id", "state": "not_read", "cause"}] with [cause] from
    {!missing_to_wire}. *)

val providers_json : Runtime_schema.provider list -> Yojson.Safe.t
(** {!row_json} for every account from {!observe_providers}, using {!read_account}.
    A later invocation re-resolves and rereads sources, so sign-in changes and
    previous failures are not hidden by a process-wide cache. *)

val inventory_json : Runtime_schema.config -> Yojson.Safe.t
(** {!providers_json} of every declared provider. *)
