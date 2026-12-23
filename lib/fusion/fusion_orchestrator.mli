(** Fusion — 패널과 심판을 돌려 심의 증거를 만드는 오케스트레이터.

    {b 비차단은 호출자 책임}: 본 함수는 동기적이다(패널 N + 심판 1 완성을 기다림,
    ~7× 지연). *)

(** 오케스트레이션 결과 (닫힌 합). *)
type compute_outcome =
  | Compute_denied of Fusion_types.deny_reason
  | Computed of Fusion_types.deliberation_evidence

(** Run the panel and the judge of one request. The caller stores the
    evidence. *)
val compute
  :  base_dir:string
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> policy:Fusion_policy.t
  -> topology:Fusion_types.fusion_topology
  -> request:Fusion_types.fusion_request
  -> compute_outcome

(** Run the configured panel and judge for an operator cable, without a Keeper chat target. *)
val compute_for_patch :
  base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  policy:Fusion_policy.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation -> compute_outcome

val compute_graph_for_patch :
  base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  policy:Fusion_policy.t -> graph:Fusion_seat_graph.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation ->
  (compute_outcome, Fusion_seat_graph.error) result
(** Run this invocation's input through precisely the selected panel and judge
    cables. Invalid wiring returns before allocating a model call. *)

(** Substitute the direct panel and judge I/O while exercising the same
    policy, topology, accounting and evidence assembly as production. *)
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

  val run_refine
    :  base_dir:string
    -> sw:Eio.Switch.t
    -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
    -> ?max_tokens:int
    -> ?timeout_s:float
    -> judge_system_prompt:string
    -> judge_model:string
    -> question:string
    -> panel:Fusion_types.panel_outcome list
    -> prior:Fusion_types.judge_synthesis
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
    val compute
      :  base_dir:string
      -> sw:Eio.Switch.t
      -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
      -> policy:Fusion_policy.t
      -> topology:Fusion_types.fusion_topology
      -> request:Fusion_types.fusion_request
      -> compute_outcome
    val compute_for_patch :
      base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
      policy:Fusion_policy.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation -> compute_outcome
    val compute_graph_for_patch :
      base_dir:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
      policy:Fusion_policy.t -> graph:Fusion_seat_graph.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation ->
      (compute_outcome, Fusion_seat_graph.error) result
  end
end
