(** Evaluate one immutable patch plan. The caller admits the run before
    invoking any model and stores its terminal evidence after evaluation. *)

type comparison =
  (Panel_attribution.checked * Panel_types.usage,
   Panel_types.judge_failure * Panel_types.usage) result

type calls = {
  model : id:string -> model:Panel_seat_graph.model -> prompt:string ->
    Panel_model_call.seat_result;
  compare : id:string -> model:Panel_seat_graph.model ->
    question:string option -> missing:string list -> input_order:string list ->
    answers:Panel_types.panel_outcome list ->
    priors:(string * Panel_attribution.checked) list ->
    comparison * Panel_types.tool_trace list * Panel_types.seat_route list;
}

val evaluate :
  calls:calls -> plan:Panel_seat_graph.plan -> question:string ->
  (Panel_types.deliberation_evidence, Panel_seat_graph.error) result
(** Each step waits only for its direct predecessors from this invocation.
    Independent branches can advance at different rates. A collector waits
    for all its inputs and preserves cable order.
    An absent upstream result never supplies an empty prompt to a call. *)

val compute_for_patch :
  base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  plan:Panel_seat_graph.plan -> invocation:Patchbay_panel_receipt.patchbay_panel_invocation ->
  (Panel_types.deliberation_evidence, Panel_seat_graph.error) result
