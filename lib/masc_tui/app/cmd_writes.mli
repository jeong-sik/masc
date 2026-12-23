(** Runs every POST, PUT and DELETE command and publishes its reply. *)

val execute_post : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_store.Cmd.post_request -> unit

val execute_put : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_store.Cmd.put_request -> unit

val execute_delete : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_store.Cmd.delete_request -> unit
