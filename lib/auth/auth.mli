(** Authorization for MASC callers: the caller [Auth_gate] admitted and the
    permission checks the dispatcher runs for it, with the token and path
    helpers they share.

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

(** {1 Permission Checks} *)

(** The permission-set narrowing a caller carries inside its role
    (RFC a-person-is-narrowed-inside-their-role 2.2 and 2.3). Computed once
    when authenticating a request and carried on {!Auth_gate.authenticated}
    and {!request_principal}. Only a human whose stored role is Member can
    be narrowed; Admins, Players, services, and unattached Members are
    {!Unnarrowed}. *)
type permission_narrowing =
  | Unnarrowed
  | Narrowed_by of
      { permission_set_id : Authz_types.Permission_set_id.t
      ; name : string
      ; permissions : Authz_permission_set_event.Permissions.t
      }

(** Outcome of checking one permission against a role and its narrowing. *)
type permission_check =
  | Permission_allowed
  | Permission_outside_role
  | Permission_outside_set of { name : string }

val narrowing_of_principal :
  Authz_state.t -> Authz_types.Principal.t -> permission_narrowing
(** The narrowing in force for [principal] in [state]: {!Unnarrowed} for a
    service, an Admin (by stored assignment, even over a PAT), a Player, or
    an unattached Member; {!Narrowed_by} for a Member holding a set. *)

val check_permission :
  role:agent_role ->
  narrowing:permission_narrowing ->
  permission:permission ->
  permission_check
(** Check [permission] against [role] first and then [narrowing]. A set
    only narrows inside the role; a permission outside [role] answers
    {!Permission_outside_role}. *)

val authorize_permission_for_role :
  agent_name:string ->
  role:agent_role ->
  ?narrowing:permission_narrowing ->
  permission:permission ->
  (unit, masc_error) result
(** [Ok ()] when [role] and [narrowing] hold [permission]; otherwise [Forbidden]. *)

(** {1 Request admission} *)

(** Who a request is: the caller [Auth_gate] admitted
    (RFC-a-request-reads-its-bearer-once-at-the-door). Private: only
    {!request_principal_of_auth_gate} makes one. [agent_name] holds [role]
    narrowed by [narrowing], and [credential] is the agent credential the
    gate's verdict names. [token] stays empty: the gate does not hand the
    raw bearer on. *)
type request_principal = private
  { agent_name : string
  ; role : agent_role
  ; pat_binding : Authz_types.Pat_binding.t
  ; narrowing : permission_narrowing
  ; credential : agent_credential
  ; token : string
  }

val request_principal_of_auth_gate :
  agent_name:string ->
  role:agent_role ->
  pat_binding:Authz_types.Pat_binding.t ->
  ?narrowing:permission_narrowing ->
  binding_id:string ->
  request_principal
(** Construct a verified {!request_principal} from an {!Auth_gate.decide}
    verdict, so MCP dispatch uses the gate's principal, effective role,
    permission-set narrowing, and scoped PAT binding. *)

val authorize_permission_for_pat_binding :
  agent_name:string ->
  pat_binding:Authz_types.Pat_binding.t ->
  permission:permission ->
  (unit, masc_error) result
(** Enforce scoped PAT effect restrictions for [permission]. Non-PAT callers
    pass unchanged; scoped PATs never receive admin permissions and require
    the matching {!Authz_types.Effect.t} in [allowed_effects]. *)

(** What the role and permission-set narrowing say about one tool: the catalog
    permission the tool needs and whether the caller holds it. *)
type tool_access =
  | Tool_in_role of permission
  | Tool_outside_role of permission
  | Tool_outside_permission_set of
      { permission : permission
      ; permission_set_name : string
      }
  | Tool_unregistered  (** The catalog holds no metadata for the tool. *)

val tool_access :
  role:agent_role ->
  ?narrowing:permission_narrowing ->
  tool_name:string ->
  tool_access
(** The role and permission-set half of {!authorize_tool_for_principal},
    without the PAT check and without counting a denial. A view that asks
    "may this person use this tool" reads it, so the answer it shows is the
    one a call gets. *)

val authorize_tool_for_principal :
  agent_name:string ->
  role:agent_role ->
  pat_binding:Authz_types.Pat_binding.t ->
  ?narrowing:permission_narrowing ->
  tool_name:string ->
  (unit, masc_error) result
(** Pure role, permission-set, and scoped PAT check against the catalog-owned
    per-tool permission. Unregistered tools fail closed. *)
