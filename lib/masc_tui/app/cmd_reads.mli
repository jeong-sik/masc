(** Runs every GET command and publishes its reply. *)

val execute_get :
  Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_store.Cmd.get_request -> unit
