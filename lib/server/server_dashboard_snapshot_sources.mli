(** Source-driven owners of the Tools read model and the cached 24h cost. *)

val install :
  state:Mcp_server.server_state -> sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  mono_clock:_ Eio.Time.Mono.t -> unit
(** Subscribe before the initial reads. Each component has independent bounded
    read debt and failure retry. The 24h cost warmer keeps the shared
    1440-minute model-metrics cursor warm and stores the cost
    ({!Cost_24h_cache}) that [Query.dashboardShell] shows; it announces [shell]
    when that cost changes. Once a successful read crosses a known 24h expiry, the warmer announces
    workspace [Model_metrics]. The captured epoch owns every subscription,
    worker and publisher. Raw commit owners are resolved outside their
    writers. Completion is announced after the immutable value is installed
    and never reclassified as source input. *)

module For_testing : sig
  type readers = {
    tools : Workspace.config -> Dashboard_snapshot.tools_result;
    cost_24h : now:float -> Workspace.config -> Server_model_metrics_stream.cost_24h_observation;
  }
  val with_readers : readers -> (unit -> 'a) -> 'a
end
