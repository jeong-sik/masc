(** Typed RBAC & auth-session Single Source of Truth for the MASC TUI.

    Every access decision is derived from a closed sum type {!auth_session}
    and a closed capability requirement {!route_access} via exhaustive pattern
    matching with zero catch-all defaults and zero default admin elevation on
    unknown or unverified states. *)

type auth_methods = {
  google : bool;
  github : bool;
  dev_token : bool;
  local_operator : bool;
}

val default_auth_methods : auth_methods

type role =
  | Admin
  | Worker
  | Player

type principal_kind =
  | Human
  | Service
  | Host_agent

type principal = {
  kind : principal_kind;
  id : string;
}

type local_operator_access = Local_admin | No_local_admin

type host_binding =
  | Host_local of local_operator_access
  | Host_bearer of local_operator_access
  | Host_required_bearer of { effective_admin : bool }

type binding_kind =
  | Session
  | Pat
  | Service_credential
  | Host of host_binding
      (** Host dashboard shell receipt. [Host_required_bearer] means the host
          both required bearer auth and verified the supplied token. *)

type credential_binding = {
  kind : binding_kind;
  id : string;
}

type auth_gate_reason =
  | Token_required
  | Token_invalid of string
  | Signed_out of string option
  | Forbidden_credential of string
  | Auth_unavailable of string

type auth_session =
  | Probing_health
      (** Initial fail-closed state before [GET /health] succeeds. *)
  | Probing_identity of { auth_methods : auth_methods }
      (** [GET /health] succeeded; awaiting the selected server identity probe. *)
  | Signed_out of {
      auth_methods : auth_methods;
      reason : auth_gate_reason;
    }
      (** Server requires sign-in or rejected the presented credential. *)
  | Signed_in of {
      principal : principal;
      role : role;
      binding : credential_binding;
      auth_methods : auth_methods;
    }
      (** Verified identity from an account whoami or a host shell receipt. *)
  | Auth_unavailable of { reason : string }
      (** Account store or auth identity endpoint is unavailable. *)

(** Server capability requirement matching [lib/route_access.mli],
    [lib/auth_gate.ml], and [lib/server/server_account_dashboard_bridge.ml]. *)
type route_access =
  | Always_public
      (** Open in every session state ([GET /health], local overlays/commands). *)
  | Identity_probe
      (** The selected server identity probe, allowed during {!Probing_identity}
          and when {!Signed_in}. *)
  | Workspace_read
      (** [Read_auth] / [CanReadState]: Admin or Worker (any binding), including
          [GET /api/v1/dashboard/shell], workspace files, and operator fleet views. *)
  | Workspace_write
      (** [CanAddTask] / [CanClaimTask] / [CanCompleteTask] / [CanBroadcast] /
          [CanVote]: Admin or Worker (any binding). *)
  | Host_workspace_read
      (** Workspace read streams ([/api/v1/stream/fleet],
          [/api/v1/models/metrics/stream], [/api/v1/tool-metrics/series/stream]):
          Admin, Worker, or Service on both unified account and legacy host servers. *)
  | Host_workspace_write
      (** Workspace tool mutations ([POST /api/v1/tools/masc_schedule_create]):
          Admin, Worker, or Service on both unified account and legacy host servers. *)
  | Host_admin
      (** Setup inventory ([GET /api/v1/setup/inventory]): Account Admin with
          {!Session} or legacy Host Admin with a required verified bearer. *)
  | Member_read
      (** Human Admin or Worker (Session or PAT); Service credentials denied
          with {!Human_credential_required}. Covers Board, Fusion runs,
          published artifacts, and keeper-scoped memory diff. Host agents use
          the host workspace role. *)
  | Keeper_operator_decision
      (** Keeper Ask and held tool decisions. An optional host bearer needs
          effective Admin authority. Without a bearer, a host with disabled
          HTTP auth must affirm that it admits this client's tool requests. *)
  | Admin_only
      (** [CanAdmin]: Account Admin with {!Session}, or a Host Admin with a
          required verified bearer and explicit effective-admin authority. *)
  | Manage_own_provider
      (** Account Human Admin or Worker (Session or PAT); Service credentials denied
          with {!Human_credential_required}. *)
  | Provider_login
      (** Runtime provider login and its controls. Host Admin or account owner. *)
  | Infra_operator_read
      (** Host workspace read or account Admin for logs and sandbox inventory. *)
  | Artifact_catalog_read
      (** Host Admin or account member for the published-artifact catalog. *)
  | Manage_own_keeper
      (** Account Human Admin or Worker (Session or PAT); Service credentials denied
          with {!Human_credential_required}. Owner-only Person Keeper surfaces. *)
  | Own_keeper_sandbox_read
      (** [GET /api/v1/infra/sandboxes/:keeper] and sandbox logs: Admin or
          Worker (server enforces Admin or owning principal). *)
  | Observer_sse
      (** [GET /api/v1/auth/events]: Admin or Worker with {!Session} cookie
          only; PAT and Service credentials denied with
          {!Session_credential_required}. The host Observer uses the host
          workspace-read authorization. *)
  | Machine_play
      (** [GET /api/v1/machines/stream] ([CanPlayMachine]): Account Admin,
          Worker, or Player ({!Session}, {!Pat}, or {!Service_credential}), or
          legacy Host verified mandatory bearer. *)

type deny_reason =
  | Probing_auth
  | Auth_required of auth_gate_reason
  | Requires_admin
  | Pat_cannot_admin
  | Human_credential_required
  | Requires_worker_or_admin
  | Session_credential_required
  | Requires_host_runtime

type access_verdict =
  | Allowed
  | Denied of deny_reason

(** {1 Strict Parsers (Parse, Don't Validate)} *)

val role_of_string : string -> (role, string) result
val role_to_string : role -> string
val principal_kind_of_string : string -> (principal_kind, string) result
val principal_kind_to_string : principal_kind -> string
val binding_kind_of_string : string -> (binding_kind, string) result
val binding_kind_to_string : binding_kind -> string

(** {1 Session Fixtures & Classification} *)

val admin_session : auth_session
(** Verified Human Admin session-cookie fixture for tests. Never used as a
    fallback or initial boot state. *)

val admin_pat : auth_session
(** Verified Human Admin PAT fixture for tests. *)

val worker_session : auth_session
(** Verified Human Worker session-cookie fixture for tests. *)

val worker_pat : auth_session
(** Verified Human Worker PAT fixture for tests. *)

val service_worker : auth_session
(** Verified Service Worker credential fixture for tests. *)

val player_session : auth_session
(** Verified Human Player session-cookie fixture for tests. *)

val auth_methods_of_session : auth_session -> auth_methods
val role_of_session : auth_session -> role option
val is_authenticated : auth_session -> bool
val is_host_session : auth_session -> bool
(** True when the signed-in identity came from the host shell. *)

val requires_auth_gate : auth_session -> bool
val can_admin : auth_session -> bool

val decide : auth_session -> route_access -> access_verdict
(** Exhaustive 2D access decision matrix with zero catch-alls. *)

val is_allowed : auth_session -> route_access -> bool

(** {1 Demotion & Identity Change Detection} *)

val is_privilege_demotion : prev:auth_session -> next:auth_session -> bool
(** True whenever [next] loses authenticated status or loses any tracked
    capability relative to [prev]. *)

val session_identity_changed : prev:auth_session -> next:auth_session -> bool
(** True whenever authenticated principal, role, or credential binding changed
    across two verified sessions, or when leaving an authenticated session. *)

(** {1 Structural Equality} *)

val equal_auth_methods : auth_methods -> auth_methods -> bool
val equal_role : role -> role -> bool
val equal_principal_kind : principal_kind -> principal_kind -> bool
val equal_principal : principal -> principal -> bool
val equal_binding_kind : binding_kind -> binding_kind -> bool
val equal_credential_binding : credential_binding -> credential_binding -> bool
val equal_auth_gate_reason : auth_gate_reason -> auth_gate_reason -> bool
val equal_auth_session : auth_session -> auth_session -> bool
val equal_route_access : route_access -> route_access -> bool
val equal_deny_reason : deny_reason -> deny_reason -> bool
val equal_access_verdict : access_verdict -> access_verdict -> bool

(** {1 Localized Operator Display Helpers} *)

val session_badge : compact:bool -> auth_session -> Say.t
(** Concise top-rail pill text naming role and credential binding. *)

val deny_reason_say : deny_reason -> Say.t
(** Operator-facing explanation for a blocked screen, action, or command. *)

val auth_gate_title : auth_session -> Say.t
val auth_gate_detail : auth_session -> Say.t
val auth_gate_remediation : auth_session -> Say.t

(** {1 Account/Session Inspection & Capability Matrix} *)

type binding_display =
  | Binding_session
  | Binding_pat
  | Binding_service_credential
  | Binding_host
  | Binding_none

val equal_binding_display : binding_display -> binding_display -> bool
val binding_display_to_string : binding_display -> string
val binding_display_of_session : auth_session -> binding_display
val binding_id_of_session : auth_session -> string option
val principal_display : auth_session -> string
val role_display : auth_session -> string
val auth_error_detail_of_session : auth_session -> string option

type capability_matrix = {
  can_read : bool;
  can_write : bool;
  can_admin : bool;
  can_manage_own_provider : bool;
  can_manage_own_keeper : bool;
}

type capability_row = {
  key : string;
  label : Say.t;
  route : route_access;
  allowed : bool;
  verdict : access_verdict;
}

val capability_matrix_of_session : auth_session -> capability_matrix
val capability_rows_of_session : auth_session -> capability_row list
val short_deny_reason_say : deny_reason -> Say.t
