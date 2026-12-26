(** Admin-only durable Keeper event-queue control boundary. *)

module Http = Http_server_eio

val route : string -> string option

val handle_post :
  Mcp_server.server_state ->
  actor:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  keeper_name:string ->
  string ->
  unit

val run_recorded :
  config:Workspace.config ->
  actor:string ->
  keeper_name:string ->
  Server_dashboard_http_keeper_event_queue_operator_execute.request ->
  ( Server_dashboard_http_keeper_event_queue_operator_execute.outcome
  , string )
  result
  * Yojson.Safe.t
(** Runs one action on one queue row and appends an audit row naming [actor].
    The second value says whether that audit row was written. *)

module For_testing : sig
  val record_audit : (unit -> unit) -> Yojson.Safe.t
  (** The production audit receipt boundary. Exceptions never become public
      payload; cancellation still propagates. *)
end
