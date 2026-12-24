(** The local server the TUI starts when none answers, and stops when it leaves. *)

val is_health_body_ready : string -> bool
(** Pure [/health] readiness predicate: [true] iff [body] decodes via
    {!Masc_tui_protocol.Wire_common.decode_server_health} with [ok = true] and
    [ready <> Some false]. *)

val stop_owned_server_async : Masc_server_lifecycle.owned_server -> unit

val execute_start_local_server : Executor_state.t -> unit
