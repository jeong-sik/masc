(** One free-text model call. The node ID is stable across runtime
    selection, retries and changes to the configured order. *)
type seat_result =
  { outcome : Panel_types.panel_outcome
  ; traces : Panel_types.tool_trace list
  ; route : Panel_types.seat_route
  }

val run :
  base_dir:string -> sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  id:string -> model:Panel_seat_graph.model -> prompt:string -> seat_result
(** Uses the selected order and records every attempted runtime. An unknown
    order or an exhausted candidate list yields a failure for this node only. *)

module For_testing : sig
  val attempt_of_result
    :  model:string
    -> (Agent_core.Types.api_response, Agent_core.Error.t) result
    -> (string * Panel_types.usage, Panel_types.panel_failure * Panel_types.usage) result
end
