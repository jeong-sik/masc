(** Env_config_keeper — keeper runtime parameters from environment.

    {!Keeper_runtime_setting_registry} is the public inventory. Only settings
    classified there with a TOML key ([Toml_only], [Toml_and_env]) can be
    declared in [<resolved config root>/runtime.toml]; the remainder are
    explicitly [Env_only]. The TOML loader ({!Keeper_runtime_config.load_and_apply}) runs
    at server startup and records unset values in the process-local boot
    override store. TOML-backed accessors read that store when called, after
    startup has loaded the document; module initialization precedes that load.

    Precedence: process env > TOML > default. A row that names a key in the
    runtime.toml this build carries ({!Shipped_runtime_toml}) takes its
    default from that file; the rest still use a literal below (#57307). A
    setting classified [Toml_only] has no process-env step.

    See [docs/ENV-CONTRACT.md] for the environment contract. *)

open Env_config_core

(** {1 Keeper Bootstrap Configuration} *)

module KeeperBootstrap = struct
  let enabled_env = "MASC_KEEPER_AUTONOMOUS_ENABLED"
  let enabled_toml_key = "autonomous.enabled"

  (** [MASC_KEEPER_AUTONOMOUS_ENABLED]: the global switch for automatic
      Keeper startup and spontaneous (autonomous/proactive) turns. *)
  let enabled () = get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env

  let keeper_listener_retry_interval_sec_env =
    "MASC_KEEPER_BOOTSTRAP_LISTENER_RETRY_INTERVAL_SEC"
  ;;

  let keeper_listener_retry_interval_sec_toml_key =
    "bootstrap.listener_retry_interval_sec"
  ;;

  (** Polling interval (seconds) for the keeper-lifecycle listener
      retry loop in [server_bootstrap_loops.ml]. After a listener
      iteration raises (non-cancellation) the loop sleeps for this
      interval before retrying — keeping the spinning under control
      when an upstream subsystem is briefly down. At least 0.05. The
      default is in the runtime.toml this build carries, under
      [[bootstrap]]. *)
  let keeper_listener_retry_interval_sec () =
    Float.max
      0.05
      (get_float
         ~default:(Shipped_runtime_toml.float keeper_listener_retry_interval_sec_toml_key)
         keeper_listener_retry_interval_sec_env)
  ;;
end

(** {1 Keeper Reactive Configuration} *)

module KeeperReactive = struct
  let enabled_env = "MASC_KEEPER_REACTIVE_ENABLED"
  let enabled_toml_key = "reactive.enabled"

  (** Global kill-switch for reactive keeper turns. The autonomous
      counterpart is {!KeeperBootstrap.enabled}. *)
  let enabled () = get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env
end

module KeeperWikiContents = struct
  (** Whether each Keeper turn carries the wiki table of contents; off, the
      turn neither lists the wiki nor carries the paragraph. *)
  let enabled_env_key = "MASC_KEEPER_WIKI_CONTENTS_ENABLED"
  let enabled_toml_key = "wiki_contents.enabled"
  let enabled () = get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env_key
end

(** {1 Keeper Turn Configuration} *)

(* The boot layer (the workspace's runtime.toml, else the one this build
   carries) under the [keeper.turn.*] Runtime_params in [Keeper_config]: each
   param's default thunk and validation bounds are these, and the operator
   settings projection reads the same readers. *)
module KeeperTurn = struct
  let batch_limit_env = "MASC_KEEPER_BATCH_LIMIT"
  let batch_limit_toml_key = "turn.batch_limit"
  let batch_limit_min = 10
  let batch_limit_max = 2000

  let batch_limit () =
    get_int_clamped
      ~default:(Shipped_runtime_toml.int batch_limit_toml_key)
      ~min_v:batch_limit_min
      ~max_v:batch_limit_max
      batch_limit_env
  ;;

  let temperature_env = "MASC_KEEPER_UNIFIED_TEMP"
  let temperature_toml_key = "turn.temperature"
  let temperature_min = 0.0
  let temperature_max = 2.0

  let temperature () =
    get_float_clamped
      ~default:(Shipped_runtime_toml.float temperature_toml_key)
      ~min_v:temperature_min
      ~max_v:temperature_max
      temperature_env
  ;;

  (* Unset (or blank) is [None]: no thinking request is sent and the selected
     runtime keeps its provider default. *)
  let enable_thinking () =
    let env_name = "MASC_KEEPER_ENABLE_THINKING" in
    match resolve_value env_name with
    | Unset -> None
    | From_toml (Config_boot_overrides.Bool b) -> Some b
    | From_toml (Config_boot_overrides.String raw) | From_env raw ->
      if String.trim raw = "" then None else Some (get_bool ~default:false env_name)
    | From_toml (Config_boot_overrides.Int _ | Config_boot_overrides.Float _) ->
      Some (get_bool ~default:false env_name)
  ;;

  let compaction_anchor_max_bytes_env = "MASC_KEEPER_COMPACTION_ANCHOR_MAX_BYTES"
  let compaction_anchor_max_bytes_toml_key = "turn.compaction_anchor_max_bytes"

  (* The default is in the runtime.toml this build carries, under [turn]. *)
  let compaction_anchor_max_bytes () =
    let value =
      get_int
        ~default:(Shipped_runtime_toml.int compaction_anchor_max_bytes_toml_key)
        compaction_anchor_max_bytes_env
    in
    if value > 0
    then value
    else
      raise
        (Env_config_core.Config_error
           (compaction_anchor_max_bytes_env ^ " must be a positive integer"))
  ;;
end

(** {1 Keeper Metrics Rotation Configuration} *)

module KeeperMetrics = struct
  let max_file_bytes_env = "MASC_KEEPER_METRICS_MAX_BYTES"
  let max_file_bytes_toml_key = "metrics.max_bytes"
  let max_rotated_files_env = "MASC_KEEPER_METRICS_MAX_ROTATED"
  let max_rotated_files_toml_key = "metrics.max_rotated"
  let store_max_bytes_env = "MASC_KEEPER_METRICS_STORE_MAX_BYTES"
  let store_max_bytes_toml_key = "metrics.store_max_bytes"

  (** Auxiliary Keeper JSONL logs: maximum file size before rotation.
      Date-sharded metrics use a separate Dated_jsonl store. The defaults of
      this module are in the runtime.toml this build carries, under
      [[metrics]]. *)
  let max_file_bytes () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int max_file_bytes_toml_key)
      max_file_bytes_env

  (** Zero discards old versions at rotation; max_bytes=0 disables rotation. *)
  let max_rotated_files_min = 0
  let max_rotated_files () =
    Int.max max_rotated_files_min
      (get_int_nonneg
         ~default:(Shipped_runtime_toml.int max_rotated_files_toml_key)
         max_rotated_files_env)

  let store_max_bytes () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int store_max_bytes_toml_key)
      store_max_bytes_env
end

(** {1 Keeper Wire Capture Configuration} *)

module KeeperWireCapture = struct
  let clamp_int ~min_value ~max_value value =
    max min_value (min max_value value)
  ;;

  let enabled_env = "MASC_KEEPER_WIRE_CAPTURE"
  let enabled_toml_key = "wire_capture.enabled"

  (** Master switch for diagnostic MASC->AGENT_CORE wire capture.
      @category Policies @ops_class operator *)
  let enabled () = get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env

  let retention_days_env = "MASC_KEEPER_WIRE_CAPTURE_RETENTION_DAYS"
  let retention_days_toml_key = "wire_capture.retention_days"
  let retention_days_ceiling = 30
  let max_bytes_env = "MASC_KEEPER_WIRE_CAPTURE_MAX_BYTES"
  let max_bytes_toml_key = "wire_capture.max_bytes"
  let max_bytes_ceiling = 1024 * 1024 * 1024

  (** Maximum age for [<masc_root>/wire-capture] day files retained by the
      diagnostic MASC->AGENT_CORE wire-capture harness. Range: [1, 30] days.
      The default is in the runtime.toml this build carries, under
      [[wire_capture]].

      @category Policies @ops_class operator *)
  let retention_days () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int retention_days_toml_key)
      retention_days_env
    |> clamp_int ~min_value:1 ~max_value:retention_days_ceiling
  ;;

  (** Maximum bytes for the active [<masc_root>/wire-capture/YYYY-MM/DD.jsonl]
      file and maximum total bytes retained below [<masc_root>/wire-capture]
      after opportunistic completed-day cleanup. Range: [1, 1024] MiB. The
      default is in the runtime.toml this build carries, under
      [[wire_capture]].

      @category Policies @ops_class operator *)
  let max_bytes () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int max_bytes_toml_key) max_bytes_env
    |> clamp_int ~min_value:1 ~max_value:max_bytes_ceiling
  ;;
end

(** {1 Keeper Supervisor Configuration} *)

module KeeperSupervisor = Env_config_keeper_supervisor

(** {1 Keeper Poll Intervals}

    Drain / poll cadences for keeper background fibers that have no
    natural event signal — they have to wake up periodically and check.
    Previously hardcoded as inline literals in the fiber loop body,
    making them invisible to the operator and impossible to tune
    without a rebuild. Operator-tunable cadence is a load-bearing
    config knob in production, not an implementation detail.

    The drain interval is [Toml_only] in {!Keeper_runtime_setting_registry}:
    runtime.toml sets it, and its default is in the runtime.toml this build
    carries. *)

module KeeperPollIntervals = struct
  let crash_persistence_drain_sec_env = "MASC_KEEPER_CRASH_PERSIST_DRAIN_INTERVAL_SEC"
  let crash_persistence_drain_sec_toml_key = "turn.crash_persist_drain_interval_sec"

  (** Crash persistence drain fiber wake interval in seconds.

      Drain fiber batches in-memory crash events and persists them
      to the dated jsonl store. Lower values reduce write batching
      (more, smaller writes); higher values risk losing the
      in-memory tail on a hard kill. A switch that closes writes
      whatever is still queued, so no record is lost to an orderly
      shutdown -- a larger value only means more of them are written
      then. Must be >= 0.1. The default is in the runtime.toml this build
      carries, under [[turn]]. {!Keeper_crash_persistence} reads it on every
      wake. *)
  let crash_persistence_drain_sec () =
    Float.max
      0.1
      (get_float
         ~default:(Shipped_runtime_toml.float crash_persistence_drain_sec_toml_key)
         crash_persistence_drain_sec_env)
  ;;
end

(** {1 Autonomous turn configuration} *)

module KeeperAutonomous = struct
  (** Upper bound on the wake prompt, in bytes.

      This value is not a system prompt: it is appended to the durable
      checkpoint as the user turn of every autonomous cycle, so its cost is
      paid again on each subsequent turn that replays the history. A long
      operator string therefore consumes prompt budget permanently rather
      than once, which is why the bound is enforced where the value is read
      instead of being left to the operator's judgement. *)
  let max_wake_prompt_bytes = 2048

  let wake_prompt_toml_key = "autonomous.wake_prompt"

  (** Contract for the fleet value. [Error] carries an operator-facing
      reason; blank is rejected rather than folded into the default, so
      "unset" and "set to nothing" stay distinguishable. *)
  let validate_wake_prompt raw =
    let trimmed = String.trim raw in
    if String.equal trimmed ""
    then Error "autonomous wake prompt must not be blank"
    else if String.length trimmed > max_wake_prompt_bytes
    then
      Error
        (Printf.sprintf
           "autonomous wake prompt is %d bytes, over the %d-byte bound (it is \
            appended to the durable checkpoint on every autonomous turn)"
           (String.length trimmed)
           max_wake_prompt_bytes)
    else Ok trimmed
  ;;

  (** The wording used when neither the fleet nor a keeper configures one.

      Read from the binary, not from [<config-root>/prompts]. That managed
      copy is distribution state for inspection; [Managed_asset_sync]
      converges it onto the embedded tree on boot. Fleet customization uses
      the runtime setting [autonomous.wake_prompt], not
      [prompt_overrides.json].

      This binding runs before startup asset sync, so reading the managed
      copy here would also fail on the first boot containing a new asset. *)
  let default_wake_prompt =
    let asset = "prompts/keeper.autonomous.wake.txt" in
    match Embedded_config.read asset with
    | None ->
      (* The crunch tree is the repository's own [config/], so a missing key
         means the binary was built without the asset. Nothing at runtime can
         supply it. *)
      raise
        (Env_config_core.Config_error
           ("autonomous wake prompt is not embedded in this binary: " ^ asset))
    | Some contents ->
      (match validate_wake_prompt (String.trim contents) with
       | Ok prompt -> prompt
       | Error detail ->
         raise
           (Env_config_core.Config_error
              (Printf.sprintf "invalid embedded autonomous wake prompt %s: %s" asset detail)))
  ;;

  (** Fleet-wide wake prompt, or [None] when unset. Read as a function: the
      value is steerable through the boot override store, and a keeper process
      outlives module-load time. *)
  let wake_prompt_opt () =
    match Env_config_core.raw_value_opt "MASC_KEEPER_AUTONOMOUS_WAKE_PROMPT" with
    | None -> None
    | Some raw ->
      (match validate_wake_prompt raw with
       | Ok value -> Some value
       | Error reason ->
         raise
           (Env_config_core.Config_error
              (Printf.sprintf "%s: %s" wake_prompt_toml_key reason)))
  ;;

  (** Fleet value else the literal default. This is what a keeper that states
      no override of its own is woken with, and what the operator settings
      projection reports. *)
  let wake_prompt () = Option.value (wake_prompt_opt ()) ~default:default_wake_prompt
end

(** {1 Keeper Runtime Configuration} *)

module KeeperRuntime = struct
  let debug_env = "MASC_KEEPER_DEBUG"
  let debug_toml_key = "debug.enabled"

  (** Enable keeper debug logging. *)
  let debug () = get_bool ~default:(Shipped_runtime_toml.bool debug_toml_key) debug_env

  let snapshot_sec_env = "MASC_KEEPER_SNAPSHOT_SEC"
  let snapshot_sec_toml_key = "heartbeat.snapshot_sec"

  (** Keeper keepalive snapshot interval, clamped to [15, 3600]. The default
      is in the runtime.toml this build carries, under [[heartbeat]]. *)
  let snapshot_sec () =
    get_int ~default:(Shipped_runtime_toml.int snapshot_sec_toml_key) snapshot_sec_env
    |> min 3600
    |> max 15
  ;;
end

(** {1 Keeper Memory OS Configuration}

    The recall and Librarian switches and the facts threshold are [Toml_only]:
    runtime.toml sets them, and their defaults are in the runtime.toml this
    build carries. Readers are functions, not module-load constants, because the
    boot load stores the file's values after module initialization. A process
    that never runs the boot load, such as a test executable, still reads them
    from the environment. *)

module KeeperMemoryOs = struct
  type librarian_config_state =
    | Enabled
    | Disabled
    | Invalid

  (* Env-key SSOT: config-introspection and tests reference these constants
     instead of re-spelling the literals, so a knob rename breaks compilation
     instead of silently drifting into a phantom registry entry. *)
  let recall_env_key = "MASC_KEEPER_MEMORY_OS_RECALL"
  let recall_toml_key = "memory_os.recall"
  let librarian_env_key = "MASC_KEEPER_MEMORY_OS_LIBRARIAN"
  let librarian_toml_key = "memory_os.librarian"
  let facts_max_bytes_env_key = "MASC_KEEPER_MEMORY_OS_FACTS_MAX_BYTES"
  let facts_max_bytes_toml_key = "memory_os.facts_max_bytes"

  let positive_count name ~default =
    let check value =
      if value > 0 then value
      else raise (Env_config_core.Config_error (name ^ " must be a positive integer"))
    in
    match Env_config_core.resolve_value name with
    | Env_config_core.Unset -> default
    | Env_config_core.From_toml (Config_boot_overrides.Int value) -> check value
    | Env_config_core.From_toml (Config_boot_overrides.String raw)
    | Env_config_core.From_env raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then default
      else
        (match int_of_string_opt trimmed with
         | Some value -> check value
         | None ->
           raise (Env_config_core.Config_error (name ^ " must be a positive integer")))
    | Env_config_core.From_toml (Config_boot_overrides.Bool _ | Config_boot_overrides.Float _) ->
      raise (Env_config_core.Config_error (name ^ " must be a positive integer"))
  ;;

  (* The default is in the runtime.toml this build carries, under
     [memory_os], with the measurement it was chosen from. *)
  let facts_max_bytes () =
    positive_count
      facts_max_bytes_env_key
      ~default:(Shipped_runtime_toml.int facts_max_bytes_toml_key)
  ;;

  let get_bool_logged name ~default =
    Env_config_memory.get_bool_logged name ~default
  ;;

  (* The default is in the runtime.toml this build carries, under
     [memory_os]. *)
  let librarian_default_state () =
    if Shipped_runtime_toml.bool librarian_toml_key then Enabled else Disabled
  ;;

  let librarian_config_state () =
    match Env_config_core.resolve_value librarian_env_key with
    | Env_config_core.Unset -> librarian_default_state ()
    | Env_config_core.From_toml (Config_boot_overrides.Bool true) -> Enabled
    | Env_config_core.From_toml (Config_boot_overrides.Bool false) -> Disabled
    | Env_config_core.From_toml (Config_boot_overrides.String raw)
    | Env_config_core.From_env raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then librarian_default_state ()
      else
        (match Env_config_memory.parse_bool_token trimmed with
         | Some true -> Enabled
         | Some false -> Disabled
         | None -> Invalid)
    | Env_config_core.From_toml (Config_boot_overrides.Int _ | Config_boot_overrides.Float _) ->
      Invalid
  ;;

  (** Memory OS recall prompt injection kill switch. Its default is in the
      runtime.toml this build carries; an invalid value raises
      [Env_config_core.Config_error] so malformed operator input is refused
      outright instead of silently leaving the kill switch at a value
      nobody chose.
      @category Policies
      @ops_class operator *)
  let recall_enabled () =
    get_bool_logged recall_env_key
      ~default:(Shipped_runtime_toml.bool recall_toml_key)
  ;;
end

(** {1 Keeper Vision Tool Configuration} *)

module KeeperVision = struct
  let clamp_int ~min_value ~max_value value =
    max min_value (min max_value value)
  ;;

  let clamp_float ~min_value ~max_value value =
    Float.max min_value (Float.min max_value value)
  ;;

  let max_image_bytes_env = "MASC_KEEPER_VISION_MAX_IMAGE_BYTES"
  let max_image_bytes_toml_key = "vision.max_image_bytes"
  let max_image_bytes_ceiling = 10 * 1024 * 1024
  let candidate_backoff_base_sec_env = "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC"
  let candidate_backoff_base_sec_toml_key = "vision.candidate_backoff_base_sec"
  let candidate_backoff_base_sec_ceiling = 5.0
  let candidate_backoff_max_sec_env = "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_MAX_SEC"
  let candidate_backoff_max_sec_toml_key = "vision.candidate_backoff_max_sec"
  let candidate_backoff_max_sec_ceiling = 30.0

  (** Maximum raw image bytes accepted by the one-shot vision tool before
      provider-message construction. Range: [1, 10 MiB], so base64 expansion
      still stays below the default HTTP body cap with headroom. The default
      is in the runtime.toml this build carries, under [[vision]].

      @category Policies @ops_class operator *)
  let max_image_bytes () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int max_image_bytes_toml_key)
      max_image_bytes_env
    |> clamp_int ~min_value:1 ~max_value:max_image_bytes_ceiling
  ;;

  let max_output_tokens_env = "MASC_KEEPER_VISION_MAX_OUTPUT_TOKENS"
  let max_output_tokens_toml_key = "vision.max_output_tokens"
  let max_output_tokens_floor = 4096
  let max_output_tokens_ceiling = 128 * 1024

  (** Maximum output tokens for the one-shot vision sub-call. On the
      OpenAI-compatible /v1 endpoint the vision runtimes use, this single budget is
      shared by the model's reasoning phase and the visible answer, so a cap that
      only fits the answer lets reasoning drain it and truncate the reply
      mid-JSON (2026-08-27 MiniMax M3 finding). The budget is a ceiling billed
      only for tokens generated, not a target, so raising it costs nothing on a
      normal reply. Range: [4096, 131072], the ceiling being M3's declared
      output limit. The default is in the runtime.toml this build carries,
      under [[vision]].

      @category Policies @ops_class operator *)
  let max_output_tokens () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int max_output_tokens_toml_key)
      max_output_tokens_env
    |> clamp_int ~min_value:max_output_tokens_floor ~max_value:max_output_tokens_ceiling
  ;;

  (** Base delay before trying the next vision runtime after a failed provider
      attempt. Range: [0, 5] seconds; 0 disables inter-candidate delay. The
      default is in the runtime.toml this build carries, under [[vision]]; it
      is small, so failover does not spin and the tool stays responsive.

      @category Timeouts @ops_class operator *)
  let candidate_backoff_base_sec () =
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float candidate_backoff_base_sec_toml_key)
      candidate_backoff_base_sec_env
    |> clamp_float ~min_value:0.0 ~max_value:candidate_backoff_base_sec_ceiling
  ;;

  (** Upper bound for the per-candidate vision failover delay. Range: [base, 30]
      seconds, so a typo cannot exceed the tool's cumulative deadline policy.
      The default is in the runtime.toml this build carries, under [[vision]].

      @category Timeouts @ops_class operator *)
  let candidate_backoff_max_sec () =
    let base = candidate_backoff_base_sec () in
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float candidate_backoff_max_sec_toml_key)
      candidate_backoff_max_sec_env
    |> clamp_float ~min_value:0.0 ~max_value:candidate_backoff_max_sec_ceiling
    |> Float.max base
  ;;

  let max_dimension_env = "MASC_KEEPER_VISION_MAX_DIMENSION"
  let max_dimension_toml_key = "vision.max_dimension"
  let max_dimension_floor = 256
  let max_dimension_ceiling = 8192

  (** Maximum image dimension (longest edge) before downscaling. Range:
      [256, 8192]. The default is in the runtime.toml this build carries,
      under [[vision]].

      @category Policies @ops_class operator *)
  let max_dimension () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int max_dimension_toml_key)
      max_dimension_env
    |> clamp_int ~min_value:max_dimension_floor ~max_value:max_dimension_ceiling
  ;;
end

(** {1 Keeper Lane Gate Configuration} *)

module KeeperLaneGate = struct
  let clamp_float ~min_value ~max_value value =
    Float.max min_value (Float.min max_value value)
  ;;

  let admission_wait_budget_sec_env = "MASC_KEEPER_LANE_ADMISSION_WAIT_BUDGET_SEC"
  let admission_wait_budget_sec_toml_key = "turn.lane_admission_wait_budget_sec"
  let admission_wait_budget_sec_ceiling = 600.0

  (** Total admission budget (seconds) shared by the submission-lane and
      persistence-lane acquisitions of one [Keeper_msg_async] submit. While a
      durable write is in progress the lane gate is held; before this bound a
      hung durable write used to leak the lane permanently and every later
      submit for that keeper hung with it (#25398). On expiry the submit fails
      with [Submit_lane_unavailable] instead of waiting. Only submit is
      bounded; status-settlement lane acquisitions stay unbounded so a
      committed write can always settle. Range: (0, 600] seconds. The default
      is in the runtime.toml this build carries, under [[turn]].

      @category Timeouts @ops_class operator *)
  let admission_wait_budget_sec () =
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float admission_wait_budget_sec_toml_key)
      admission_wait_budget_sec_env
    |> clamp_float
         ~min_value:0.001
         ~max_value:admission_wait_budget_sec_ceiling
  ;;
end

(** {1 Keeper Turn Admission Bounds} *)

module KeeperAdmissionBounds = struct
  let clamp_int ~min_value ~max_value value =
    max min_value (min max_value value)
  ;;

  let max_events_env_key = "MASC_KEEPER_ADMISSION_MAX_EVENTS"
  let max_events_toml_key = "turn.admission_max_events"
  let max_events_floor = 1
  let max_events_ceiling = 256

  (** Maximum number of durable queue selections admitted into one turn.
      [ready_batch] used to admit every ready selection in the snapshot, so a
      steady arrival rate became an unbounded backlog even while every Keeper
      stayed alive (#29365). Selections past this bound stay pending for a
      later turn instead of being dropped. Range: [1, 256]. The default is in
      the runtime.toml this build carries, under [[turn]].

      @category Limits @ops_class operator *)
  let max_events () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int max_events_toml_key) max_events_env_key
    |> clamp_int ~min_value:max_events_floor ~max_value:max_events_ceiling
  ;;
end

(** {1 Slack Guest Walks} *)

module KeeperSlackGuests = struct
  let history_exchanges_env_key = "MASC_SLACK_GUESTS_HISTORY_EXCHANGES"
  let history_exchanges_toml_key = "slack_guests.history_exchanges"
  let history_bytes_env_key = "MASC_SLACK_GUESTS_HISTORY_BYTES"
  let history_bytes_toml_key = "slack_guests.history_bytes"
  let max_concurrent_walks_env_key = "MASC_SLACK_GUESTS_MAX_CONCURRENT_WALKS"
  let max_concurrent_walks_toml_key = "slack_guests.max_concurrent_walks"
  let value_floor = 1

  let at_least_floor ~toml_key env_key =
    get_int_nonneg ~default:(Shipped_runtime_toml.int toml_key) env_key |> max value_floor
  ;;

  (** How many of a guest conversation's newest exchanges one guest walk
      receives as its opening messages (RFC a-keeper-answers-its-slack-guests
      §3.5). An exchange is a guest's message with the Keeper's answer, so the
      walk receives up to twice as many messages. At least 1. The default is
      in the runtime.toml this build carries, under [[slack_guests]].

      @category Limits @ops_class operator *)
  let history_exchanges () =
    at_least_floor ~toml_key:history_exchanges_toml_key history_exchanges_env_key
  ;;

  (** How many bytes of a guest conversation's newest exchanges one guest
      walk receives, counted as the rows on disk. At least 1. A guest walk
      keeps no session, so an input over the provider's limit is refused,
      never compacted: counting exchanges alone would let a few long ones
      fail every later message of the thread. The default is in the
      runtime.toml this build carries, under [[slack_guests]].

      @category Limits @ops_class operator *)
  let history_bytes () =
    at_least_floor ~toml_key:history_bytes_toml_key history_bytes_env_key
  ;;

  (** How many guest walks run at once in this server (RFC §3.6). At least 1.
      A guest walk waits for the same account slot as its Keeper's own turns,
      first come first served, so this also bounds how many guest walks an
      owner's turn can find ahead of it. The default is in the runtime.toml
      this build carries, under [[slack_guests]].

      @category Limits @ops_class operator *)
  let max_concurrent_walks () =
    at_least_floor ~toml_key:max_concurrent_walks_toml_key max_concurrent_walks_env_key
  ;;
end

(** {1 Patch Walks} *)

module KeeperPatchWalks = struct
  let max_concurrent_env_key = "MASC_PATCH_WALKS_MAX_CONCURRENT"
  let max_concurrent_toml_key = "patch_walks.max_concurrent"
  let answer_retention_days_env_key = "MASC_PATCH_WALKS_ANSWER_RETENTION_DAYS"
  let answer_retention_days_toml_key = "patch_walks.answer_retention_days"
  let value_floor = 1

  let at_least_floor ~toml_key env_key =
    get_int_nonneg ~default:(Shipped_runtime_toml.int toml_key) env_key |> max value_floor
  ;;

  (** How many patch walks run at once in this server (RFC
      a-patch-cable-runs-a-named-keeper-walk §3.4). At least 1. One more
      waits for a running walk to finish instead of failing. The default is
      in the runtime.toml this build carries, under [[patch_walks]].

      @category Limits @ops_class operator *)
  let max_concurrent () = at_least_floor ~toml_key:max_concurrent_toml_key max_concurrent_env_key

  (** How many days a walk's stored answer is kept (RFC §3.5). At least 1.
      The default is in the runtime.toml this build carries, under
      [[patch_walks]].

      @category Limits @ops_class operator *)
  let answer_retention_days () =
    at_least_floor ~toml_key:answer_retention_days_toml_key answer_retention_days_env_key
  ;;
end

(** {1 Keeper Generated Media Configuration} *)

module KeeperGeneratedMedia = struct
  let clamp_int ~min_value ~max_value value =
    max min_value (min max_value value)
  ;;

  let max_bytes_env = "MASC_KEEPER_GENERATED_MEDIA_MAX_BYTES"
  let max_bytes_toml_key = "generated_media.max_bytes"
  let max_bytes_ceiling = 50 * 1024 * 1024

  (** Maximum raw generated-media bytes accepted by the durable store.
      Range: [1, 50 MiB]. The default is in the runtime.toml this build
      carries, under [[generated_media]].

      @category Policies @ops_class operator *)
  let max_bytes () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int max_bytes_toml_key) max_bytes_env
    |> clamp_int ~min_value:1 ~max_value:max_bytes_ceiling
  ;;
end

(** {1 Work-as-Heartbeat Configuration (Phase 1)} *)

module WorkAsHeartbeat = struct
  (** Master switch. When true, successful Workspace.heartbeat after a
      unified turn counts as presence proof, allowing the next cycle to skip
      the full ensure_keeper_workspace_presence call. *)
  let enabled_env = "MASC_KEEPER_WORK_AS_HEARTBEAT"
  let enabled_toml_key = "heartbeat.work_as_heartbeat"
  let enabled () = get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env
end

(** {1 Keeper Keepalive Loop Constants} *)

module KeeperKeepalive = struct
  let interval_sec_env = "MASC_KEEPER_HEARTBEAT_INTERVAL_SEC"
  let interval_sec_toml_key = "heartbeat.interval_sec"
  let sleep_chunk_sec_env = "MASC_KEEPER_SLEEP_CHUNK_SEC"
  let sleep_chunk_sec_toml_key = "heartbeat.sleep_chunk_sec"

  (** Heartbeat cycle interval in seconds. The default is in the runtime.toml
      this build carries, under [[heartbeat]].
      Every positive operator-selected cadence is preserved exactly. This is
      the foundational timing constant — every keeper cycle (presence,
      snapshot, board scan, turn) runs at this cadence.

      It is a ceiling, not a fixed spacing: a queued stimulus wakes the lane
      inside [sleep_chunk_sec], so a keeper with work runs more often than
      this. Measured 2026-09-03: polisher 289 s and analyst 265 s median
      between turns, a third Keeper 88 s. *)
  let interval_sec () =
    let interval =
      get_int ~default:(Shipped_runtime_toml.int interval_sec_toml_key) interval_sec_env
    in
    if interval > 0 then interval
    else raise (Config_error (interval_sec_env ^ " must be a positive integer"))

  let stall_retry_interval_sec_env = "MASC_KEEPER_STALL_RETRY_INTERVAL_SEC"
  let stall_retry_interval_sec_toml_key = "turn.stall_retry_interval_sec"
  let stall_retry_max_env = "MASC_KEEPER_STALL_RETRY_MAX"
  let stall_retry_max_toml_key = "turn.stall_retry_max"

  (** Seconds between a turn that failed on a silent stream or a dropped
      connection and the run of its pending input from the start. Above 0:
      a zero gap would spin on a dead path. The default is in the runtime.toml
      this build carries, under [[turn]]. *)
  let stall_retry_interval_sec () =
    let seconds =
      get_float
        ~default:(Shipped_runtime_toml.float stall_retry_interval_sec_toml_key)
        stall_retry_interval_sec_env
    in
    if Float.is_finite seconds && Float.compare seconds 0.0 > 0 then seconds
    else
      raise
        (Config_error (stall_retry_interval_sec_env ^ " must be a positive number of seconds"))

  (** Consecutive stalled turns a Keeper runs again at that gap. 0 keeps the
      plain cadence. The default is in the runtime.toml this build carries,
      under [[turn]]. *)
  let stall_retry_max () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int stall_retry_max_toml_key)
      stall_retry_max_env

  (** Interruptible sleep chunk size in seconds: the upper bound on how long a
      keeper's heartbeat sleep takes to notice a wakeup atomic set by an incoming
      stimulus (board/mention/goal/schedule/approval). Smaller = faster wakeup
      response but more CPU polling. Range: [0.1, 10.0]. The default and the
      reason for it are in the runtime.toml this build carries, under
      [[heartbeat]].
      @category Thresholds
      @ops_class operator *)
  let sleep_chunk_sec () =
    get_float_clamped
      ~default:(Shipped_runtime_toml.float sleep_chunk_sec_toml_key)
      ~min_v:0.1
      ~max_v:10.0
      sleep_chunk_sec_env
  ;;

  (* How long a path rests after a throttle that stated no usable
     [Retry-After] (absent, zero, negative, infinite, NaN): a path that keeps answering
     429 is tried once a minute (RFC-provider-path-rest §3.3). The cap's lower
     clamp is this same value, so no configured cap goes below it. Not a
     setting. *)
  let rate_limit_backoff_floor_sec = 60.0

  let rate_limit_backoff_cap_sec_env = "MASC_KEEPER_RATE_LIMIT_BACKOFF_CAP_SEC"
  let rate_limit_backoff_cap_sec_toml_key = "heartbeat.rate_limit_backoff_cap_sec"

  (** Fallback rest for a hard quota that stated no usable end, and the
      upper bound of other unhinted rests (RFC-provider-path-rest §3.3).
      Usable provider [Retry-After] hints are preserved even above this value.
      A keeper waits only while the path it
      would send next rests; a rate-limit or quota wait serves queued stimuli
      when it ends (#34653), a capacity wait still wakes within
      [sleep_chunk_sec]. Range: [[rate_limit_backoff_floor_sec], 3600.0].
      The default is in the runtime.toml this build carries, under
      [[heartbeat]].
      @category Thresholds
      @ops_class operator *)
  let rate_limit_backoff_cap_sec () =
    get_float_clamped
      ~default:(Shipped_runtime_toml.float rate_limit_backoff_cap_sec_toml_key)
      ~min_v:rate_limit_backoff_floor_sec
      ~max_v:3600.0
      rate_limit_backoff_cap_sec_env
  ;;

  let parse_timeout_seconds raw =
    match Float.of_string_opt (String.trim raw) with
    | Some seconds when Float.is_finite seconds && Float.compare seconds 0.0 > 0 ->
      Ok seconds
    | Some _ | None ->
      Error "expected a finite, positive number of seconds"
  ;;

  (* The value of a declared timeout setting, read now. Unset is [None]; a
     declared value that is not a finite positive number of seconds is an
     operator configuration error, never a fallback: an unparsable string
     read as unset would switch a deadline off, and NaN would pass every
     comparison against it. *)
  let refuse_declared_timeout env_key raw detail =
    raise
      (Env_config_core.Config_error
         (Printf.sprintf "invalid %s=%S (%s)" env_key raw detail))
  ;;

  (* The seconds a declared timeout setting names, with the text the
     operator wrote: every refusal quotes that text, never a rendering of
     the parsed number, so "29.9999999" is refused as itself and not as
     "30". *)
  let declared_timeout_seconds_with_raw env_key =
    match Env_config_core.raw_value_opt env_key with
    | None -> None
    | Some raw ->
      (match parse_timeout_seconds raw with
       | Ok seconds -> Some (raw, seconds)
       | Error detail -> refuse_declared_timeout env_key raw detail)
  ;;

  (* [declared_timeout_seconds_with_raw] for a setting with a declared range: a value
     outside it is refused the way an unparsable one is, and the way the
     runtime.toml validator refuses it, instead of being moved to the nearest
     bound behind the operator's back. *)
  let declared_timeout_seconds_within ~min_sec ~max_sec env_key =
    match declared_timeout_seconds_with_raw env_key with
    | None -> None
    | Some (raw, seconds) ->
      if Float.compare seconds min_sec < 0 || Float.compare seconds max_sec > 0
      then
        refuse_declared_timeout
          env_key
          raw
          (Printf.sprintf "expected a value within [%g, %g] seconds" min_sec max_sec)
      else Some seconds
  ;;

  (* The declared range of the provider-call no-progress threshold, ahead of
     the two stream budgets because their own ceiling is its upper bound: a
     budget no threshold can cover is refused where it is read, instead of
     at every boot by the freeze rule with advice the range then rejects. *)
  let provider_call_deadline_min_sec = 30.0
  let provider_call_deadline_max_sec = 3600.0

  let declared_stream_budget_seconds env_key =
    match declared_timeout_seconds_with_raw env_key with
    | None -> None
    | Some (raw, seconds) ->
      if Float.compare seconds provider_call_deadline_max_sec > 0
      then
        refuse_declared_timeout
          env_key
          raw
          (Printf.sprintf
             "expected at most %g seconds, the longest provider_call_deadline_sec can cover"
             provider_call_deadline_max_sec)
      else Some seconds
  ;;

  let stream_idle_timeout_env_key = "MASC_KEEPER_STREAM_IDLE_TIMEOUT_SEC"
  let stream_idle_failsafe_floor_sec = 600.0

  (** Explicit idle-gap timeout for streaming AGENT_CORE provider responses.
      This bounds time between streamed lines, not total turn duration.
      A TCP connection the server opens takes its probes from it too
      ([Tcp_keepalive_net.wrap]): a quiet one whose peer cannot be reached ends
      within about this time, whether or not a line has come yet.
      Unset means no explicit value: the resolved layer substitutes
      [stream_idle_failsafe_floor_sec]; MASC and AGENT_CORE do not
      synthesize a provider/model default.  A configured value must be finite
      and strictly positive; malformed values are operator configuration
      errors, never a fallback.

      Setting: runtime.toml [turn.stream_idle_timeout_sec]. Default: unset -> [None].
      @category Timeouts @ops_class operator *)
  let stream_idle_timeout_sec () = declared_stream_budget_seconds stream_idle_timeout_env_key

  let first_event_timeout_env_key = "MASC_KEEPER_FIRST_EVENT_TIMEOUT_SEC"

  (* Fail-safe bound for the silent first-event (TTFT/prefill) wait; the
     substitution rule lives in Keeper_runtime_resolved. Same magnitude as
     [stream_idle_failsafe_floor_sec]: an order above real silent prefill
     observed in production (152s mimo 1M-context 2026-07-20; ~200-525s local
     MLX 20.7K-token keeper prompts 2026-08-16), not a per-provider tuning
     (RFC-AC-037 §3). *)
  let first_event_failsafe_floor_sec = 600.0

  (** Explicit first-event (TTFT/prefill) timeout for streaming AGENT_CORE
      provider responses. One window from the request to the provider's
      first token-bearing event, connection and response headers included
      (an opening frame such as Responses
      [response.created] neither ends it nor extends it);
      [stream_idle_timeout_sec] bounds the gaps after it. Providers that emit
      no keepalives while prefilling are legitimately silent in this phase,
      so this budget is distinct from — and typically longer than — the
      inter-line idle gap (RFC-AC-037). Unset means no explicit value; the
      resolved layer substitutes {!first_event_failsafe_floor_sec}. A
      configured value must be finite and strictly positive; malformed values
      are operator configuration errors, never a fallback. Same value grammar
      as the other timeout settings, hence the shared reader.

      Setting: runtime.toml [turn.first_event_timeout_sec]. Default: unset -> [None].
      @category Timeouts @ops_class operator *)
  let first_event_timeout_sec () = declared_stream_budget_seconds first_event_timeout_env_key

  (** Total HTTP body-consumption deadline for non-streaming AGENT_CORE completion
      calls. In agent_core this wraps [Complete.complete]'s synchronous HTTP
      body read; streaming calls deliberately ignore the knob so active
      long streams are not killed by total duration. Streaming liveness is
      always bounded: the operator's [stream_idle_timeout_sec] or its floor,
      and the attempt watchdog.

      Opt-in: unset leaves [None] so {!Runtime_agent_context} skips the
      builder wiring. Set only for sync completion callers that need a
      body-read ceiling. Read on every call from the process environment or
      runtime.toml [heartbeat.body_timeout_sec] (process env wins). A declared
      value that is not a finite positive number of seconds raises
      {!Env_config_core.Config_error}.

      Setting: runtime.toml [heartbeat.body_timeout_sec].
      Env: [MASC_KEEPER_BODY_TIMEOUT_SEC]. Default: unset -> [None].
      Declared range: [{!body_timeout_min_sec}, {!body_timeout_max_sec}]; a
      value outside it raises {!Env_config_core.Config_error}. *)
  let body_timeout_min_sec = 10.0
  let body_timeout_max_sec = 600.0

  let body_timeout_env_key = "MASC_KEEPER_BODY_TIMEOUT_SEC"
  let body_timeout_toml_key = "heartbeat.body_timeout_sec"

  let body_timeout_sec_override () =
    declared_timeout_seconds_within
      ~min_sec:body_timeout_min_sec
      ~max_sec:body_timeout_max_sec
      body_timeout_env_key
  ;;

  (* Fail-safe no-progress threshold for a provider call attempt (seconds),
     substituted by the resolved layer when runtime.toml
     [turn.provider_call_deadline_sec] declares none. Without it
     a default install runs no attempt watchdog at all and a tool's provider
     sub-call has no bound: an attempt that never produces a token holds the
     keeper until an operator interrupts it. The value is the one the live
     workspace has run under since 2026-08-07 (#27416), validated by the
     2026-08-12 measurement (longest legitimate progress gap in a healthy
     turn 120 s, the wedge it caught 65 min): 7.5 times the gap, a quarter
     of the wedge, and above the two stream floors, so a silent prefill is
     ended by the reader's typed first-token timeout, not by this. A
     universal liveness ceiling, not a per-provider tuning; an explicit
     runtime.toml value overrides it. *)
  let provider_call_deadline_failsafe_floor_sec = 900.0

  type stream_budget = First_event | Idle_gap

  let stream_budget_exceeding_watchdog ~first_event ~idle_gap ~watchdog =
    let exceeds = Option.fold ~none:false ~some:(fun value -> value > watchdog) in
    let minimum =
      max (Option.value ~default:watchdog first_event)
        (Option.value ~default:watchdog idle_gap)
    in
    if exceeds first_event then Some (First_event, minimum)
    else if exceeds idle_gap then Some (Idle_gap, minimum)
    else None
  ;;

  (** The keeper's no-progress threshold for a provider call attempt, in
      seconds (#27349; measured against the turn's progress signal since
      #28417, not against elapsed time). The attempt watchdog ends an attempt
      that made no progress for this long while no tool is in flight and no
      approval is pending, and a provider sub-call made from inside a tool,
      which that watchdog does not see, runs under it
      ({!Keeper_provider_subcall}).

      On expiry the watchdog classifies the failure as the existing typed
      [Api (Timeout { phase = Some Wall_clock })] and routes it through the
      existing declared-lane rotation.

      Unset leaves [None] here; the resolved layer substitutes
      {!provider_call_deadline_failsafe_floor_sec}. Read on every call, so a
      runtime.toml value applied at boot is seen; a declared value that is
      not a finite positive number of seconds raises
      {!Env_config_core.Config_error}.

      Declared range: [{!provider_call_deadline_min_sec},
      {!provider_call_deadline_max_sec}]; a value outside it raises
      {!Env_config_core.Config_error}.

      Setting: runtime.toml [turn.provider_call_deadline_sec]. Default: unset -> [None].
      @category Timeouts
      @ops_class operator *)
  let provider_call_deadline_env_key = "MASC_KEEPER_PROVIDER_CALL_DEADLINE_SEC"

  let provider_call_deadline_sec_override () =
    declared_timeout_seconds_within
      ~min_sec:provider_call_deadline_min_sec
      ~max_sec:provider_call_deadline_max_sec
      provider_call_deadline_env_key
  ;;

  (** When an [At_tick] input wakes its Keeper: at once, or at that Keeper's
      next tick boundary [n * seconds + offset(keeper)]. [Off] is its own
      shape and is not written as 0 or as a blank value.

      Setting: runtime.toml [heartbeat.turn_tick_sec], the text [off] or a
      finite positive number of seconds. Read from the boot store only: a
      shell's environment never decides when Keepers wake. Blank is unset and
      reads the value in the runtime.toml this build carries. A value that is
      neither shape is an [Error] naming the key, never the build's value.
      @category Timeouts
      @ops_class operator *)
  type turn_tick =
    | Off
    | Every of float

  let turn_tick_sec_env = "MASC_KEEPER_TURN_TICK_SEC"
  let turn_tick_sec_toml_key = "heartbeat.turn_tick_sec"

  (* Decimal spelling only, as the settings editor writes a number. Reading
     with [float_of_string_opt] alone would also take hexadecimal digits and
     digits joined by underscores. *)
  let turn_tick_of_string raw =
    let text = String.trim raw in
    let decimal = function
      | '0' .. '9' | '.' | '-' | '+' | 'e' | 'E' -> true
      | _ -> false
    in
    if String.equal text "off" then Ok Off
    else if text = "" || not (String.for_all decimal text) then
      Error "expected off or a positive number of seconds"
    else
      match float_of_string_opt text with
      | Some seconds when Float.is_finite seconds && seconds > 0.0 ->
          Ok (Every seconds)
      | Some _ -> Error "expected a finite, positive number of seconds"
      | None -> Error "expected off or a positive number of seconds"
  ;;

  (* The text the boot store writes a float with: the fewest significant digits
     that read back to the same number. *)
  let turn_tick_to_string = function
    | Off -> "off"
    | Every seconds ->
        Config_boot_overrides.typed_value_to_string (Config_boot_overrides.Float seconds)
  ;;

  let turn_tick_sec () =
    let read raw =
      Result.map_error
        (fun detail -> turn_tick_sec_toml_key ^ ": " ^ detail)
        (turn_tick_of_string raw)
    in
    match Config_boot_overrides.get_opt turn_tick_sec_env with
    | Some raw when String.trim raw <> "" -> read raw
    | Some _ | None -> read (Shipped_runtime_toml.string turn_tick_sec_toml_key)
  ;;
end

(** {1 Proactive Generation} *)

module KeeperProactive = struct
  let stage_timing_ring_size_env = "MASC_KEEPER_STAGE_TIMING_RING_SIZE"
  let stage_timing_ring_size_toml_key = "heartbeat.stage_timing_ring_size"

  (** Stage timing ring buffer size for Phase 0 profiling. Range: [10, 1000].
      Read when called, so a runtime.toml value reaches it; the default is in
      the runtime.toml this build carries, under [[heartbeat]]. *)
  let stage_timing_ring_size () =
    max
      10
      (min
         1000
         (get_int
            ~default:(Shipped_runtime_toml.int stage_timing_ring_size_toml_key)
            stage_timing_ring_size_env))
  ;;
end

module KeeperResultFilter = struct
  let clamp_int ~min_value ~max_value value = max min_value (min max_value value)
  let memory_bytes_env = "MASC_KEEPER_RESULT_FILTER_MEMORY_BYTES"
  let memory_bytes_toml_key = "result_filter.memory_bytes"
  let memory_bytes_floor = 16 * 1024 * 1024
  let memory_bytes_ceiling = 2 * 1024 * 1024 * 1024

  (** Memory one filter run may use. Range: [16 MiB, 2 GiB]. The default is in
      the runtime.toml this build carries, under [[result_filter]].

      @category Policies @ops_class operator *)
  let memory_bytes () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int memory_bytes_toml_key) memory_bytes_env
    |> clamp_int ~min_value:memory_bytes_floor ~max_value:memory_bytes_ceiling
  ;;

  let fuel_env = "MASC_KEEPER_RESULT_FILTER_FUEL"
  let fuel_toml_key = "result_filter.fuel"
  let fuel_floor = 1_000_000

  (** WebAssembly instructions one filter run may execute, at least a million.
      The default is in the runtime.toml this build carries, under
      [[result_filter]].

      @category Policies @ops_class operator *)
  let fuel () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int fuel_toml_key) fuel_env |> max fuel_floor
  ;;

  let concurrent_env = "MASC_KEEPER_RESULT_FILTER_CONCURRENT"
  let concurrent_toml_key = "result_filter.concurrent"
  let concurrent_ceiling = 256

  (** Filter runs side by side; a further call waits. Range: [1, 256]. Read at
      the first filter call of a server. The default is in the runtime.toml
      this build carries, under [[result_filter]].

      @category Policies @ops_class operator *)
  let concurrent () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int concurrent_toml_key) concurrent_env
    |> clamp_int ~min_value:1 ~max_value:concurrent_ceiling
  ;;
end

module KeeperPeerArtifact = struct
  let clamp_int ~min_value ~max_value value = max min_value (min max_value value)
  let max_bytes_env = "MASC_KEEPER_PEER_ARTIFACT_MAX_BYTES"
  let max_bytes_toml_key = "peer_artifact.max_bytes"
  let max_bytes_ceiling = 256 * 1024 * 1024

  (** Largest artifact a Keeper may hand to a peer through
      [keeper_artifact_transfer]. The Keeper names the path, the whole file is
      held here while the blob store takes it, and the blob is then durable --
      so this is the size a Keeper can commit on its own. Range: [1, 256 MiB].
      The default is in the runtime.toml this build carries, under
      [[peer_artifact]]; it is above generated media because these are build
      outputs.

      @category Policies @ops_class operator *)
  let max_bytes () =
    get_int_nonneg ~default:(Shipped_runtime_toml.int max_bytes_toml_key) max_bytes_env
    |> clamp_int ~min_value:1 ~max_value:max_bytes_ceiling
  ;;
end

(* MASC_KEEPER_RUNTIME_PROVIDER_ALLOWLIST (KeeperRuntimeProviderFilter) was
   deleted (audit F8): its value was threaded as [?provider_filter] into
   [Keeper_turn_driver.run_named], which silently ignored it. The knob was dead
   while its docs were live; deletion documents reality. Provider selection is
   runtime.toml SSOT ([runtime].default / [[runtime.assignments]]). *)

(** Print configuration summary for debugging *)
