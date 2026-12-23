(** Runs every GET command and publishes its reply. *)

val artifact_read_result : ('a Masc_tui_protocol.Wire_artifacts.artifact_read, Masc_tui_store.Msg.http_error) result -> ('a, Masc_tui_store.Msg.http_error) result

val execute_get : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_store.Cmd.get_request -> unit
