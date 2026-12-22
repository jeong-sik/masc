(** Read-only projection of the Keeper surface implied by current metadata,
    profile, Skill snapshot, runtime, and native posture. It uses the
    same immutable constructor as a turn but does not claim that a past or
    active turn executed this recomputed value. *)

type tool_origin =
  | Descriptor
  | Instruction_skill

type tool =
  { name : string
  ; origin : tool_origin
  }

type tool_delivery =
  | Tools_delivered
  | Tools_suppressed_runtime_unsupported

type skill_load_reason =
  | Catalog_default
  | Keeper_profile

type projection_basis =
  | Computed_current
(** Provenance of this projection. A future frozen-turn ledger projection must
    add a distinct constructor instead of relabeling current state. *)

type t =
  { projection_basis : projection_basis
  ; keeper_name : string
  ; runtime_id : string
  ; official_client_kind : string
  ; tool_delivery : tool_delivery
  ; native_posture : Runtime_native_tools.posture option
  ; masc_enabled : bool
        (** Whether the turn gets any MASC tool; {!tools} says which. *)
  ; skill_names : string list option
        (** [None] means all; [Some []] means the profile explicitly selects none. *)
  ; tool_deny : string list
        (** Model-visible built-in tool names the profile refuses; matching
            descriptors were dropped from the capability surface, so they are
            absent from {!tools} rather than marked. *)
  ; unavailable_skill_names : Keeper_skill_catalog.configured_name_unavailable list
  ; current_task_id : string option
  ; skill_snapshot_revision : Skill_catalog_snapshot.snapshot_revision
  ; skill_resource_read_max_bytes : int option
  ; instruction_skills : Skill_reference.t list
  ; skill_profiles : Keeper_skill_observability.profile list
  ; skill_load_reasons : (Skill_reference.t * skill_load_reason list) list
  ; tool_surface_bytes : int
  ; skill_tool_surface_bytes : int
  ; skill_discovery_bytes : int
  ; skill_body_bytes : int
  ; lane_addon_conflicts : Lane_addon_tool_export.conflict list
  ; lane_addon_unready : Lane_addon_unready.t list
        (** Visible installations whose tools are missing from [tools]
            because they cannot serve now, with why. *)
  ; skills_left_out : string list
        (** Documents the catalog could not read, by the directory they were
            found in and why. This surface answers "what can this Keeper
            call"; a skill left out is absent from that answer, and absence
            with no reason beside it reads as a skill nobody wrote. *)
  ; tools : tool list
  ; tool_surface_sha256 : string option
        (** Pure descriptor/posture projection. The session endpoint exposes
            its account-bound digest separately as [session_binding_sha256]. *)
  }

type unavailable =
  { keeper_name : string
  ; reason : string
  ; detail : string
  }

type outcome =
  | Available of t
  | Unavailable of unavailable

type projection_error =
  | Tool_schema_error of Tool_bridge.schema_error

val projection_error_to_string : projection_error -> string

type approval_surface = private
  { strongest_posture : Runtime_native_tools.posture
  ; direct_mcp : bool
  }

val approval_surface :
  base_path:string -> keeper_name:string -> (approval_surface, string) result
(** The declared surface of the eligible head and its spares. [direct_mcp]
    identifies a client whose profile servers the review policy omits. *)

val approval_posture :
  base_path:string -> keeper_name:string -> (Runtime_native_tools.posture, string) result
(** Strongest native posture among eligible clients on the current route.
    Agent Core has no built-in tools. A missing route is a separate error. *)

val resolve : config:Workspace.config -> keeper_name:string -> outcome
val to_yojson : outcome -> Yojson.Safe.t

module For_testing : sig
  val candidate_ids : keeper_name:string -> string -> string list

  val lane_approval_surface :
    declared_servers:bool ->
    first:(Runtime_native_tools.posture option * bool) ->
    project:(string -> Runtime_native_tools.posture option * bool) ->
    string list ->
    approval_surface

  val project :
    keeper_name:string ->
    runtime_id:string ->
    skills_left_out:string list ->
    official_client_kind:string ->
    tool_delivery:tool_delivery ->
    native_posture:Runtime_native_tools.posture option ->
    tool_deny:string list ->
    sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile ->
    skill_names:string list option ->
    current_task_id:string option ->
    tool_authority:Keeper_turn_tool_authority.t option ->
    skill_snapshot:Skill_catalog_snapshot.t ->
    (t, projection_error) result
  (** Pure projection seam over one captured turn authority and snapshot. *)

  val project_with_masc_tools :
    masc_tools:Keeper_masc_tools.t ->
    keeper_name:string ->
    runtime_id:string ->
    skills_left_out:string list ->
    official_client_kind:string ->
    tool_delivery:tool_delivery ->
    native_posture:Runtime_native_tools.posture option ->
    tool_deny:string list ->
    sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile ->
    skill_names:string list option ->
    current_task_id:string option ->
    tool_authority:Keeper_turn_tool_authority.t option ->
    skill_snapshot:Skill_catalog_snapshot.t ->
    (t, projection_error) result
end
