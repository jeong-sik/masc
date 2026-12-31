(** Keeper status surface helpers — JSON projections for dashboard/operator.

    These functions project keeper runtime state (meta, defaults, config)
    into JSON structures consumed by the dashboard and operator control
    endpoints.

    Without this .mli, OCaml may generate an empty module interface when
    types from other modules (keeper_meta, keeper_profile_defaults) escape
    through return types. This caused phantom module issues in CI (#2894).

    @since 2.130.0
    @since 2.149.0 — .mli added to stabilize module interface *)

open Keeper_meta_contract
open Keeper_types_profile

type runtime_blocker_class = Keeper_status_bridge_blocker.runtime_blocker_class =
  | Blocked_by_heartbeat_failures
  | Blocked_by_turn_failures
  | Blocked_by_provider_runtime_error
  | Blocked_by_effect_review
  | Blocked_by_turn_configuration_error
  | Blocked_by_unresolved_fiber
  | Blocked_by_exception
  | Blocked_by_operator_interrupt
  | Blocked_by_sandbox_lane

val runtime_blocker_class_to_string : runtime_blocker_class -> string

type runtime_blocker_surface = Keeper_status_bridge_blocker.runtime_blocker_surface = {
  blocker_class : runtime_blocker_class;
  headline : string;
  summary : string Lazy.t;
  diagnostic : Keeper_status_bridge_blocker.diagnostic option;
}

val runtime_blocker_signature : runtime_blocker_surface -> string option
(** The log signature behind a human-readable diagnosis. *)

val runtime_blocker_without_words : runtime_blocker_surface -> runtime_blocker_surface
(** {!Keeper_status_bridge_blocker.runtime_blocker_without_words}. *)

(** A single registry observation for the roster and fleet recommendations.
    A typed intervention can arrive before its durable receipt. *)
val failure_observation :
  Keeper_registry.failure_reason -> string * Keeper_execution_receipt.intervention option

(** [latest_receipt] is read only for [Turn_consecutive_failures], whose
    count carries no cause; the summary then names the newest receipt's
    terminal reason when that receipt is a failed turn. *)
val runtime_blocker_surface_of_failure_reason :
  latest_receipt:(unit -> Keeper_execution_receipt.latest_receipt_reading) ->
  Keeper_registry.failure_reason -> runtime_blocker_surface option

val workspace_surface_json : keeper_meta -> Yojson.Safe.t

val live_override_fields :
  keeper_meta -> keeper_profile_defaults -> string list

val trace_changed_reason : string

val matches_trace :
  trace_id:string -> Keeper_registry.registry_entry option -> bool
(** A missing registration is compatible with an offline read. A different
    trace at the same name invalidates this read. *)

val runtime_phase :
  Workspace_utils.config -> keeper_meta -> Keeper_state_machine.phase option
(** The keeper's registry phase, [None] when it has no registry entry. *)

val runtime_keepalive_running :
  Workspace_utils.config -> keeper_meta -> bool
(** {!Keeper_status_runtime.keepalive_running_of_phase} of {!runtime_phase}. *)

val runtime_keepalive_started_at :
  Workspace_utils.config -> keeper_meta -> float option

type runtime_blocker_observation =
  { surface : runtime_blocker_surface
  ; failed_at_unix : float option
      (** When the registry recorded the failure behind the blocker, read from
          the same registry entry. [None] when that entry holds the reason
          without a time. *)
  }

val runtime_blocker_observation_opt :
  Workspace_utils.config -> keeper_meta -> runtime_blocker_observation option
(** The registry's blocker, or when it holds none, the lane blocker of
    {!sandbox_lane_blocker_observation}. *)

val sandbox_lane_blocker_observation :
  Workspace_utils.config -> keeper_meta -> runtime_blocker_observation option
(** [Blocked_by_sandbox_lane] while the Keeper's last probe or dispatch on its
    execution lane was not delivered ({!Keeper_sandbox_remote.lane_standing}),
    or the last start of its microVM failed ({!Keeper_guest_start_failure}),
    [None] when the lane answered or was never asked in this process, when its
    guest runs another build, which the next Execute replaces, or when the
    Keeper has no remote lane. A failure on another endpoint that a call named
    is not the Keeper's own lane and gives [None]; when the declaration does
    not read, the failure stays. Reads one in-memory list,
    and for a failure the Keeper's declaration too; [failed_at_unix] is when
    the lane last failed. A Keeper that stops dispatching keeps this until its
    next probe or dispatch is delivered. *)

(** The blocker one registry entry shows. A turn or fiber cause leads; a
    failing workspace heartbeat shows when there is no cause, or when the
    cause names no blocker. *)
val runtime_blocker_observation_of_entry :
  latest_receipt:(unit -> Keeper_execution_receipt.latest_receipt_reading) ->
  Keeper_registry.registry_entry -> runtime_blocker_observation option

(** The keeper's phase and failure observation from one registry read,
    [None] when it has no registry entry. *)
val runtime_lifecycle_reading :
  Workspace_utils.config -> keeper_meta -> Keeper_registry.Lifecycle_reading.t option
(** The blocker the registry holds for this Keeper and when its failure was
    recorded, read from one registry entry. *)

val runtime_blocker_surface_opt :
  Workspace_utils.config -> keeper_meta -> runtime_blocker_surface option
(** The blocker the registry holds for this Keeper, read once. A reader that
    needs the class or the summary takes them from here, not back out of the
    JSON {!runtime_blocker_fields_json_of_surface} writes. *)

val runtime_blocker_fields_json_of_surface :
  words:bool -> runtime_blocker_surface option -> (string * Yojson.Safe.t) list
(** The status JSON fields for a blocker already read with
    {!runtime_blocker_surface_opt}. Forces [summary]. Besides the class and
    the summary the fields carry [runtime_blocker_signature]: the machine
    wire behind a summary that replaced it with a human sentence, [null]
    wherever the summary already leads with the machine wire.

    [words] is whether the reader may read the Keeper
    ([Keeper_access_scope.Private_read]). When false the fields are those of
    {!runtime_blocker_without_words}. *)

val runtime_blocker_fields_json :
  Workspace_utils.config -> keeper_meta -> (string * Yojson.Safe.t) list
(** {!runtime_blocker_fields_json_of_surface} of {!runtime_blocker_surface_opt},
    with the words. *)

type approval_queue_attention =
  | Approval_queue_ready of int
  | Approval_queue_unavailable of Keeper_approval_queue_result.storage_error

val approval_queue_state_json : words:bool -> approval_queue_attention -> Yojson.Safe.t
(** Whether the queue reads. Without [words] an unreadable queue says so and not
    why: the store's error can quote what it could not decode. *)

(** Compare a receipt with one registry observation. A known turn number
    beats recording time and a failure reported within a turn wins ties. *)
val operator_actions :
  trace_id:string ->
  registry_entry:Keeper_registry.registry_entry option ->
  Keeper_execution_receipt.latest_observation ->
  Keeper_execution_receipt.operator_actions

(** The class and explanation of a verified operator decision. *)
val operator_blocker :
  Keeper_execution_receipt.operator_disposition -> runtime_blocker_surface option

type runtime_reading =
  { registry_entry : Keeper_registry.registry_entry option
  ; blocker : runtime_blocker_observation option
  ; fault : runtime_blocker_surface option
  ; keepalive_running : bool
  ; receipt : Keeper_execution_receipt.latest_observation
  ; actions : Keeper_execution_receipt.operator_actions
  ; latest_decision : Yojson.Safe.t option
  ; turn : Keeper_runtime_trust_turn.t
  }

val trace_changed : runtime_reading -> bool

val registration_matches : Workspace_utils.config -> keeper_meta -> runtime_reading -> bool
(** Check the lane that supplied a reading, including a transition to or from
    an absent registration. A replacement can have the same trace. *)

val keepalive_json : runtime_reading -> Yojson.Safe.t
(** A trace change leaves the running flag unknown. *)

val read_completeness : runtime_reading -> Dashboard_projection_read.completeness
(** Retry a changed registration or a failed store read. A diagnosed row
    with invalid content is still a complete read. *)

type turn_problem = private
  { reason : Keeper_attention_reason.t
  ; detail : string
  ; completeness : Dashboard_projection_read.completeness
  }

val runtime_attention :
  meta:keeper_meta -> runtime_reading -> Keeper_status_bridge_blocker.attention * turn_problem option
(** The problem accompanies the blocked verdict only when it supplies
    the cause. An independent runtime fault keeps its own cause. *)

val with_read_diagnostics : runtime_reading -> Yojson.Safe.t -> Yojson.Safe.t

(** The registry entry supplies phase, blocker and streak. The reading
    captures both rows and their selected turn before deriving any action. *)
val read_runtime :
  ?decision:Keeper_runtime_trust_turn.decision_read ->
  ?receipt:Keeper_execution_receipt.latest_observation ->
  Workspace_utils.config ->
  keeper_meta ->
  registry_entry:Keeper_registry.registry_entry option ->
  runtime_reading

(** Sample the receipt before the registry. Share the resulting immutable
    evidence between the status fields, runtime detail and trust timeline. *)
val observe_runtime : Workspace_utils.config -> keeper_meta -> runtime_reading

val attention_of_surface_reading :
  disposition:
    (Keeper_execution_receipt.operator_disposition_kind
    * Keeper_execution_receipt.operator_disposition_reason)
    option ->
  keepalive_running:bool ->
  meta:keeper_meta ->
  runtime_blocker_surface option ->
  approval_queue_attention ->
  Keeper_attention_reason.t option
(** Pure attention verdict derived from {!Keeper_status_bridge_blocker.attention_of_blocker},
    so [needs_attention] and the row's [attention.state] share one source of
    truth for active Keepers. *)

val attention_of_reading :
  keeper_meta ->
  runtime_reading ->
  approval_queue_attention ->
  Keeper_attention_reason.t option * Dashboard_projection_read.completeness
(** Derive attention and completeness from one observation of the receipt,
    registration and approvals. A replacement trace has no current action. *)

val attention_fields_json_of :
  keeper_meta ->
  approval_queue_attention ->
  Keeper_attention_reason.t option ->
  (string * Yojson.Safe.t) list
(** The status JSON fields of an attention already decided, with the
    approval queue it was decided from. They serve every reader, so an
    unreadable queue is written without the store's error. *)

val attention_fields_with_runtime_trust :
  (string * Yojson.Safe.t) list -> Yojson.Safe.t -> (string * Yojson.Safe.t) list

val runtime_surface_of_reading :
  Workspace_utils.config ->
  keeper_meta ->
  runtime_reading ->
  attention_fields:(string * Yojson.Safe.t) list ->
  Yojson.Safe.t

val source_provenance_json :
  Workspace_utils.config -> keeper_meta -> Yojson.Safe.t

type source_provenance =
  { overrides : Keeper_status_bridge_override.t list
  ; live_meta_path : string
  ; default_manifest_path : string option
  ; default_source_kind : string option
  ; default_config_error : Keeper_types_profile.keeper_toml_config_error option
  ; resolution : Config_dir_resolver.resolution
  }
(** Where a Keeper's config comes from and which fields its live meta
    overrides. {!source_provenance_json} renders this record. *)

val source_provenance :
  Workspace_utils.config -> keeper_meta -> source_provenance

val active_config_root : source_provenance -> string
val active_config_root_source : source_provenance -> string
