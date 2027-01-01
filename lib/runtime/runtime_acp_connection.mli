(** A running host: the lines to and from it, its open calls, its stderr, and its end. *)

(** {1 Persistent client handle} *)

(** The newest [usage_update] of an ACP session: [used] ("tokens currently
    in context") and [size]. *)
type session_context =
  { held_tokens : int
  ; window_tokens : int option
  }

type active_turn_hooks =
  { session_id : string
  ; permission_policy : Runtime_acp_permission.permission_policy
  ; mcp_server_name : string option
  ; tool_calls_by_id : (string, Runtime_acp_tool_frame.t) Hashtbl.t
  ; on_event : Runtime_acp_protocol.stream_event -> unit
  }

type rpc_response =
  | Rpc_ok of Yojson.Safe.t
  | Rpc_err of int * string * Yojson.Safe.t option
  | Rpc_closed of string

type usage_journal =
  | No_usage_journal
  | Muse_usage_journal of
      (Runtime_muse_session_log.root, Runtime_muse_session_log.error) result

type kimi_prompt_cursor =
  { since : Runtime_kimi_session_log.mark
  ; carried_compactions : Runtime_kimi_session_log.compactions
  }

type compaction_journal =
  | No_compaction_journal
  | Kimi_compaction_journal of
      { root : (Runtime_kimi_session_log.root, Runtime_kimi_session_log.error) result
      ; counted_to : (string, kimi_prompt_cursor) Hashtbl.t
      }

type activity_mark =
  { seen : Runtime_acp_error.agent_activity
  ; seen_at_ns : int64
  }

type t =
  { driver : Runtime_acp_driver.driver
  ; start_effort : Llm_provider.Reasoning_effort.t option
  ; mutable capabilities : Runtime_acp_protocol.agent_capabilities
  ; mutable init_latency_ms : int
  ; managed_schema_root : (string * string) option
  ; saved_results_root : string option
    (* Where the host keeps the tool results it shows the model as a path
       ({!Runtime_antigravity_kept_dir.brain}). *)
  ; mcp_server_name : string option
  ; mcp_server_isolation : Runtime_acp_driver.mcp_server_isolation
  ; host_saved_media_root : string option
    (* Where the host saves the files its image tool makes, for a host that
       returns only their path ({!Runtime_acp_media.read_host_saved_image}). *)
  ; usage_journal : usage_journal
  ; compaction_journal : compaction_journal
  ; mutable stderr_secrets : string list
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; signal_term : unit -> unit
  ; signal_kill : unit -> unit
  ; signal_close : unit -> unit
  ; await_reaped : unit -> Runtime_acp_host_folders.close_outcome
  ; to_stdin : Process_eio.stdin_writer
  ; write_mutex : Eio.Mutex.t
  ; outbound_queue : Yojson.Safe.t Eio.Stream.t
  ; outbound_queued : int Atomic.t
  ; state_mutex : Stdlib.Mutex.t
  ; mutable next_id : int
  ; pending : (int, rpc_response Eio.Promise.u * (Yojson.Safe.t -> unit) option) Hashtbl.t
  ; mutable active_turn : active_turn_hooks option
  ; session_observers : (string, Runtime_acp_protocol.stream_event -> unit) Hashtbl.t
  ; session_context : (string, session_context) Hashtbl.t
    (* The newest [usage_update] of each session, kept whether or not a prompt
       is waiting: Kimi Code sends it after the prompt's response. *)
  ; session_compactions : (string, Runtime_acp_compaction.t) Hashtbl.t
  ; mutable cached_available_modes : string list
  ; mutable cached_available_models : string list
  ; mutable cached_config_options : Runtime_acp_protocol.config_option list
  ; activity : activity_mark Atomic.t
  ; in_flight_external_work : int Atomic.t
  ; alive : bool Atomic.t
  ; closed : bool Atomic.t
  ; stderr_buf : Buffer.t
  ; stderr_mutex : Stdlib.Mutex.t
  }

val driver : t -> Runtime_acp_driver.driver

val mcp_server_isolation : t -> Runtime_acp_driver.mcp_server_isolation
(** Effective MCP server isolation proven for this live client handle
    ({!Runtime_acp_driver.Single_pinned_server} only when MASC materialized an isolated single-entry
    [--gemini-dir/config/mcp_config.json]; {!Runtime_acp_driver.Shared_or_multi_server} otherwise). *)

val capabilities : t -> Runtime_acp_protocol.agent_capabilities

val init_latency_ms : t -> int

val is_alive : t -> bool

(** What [session_id] held at its newest [usage_update], from any frame this
    client read, during a prompt or after it. Kimi Code answers
    [session/prompt] first and sends the turn's [usage_update] after it, so a
    prompt's {!Runtime_acp_usage.usage} can miss the count this still has. [None] until the
    session sends a positive [used], and after {!Runtime_acp_session.close_session}. *)
val latest_session_context : t -> session_id:string -> session_context option

val session_compactions : t -> session_id:string -> Runtime_acp_compaction.t
(** Start following this session if necessary, and snapshot the observations
    so far, including replay and late updates. Reading consumes nothing.
    Closing the session drops its state. *)

val stderr_tail : t -> string
(** Recent child stderr output, UTF-8-safe bounded and redacted with
    {!Secret_patterns.redact_text} plus any configured MCP server header
    secrets. *)

val with_external_activity : t -> (unit -> 'a) -> 'a
(** Bracket caller-owned work (such as executing a loopback MASC MCP tool call)
    so the client's activity trace records that the agent is waiting on MASC. *)

val last_activity : t -> Runtime_acp_error.activity_trace
(** What was last seen on this client and how long ago. *)

val cancel : t -> session_id:string -> unit
(** Send a best-effort [session/cancel] notification for [session_id]. *)

val close : t -> unit
(** Gracefully close stdin and stop the persistent child process. Idempotent.
    Waits for the child as {!close_awaiting_reap} does and logs a child that
    outlived the wait; a folder left is logged where its removal failed. *)

val close_awaiting_reap : t -> Runtime_acp_host_folders.close_outcome
(** {!close}, and how the host ended. A later call waits for the same child
    again. *)

val kill : t -> unit
(** SIGKILL to the host and its process group, without waiting. The close that
    follows gives no TERM grace and only reaps. *)

val default_reap_grace_seconds : float

val reap_wait_seconds : float

val with_state_lock : t -> (unit -> 'a) -> 'a

val monotonic_now_ns : unit -> int64

val activity_trace : t -> Runtime_acp_error.activity_trace

val utf8_safe_suffix : max_bytes:int -> string -> string

val redact_stderr_text : ?extra_secrets:string list -> string -> string

val stderr_secrets_of_mcp_server : Runtime_acp_protocol.mcp_http_server option -> string list

val register_stderr_secrets : t -> Runtime_acp_protocol.mcp_http_server option -> unit

val append_stderr : t -> string -> unit

val send_json :
  ?before_send:(unit -> (unit, string) result) -> ?on_write_start:(unit -> unit) ->
  ?request_method:string -> t ->
  Yojson.Safe.t -> (unit, Runtime_acp_error.error) result

val fail_all_pending : t -> string -> unit

val close_internal : t -> unit

val tell_listener : ('a -> unit) -> 'a -> unit

val dispatch_incoming_message : t -> Yojson.Safe.t -> unit

val log_host_error : t -> Runtime_acp_error.error -> unit

val rpc_call_with_wait :
  ?before_send:(unit -> (unit, string) result) -> ?on_write_start:(unit -> unit) ->
  ?refresh_params:(unit -> (Yojson.Safe.t option, Runtime_acp_error.error) result) ->
  ?on_sent:(unit -> unit) ->
  ?on_write_unknown:(unit -> unit) ->
  ?on_result:(Yojson.Safe.t -> unit) -> t -> method_name:string -> params:Yojson.Safe.t ->
  decoder:'a Runtime_acp_protocol.json_decoder ->
  wait:(rpc_response Eio.Promise.t -> (rpc_response, Runtime_acp_error.error) result) ->
  ('a, Runtime_acp_error.error) result
(** [refresh_params] may replace the prepared params after [before_send]
    admits the request, under the same writer lock. An error sends nothing
    and runs neither [on_write_start] nor [on_sent]. *)

val rpc_call_decoded :
  ?before_send:(unit -> (unit, string) result) -> ?on_result:(Yojson.Safe.t -> unit) -> t ->
  method_name:string -> params:Yojson.Safe.t -> decoder:'a Runtime_acp_protocol.json_decoder ->
  ('a, Runtime_acp_error.error) result
