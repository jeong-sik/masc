(** Run only the panel and judges connected to the output of this patch.
    The caller stores the resulting evidence. *)

val compute_for_patch :
  base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  plan:Fusion_seat_graph.plan -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation ->
  (Fusion_types.deliberation_evidence, Fusion_seat_graph.error) result

module type Panel_effect = sig
  val run
    :  base_dir:string
    -> sw:Eio.Switch.t
    -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
    -> groups:Fusion_policy.panel_group list
    -> prompt:string
    -> ?on_tool_trace:(Fusion_types.tool_trace -> unit)
    -> ?on_seat_routes:(Fusion_types.seat_route list -> unit)
    -> unit
    -> Fusion_types.panel_outcome list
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
    -> panel:Fusion_types.panel_outcome list
    -> web_tools:bool
    -> ?tool_trace:
         (Fusion_types.tool_trace_actor * (Fusion_types.tool_trace -> unit))
    -> ?seat_route:(Fusion_types.judge_role * (Fusion_types.seat_route -> unit))
    -> unit
    -> ( Fusion_types.judge_synthesis * Fusion_types.usage
       , Fusion_types.judge_failure * Fusion_types.usage )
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
    -> panel:Fusion_types.panel_outcome list
    -> priors:(string * Fusion_types.judge_synthesis) list
    -> web_tools:bool
    -> ?tool_trace:
         (Fusion_types.tool_trace_actor * (Fusion_types.tool_trace -> unit))
    -> ?seat_route:(Fusion_types.judge_role * (Fusion_types.seat_route -> unit))
    -> unit
    -> ( Fusion_types.judge_synthesis * Fusion_types.usage
       , Fusion_types.judge_failure * Fusion_types.usage )
       result
end

module For_testing : sig
  module Make (Panel : Panel_effect) (Judge : Judge_effect) : sig
    val compute_for_patch :
      base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
      plan:Fusion_seat_graph.plan -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation ->
      (Fusion_types.deliberation_evidence, Fusion_seat_graph.error) result
  end
end
