(** A disposable workspace can only isolate clients that keep their state
    there. This is a capability check, not a reservation of an account. *)
val sessions_stay_in_server_home : Keeper_request_source.t -> Runtime_execution.t -> bool

val fork_route : keeper_name:string -> string option
(** Return the assigned route only if it has an isolated, tool-free candidate.
    Preserve the lane so that eligible fallback candidates remain available. *)
