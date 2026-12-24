(** What the client does by itself in a turn: its own tool calls, background tasks, heartbeats and retries. *)

type native_task_status = Runtime_native_tasks.status =
  | Task_pending | Task_running | Task_completed | Task_failed | Task_killed | Task_paused

type native_task_terminal = Runtime_native_tasks.terminal = Task_completed_notice | Task_failed_notice | Task_stopped_notice

type native_task_reason = Runtime_native_tasks.reason = Worker_restart

type native_task_boundary = Runtime_native_tasks.boundary = Task_terminal_unobserved | Task_terminal_observed
(** Whether this run has supplied terminal evidence, not whether it is running.
    A resumed run needs a fresh registration and a newer provider run_id. *)

type native_task_usage = Runtime_native_tasks.usage =
  { total_tokens : int; tool_uses : int; duration_ms : int }
(** Provider task observations, never the root model's usage. [duration_ms]
    preserves the signed safe integer reported by the provider's wall-clock
    subtraction; a negative value neither fails nor terminates the task. *)

type native_task_event = Runtime_native_tasks.event =
  | Task_registered of
      { subagent_type : string option; is_backgrounded : bool option
      ; skip_transcript : bool option; ambient : bool option }
      (** Registration declares no task status. [None] means not reported. *)
  | Task_patched of
      { status : native_task_status option; is_backgrounded : bool option
      ; end_time : int option; total_paused_ms : int option }
      (** [total_paused_ms] retains signed safe integers; absence is
          unreported, not zero. [end_time] admission retains the separate
          nonnegative timestamp check. *)
  | Task_progress_reported of
      { usage : native_task_usage; last_tool_name : string option }
  | Task_terminal_reported of
      { outcome : native_task_terminal; reason : native_task_reason option
      ; usage : native_task_usage option; skip_transcript : bool option
      ; ambient : bool option }

type native_task_owner = private
  { invocation : Runtime_claude_input_attribution.ticket
  ; task_id : string; run_id : string; call_id : string
  ; call_envelope_uuid : string; call_ordinal : int }
(** Exact root Agent occurrence that registered this task run. The call may
    already have returned an async launch result. [run_id] is opaque except
    for the provider-declared lexical ordering of runs of the same task.
    [invocation] is the actual ticket minted before this runtime invocation's
    user write, also emitted by its Prepared input observation. Replayed SDK
    IDs cannot replace this invocation identity. It proves the receiving
    invocation, not the native envelope's consumed-input attribution. *)

type native_task_observation = private
  { owner : native_task_owner; uuid : string; event : native_task_event
  ; boundary : native_task_boundary }
(** Invocation-local observations: explicit session/run identity, Native_full,
    unambiguous Root_response/Built_in Agent and provider root spawn depth.
    No ownership is inferred for run-less, unknown or child task frames.
    Raw prompt, summary, description, error and output-file bodies are excluded.
    [boundary] is the registry's post-event fact. Later terminal notices and
    metadata-only patches preserve it; they cannot reopen a sealed run.
    Task termination does not terminate the native call, model response or turn.
    This client still returns on the first root result; post-result receiving
    requires a separate process/session lifetime implementation. *)

type native_agent_parent_witness = private
  { invocation : Runtime_claude_input_attribution.ticket
  ; call_id : string
  ; call_envelope_uuid : string
  ; call_ordinal : int
  }
(** Invocation-registry witness to an unambiguous Root_response/Built_in Agent
    call admitted under Native_full. An open or returned native call retains
    the same original envelope UUID and its observed content-array ordinal;
    this is not an API streaming index. [invocation] refers to the actual
    immutable Prepared ticket captured once by that runtime's native registry,
    not a copied provider session or a newly generated identifier. No task/run,
    consumed-input attribution or publication authority is inferred. A later
    input join must compare the whole ticket, including receiver generation and
    client UUID, before reading or changing its owner evidence cache.
    Later call-ID reuse can make
    the registry ambiguous and subsequent child observations unknown; an
    earlier witness remains its immutable historical snapshot, not current
    authority or cancellation evidence. It certifies only the original
    native call, not a separately supplied body's authenticity or parent pairing.
    [complete_child_content] retains the actual accepted body/parent together;
    a downstream input join also compares its literal parent with [call_id]. *)

type native_call_owner =
  { observation : Runtime_native_tools.observation
  ; scope : Runtime_claude_frame.assistant_scope
  ; envelope_uuid : string
  ; ordinal : int
  }

type native_call_state =
  | Native_open of native_call_owner
  | Native_closed of native_call_owner
  | Native_ambiguous

type heartbeat =
  { uuid : string
  ; progress_id : string
  ; parent_id : string
  ; tool_name : string
  ; elapsed_seconds : int
  }

type agent_retry_frame =
  { retry_uuid : string
  ; progress_id : string
  ; parent_id : string
  ; subagent_type : string
  ; note : Runtime_native_tools.retry_note option
  }

type task_frame =
  { task_uuid : string; task_id : string; run_id : string option
  ; tool_use_id : string option; root_registration : bool
  ; task_event : native_task_event }

type observed_progress =
  | Heartbeat_frame of heartbeat
  | Agent_retry_frame of agent_retry_frame
  | Task_frame of task_frame

type task_binding =
  | Task_unowned
  | Task_owned of
      { owner : native_task_owner; registration : native_task_event
      ; mutable boundary : native_task_boundary }

type task_run = { run_id : string; mutable binding : task_binding }

type retry_binding =
  { progress_id : string; agent : Runtime_native_tools.retry_agent; mutable pending : bool }

type native_call_registry =
  { invocation : Runtime_claude_input_attribution.ticket
  ; calls : (string, native_call_state) Hashtbl.t
  ; progress_uuids : (string, observed_progress) Hashtbl.t
  ; retry_bindings : (string, retry_binding) Hashtbl.t
  ; task_runs : (string, task_run) Hashtbl.t
  ; native_posture : Runtime_native_tools.posture
  }

type native_start =
  | Native_start_new
  | Native_start_active_replay
  | Native_start_closed_replay
  | Native_start_conflict

val observe_native_start :
  native_call_registry -> scope:Runtime_claude_frame.assistant_scope -> uuid:string ->
  ordinal:int -> Runtime_native_tools.observation -> native_start

val finish_native_call :
  native_call_registry -> scope:Runtime_claude_frame.assistant_scope option -> string ->
  Runtime_native_tools.observation option

val root_native_agent_parent :
  native_call_registry -> call_id:string -> native_agent_parent_witness option

type heartbeat_ignored =
  | Not_heartbeat
  | Malformed_heartbeat
  | Other_session
  | Replayed_heartbeat
  | Conflicting_heartbeat
  | No_active_root_call

type heartbeat_projection =
  | Heartbeat_observed of Runtime_native_tools.action_identity * int
  | Heartbeat_ignored of heartbeat_ignored

val project_native_heartbeat :
  native_call_registry -> expected_session_id:string -> (string * Yojson.Safe.t) list ->
  heartbeat_projection

type retry_projection =
  | Retry_observed of Runtime_native_tools.action_identity * Runtime_native_tools.retry_observation
  | Retry_ignored

val project_agent_retry :
  native_call_registry -> expected_session_id:string -> (string * Yojson.Safe.t) list ->
  retry_projection

val project_native_task :
  native_call_registry -> expected_session_id:string -> (string * Yojson.Safe.t) list ->
  native_task_observation option
