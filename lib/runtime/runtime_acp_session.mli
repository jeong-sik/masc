(** A session on a running host: opening, loading and closing it, and its mode, model and effort. *)

(** [before_send] runs under the writer lock before releasing the new
    session's system guidance to the client. A refusal writes no request.

    With [require_model], a requested explicit model must already be active
    or the driver must accept the selection. Readiness checks use this
    before sending their challenge. CLI defaults need no selection.
    Supplying [on_model_unavailable] for a required selection pins the
    active model across option updates. It observes an unavailable model
    or conflicting choice, including a retained choice after a menu change.
    A guarded session also watches for contradictory option updates
    between the session reply and its first prompt. Submitting that prompt
    checks the watch before writing any input. A strength encoded in the
    model ID cannot be silently lowered to match the advertised menu.
    Transport failures and rejected RPCs do not establish this condition.

    [effort] is what the session is to run at. An {!Runtime_acp_driver.Effort_in_session} driver
    sets it on the session. An {!Runtime_acp_driver.Effort_at_start} host runs every session at
    its [start_effort]: that effort leaves nothing to set, and another returns
    [Invalid_config] before any request is sent. The other session calls take
    [effort] the same way. *)
val new_session
  :  Runtime_acp_connection.t
  -> cwd:string
  -> ?system_prompt_append:string
  -> ?before_send:(unit -> (unit, string) result)
  -> ?mcp_server:Runtime_acp_protocol.mcp_http_server
  -> ?additional_directories:string list
  -> ?mode:string
  -> ?model:Runtime_acp_driver.model_selection
  -> ?require_model:bool
  -> ?on_model_unavailable:(unit -> unit)
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (Runtime_acp_protocol.session_info, Runtime_acp_error.error) result

val load_session
  :  Runtime_acp_connection.t
  -> session_id:string
  -> cwd:string
  -> ?mcp_server:Runtime_acp_protocol.mcp_http_server
  -> ?additional_directories:string list
  -> ?mode:string
  -> ?model:Runtime_acp_driver.model_selection
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (Runtime_acp_protocol.session_info, Runtime_acp_error.error) result
(** Load an existing ACP session. Load and resume preserve the last
    reported model independently of the latest option menu. A model
    explicitly cleared by the session drops the observation. A current
    model in the response takes precedence over replayed events. *)

val resume_session
  :  Runtime_acp_connection.t
  -> session_id:string
  -> cwd:string
  -> ?mcp_server:Runtime_acp_protocol.mcp_http_server
  -> ?additional_directories:string list
  -> ?mode:string
  -> ?model:Runtime_acp_driver.model_selection
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (Runtime_acp_protocol.session_info, Runtime_acp_error.error) result

val reconfigure_session
  :  Runtime_acp_connection.t
  -> Runtime_acp_protocol.session_info
  -> ?mode:string
  -> ?model:Runtime_acp_driver.model_selection
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (Runtime_acp_protocol.session_info, Runtime_acp_error.error) result
(** Idempotently apply [mode], [model], and [effort] deltas to an already-open
    session. Sends zero RPCs when the desired values already match [session_info]. *)

val close_session :
  timeout_s:float -> Runtime_acp_connection.t -> session_id:string ->
  (unit, Runtime_acp_error.error) result
(** Invoke ACP [session/close] to release server-side state for [session_id],
    waiting at most [timeout_s] for the agent to confirm: a close is best
    effort on a session the caller is leaving. *)

val set_mode :
  Runtime_acp_connection.t -> session_id:string -> mode_id:string ->
  (unit, Runtime_acp_error.error) result

val set_model :
  Runtime_acp_connection.t -> session_id:string -> model_id:string ->
  (unit, Runtime_acp_error.error) result
(** Invoke standard ACP [session/set_model] for drivers that advertise
    [models.availableModels] (e.g. Antigravity effort-qualified model IDs). *)

val set_config_option
  :  Runtime_acp_connection.t
  -> session_id:string
  -> config_id:string
  -> value:string
  -> (Runtime_acp_protocol.config_option list, Runtime_acp_error.error) result

val session_after_event :
  driver:Runtime_acp_driver.driver -> Runtime_acp_protocol.session_info ->
  Runtime_acp_protocol.stream_event -> Runtime_acp_protocol.session_info
(** Apply an attributed mode or options update to the current session.
    An options notification replaces the selectable options. A model field
    updates both identities, including an explicitly cleared value. *)

val keeps_named_model :
  driver:Runtime_acp_driver.driver -> model:Runtime_acp_driver.model_selection ->
  Runtime_acp_protocol.session_info -> bool
(** Check a selected model against a session snapshot and its latest report.
    A short Antigravity model name can identify an advertised full protocol
    ID when its reported effort agrees. Clearing the model loses the pin. *)

val resolve_model_option_value :
  driver:Runtime_acp_driver.driver -> requested:Runtime_acp_driver.model_selection ->
  option:Runtime_acp_protocol.config_option -> string option

val resolve_effort_option_value :
  driver:Runtime_acp_driver.driver -> requested:Llm_provider.Reasoning_effort.t ->
  option:Runtime_acp_protocol.config_option -> string option

val muse_held_tokens : Runtime_muse_session_log.counts -> int
