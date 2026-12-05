(** Authorization for MASC callers: the caller [Auth_gate] admitted and the
    permission checks the dispatcher runs for it, with the token and
    [config.json] helpers they share.

    Types ([auth_config], [agent_credential], [masc_error], [agent_role],
    [permission]) are re-exported from the [Types] module via [open Masc_domain]. *)

open Masc_domain

(** {1 Token Generation} *)

val generate_token : unit -> string
(** Generate a cryptographically random token: exactly 64 lowercase hex
    characters encoding 32 random bytes. *)

val is_generated_token_shape : string -> bool
(** [is_generated_token_shape raw] checks the exact lexical shape produced by
    {!generate_token}. It does not establish token provenance or validity. *)

val sha256_hash : string -> string
(** Hash a token/secret with SHA-256 and return exactly 64 lowercase hex
    characters. Secret comparisons use Eqaf on this fixed-width form. *)

val save_private_text_file : string -> string -> unit
(** [save_private_text_file path content] writes [content] to [path] with
    mode 0o600 using an fsynced sibling replacement. *)

(** {1 Path Helpers} *)

val auth_dir : string -> string
val auth_config_file : string -> string

(** {1 Auth Config} *)

exception Auth_config_error of {
  file : string;
  reason : string;
}

val load_auth_config : string -> auth_config
(** [load_auth_config config] reads [.masc/auth/config.json] under [config].
    An absent path yields {!default_auth_config}. Malformed, unreadable or
    nonregular configuration raises {!Auth_config_error}; dangling links are
    unreadable. Symlinks to regular files are accepted. Cancellation propagates. *)

val save_auth_config : string -> auth_config -> unit
(** [save_auth_config config cfg] persists the auth config. *)

(** {1 Permission Checks} *)

val authorize_permission_for_role :
  agent_name:string -> role:agent_role -> permission:permission ->
  (unit, masc_error) result
(** [Ok ()] when [role] holds [permission]; otherwise [Forbidden]. *)

(** {1 Request admission} *)

(** Who a request is: the caller [Auth_gate] admitted
    (RFC-a-request-reads-its-bearer-once-at-the-door). Private: only
    {!request_principal_of_auth_gate} makes one. [agent_name] holds [role]
    and [credential] is the agent credential the gate's verdict names.
    [token] stays empty: the gate does not hand the raw bearer on. *)
type request_principal = private
  { agent_name : string
  ; role : agent_role
  ; pat_binding : Authz_types.Pat_binding.t
  ; credential : agent_credential
  ; token : string
  }

val request_principal_of_auth_gate :
  agent_name:string ->
  role:agent_role ->
  pat_binding:Authz_types.Pat_binding.t ->
  binding_id:string ->
  request_principal
(** Construct a verified {!request_principal} from an {!Auth_gate.decide}
    verdict, so MCP dispatch uses the gate's principal, effective role and
    scoped PAT binding. *)

val authorize_permission_for_pat_binding :
  agent_name:string ->
  pat_binding:Authz_types.Pat_binding.t ->
  permission:permission ->
  (unit, masc_error) result
(** Enforce scoped PAT effect restrictions for [permission]. Non-PAT callers
    pass unchanged; scoped PATs never receive admin permissions and require
    the matching {!Authz_types.Effect.t} in [allowed_effects]. *)

val authorize_tool_for_principal :
  agent_name:string ->
  role:agent_role ->
  pat_binding:Authz_types.Pat_binding.t ->
  tool_name:string ->
  (unit, masc_error) result
(** Pure role and scoped PAT check against the catalog-owned per-tool
    permission. Unregistered tools fail closed. *)

(** {1 Auth Toggle} *)

val disable_auth : string -> unit

val is_auth_enabled : string -> bool
