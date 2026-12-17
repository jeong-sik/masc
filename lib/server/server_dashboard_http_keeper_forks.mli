(** Read-only per-Keeper fork progress for operator administrators. *)
val route : string -> string option
val query : Uri.t -> (Keeper_fork_report.view * int64 option, string) result

val handle_get :
  reauthorize:(unit -> (Auth_gate.authenticated * Authz_state.t,
    Server_auth_gate_wrappers.keeper_access_refusal) result) ->
  Mcp_server.server_state -> keeper:string -> Httpun.Request.t -> Http_reqd.t -> unit
