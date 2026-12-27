(** Keeper_meta_contract — Keeper meta policy + runtime contract
    types and pure helpers.

    Included by {!Keeper_types} so existing [Keeper_types.*]
    callers keep their public API.  This module separates the
    type-heavy contract from JSON parsing
    ({!Keeper_meta_json}) and store I/O. *)

(** {1 Policy types} *)

type proactive_cycle_outcome =
  | Proactive_never_started
  | Proactive_unknown
  | Proactive_silent
  | Proactive_text_response
  | Proactive_tool_use
  | Proactive_mixed_response
  | Proactive_error
  | Proactive_rested
      (** The provider refused on its own quota and stated when it resets, so
          the cycle rests until then; not a failure. *)
(** Outcome variants for a single proactive (autonomous) cycle. *)

(** {1 Runtime state types} *)


type proactive_runtime = {
  count_total : int;
  last_ts : float;
  visible_count_total : int;
  last_visible_ts : float;
  last_outcome : proactive_cycle_outcome;
  last_reason : string;
  last_preview : string;
}

type usage_metrics = {
  total_turns : int;
  total_input_tokens : int;
  total_output_tokens : int;
  total_tokens : int;
  total_cost_usd : Keeper_cost_coverage.t;
  last_turn_ts : float;
  last_input_tokens : int;
  last_output_tokens : int;
  last_total_tokens : int;
  last_usage_reported_at : float option;
      (** Timestamp of the most recent provider-reported usage observation.
          [None] means no provider usage has been observed. *)
  last_latency_ms : int;
}

val with_last_reported_usage :
  usage_metrics ->
  usage_reported:bool ->
  input_tokens:int ->
  output_tokens:int ->
  total_tokens:int ->
  observed_at:float ->
  usage_metrics
(** Replace the last provider-usage observation only when the provider
    reported usage. Missing usage preserves the three token fields and their
    timestamp as one observation. *)

(** {1 Runtime exhaustion} *)

type runtime_exhaustion_reason = Keeper_internal_error.runtime_exhaustion_reason =
  | Connection_refused
  | Dns_failure
      (** Typed surface for hostname-resolution failure.
          Closes the dominant Other_detail share (50% live on 5/21,
          "failed to resolve hostname: ...") by mapping the existing
          [Llm_provider.Http_error.network_error_kind.Dns_failure] kind
          directly to a typed runtime reason instead of routing through
          the substring SSOT. *)
  | No_providers_available
  | All_providers_failed
  | Candidates_filtered_after_cycles
  | Session_conflict
      (** The provider session lease is owned by another process. This remains
          terminal for automatic retry and is never inferred from message text. *)
  | Other_detail of string

(** {1 Agent runtime state record} *)

type agent_runtime_state = {
  usage : usage_metrics;
  usage_cursor : Keeper_usage_resolution.cursors;
  last_usage_resolution : Keeper_usage_resolution.t option;
  proactive_rt : proactive_runtime;
  trace_id : Keeper_id.Trace_id.t;
 last_turn_id : int;
 (** The newest Keeper turn number the Keeper Owner has handed out
     ([Allocate_turn]). A turn takes its number from this counter before it
     writes anything under it, so two turns never share a number even when
     one ends before its usage commit. [usage.total_turns] counts the turns
     whose usage was committed and is not a turn number (#52839). *)
  message_scope_ack_id : string option;
  (** Stable chat-row id of the newest message-scope row injected into a
      completed Keeper turn. *)
}

(** {1 Keeper meta record} *)

type keeper_meta = {
  (* Identity & profile *)
  id : Ids.Keeper_id.t option;
  name : string;
  instructions : string;
  (* Policy *)
  sandbox_profile : Keeper_types_profile.sandbox_profile;
  sandbox_image : string option;
  network_mode : Keeper_types_profile.network_mode;
  microvm_backend : Keeper_microvm_backend.t option;
  microvm_memory : Keeper_microvm_guest_size.memory option;
  microvm_cpus : Keeper_microvm_guest_size.cpus option;
  mention_targets : string list;
  board_interests : string list;
  (* Lifecycle *)
  created_at : string;
  updated_at : string;
  (* Performance & limits *)
  max_context_override : int option;
  (* Operational control *)
  paused : bool;
  latched_reason : Keeper_latched_reason.t option;
      (** Typed companion to [paused]: the operator pause that set it
          ([Keeper_latched_reason.Operator_paused]). [None] while paused is a
          fail-closed unclassified state requiring operator action. *)
  activation_mode : Keeper_activation_mode.t;
  current_task_id : Keeper_id.Task_id.t option;
      (** Currently claimed task ID for cost attribution.  Set
          when keeper claims a task; cleared on
          masc_transition action=done.  Propagated to
          trajectory accumulator for per-task cost tracking. *)
  telemetry_feedback_enabled : bool option;
  telemetry_feedback_window_hours : int option;
  always_allow : bool option;
  voice_always_allow : bool option;
  masc_tools_enabled : bool option;
  (* Agent runtime state *)
  runtime : agent_runtime_state;
  (* Identity & concurrency *)
  keeper_id : Keeper_id.Uid.t option;
}

val is_operator_keeper_or_single_user : string -> bool
(** Whether the Keeper of this name is the operator's. [false] for a person's
    Keeper, for a name the authorization log does not hold, and while that log
    cannot be read. *)

val masc_tools_for :
  keeper_name:string -> masc_tools_enabled:bool option -> Keeper_masc_tools.t
(** The MASC tools this Keeper's turn gets. An operator's Keeper gets all of
    them unless [tools.masc_enabled] is [false]. A Keeper whose owner is an
    active person gets the Board reads, whatever its definition says. Every
    other Keeper gets none, and so does each while the authorization log
    cannot be read. *)

val masc_tools : keeper_meta -> Keeper_masc_tools.t
(** {!masc_tools_for} this Keeper's name and effective setting. *)

(** Sanctioned generic unpause transform. Clears the pause bit together
    with any latched reason. *)
val mark_resumed : keeper_meta -> keeper_meta

(** Overlay Keeper configuration defaults onto persisted runtime meta for
    status-facing reads. Persisted runtime JSON intentionally omits
    TOML-owned fields such as [sandbox_profile] and [network_mode]. *)
val effective_meta_result :
  base_path:string -> keeper_meta -> (keeper_meta, string) result

(** The overlay alone, over defaults the caller already holds.

    {!effective_meta_result} loads the profile and applies it in one step,
    which is right for a one-shot status read. A turn that overlays more than
    once must not re-read the profile between them, or two reads of the same
    turn can disagree; it loads once and applies with this.

    Rejects a keeper with no profile source at all: the placeholder the
    decoder fills in is not an answer, and since #32078 there is no host arm
    for it to mean. *)
val sandbox_profile_admission :
  keeper_name:string ->
  Keeper_types_profile.keeper_profile_defaults ->
  (Keeper_types_profile.sandbox_profile, Keeper_toml_key.t * string) result
(** The sandbox profile a Keeper's TOML declares, or the field and reason boot refuses
    it: no profile, [remote_ssh] without [remote_endpoint], [microvm] with no
    runtime on this host, or a container profile without [sandbox_image].
    {!effective_meta_of_profile_defaults} asks this first; the dashboard's
    create asks it before writing a new Keeper. *)

val effective_meta_of_profile_defaults :
     Keeper_types_profile.keeper_profile_defaults
  -> keeper_meta
  -> (keeper_meta, string) result

val microvm_backend_of_profile_defaults :
  Keeper_types_profile.keeper_profile_defaults -> Keeper_microvm_backend.t option
(** The runtime a [microvm] Keeper's guest runs on: the declared
    [microvm_backend], else this host's default. [None] when there is neither;
    {!effective_meta_of_profile_defaults} refuses a [microvm] Keeper then. The
    overlay reads this, so a caller that has no meta yet (keeper up) finds the
    same runtime the overlay would. *)

val microvm_backend_for_profile :
  sandbox_profile:Keeper_types_profile.sandbox_profile ->
  Keeper_types_profile.keeper_profile_defaults -> Keeper_microvm_backend.t option
(** Apply the host default only to a microVM. Use this before the first
    keepalive launch as well as when applying a saved profile. *)

val missing_required_sandbox_profile_error :
  keeper_name:string ->
  Keeper_types_profile.keeper_profile_defaults ->
  string
(** Error text shared by effective-meta reconcile and keeper-up parsing when a
    declarative keeper profile omits the required [sandbox_profile]. *)

val declared_or_live :
  Keeper_types_profile.keeper_profile_defaults -> 'a option -> 'a option -> 'a option
(** [declared_or_live defaults declared live] is an optional setting of a
    Keeper whose keeper.toml is [defaults]. The file owns the setting: a key it
    leaves out is unset, whatever the running record still holds. [live] answers
    only for a Keeper that has no file ([defaults.manifest_path = None]). *)

val missing_required_sandbox_image_error :
  keeper_name:string ->
  Keeper_types_profile.sandbox_profile ->
  Keeper_types_profile.keeper_profile_defaults ->
  string option
(** [Some reason] when [sandbox_profile] runs a container ([docker],
    [microvm]) and [defaults.sandbox_image] is absent or blank; [None]
    otherwise. [remote_ssh] runs no image and is never asked. Shared by both
    boot reconciles and keeper-up parsing, so a Keeper cannot boot or be
    created on an image nobody named (#37523). *)

val runtime_route_of_keeper_name : string -> string option
(** The route a turn of this Keeper enters on: the Keeper's assignment when it
    has one, otherwise the default route ([runtime.default]). An operator
    Keeper is assigned in the runtime file ([runtime.assignments]). A person's
    Keeper is assigned in the authorization records and never takes the
    default. Either may name a lane rather than a single runtime. It is read
    when called, so a later reader can see a different route than the one an
    earlier turn used. [None] when there is neither. *)

type missing_runtime_route =
  | Runtime_unassigned
      (** The Keeper has no runtime of its own, and the default route serves
          operator Keepers only. *)
  | Runtime_not_loaded  (** This server has loaded no runtime for any Keeper. *)

val runtime_route : keeper_name:string -> (string, missing_runtime_route) result
(** {!runtime_route_of_keeper_name} for a reader that shows why there is none.
    While nothing is loaded every Keeper is [Runtime_not_loaded], one with an
    assignment included. *)

val missing_runtime_route_to_string : missing_runtime_route -> string
(** What to tell a reader. While nothing is loaded, the reason the server gave
    when it started. *)

(** {1 Outcome <-> string} *)

val proactive_cycle_outcome_to_string :
  proactive_cycle_outcome -> string
(** Canonical lowercase labels: ["never_started"], ["unknown"],
    ["silent"], ["text_response"], ["tool_use"],
    ["mixed_response"], ["error"], ["rested"]. *)

val proactive_cycle_outcome_of_string :
  string -> proactive_cycle_outcome option
(** The variant whose {!proactive_cycle_outcome_to_string} label is
    exactly [raw]. [None] for anything else, including a label in other
    case or with surrounding whitespace. *)

val all_proactive_cycle_outcomes : proactive_cycle_outcome list
(** Every variant, in declaration order. *)

(** {1 Updater helpers} *)

val now_iso : unit -> string
(** [now_iso ()] is the ISO-8601 timestamp from
    {!Masc_domain.now_iso}. *)


val map_usage :
  (usage_metrics -> usage_metrics) ->
  keeper_meta ->
  keeper_meta
(** [map_usage f m] replaces [m]'s runtime usage with [f] applied to it —
    convenience for usage-only updates. *)
