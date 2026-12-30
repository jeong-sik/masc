(** Runs one turn on a Codex app-server.

    This is an agent-runtime boundary, not an {!Llm_provider.Llm_transport}
    implementation. Codex owns the whole turn. MASC owns process lifetime,
    typed CLI authentication admission, and terminal projection. *)

val validate_turn :
  ?dynamic_tools:Runtime_codex_turn.dynamic_tool list ->
  thread:Runtime_codex_config.thread ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  Runtime_codex_config.config ->
  prompt:string ->
  images:Runtime_codex_turn.image_input list ->
  (unit, Runtime_codex_error.error) result
(** Validate every deterministic client-side admission condition. Keeper calls
    this before it durably claims a session; [run_turn] repeats the same check
    at the process boundary. *)

val run_turn :
  ?on_protocol_result:((Runtime_codex_turn.turn_result, Runtime_codex_error.error) result -> unit) ->
  (* Called at most once, when the protocol returns a typed result,
     before closing stdin and reaping the child. Local admission and
     exceptions can bypass this callback. Cleanup can still interrupt
     the call. This observer runs synchronously. *)
  ?dynamic_tools:Runtime_codex_turn.dynamic_tool list ->
  ?on_undelivered_tool_result:(Runtime_codex_turn.undelivered_tool_result -> (unit, string) result) ->
  (* Persist before returning the ended turn. A persistence failure fails the
     attempt; a Keeper must replay the retained receipt into its next input,
     never replay the already executed tool or wait on an old exec cell. *)
  ?on_tool_response_confirmed:(call_id:string -> unit) ->
  (* A same-turn dynamicToolCall completed item independently matches the
     exact successful response written for this unique call. Failed responses
     are not confirmed because Codex can synthesize indistinguishable failures.
     This witnesses client receipt, not final model-input consumption. *)
  ?reasoning_effort:Llm_provider.Reasoning_effort.t ->
  thread:Runtime_codex_config.thread ->
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  ?history:Runtime_codex_turn.history_message list ->
  ?developer_context:string list ->
  (* Explicit developer items appended on Start and Resume before turn/start.
     They retain developer authority and persist in the thread; this is not
     a temporary context replacement or an idempotent delivery API. Callers
     own retry/reconciliation and must not infer token savings from IPC bytes.
     Empty by default; Keeper production projection is unchanged. *)
  ?on_context_submission:(Runtime_codex_wire.context_submission_method -> unit) ->
  (* Called with the method of every context-bearing frame after both payload
      and newline were written, outside the write deadline. A written
      turn/start sets the dispatch fence before this callback runs. *)
  ?on_prompt_write_start:(unit -> unit) ->
  (* Runs after admission, immediately before the turn input write. May
     precede an interrupted write. Must neither raise nor yield. *)
  ?on_prompt_sent:(unit -> unit) ->
  (* Called after the complete turn-input message is written to the CLI.
      This is transport evidence, not provider acceptance. Never called for
      preparation, spawn, handshake, or incomplete input-write failures. *)
  ?on_terminal_http_failure:(status:int -> received_at:Mtime.t -> unit) ->
  (* Only a matching failed turn/completed or non-retrying error notification
     with a structured HTTP 4xx/5xx code. The timestamp is captured when the
     dispatch reader receives the terminal, before waiting for tool workers. *)
  ?on_reasoning_effort_resolved:(model:string ->
    requested:Llm_provider.Reasoning_effort.t option ->
    effective:Llm_provider.Reasoning_effort.t option -> unit) ->
  (* Explicit effort is admitted against this account's paginated model/list
     before turn input is sent. Unsupported values snap to the nearest known
     lower advertised tier, or the lowest known tier. Unknown upstream strings
     remain discovery metadata; they never acquire an invented rank. An unset
     request leaves Codex's default in charge and sends no model/list request,
     unless the config asks for a speed. *)
  ?on_speed_resolved:(model:string ->
    asked:Runtime_speed.t -> admitted:Runtime_speed.t option -> unit) ->
  (* Called before the turn input when the config asks for a speed.
     [admitted] is the fastest one the account lists for the model that is not
     above [asked]. [None] sends none, and the turn runs at the speed of its
     thread. No turn is refused for a speed. *)
  ?on_thread_ready:(thread_id:string -> (unit, string) result) ->
  ?on_turn_starting:(thread_id:string -> (unit, string) result) ->
  ?authorize_input:(unit -> (unit, string) result) ->
  (* If supplied, check before the thread request, which carries the
     instructions, and again before the injected messages and the turn. Each
     check follows the encoding of its request. *)
  ?on_turn_started:(thread_id:string -> turn_id:string -> (unit, string) result) ->
  ?on_stream_event:(Runtime_codex_turn.stream_event -> unit) ->
  account:Runtime_codex_config.authorized_account ->
  (* The account the app-server starts on. Its environment comes from this
     value alone. *)
  Runtime_codex_config.config ->
  prompt:string ->
  images:Runtime_codex_turn.image_input list ->
  (Runtime_codex_turn.turn_result, Runtime_codex_error.error) result
(** [config.admission_timeout_s] finitely bounds initialization, account
    admission, thread preparation, and the complete [turn/start] write. After
    that write no read waits under a window.

    Registered dynamic-tool workers settle before the turn returns, including
    refusal at an already-closed terminal gate. Only handlers that crossed
    that gate produce their original tool outcome; registration does not
    grant permission for another effect after terminal closure. A peer
    failure cannot be hidden by an earlier completed or deferred host stop.
    Among host stops, failure takes priority over completion, then checkpoint
    yield; an earlier non-host failure, including the outer protocol reader's
    error before worker drain, remains authoritative. No tool effect
    is replayed to make this decision. *)
