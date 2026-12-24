(** Personal Memory requests, answered as closed values so that no private text reaches a message. *)

val personal_memory_read : timeout_sec:float -> Executor_state.t -> keeper:string -> path:string -> (Masc_tui_protocol.Wire_personal_memory.inventory, Masc_tui_protocol.Wire_personal_memory.read_failure) result Masc_tui_store.Msg.personal_memory_answer

val personal_memory_retraction : wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t -> path:string -> body:Yojson.Safe.t -> Masc_tui_protocol.Wire_personal_memory.retraction_request -> Masc_tui_protocol.Wire_personal_memory.retraction_outcome Masc_tui_store.Msg.personal_memory_answer
