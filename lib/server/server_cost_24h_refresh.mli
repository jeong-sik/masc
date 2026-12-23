(** Keeps the cost of the last 24 hours ready for the Shell.

    The first scan of a workspace can read hundreds of MB, so
    [Query.dashboardShell] shows the stored cost ({!Cost_24h_cache}) and this
    worker stores it: at start, after a row that carries a cost, when a row
    leaves the 24-hour window, and before the scan's cursor would go stale. *)

val install :
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  unit
(** One worker per workspace scope. It announces [shell] when the cost
    changed, and [model_metrics] once a read has passed the time at which a
    row was due to leave the window. A read that fails is retried. *)

module For_testing : sig
  val with_reader :
    (now:float -> Workspace.config -> Server_model_metrics_stream.cost_24h_observation) ->
    (unit -> 'a) ->
    'a
end
