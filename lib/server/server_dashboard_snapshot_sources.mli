(** Source-driven owners of the immutable Shell, Tools and 24h cost components. *)

val install :
  state:Mcp_server.server_state -> sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  mono_clock:_ Eio.Time.Mono.t -> unit
(** Subscribe before the initial reads. Each component has independent bounded
    read debt and failure retry; the 24h cost warmer keeps the shared
    1440-minute model-metrics cursor warm outside the Shell timeout budget.
    Once a successful read crosses a known 24h expiry, the warmer announces
    workspace [Model_metrics]. The captured epoch owns every subscription,
    worker and publisher. Raw commit owners are resolved outside their
    writers. Completion is announced after the immutable value is installed
    and never reclassified as source input. *)

module For_testing : sig
  type readers = {
    shell : Workspace.config -> Server_dashboard_http_core.shell_payloads;
    tools : Workspace.config -> Dashboard_snapshot.tools_result;
    cost_24h : now:float -> Workspace.config -> Server_model_metrics_stream.cost_24h_observation;
  }
  val with_readers : readers -> (unit -> 'a) -> 'a
end
