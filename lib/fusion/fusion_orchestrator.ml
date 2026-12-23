(* Fusion — out-of-band 심의 오케스트레이터 (구현).
   계약: fusion_orchestrator.mli *)

type compute_outcome =
  | Compute_denied of Fusion_types.deny_reason
  | Computed of Fusion_types.deliberation_evidence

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

module Compute_with (Panel : Panel_effect) (Judge : Judge_effect) = struct
let compute_for_patch ~base_dir ~sw ~net ~policy
    ~(invocation : Patchbay_fusion_receipt.patchbay_fusion_invocation) : compute_outcome =
  match Fusion_policy.admit ~policy ~preset:invocation.preset ~depth:invocation.depth with
  | Error reason -> Compute_denied reason
  | Ok () ->
    (* 요청의 명단을 얹은 preset 을 이 실행의 모든 자리(panel, judge)가 쓴다. *)
    (match
       Fusion_policy.effective_preset ~policy ~preset:invocation.preset
         ~roster:invocation.roster
     with
     | Error reason -> Compute_denied reason
     | Ok vp ->
          let preset = Fusion_policy.Validated_preset.preset vp in
          let tool_trace_mutex = Stdlib.Mutex.create () in
          let tool_traces = ref [] in
          let record_tool_trace trace =
            Stdlib.Mutex.protect tool_trace_mutex (fun () ->
              tool_traces := trace :: !tool_traces)
          in
          let panel_seat_routes = ref [] in
          let judge_seat_routes = ref [] in
          let groups = preset.Fusion_policy.panels in
          let effective_groups =
            List.map
              (fun (g : Fusion_policy.panel_group) ->
                { g with
                  Fusion_policy.web_tools = invocation.web_tools || g.web_tools
                })
              groups
          in
          let panel =
            Panel.run ~base_dir ~sw ~net
              ~groups:effective_groups ~prompt:invocation.prompt
              ~on_tool_trace:record_tool_trace
              ~on_seat_routes:(fun routes -> panel_seat_routes := routes)
              ()
          in
          let judge, judges, judge_usage =
            match
              Fusion_types.judge_skip_reason ~panel
                ~min_answered:preset.Fusion_policy.min_answered
            with
            | Some reason ->
              (* typed 그대로 propagate — 패널 전멸이나 정족수 미달이 심판의 실패로
                 읽히지 않는다. 렌더는 텍스트 경계에서 한다. *)
              Error (Fusion_types.Panels_unavailable reason), [], Fusion_types.zero_usage
            | None ->
              let identity =
                Fusion_policy.panelist_id ~label:"single" ~model:preset.Fusion_policy.judge
              in
              (match
                 Judge.run ~base_dir ~sw ~net
                   ?max_tokens:preset.Fusion_policy.judge_max_output_tokens
                   ?timeout_s:preset.Fusion_policy.judge_timeout_s
                   ~judge_system_prompt:preset.Fusion_policy.judge_system_prompt
                   ~judge_model:preset.Fusion_policy.judge
                   ~question:invocation.prompt ~panel
                   ~web_tools:
                     (Fusion_policy.judge_web_tools_of ~req_web_tools:invocation.web_tools
                        groups)
                   ~tool_trace:
                     (Fusion_types.Judge_actor { role = Single; identity }, record_tool_trace)
                   ~seat_route:
                     (Fusion_types.Single, fun route -> judge_seat_routes := [ route ])
                   ()
               with
               | Ok (synthesis, usage) ->
                 ( Ok synthesis
                 , [ Fusion_types.Synthesized { role = Single; synthesis; usage } ]
                 , usage )
               | Error (failure, usage) ->
                 ( Error failure
                 , [ Fusion_types.Judge_failed { failed_role = Single; failure; usage } ]
                 , usage ))
          in
          List.iter Fusion_metrics.record_judge_execution judges;
          let tool_trace =
            Stdlib.Mutex.protect tool_trace_mutex (fun () ->
              Fusion_types.merge_tool_traces (List.rev !tool_traces))
          in
          Computed
            { Fusion_types.question = invocation.prompt
            ; panel
            ; judge
            ; judges
            ; judge_usage
            ; tool_trace
            ; seat_routes = !panel_seat_routes @ !judge_seat_routes
            })

let compute_graph_for_patch ~base_dir ~sw ~net ~policy ~graph
    ~(invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation) =
  let module G = Fusion_seat_graph in
  let module T = Fusion_types in
  let module P = Fusion_policy in
  let ( let* ) = Result.bind in
  let policy_result result = Result.map_error (fun reason -> G.Policy_denied reason) result in
  let* () = policy_result (P.admit ~policy ~preset:invocation.preset ~depth:invocation.depth) in
  let* preset = policy_result (P.effective_preset ~policy ~preset:invocation.preset ~roster:invocation.roster) in
  let* plan = G.validate_preset preset graph in
  let policy_preset = P.Validated_preset.preset preset in
  let groups = List.map (fun (group:P.panel_group) ->
      {group with web_tools=invocation.web_tools || group.web_tools}) plan.panels in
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
  let judge_web_tools = P.judge_web_tools_of ~req_web_tools:invocation.web_tools plan.panels in
  let quorum = T.judge_skip_reason ~panel ~min_answered:policy_preset.min_answered in
  let run_step prior (step:G.judge_step) =
    let selected = List.map (fun id -> List.assoc id panels_by_id) step.panel_inputs in
    let dependencies = List.map (fun role -> let identity,outcome,_ = List.assoc role prior in identity,outcome) step.judge_inputs in
    let successful = List.filter_map (function
      | _,T.Judge_failed _ -> None
      | name,T.Synthesized row -> Some (name,row.synthesis)) dependencies in
    (* The preset's quorum covers the run. Once it is met, a judge may use
       only its own connected evidence, which can consist entirely of priors. *)
    let unavailable = match quorum with
      | Some reason -> Some (T.Panels_unavailable reason)
      | None when successful <> [] || T.answered_of selected <> [] -> None
      | None ->
          let failure = List.find_map (function
            | _, T.Judge_failed row -> Some row.failure
            | _, T.Synthesized _ -> None) dependencies in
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
            ?max_tokens:(Fusion_orchestrator_judge_wave.first_judge_max_tokens ~preset:policy_preset spec)
            ?timeout_s:(Fusion_orchestrator_judge_wave.first_judge_timeout_s ~preset:policy_preset spec)
            ~judge_system_prompt:spec.jsystem_prompt ~judge_model:spec.jmodel
            ~question ~panel:selected ~web_tools:(Fusion_orchestrator_judge_wave.first_judge_web_tools ~judge_web_tools spec)
            ~tool_trace:(T.Judge_actor {role=step.role;identity},record_trace)
            ~seat_route:(step.role,record judge_routes) (),true in
    let node = match outcome with
      | Ok (synthesis,usage) -> T.Synthesized {role=step.role;synthesis;usage}
      | Error (failure,usage) -> T.Judge_failed {failed_role=step.role;failure;usage} in
    step.role,(identity,node,attempted) in
  let finished = List.fold_left (fun prior wave ->
      prior @ Eio.Fiber.List.map (run_step prior) wave) [] plan.judge_waves in
  let judges = List.filter_map (fun (_,(_,node,attempted)) -> if attempted then Some node else None) finished in
  let judge_usage = List.fold_left (fun total node ->
      T.add_usage total (match node with T.Synthesized row -> row.usage | T.Judge_failed row -> row.usage)) T.zero_usage judges in
  let _,terminal,_ = List.assoc plan.terminal finished in
  let judge = match terminal with
    | T.Synthesized row -> Ok row.synthesis | T.Judge_failed row -> Error row.failure in
  let seat_routes = !panel_routes @ List.filter_map (fun (role,_) ->
      List.find_opt (fun (route:T.seat_route) -> T.equal_seat route.seat (T.Judge_seat role)) !judge_routes) finished in
  Ok (Computed {question;panel;judges;judge;judge_usage;tool_trace=T.merge_tool_traces (List.rev !traces);seat_routes})

end

module Production = Compute_with (Fusion_panel) (Fusion_judge)
let compute_for_patch = Production.compute_for_patch
let compute_graph_for_patch = Production.compute_graph_for_patch

module For_testing = struct
  module Make = Compute_with
end
