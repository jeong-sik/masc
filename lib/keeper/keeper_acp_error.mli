(** What an error of an ACP host means to MASC: the core error, the session failure it leaves, and whether its child is kept. *)

val config_error : field:string -> string -> Agent_core.Error.t

val internal_error : string -> Agent_core.Error.t

val acp_error_to_core_error : ?response_clock:Keeper_official_client_attempt.Response_clock.t -> Runtime_acp_error.error -> Agent_core.Error.t

val should_evict_persistent_child_on_error : Runtime_acp_error.error -> bool

val session_failure_of_acp_error : Runtime_acp_error.error -> Keeper_official_client_session_store.failure

val classify_prompt_error : ?response_clock:Keeper_official_client_attempt.Response_clock.t -> is_gate_continuation:bool -> activity_observed:bool -> Runtime_acp_error.error -> Keeper_official_client_session_store.failure * Agent_core.Error.t

val refused_as_too_large_for_context : Runtime_acp_error.error -> bool
(** The host answered the request itself with a context overflow, so it ran
    nothing for it. A failure in the host's own record does not say that. *)

val should_evict_on_session_setup_error : Runtime_acp_error.error -> bool
