(** Env_config_keeper — keeper runtime parameters from environment.

    {!Keeper_runtime_setting_registry} declares which settings accept TOML
    in [<resolved config root>/runtime.toml] and which remain environment-only.
    TOML-backed readers resolve the boot overrides when called, after startup
    has loaded the runtime document.
    Precedence: process env > TOML > default. A setting whose default is in
    the runtime.toml this build carries ({!Shipped_runtime_toml}) reads it
    from that file; the rest still use a literal (#57307). A setting
    classified [Toml_only] has no process-env step.

    Surface flows through [include Env_config_keeper] in
    {!Env_config}, so callers reach values either as
    [Env_config.<Module>.<field>] or as [Env_config.<top_level>] for
    the few unscoped lets at this boundary. *)

(** {1 Keeper bootstrap} *)

module KeeperBootstrap : sig
  val enabled_env : string
  val enabled_toml_key : string

  val enabled : unit -> bool
  (** [MASC_KEEPER_AUTONOMOUS_ENABLED], then [[autonomous] enabled]. The
      default is in the runtime.toml this build carries
      ({!Shipped_runtime_toml}). *)

  val keeper_listener_retry_interval_sec_env : string
  val keeper_listener_retry_interval_sec_toml_key : string

  val keeper_listener_retry_interval_sec : unit -> float
  (** At least 0.05 seconds. The default is in the runtime.toml this build
      carries ({!Shipped_runtime_toml}). *)
end
(** {1 Keeper reactive turns} *)

module KeeperReactive : sig
  val enabled_env : string
  val enabled_toml_key : string

  val enabled : unit -> bool
  (** [[reactive] enabled]. The default is in the runtime.toml this build
      carries ({!Shipped_runtime_toml}). *)
end

module KeeperWikiContents : sig
  val enabled_env_key : string
  (** [MASC_KEEPER_WIKI_CONTENTS_ENABLED]. *)

  val enabled_toml_key : string

  val enabled : unit -> bool
  (** Whether a Keeper turn carries the wiki table of contents. The default
      is in the runtime.toml this build carries ({!Shipped_runtime_toml}). *)
end

(** {1 Keeper turn} *)

(** The runtime.toml layer under [Keeper_config]'s [keeper.turn.*] runtime
    params: their default thunks and validation bounds. A default is in the
    runtime.toml this build carries ({!Shipped_runtime_toml}). *)
module KeeperTurn : sig
  val batch_limit_env : string
  val batch_limit_toml_key : string
  val batch_limit_min : int
  val batch_limit_max : int

  val batch_limit : unit -> int
  (** [turn.batch_limit], clamped to [[batch_limit_min, batch_limit_max]].
      The loader leaves the file's value in the boot store under
      {!batch_limit_env}. A process that has not run the loader reads the
      environment variable of that name instead. *)

  val temperature_env : string
  val temperature_toml_key : string
  val temperature_min : float
  val temperature_max : float

  val temperature : unit -> float
  (** [turn.temperature], clamped to [[temperature_min, temperature_max]].
      The loader leaves the file's value in the boot store under
      {!temperature_env}. A process that has not run the loader reads the
      environment variable of that name instead. *)

  val enable_thinking : unit -> bool option
  (** [MASC_KEEPER_ENABLE_THINKING]. [None] when unset or blank: the
      selected runtime keeps its provider default.
      @raise Env_config_core.Config_error on a malformed value. *)

  val compaction_anchor_max_bytes_env : string
  val compaction_anchor_max_bytes_toml_key : string

  val compaction_anchor_max_bytes : unit -> int
  (** [turn.compaction_anchor_max_bytes]: the largest compaction anchor a
      Keeper's prompt carries, in bytes. The loader leaves the file's value in
      the boot store under {!compaction_anchor_max_bytes_env}.
      @raise Env_config_core.Config_error when the value is not positive. *)
end

(** {1 Keeper metrics rotation} *)

module KeeperMetrics : sig
  val max_file_bytes_env : string
  val max_file_bytes_toml_key : string
  val max_rotated_files_env : string
  val max_rotated_files_toml_key : string
  val store_max_bytes_env : string
  val store_max_bytes_toml_key : string

  (** Rotation settings for auxiliary Keeper JSONL logs written through
      [Keeper_types_support.append_jsonl_line], not the date-sharded metrics store. *)
  val max_file_bytes : unit -> int
  val max_rotated_files_min : int
  val max_rotated_files : unit -> int
  (** Zero discards old versions at rotation; positive values retain backups. *)
  val store_max_bytes : unit -> int
  (** Per-Keeper date-sharded turn/heartbeat metric byte target. Zero keeps all
      records. Captured when the store is opened; reload requires restart. *)
end

(** {1 Keeper wire capture} *)

module KeeperWireCapture : sig
  val enabled_env : string
  val enabled_toml_key : string

  val enabled : unit -> bool
  (** The default is in the runtime.toml this build carries
      ({!Shipped_runtime_toml}). *)

  val retention_days_env : string
  val retention_days_toml_key : string
  val retention_days : unit -> int
  val max_bytes_env : string
  val max_bytes_toml_key : string
  val max_bytes : unit -> int
end

(** {1 Keeper supervisor} *)

module KeeperSupervisor : sig
  val sweep_interval_env : string
  val sweep_interval_toml_key : string
  val sweep_interval_min_sec : float
  val sweep_interval_max_sec : float
  val sweep_interval_sec : unit -> float
end

(** {1 Keeper poll intervals} *)

module KeeperPollIntervals : sig
  val crash_persistence_drain_sec_env : string
  val crash_persistence_drain_sec_toml_key : string

  val crash_persistence_drain_sec : unit -> float
  (** At least 0.1 seconds. The default is in the runtime.toml this build
      carries ({!Shipped_runtime_toml}). *)
end

(** {1 Autonomous turns} *)

module KeeperAutonomous : sig
  val max_wake_prompt_bytes : int
  (** Byte bound on a wake prompt. The value is appended to the durable
      checkpoint every autonomous turn, so its cost recurs for the life of the
      conversation rather than being paid once. *)

  val wake_prompt_toml_key : string
  (** The runtime.toml key of the fleet wake prompt; a refusal names it. *)

  val validate_wake_prompt : string -> (string, string) result
  (** Trims, then rejects blank and over-bound values with an operator-facing
      reason. Applied where runtime.toml is validated and where the value is
      read. *)

  val default_wake_prompt : string
  (** Wording used when the fleet does not configure one. Single definition;
      {!Keeper_unified_prompt.autonomous_wake_marker} aliases it. *)


  val wake_prompt : unit -> string
  (** Fleet value else {!default_wake_prompt} -- what a keeper with no override
      of its own is woken with, and what the operator settings projection
      reports. *)
end

(** {1 Keeper runtime} *)

module KeeperRuntime : sig
  val debug_env : string
  val debug_toml_key : string

  val debug : unit -> bool
  (** The default is in the runtime.toml this build carries
      ({!Shipped_runtime_toml}). *)

  val snapshot_sec_env : string
  val snapshot_sec_toml_key : string
  val snapshot_sec : unit -> int
end

(** {1 Keeper Memory OS} *)

module KeeperMemoryOs : sig
  type librarian_config_state =
    | Enabled
    | Disabled
    | Invalid

  (** Env-var names (SSOT). The config-introspection registry and tests must
      reference these constants rather than re-spelling the literals, so a
      knob rename breaks compilation instead of silently drifting. *)

  val recall_env_key : string
  val recall_toml_key : string
  val librarian_env_key : string
  val librarian_toml_key : string
  val facts_max_bytes_env_key : string
  val facts_max_bytes_toml_key : string

  val facts_max_bytes : unit -> int
  (** Rendered-byte threshold for requesting a Keeper memory molt. Its default
      is in the runtime.toml this build carries, under [[memory_os]]. A
      malformed explicit value raises Config_error. *)

  val librarian_config_state : unit -> librarian_config_state
  (** Typed projection of the effective librarian toggle. Blank or absent
      input uses the default in the runtime.toml this build carries, under
      [[memory_os]]; malformed non-blank input is [Invalid] rather than being
      collapsed into [Disabled]. *)

  val recall_enabled : unit -> bool
  (** Its default is in the runtime.toml this build carries, under
      [[memory_os]]. Malformed input reads as [false]. *)
end

(** {1 Keeper vision tool} *)

module KeeperVision : sig
  val max_image_bytes_env : string
  val max_image_bytes_toml_key : string

  (** Raw image-byte budget for [keeper_analyze_image], clamped to [1, 10 MiB]. *)
  val max_image_bytes : unit -> int

  val max_output_tokens_env : string
  val max_output_tokens_toml_key : string

  (** Output-token budget for [keeper_analyze_image], shared by the reasoning phase and
      the answer on the /v1 vision runtimes, clamped to [4096, 131072]. *)
  val max_output_tokens : unit -> int

  val candidate_backoff_base_sec_env : string
  val candidate_backoff_base_sec_toml_key : string

  (** Base inter-candidate backoff, clamped to [0, 5] seconds. *)
  val candidate_backoff_base_sec : unit -> float

  val candidate_backoff_max_sec_env : string
  val candidate_backoff_max_sec_toml_key : string

  (** Max inter-candidate backoff, clamped to [base, 30] seconds. *)
  val candidate_backoff_max_sec : unit -> float

  val max_dimension_env : string
  val max_dimension_toml_key : string

  (** Maximum image dimension (longest edge) before downscaling, clamped to [256, 8192]. *)
  val max_dimension : unit -> int
end

(** {1 Keeper lane gate} *)

module KeeperLaneGate : sig
  val admission_wait_budget_sec_env : string
  val admission_wait_budget_sec_toml_key : string

  (** Total admission budget shared by one submit's submission-lane and
      persistence-lane acquisitions, clamped to (0, 600] seconds. On expiry
      submit fails with [Submit_lane_unavailable] instead of hanging behind a
      stuck durable write (#25398). *)
  val admission_wait_budget_sec : unit -> float
end

(** {1 Keeper turn admission bounds} *)

module KeeperAdmissionBounds : sig
  (** The name the boot store keeps the runtime file's
      [turn.admission_max_events] under. The registry row and {!max_events}
      both read it from here. *)
  val max_events_env_key : string

  (** The runtime file key, [turn.admission_max_events]. Its default is in the
      runtime.toml this build carries. *)
  val max_events_toml_key : string

  (** The range the runtime file's value is accepted in. The registry row
      reads it, so the loader and {!max_events} cannot disagree on the range. *)
  val max_events_floor : int
  val max_events_ceiling : int

  (** Maximum durable queue selections admitted into one turn, in [1, 256].
      Default 32. Selections past this bound stay pending for a later turn
      (#29365).

      In a server the runtime file is its only input: the loader declares
      {!max_events_env_key} file-owned before any turn runs and refuses a value
      outside the range, so the clamp changes nothing there. A process that
      never ran the loader still reads the environment variable of that name,
      and the clamp keeps what it returns inside the range. *)
  val max_events : unit -> int
end

(** {1 Slack guest walks} *)

(** What a guest walk carries and how many run at once (RFC
    a-keeper-answers-its-slack-guests §3.5, §3.6). Each value comes from the
    runtime file alone: the [*_env_key] names are the keys the boot store
    keeps the file's values under. *)
module KeeperSlackGuests : sig
  val history_exchanges_env_key : string
  val history_exchanges_toml_key : string
  val history_bytes_env_key : string
  val history_bytes_toml_key : string
  val max_concurrent_walks_env_key : string
  val max_concurrent_walks_toml_key : string

  (** The smallest value each of the three takes. The registry rows read it,
      so the loader and the readers cannot disagree on the range. *)
  val value_floor : int

  (** How many of a guest conversation's newest exchanges one guest walk
      receives, at least {!value_floor}. An exchange is a guest's message
      with the Keeper's answer, so the walk receives up to twice as many
      messages. *)
  val history_exchanges : unit -> int

  (** How many bytes of a guest conversation's newest exchanges one guest
      walk receives, counted as the rows on disk, at least {!value_floor}. A
      guest walk keeps no session, so an input over the provider's limit is
      refused instead of compacted. *)
  val history_bytes : unit -> int

  (** How many guest walks run at once in this server, at least
      {!value_floor}. *)
  val max_concurrent_walks : unit -> int
end

(** {1 Patch walks} *)

(** How many patch walks run at once and how long their answers stay (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.4, §3.5). Each value comes from
    the runtime file alone: the [*_env_key] names are the keys the boot store
    keeps the file's values under. *)
module KeeperPatchWalks : sig
  val max_concurrent_env_key : string
  val max_concurrent_toml_key : string
  val answer_retention_days_env_key : string
  val answer_retention_days_toml_key : string

  (** The smallest value each of the two takes. The registry rows read it,
      so the loader and the readers cannot disagree on the range. *)
  val value_floor : int

  (** How many patch walks run at once in this server, at least
      {!value_floor}. One more waits; it does not fail. *)
  val max_concurrent : unit -> int

  (** How many days a walk's stored answer is kept, at least
      {!value_floor}. *)
  val answer_retention_days : unit -> int
end

(** The time limits of a walk on a Codex runtime and of the measurement that
    admits one (RFC a-walk-runs-on-a-runtime-that-asks-first §4.2, §4.4).
    Each value comes from the runtime file alone: the [*_store_name] names
    are the keys the boot store keeps the file's values under. The [exec]
    global names of the same table are a list and are read with the runtime
    configuration ({!Runtime_toml_codex_walks}). *)
module KeeperCodexWalks : sig
  val measure_turn_timeout_store_name : string
  val measure_turn_timeout_toml_key : string
  val hook_timeout_store_name : string
  val hook_timeout_toml_key : string
  val measure_unanswered_hook_timeout_store_name : string
  val measure_unanswered_hook_timeout_toml_key : string

  (** The smallest value each of the three takes. The registry rows read it,
      so the loader and the readers cannot disagree on the range. *)
  val value_floor : int

  (** Seconds one turn of the measurement may take, at least {!value_floor}. *)
  val measure_turn_timeout_sec : unit -> int

  (** Seconds Codex waits for the walk hook before it refuses the tool call,
      at least {!value_floor}. A measuring turn and a walk give the hook the
      same wait. *)
  val hook_timeout_sec : unit -> int

  (** The same wait in the measuring turn whose hook never answers, at least
      {!value_floor}. *)
  val measure_unanswered_hook_timeout_sec : unit -> int
end

(** {1 Keeper generated media} *)

module KeeperGeneratedMedia : sig
  val max_bytes_env : string
  val max_bytes_toml_key : string

  (** Raw generated-media byte budget for the durable store, clamped to
      [1, 50 MiB]. *)
  val max_bytes : unit -> int
end

(** {1 Work-as-Heartbeat (Phase 1)} *)

module WorkAsHeartbeat : sig
  val enabled_env : string
  val enabled_toml_key : string

  val enabled : unit -> bool
  (** The default is in the runtime.toml this build carries
      ({!Shipped_runtime_toml}). *)
end

(** {1 Keeper keepalive loop} *)

module KeeperKeepalive : sig
  val interval_sec_env : string
  val interval_sec_toml_key : string
  val interval_sec : unit -> int
  val stall_retry_interval_sec_env : string
  val stall_retry_interval_sec_toml_key : string
  val stall_retry_max_env : string
  val stall_retry_max_toml_key : string

  val stall_retry_interval_sec : unit -> float
  (** Seconds a Keeper waits after a turn failed on a silent stream or a
      dropped connection, before its input runs again from the start; a chat
      operation that saved no tool result waits the same time. Above 0, else
      {!Env_config_core.Config_error}. Setting: runtime.toml
      [turn.stall_retry_interval_sec]; the default is the runtime.toml this
      build carries. *)

  val stall_retry_max : unit -> int
  (** Times a stalled turn runs its input again at that gap: heartbeat turns
      in a row, a chat operation in total. 0 keeps the plain cadence and ends
      a stalled chat operation as failed. Setting: runtime.toml [turn.stall_retry_max]; the default is
      the runtime.toml this build carries. *)

  val sleep_chunk_sec_env : string
  val sleep_chunk_sec_toml_key : string
  val sleep_chunk_sec : unit -> float

  val rate_limit_backoff_floor_sec : float
  (** How long a path rests after a provider throttle ([429], capacity, or a
      transient class) that stated no usable [Retry-After] (absent, zero,
      negative, infinite, NaN): the signal is real even without a duration
      (RFC-provider-path-rest §3.3). Also the lower clamp of
      {!rate_limit_backoff_cap_sec}. Fixed at [60.0]; not a setting. *)

  val rate_limit_backoff_cap_sec_env : string
  val rate_limit_backoff_cap_sec_toml_key : string

  val rate_limit_backoff_cap_sec : unit -> float
  (** Fallback rest for a hard quota that stated no usable end, and the
      upper bound of other unhinted rests (RFC-provider-path-rest §3.3).
      Usable provider Retry-After hints are preserved even above this value.
      The setting is clamped to [{!rate_limit_backoff_floor_sec}, 3600.0];
      the default is in the runtime.toml this build carries
      ({!Shipped_runtime_toml}). A keeper waits for a rest only when the path
      it would send next is resting. *)
  val stream_idle_failsafe_floor_sec : float
  (** Resolved runtime fallback used only when the explicit idle timeout is
      absent. Kept here so runtime execution and operator projection share one
      value. *)


  (** Env names of the four turn budgets. The readers below, the resolved
      layer's source attribution and the suites that declare a budget use
      these, never a re-spelled literal; the settings panel's projector
      still names them as literals. *)

  val stream_idle_timeout_env_key : string
  val first_event_timeout_env_key : string
  val body_timeout_env_key : string
  val body_timeout_toml_key : string
  val provider_call_deadline_env_key : string

  val stream_idle_timeout_sec : unit -> float option
  (** Explicit streaming-provider idle-gap timeout as the operator wrote it.
      [None] means no explicit value (the resolved layer substitutes
      {!stream_idle_failsafe_floor_sec}); MASC does not infer a
      timeout from provider/model kind. A configured value must be finite,
      strictly positive and at most {!provider_call_deadline_max_sec}: a
      budget longer than the longest no-progress threshold could never be
      allowed by any threshold, so it is refused where it is read rather
      than at every boot by the freeze rule. Otherwise configuration loading
      raises {!Env_config_core.Config_error}. *)

  val first_event_failsafe_floor_sec : float
  (** Resolved runtime fallback used only when the explicit first-event
      timeout is absent. Kept beside {!stream_idle_failsafe_floor_sec} so
      runtime execution and operator projection share one value. *)

  val first_event_timeout_sec : unit -> float option
  (** Explicit streaming-provider first-event (TTFT/prefill) timeout. Bounds
      only the wait for the provider's first token-bearing event (an opening
      frame such as Responses [response.created] does not end it);
      {!stream_idle_timeout_sec} bounds inter-line gaps after it
      (RFC-AC-037). [None] means no explicit
      value (the resolved layer substitutes the fail-safe floor). A configured
      value must be finite, strictly positive and at most
      {!provider_call_deadline_max_sec}, as for {!stream_idle_timeout_sec},
      or configuration loading raises {!Env_config_core.Config_error}. *)

  val body_timeout_min_sec : float
  val body_timeout_max_sec : float
  (** The declared range of {!body_timeout_sec_override}, in seconds. The
      settings registry projects and validates against these; the reader
      refuses a value outside them. *)

  val body_timeout_sec_override : unit -> float option
  (** Total HTTP body-consumption deadline for non-streaming AGENT_CORE
      completion calls, read on every call from the environment or runtime.toml
      [heartbeat.body_timeout_sec] (process env wins). [None] (unset) leaves the
      runtime builder wire untouched. [Some s] forwards to
      [Agent.options.body_timeout_s]: it bounds a non-streaming completion's
      round trip, and the count-tokens measurement an exact-fit binding makes
      before either kind of completion. A streaming completion itself is bounded
      by {!first_event_timeout_sec} and {!stream_idle_timeout_sec} (the
      operator's values or their floors) and by the attempt watchdog. A declared
      value that is not a finite positive number of seconds within the declared
      range raises {!Env_config_core.Config_error}.

      Setting: runtime.toml [heartbeat.body_timeout_sec].
      Env: [MASC_KEEPER_BODY_TIMEOUT_SEC]. *)

  val provider_call_deadline_failsafe_floor_sec : float
  (** Resolved runtime fallback for the provider-call no-progress threshold
      when runtime.toml declares none. Kept beside the two
      stream floors so runtime execution and operator projection share one
      value. *)

  val provider_call_deadline_min_sec : float
  val provider_call_deadline_max_sec : float
  (** The declared range of {!provider_call_deadline_sec_override}, in
      seconds. The settings registry projects and validates against these;
      the reader refuses a value outside them. *)

  type stream_budget = First_event | Idle_gap

  val stream_budget_exceeding_watchdog :
    first_event:float option -> idle_gap:float option -> watchdog:float ->
    (stream_budget * float) option
  (** The first explicit stream budget the watchdog would interrupt, and the
      minimum watchdog timeout that covers both explicit budgets. *)

  val provider_call_deadline_sec_override : unit -> float option
  (** The keeper's no-progress threshold for a provider call attempt
      (#27349, #28417), read on every call (from the runtime.toml boot
      override). [None] (unset) means no explicit value; the resolved layer
      substitutes {!provider_call_deadline_failsafe_floor_sec}. A declared
      value that is not a finite positive number of seconds within the
      declared range raises {!Env_config_core.Config_error}.

      Setting: runtime.toml [turn.provider_call_deadline_sec]. *)

  type turn_tick =
    | Off
    | Every of float
  (** When an [At_tick] input wakes its Keeper: at once, or at that Keeper's
      next tick boundary [n * seconds + offset(keeper)]. [Off] is its own
      shape and is not written as 0 or as a blank value. *)

  val turn_tick_of_string : string -> (turn_tick, string) result
  (** [off] or a finite positive number of seconds in decimal spelling. Hex
      digits, underscores, [nan] and [inf] are refused. Anything else is an
      [Error]; the text names what was expected and leaves the key to the
      reader. *)

  val turn_tick_to_string : turn_tick -> string
  (** The text [turn_tick_of_string] reads back to the same value. *)

  val turn_tick_sec_env : string
  (** The boot store's name for the setting. The process environment is not
      read for it. *)

  val turn_tick_sec_toml_key : string

  val turn_tick_sec : unit -> (turn_tick, string) result
  (** The workspace's runtime.toml, else the runtime.toml this build carries.
      Only the boot store is read. Blank is unset. A value that is neither
      shape is an [Error] naming the key, never the build's value.

      Setting: runtime.toml [heartbeat.turn_tick_sec]. Shipped: [300]. *)

end

(** {1 Proactive generation} *)

module KeeperProactive : sig
  val stage_timing_ring_size_env : string
  val stage_timing_ring_size_toml_key : string
  val stage_timing_ring_size : unit -> int
end

(** {1 Peer artifact handoff} *)

module KeeperPeerArtifact : sig
  val max_bytes_env : string
  val max_bytes_toml_key : string
  val max_bytes : unit -> int
end
