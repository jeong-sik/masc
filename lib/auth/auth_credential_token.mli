(** Token operations for MASC authentication.

    Auth includes these operations behind its own public signature. Admitted
    transaction owners also use the read-only lookup helper below to share
    bearer collision and expiry validation. *)

open Masc_domain

(** {1 Credential comparison} *)

type credential_field_diff =
  | Agent_name of { left : string; right : string }
  | Role of { left : agent_role; right : agent_role }
  | Created_at of { left : string; right : string }
  | Expires_at of { left : string option; right : string option }
  | Agent_id of { left : string option; right : string option }
  | Credential_id of { left : string option; right : string option }
  | Token_hash of { left : string; right : string }

(** Observability payload emitted when two credentials hash to the same
    value but are not identical. *)
type collision_log = {
  token_hash_prefix : string;
  left_agent : string;
  right_agent : string;
  field_diffs : credential_field_diff list;
}

(** Pure comparison result: [Equal] means the two credentials are
    identical on every field; [Different log] carries a typed record
    of the divergence. *)
type credential_comparison =
  | Equal
  | Different of collision_log

val constant_time_string_equal : string -> string -> bool
(** Timing-resistant equality provided by {!Eqaf.equal}. Execution time
    depends on the input lengths, not their contents. Auth callers compare
    fixed-width SHA-256 hex digests. *)

val compare_credentials :
  token_hash_prefix:string -> agent_credential -> agent_credential -> credential_comparison

(** {1 Token lookup} *)

(** The credential a bearer token resolved to, and which store answered:
    an OAuth access record, or a static bearer whose owner's current file
    still holds it. Private: only {!find_token_credential} makes one, so a
    value always stands for a lookup that succeeded. *)
type token_credential = private
  | Oauth_access of agent_credential
  | Static_bearer of agent_credential

val token_credential_agent_credential : token_credential -> agent_credential

val static_bearer_of_verified : agent_credential -> token_credential
(** Wrap a credential already verified by {!Auth_gate.decide} in multi-account
    mode so downstream MCP dispatch sees a verified {!token_credential} without
    consulting legacy disk token files. *)

val find_token_credential :
  string -> token:string -> (token_credential, masc_error) result
(** {!find_credential_by_token}, saying which store answered. *)

val find_credential_by_token :
  string -> token:string -> (agent_credential, masc_error) result

val find_static_credential_by_token :
  string -> token:string -> (agent_credential, masc_error) result
(** Static bearer-only lookup. OAuth bootstrap uses this entrypoint so an
    OAuth access token cannot mint a new OAuth grant recursively. General
    request authentication should use {!find_credential_by_token}. Static
    candidates must match the complete current named credential, including
    after a cache rebuild; standalone UUID payloads are data, not independent
    bearer authority. *)

val find_static_credential_with_lookup :
  lookup:(string -> agent_credential list option) -> token:string ->
  (agent_credential, masc_error) result
(** Hash and validate a bearer against the caller's admitted, read-only owner
    lookup. [None] or [Some []] means no match. Collision reporting and expiry
    checks remain here; the lookup must not mutate or re-admit storage. *)

val find_static_credential_in_transaction :
  ?leaf_policy:Auth_credential_base.credential_leaf_policy ->
  Auth_credential_base.credential_transaction -> token:string ->
  (agent_credential, masc_error) result
(** Reads all current owners under the caller's transaction, without consulting
    the request cache or acquiring the transaction again. *)

val resolve_agent_from_token :
  string -> token:string -> (string, masc_error) result

(** {1 Raw token credential persistence} *)

val save_raw_token_credential :
  string -> agent_name:string -> role:agent_role -> raw_token:string ->
  (agent_credential, masc_error) result

val save_raw_token_credential_without_expiry :
  string -> agent_name:string -> role:agent_role -> raw_token:string ->
  (agent_credential, masc_error) result

val save_file_backed_raw_token_credential :
  string -> agent_name:string -> role:agent_role -> raw_token:string ->
  (agent_credential, masc_error) result

type startup_admin_token_source =
  | Stored_admin_token
  | Minted_admin_token
  | Supplied_admin_token

val prepare_startup_admin_token :
  string -> raw_token:string option ->
  (string * agent_credential * startup_admin_token_source, masc_error) result
(** Resolve the startup Admin owner and prepare its bearer under one credential
    transaction. An absent owner file selects [admin]; an occupied blank or
    unreadable owner refuses. [Some raw_token] keeps explicit
    startup publication semantics. [None] reuses a valid matching persisted
    Admin pair without rewriting its identity, role, expiry or bytes, and mints
    a file-backed pair using the configured expiry only when both paths are
    absent. Missing halves, unreadable or invalid pairs and expired credentials
    refuse without replacement. Auth enablement and internal Keeper tokens are
    unchanged. Publication errors retain the existing partial-effect report. *)

type file_backed_token_lifetime = Config_expiry | No_expiry | Expires_in_hours of int

type login_auth_change = Auth_already_required | Auth_enabled | Require_token_enabled

val create_file_backed_login_token :
  string -> agent_name:string -> role:agent_role -> lifetime:file_backed_token_lifetime ->
  (string * agent_credential * login_auth_change, masc_error) result
(** Admit current target ownership before login bootstrap config and credential
    effects; enable required bearer auth and publish both files in one admitted
    transaction. Player login is refused before effects. So is a Reader login
    while bearer auth is off, over a credential of another role, or with any
    lifetime but [No_expiry]. Errors describe partial
    publication; bootstrap config changes may survive failure, without rollback. *)

(** {1 Token lifecycle} *)

val create_token :
  string -> agent_name:string -> role:agent_role ->
  (string * agent_credential, masc_error) result

val create_token_without_expiry :
  string -> agent_name:string -> role:agent_role ->
  (string * agent_credential, masc_error) result

val create_token_expiring_in :
  string -> agent_name:string -> role:agent_role -> hours:int ->
  (string * agent_credential, masc_error) result
(** [create_token_expiring_in config ~agent_name ~role ~hours] returns a fresh
    raw token whose credential expires [hours] from now, ignoring the auth
    config's own window. Rejects a window outside 1..8760 hours rather than
    raising, so a caller that computes the number can report the refusal. *)

(** {1 Shared-token rotation} *)

type create_token_error =
  | Credential_name_taken
  | Credential_not_created of masc_error

val create_token_expiring_in_if_absent :
  string -> agent_name:string -> role:agent_role -> hours:int ->
  (string * agent_credential, create_token_error) result
(** Check name-file absence and publish under the same credential transaction.
    Existing names are refused even when their credential cannot be read. *)

type rotation_publication =
  | Published
  | Not_published
  | Publication_unreadable of masc_error

type rotation_failure = {
  error : masc_error;
  raw_token : rotation_publication;
  credential : rotation_publication;
}
(** Observed publication after a per-agent write failure. Files may have changed
    before the failure. Unreadable state is retained rather than guessed. *)

type rotation_outcome = {
  token_hash_prefix : string;
  rotated_agents : (string * (unit, rotation_failure) result) list;
}

val rotation_failure_to_string : rotation_failure -> string

val rotate_shared_tokens : string -> (rotation_outcome list, masc_error) result
(** Read the current canonical credentials and rotate shared groups under one
    Auth transaction. Admission or discovery I/O failure returns [Error] before
    any rotation. Per-agent publication failures remain in the group's results;
    a successful agent has both its credential and recoverable raw token written.
    Rotation forces consumers to fetch their current bearer again. *)

val rotate_shared_tokens_for_agents :
  string -> agent_names:string list -> (rotation_outcome list, masc_error) result
(** Shared groups are discovered globally; only selected canonical owners are rotated. The current role
    and identity are preserved while publishers, revoke and prune are excluded
    by the same transaction. *)

(** {1 Bearer-token mismatch helpers} *)

val verify_token_owner_alias :
  string -> agent_name:string -> token:string -> (agent_credential, masc_error) result

val verify_token :
  string -> agent_name:string -> token:string -> (agent_credential, masc_error) result
(** Static verification through a UUID or stored redirect alias requires its
    owner's current named binding to still hold the same token, and answers
    with that binding, so a role or expiry edited since the read is the one
    returned. A replaced or removed binding is [InvalidToken]. Direct UUID
    data reads do not grant independent bearer authority. *)

(** {1 Testing} *)

module For_testing : sig
  val canonical_credential_of_token :
    string -> agent_credential -> (agent_credential, masc_error) result
  (** The credential in the owner's own file when it still holds the token of
      the given one for the same owner, with that file's current role and
      expiry; [Error (Auth (InvalidToken _))] when the file is gone, cannot be
      decoded, or holds another token or owner; [Error] when it could not be
      read. *)

  val credential_matches_live_disk :
    string -> agent_credential -> (bool, masc_error) result
  (** [Ok true] when the named file still holds the credential, [Ok false]
      when it holds something else or is gone, [Error] when a file is
      there and could not be read. *)

  val live_matches_hold : string -> agent_credential list -> (bool, masc_error) result
  (** [Ok true] when every match holds, [Ok false] when some match differs
      and none failed to read, [Error] when any match could not be read. *)
end
