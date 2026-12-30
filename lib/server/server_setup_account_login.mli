(** Official-client login of a provider account. Session control also checks
    the caller and the canonical workspace. A request names no browser path
    or command; {!sign_in_browser} decides what the client is handed. *)

(** Who connects the account. It decides where the account home lies and
    what a confirmed login leaves behind. *)
type person =
  { zone : Authz_zone.t
  ; user_id : Authz_types.User_id.t
  ; namespace : Authz_types.Account_home_namespace.t
      (** The namespace the admission of [user_id] fixed. *)
  }

type owner =
  | Operator of { actor : string }
      (** Single-user: the caller passed [CanAdmin], and [actor] is its agent
          name. A login through a provider runtime.toml declares signs in to
          the [account-home] that provider declares; one that declares none is
          refused. A login of a new account makes a new home under the
          workspace's official-clients directory. A confirmed login publishes
          the account to the setup registry. *)
  | Person of person
      (** Multi-account: the caller passed [Manage_own_provider] as [user_id]
          (plan D1-4). The home goes under [accounts/<namespace>] of the
          workspace's masc directory, and a confirmed login links the account,
          whose id is the login id, to [user_id] in the authorization log. A
          person always makes a new account. A person logs in only where
          {!Person_login_target.person_target} allows. *)

(** The CORS headers of the event stream that {!start} answers. A person's
    stream has none: the page of the account server reads it from the same
    origin, and no other origin is allowed to read it with the person's
    credentials. The operator's stream reflects only origins admitted by the
    current request authority ({!Server_auth.admitted_cors_headers}). *)
val stream_cors_headers : owner -> Httpun.Request.t -> (string * string) list

(** What the sign-in child of [owner] is handed for the browser it would
    start. A person signs in from another machine, so their client gets a
    command that does nothing ({!Runtime_setup_login_client.no_host_browser}),
    and the sign-in is refused on a machine that has none. The operator's
    client gets {!Runtime_setup_login_client.host_browser}. {!start} hands the
    answer to {!Runtime_setup_login_client.prepare}, which makes the home of
    the login, so a refused sign-in has no directory made for it. *)
val sign_in_browser : owner -> (Runtime_setup_login_client.browser, string) result

(** An operator login to an existing row may include [expected_revision]
    alongside the selected scope. A mismatch returns 409 before resolving a
    client or starting a session. Omission keeps the scope-only contract. *)
val start : owner:owner -> base_path:string -> body:string ->
  Httpun.Request.t -> Http_reqd.t -> unit
(** Starts the account login stream. The body is [integration_id], or for the
    operator the [service] a new account is of ({!subject}), and an optional
    [terminal_size]. Emits structured [auth_url] and [device_code] SSE events
    unconditionally alongside [output] and [screen]. *)

val control : owner:owner -> base_path:string -> body:string ->
  Httpun.Request.t -> Http_reqd.t -> unit
(** Returns 202 with [accepted], [login_id] and [action] only after
    admission to that login. Delivery and termination come on the stream. *)

val status : owner:owner -> base_path:string ->
  Httpun.Request.t -> Http_reqd.t -> unit

(** Calls a person's own account once (plan D1-6a): the body is
    {!Runtime_verification_account.request_json}. The account must be one the
    person owns in the authorization log; another person's is answered as one
    that does not exist (404), before the call of the account is taken, so
    whether a call of another person's account runs is not told. The runtime
    asks the account for the model, the effort and the switch of the body
    ({!person_runtime}). What the account cannot be asked for is a 400, and the
    call is not made. The call is {!Runtime_verification.verify_as_command},
    the readiness check of the [runtime-verify] command: a model answer and a
    tool round trip, within 120 seconds.

    The answer is [{"request": ..., "verification": ..., "runtime": ...}].
    [request] identifies the account on which the call ran and the requested
    choices. A configured alias may select a different model name.
    [verification] is {!Runtime_verification.to_member_json}: the detail of a
    failure goes to the server log, since it can name a path of the server.
    When the call passes, what was asked is a Runtime of the person: the first
    pass writes its record with a Self grant to the authorization log
    ({!Authz_runtime.make}); the grant allows [read_state], [invoke_model]
    and [use_tool]. [runtime] is
    [{"runtime_id":...,"record":"made"}], or ["existing"] on a later pass.
    When it fails, [runtime] is [null]. Nothing is written to runtime.toml.
    A Runtime with the same id that asks for something else is a 409, before
    the call.

    One call of an account runs at a time ({!Runtime_account_call.one_call_of}): a request while a
    verification or a Keeper turn of the account runs is answered 409. A key
    account whose key file is not there or is not read as a key is a 409 too,
    with the [code] [key_missing] or [key_unreadable] beside the [error].

    A call the provider answered with HTTP 401 on a key account is a 200
    whose [verification] failed with the code [key_refused]
    ({!Runtime_verification.failure}); on a login account the code stays
    [provider_auth_refused]. *)
val verify : person:person -> base_path:string -> body:string ->
  Httpun.Request.t -> Http_reqd.t -> unit

(** Which runtime of the account. *)
type chosen =
  | Asked_for of Authz_runtime_event.asked
      (** One that a check is about to call for the first time, or again. *)
  | Recorded of Authz_types.Runtime_id.t
      (** The Runtime a record of the authorization log names (plan D2-8). It
          asks for what the record says and keeps the id it was made with. *)

(** The runtime of a person's own account. *)
type prepared =
  { provider_account_id : Authz_types.Provider_account_id.t
  ; runtime_id : Authz_types.Runtime_id.t
      (** The id of [runtime], which a Runtime record of the person names. *)
  ; runtime : Runtime_instance.t
  }

(** Why {!person_runtime} made no runtime. *)
type runtime_error =
  | Refused of [ `Bad_request | `Not_found | `Service_unavailable ] * string
      (** The status and the sentence of the answer. *)
  | Key_unusable of Runtime_api_key_file.read_error
      (** The account is a key account and its key file gave no key. No
          client starts (RFC a-persons-api-key-is-their-own-provider-account
          3.5). The reason is in the server log. *)

(** What a person is told of a key file that gave no key. It names no path
    and nothing of the key. The code of the answer is
    {!Runtime_api_key_file.read_error_code}. *)
val key_unusable_message : Runtime_api_key_file.read_error -> string

val person_image_identity :
  config:Runtime_schema.config -> state:Authz_state.t -> owner:Authz_types.User_id.t ->
  keeper_id:Authz_types.Keeper_id.t -> string list option
(** The direct image generator assigned to the person's Keeper, or [None] if
    the binding cannot draw private memories. Checks the account template
    without opening a provider credential. *)

(** The chosen runtime on the home of the account of the call, an account of the
    person: it runs as a provider of the workspace does, with the home of the
    account ({!Runtime_account_runtime}).

    It takes the call of the account ({!Runtime_account_call.one_call_of}), so the records of the
    account and its key file are read inside that call. The files of an
    account change only inside its call, so no runtime is made on a key that
    a removal or a replacement was taking away.

    The record that linked the account says what it runs on. Both a login
    account and a key account are of the provider their record names. A login
    account runs on the login in its home. A key account runs on the key in the
    file of the generation the records say. That file is read before the home
    is looked at: an account whose record was written and whose files were not
    is [Key_unusable Key_missing].

    An account the person does not own is a 404. *)
val person_runtime
  :  Runtime_account_call.t
  -> person
  -> base_path:string
  -> chosen
  -> (prepared, runtime_error) result

(** The runtime root of [person] under [base_path], made when it is not
    there: the folder the homes and the key files of their accounts are
    under ({!Runtime_account_home_layout.person_runtime_root}). A login and
    a verification make it the same way. The registration of a key asks for
    it after the record of its account is written
    ({!Server_key_account_registration}), and the replacement of a key
    before its record ({!Server_key_account_replacement}). A name that is
    there is taken as the folder: whether it is one, and whether it is
    reached, is for whoever makes a file under it. The error is a sentence
    that names no path. *)
val person_runtime_root : person -> base_path:string -> (string, string) result

(** Whether the files of a key account of [integration_id] are made with a
    Claude Code home or with no CLI home (HTTP providers, RFC
    a-persons-api-key-is-their-own-provider-account 3.9). It reads
    [base_path]'s runtime.toml as it is now, so it says nothing of the files
    that are on disk already. {!Runtime_key_account_files.Claude_home} when
    the workspace config is unreadable or does not declare [integration_id]. *)
val key_account_home_kind_at
  :  base_path:string
  -> integration_id:Authz_types.Integration_id.t
  -> Runtime_key_account_files.home_kind

(** Whom a login signs in. *)
type subject =
  | Row of { integration_id : string; expected_scope_id : string option }
    (** The account runtime.toml declares under this id. A person's login
        makes an account of their own that runs as this one does. *)
  | New_account of Runtime_service.t
    (** An account of a model service that no provider declares yet, whatever
        the names the declared ones have. Its receipt has the name of the
        service as [integration_id]. *)

module For_testing : sig
  val account_of
    :  owner
    -> Runtime_schema.config
    -> subject
    -> Runtime_setup_login_client.client
    -> (Runtime_setup_login_client.account, string) result

  val note_signed_in
    :  owner
    -> Runtime_schema.config
    -> subject
    -> asked_at:float
    -> Runtime_setup_login_client.observation
    -> unit

  val initial_account_for_login
    :  owner
    -> Runtime_setup_login_client.client
    -> base_path:string
    -> integration_id:string
    -> cli_path:string
    -> Runtime_setup_login_client.t
    -> (Runtime_setup_login_receipt.account, string) result

  val finish_login
    :  owner
    -> client:Runtime_setup_login_client.client
    -> base_path:string
    -> integration_id:string
    -> cli_path:string
    -> login_id:string
    -> Runtime_setup_login_client.t
    -> (Runtime_setup_login_receipt.account, string) result

  val auth_hint_sender
    :  login_id:string
    -> send:(string -> Yojson.Safe.t -> unit)
    -> Runtime_setup_login_session.auth_hint -> unit
end
