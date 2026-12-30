(** Run only the panel and judges connected to the output of this patch.
    The caller stores the resulting evidence. *)

val compute_for_patch :
  base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  plan:Panel_seat_graph.plan -> invocation:Patchbay_panel_receipt.patchbay_panel_invocation ->
  (Panel_types.deliberation_evidence, Panel_seat_graph.error) result

module type Panel_effect = sig
  val run
    :  base_dir:string
    -> sw:Eio.Switch.t
    -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
    -> groups:Panel_policy.panel_group list
    -> prompt:string
    -> ?on_tool_trace:(Panel_types.tool_trace -> unit)
    -> ?on_seat_routes:(Panel_types.seat_route list -> unit)
    -> unit
    -> Panel_types.panel_outcome list
end

module type Judge_effect = sig
  val run
    :  base_dir:string
    -> sw:Eio.Switch.t
    -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
    -> ?max_tokens:int
    -> ?timeout_s:float
    -> judge_system_prompt:string
    -> judge_model:string
    -> question:string
    -> panel:Panel_types.panel_outcome list
    -> web_tools:bool
    -> ?tool_trace:
         (Panel_types.tool_trace_actor * (Panel_types.tool_trace -> unit))
    -> ?seat_route:(Panel_types.judge_role * (Panel_types.seat_route -> unit))
    -> unit
    -> ( Panel_attribution.checked * Panel_types.usage
       , Panel_types.judge_failure * Panel_types.usage )
       result

  val run_meta
    :  base_dir:string
    -> sw:Eio.Switch.t
    -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
    -> ?max_tokens:int
    -> ?timeout_s:float
    -> judge_system_prompt:string
    -> judge_model:string
    -> question:string
    -> panel:Panel_types.panel_outcome list
    -> priors:(string * Panel_attribution.checked) list
    -> web_tools:bool
    -> ?tool_trace:
         (Panel_types.tool_trace_actor * (Panel_types.tool_trace -> unit))
    -> ?seat_route:(Panel_types.judge_role * (Panel_types.seat_route -> unit))
    -> unit
    -> ( Panel_attribution.checked * Panel_types.usage
       , Panel_types.judge_failure * Panel_types.usage )
       result
end

module For_testing : sig
  module Make (Panel : Panel_effect) (Judge : Judge_effect) : sig
    val compute_for_patch :
      base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
      plan:Panel_seat_graph.plan -> invocation:Patchbay_panel_receipt.patchbay_panel_invocation ->
      (Panel_types.deliberation_evidence, Panel_seat_graph.error) result
  end
end
