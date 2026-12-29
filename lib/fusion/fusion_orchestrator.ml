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
    -> ( Fusion_attribution.checked * Fusion_types.usage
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
    -> priors:(string * Fusion_attribution.checked) list
    -> web_tools:bool
    -> ?tool_trace:
         (Fusion_types.tool_trace_actor * (Fusion_types.tool_trace -> unit))
    -> ?seat_route:(Fusion_types.judge_role * (Fusion_types.seat_route -> unit))
    -> unit
    -> ( Fusion_attribution.checked * Fusion_types.usage
       , Fusion_types.judge_failure * Fusion_types.usage )
       result
end

module Compute_with (Panel : Panel_effect) (Judge : Judge_effect) = struct
let compute_for_patch ~base_dir ~sw ~net ~(plan : Fusion_seat_graph.plan)
    ~(invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation) =
  let module G = Fusion_seat_graph in
  let module T = Fusion_types in
  let module P = Fusion_policy in
  let preset = P.Validated_preset.preset plan.preset in
  let groups = plan.panels in
  let traces = ref [] and panel_routes = ref [] and judge_routes = ref [] in
  let lock = Stdlib.Mutex.create () in
  let record cell entry = Stdlib.Mutex.protect lock (fun () -> cell := entry :: !cell) in
  let record_trace = record traces in
  let panel = Panel.run ~base_dir ~sw ~net ~groups ~prompt:invocation.prompt
      ~on_tool_trace:record_trace ~on_seat_routes:(fun routes -> panel_routes := routes) () in
  let panel_id : T.panel_outcome -> string = function Answered a -> a.model | Failed e -> e.failed_model in
  let expected = List.concat_map (fun (group:P.panel_group) ->
      List.map (fun model -> P.panelist_id ~label:group.label ~model) group.models) groups in
  let actual = List.map panel_id panel in
  if expected<>actual then Error (G.Panel_results_mismatch {expected;actual}) else
  let panels_by_id = List.combine actual panel in
  let question = invocation.prompt in
  let quorum = T.judge_skip_reason ~panel ~min_answered:preset.min_answered in
  let run_step prior (step:G.judge_step) =
    let selected = List.map (fun id -> List.assoc id panels_by_id) step.panel_inputs in
    let dependencies = List.map (fun role -> let identity,outcome,_ = List.assoc role prior in identity,outcome) step.judge_inputs in
    let successful = List.filter_map (function
      | _,Error _ -> None
      | name,Ok (checked, _) -> Some (name, checked)) dependencies in
    (* The preset's quorum covers the run. Once it is met, a judge may use
       only its own connected evidence, which can consist entirely of priors. *)
    let unavailable = match quorum with
      | Some reason -> Some (T.Panels_unavailable reason)
      | None when successful <> [] || T.answered_of selected <> [] -> None
      | None ->
          let failure = List.find_map (function
            | _, Error (failure, _) -> Some failure
            | _, Ok _ -> None) dependencies in
          Some (Option.value failure ~default:(T.Panels_unavailable
            (T.No_panel_answers {total=List.length selected}))) in
    let spec = step.spec in
    let identity = step.identity in
    let outcome,attempted = match unavailable with
      | Some reason -> Error (reason,T.zero_usage),false
      | None ->
          let execute = match successful with
            | [] -> Judge.run
            | _::_ -> Judge.run_meta ~priors:successful in
          execute ~base_dir ~sw ~net
            ?max_tokens:spec.jmax_output_tokens
            ?timeout_s:spec.jtimeout_s
            ~judge_system_prompt:spec.jsystem_prompt ~judge_model:spec.jmodel
            ~question ~panel:selected ~web_tools:spec.jweb_tools
            ~tool_trace:(T.Judge_actor {role=step.role;identity},record_trace)
            ~seat_route:(step.role,record judge_routes) (),true in
    step.role,(identity,outcome,attempted) in
  let finished = List.fold_left (fun prior wave ->
      prior @ Eio.Fiber.List.map (run_step prior) wave) [] plan.judge_waves in
  let judges = List.filter_map (fun (role,(_,outcome,attempted)) ->
    if not attempted then None
    else match outcome with
      | Ok (checked,usage) ->
        Some (T.Synthesized {role; synthesis=checked.Fusion_attribution.synthesis; usage})
      | Error (failure,usage) -> Some (T.Judge_failed {failed_role=role;failure;usage})) finished in
  List.iter Fusion_metrics.record_judge_execution judges;
  let judge_usage = List.fold_left (fun total node ->
      T.add_usage total (match node with T.Synthesized row -> row.usage | T.Judge_failed row -> row.usage)) T.zero_usage judges in
  let _,terminal,_ = List.assoc plan.terminal finished in
  let judge = match terminal with
    | Ok (checked, _) -> Ok checked.Fusion_attribution.synthesis
    | Error (failure, _) -> Error failure in
  let seat_routes = !panel_routes @ List.filter_map (fun (role,_) ->
      List.find_opt (fun (route:T.seat_route) -> T.equal_seat route.seat (T.Judge_seat role)) !judge_routes) finished in
  Ok {T.question;panel;judges;judge;judge_usage;tool_trace=T.merge_tool_traces (List.rev !traces);seat_routes}

end

module Production = Compute_with (Fusion_panel) (Fusion_judge)
let compute_for_patch = Production.compute_for_patch

module For_testing = struct
  module Make = Compute_with
end
