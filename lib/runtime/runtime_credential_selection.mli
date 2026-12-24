(** One credential reference/value observation and its non-secret authority. *)

type requirement =
  | Not_required
  | Unknown_provider
  | Required_undeclared
  | Required_env of string
  | Required_inline
  | Required_file

type admission
(** Immutable, non-secret provider ownership, requirement and quota scope.
    Inline values and file contents are never retained here. *)

type materialized = private
  { api_key : Llm_provider.Secret.t
  ; admission : admission
  }
(** The transient secret and admission originate from the same observation. *)

val materialize :
  provider_id:string -> requires_api_key:bool option ->
  credential:Runtime_schema.credential option -> materialized
(** [None] for [requires_api_key] means the selected provider has no catalog
    declaration. A credential that gives no value is an empty key here, so the
    account stays in the runtime table and only its own calls are refused. Of a
    file, {!unread} says why. Env aliases are selected together with their
    value, once. *)

val account_scope : Runtime_schema.provider -> Runtime_quota_window.scope option
(** A declared CLI account's quota owner, using its credential reference,
    home or host store. Compare its opaque id to detect a changed selection.
    This identity does not grant permission to sign in. *)

val provider_id : admission -> string
val requirement : admission -> requirement
val quota_scope : admission -> Runtime_quota_window.scope

val unread : admission -> Runtime_api_key_file.read_error option
(** Why the declared key file gave no key. [None] for a file that did, and for
    every other credential. *)

(** Non-secret credential admission for a person-owned HTTP API key account.
    Reads no key file, environment variable, or operator declaration at
    materialization time; authorization injects the person's key on demand
    per request. Its quota scope is that person's account, so a refusal or a
    cooldown on one person's key does not rest another person on the same
    template provider. *)
val person_key_admission
  :  provider_id:string
  -> provider_account_id:Authz_types.Provider_account_id.t
  -> admission

val require_key : materialized -> (Llm_provider.Secret.t, string) result
(** Fresh discovery requires an explicit or declared credential contract.
    Unknown providers, missing required declarations and empty required values
    are refused, without another reference or value lookup. *)

val resolve_explicit : Runtime_schema.credential -> (Llm_provider.Secret.t, string) result
(** Fresh anonymous-endpoint discovery with an explicit credential. Shares the
    reference/value selector; it does not invent a named provider. *)
