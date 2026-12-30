(* One model request on a patch-local node. Its provider candidate is
   distinct from its utility ID. Only visible text counts as an answer,
   and even an empty answer carries the usage the provider reported. *)
let attempt_of_result ~(model : string)
    (res : (Agent_core.Types.api_response, Agent_core.Error.t) result)
  : (string * Panel_types.usage, Panel_types.panel_failure * Panel_types.usage) result
  =
  match res with
  | Ok resp ->
    let answer = String.trim (Panel_agent_core.answer_text resp) in
    let usage = Panel_agent_core.usage_of resp in
    if String.length answer = 0 then
      Error (Panel_types.Empty_response (Panel_agent_core.empty_response_detail resp), usage)
    else Ok (answer, usage)
  | Error (Agent_core.Error.Api (Agent_core.Retry.Timeout _)) ->
    (* per-agent HTTP 타임아웃을 typed [Timeout]으로. [Panel_judge.failure_of_core_error]
       와 대칭. *)
    Error (Panel_types.Timeout, Panel_types.unreported_usage)
  | Error (Agent_core.Error.Provider (Llm_provider.Error.Timeout _)) ->
    (* provider-level 타임아웃. 비스트리밍 sync 경로의 connect_timeout(기본 60s)이
       응답 본문 전체를 바운드해 발생하며 detail은 "timeout phase=http_operation"으로
       렌더된다. [Api (Retry.Timeout _)] 외곽 래퍼와 다른 variant 이지만 같은
       타임아웃이다 (CLAUDE.md §Unknown→Permissive/catch-all 회피). *)
    Error (Panel_types.Timeout, Panel_types.unreported_usage)
  | Error
      (( Agent_core.Error.Api
           ( Llm_provider.Retry.RateLimited _
           | Llm_provider.Retry.Overloaded _
           | Llm_provider.Retry.ServerError _
           | Llm_provider.Retry.AuthError _
           | Llm_provider.Retry.AuthorizationError _
           | Llm_provider.Retry.PaymentRequired _
           | Llm_provider.Retry.InvalidRequest _
           | Llm_provider.Retry.NotFound _
           | Llm_provider.Retry.ContextOverflow _
           | Llm_provider.Retry.InputCapacity _
           | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _ )
       | Agent_core.Error.Provider
           ( Llm_provider.Error.InvalidConfig _
           | Llm_provider.Error.ParseError _
           | Llm_provider.Error.ProviderWireError _
           | Llm_provider.Error.ProviderReportedError _
           | Llm_provider.Error.UnknownVariant _
           | Llm_provider.Error.ProviderUnavailable _
           | Llm_provider.Error.EmptyCompletion _
           | Llm_provider.Error.RateLimit _
           | Llm_provider.Error.HardQuota _
           | Llm_provider.Error.CapacityExhausted _
           | Llm_provider.Error.AuthError _
           | Llm_provider.Error.AuthorizationError _
           | Llm_provider.Error.ServerError _
           | Llm_provider.Error.NetworkError _ | Llm_provider.Error.Connect_failed _
           | Llm_provider.Error.InvalidRequest _
           | Llm_provider.Error.NotFound _
           | Llm_provider.Error.ProviderTerminal _ )
       | Agent_core.Error.Agent _
       | Agent_core.Error.Mcp _
       | Agent_core.Error.Config _
       | Agent_core.Error.Serialization _
       | Agent_core.Error.Io _
       | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _
       | Agent_core.Error.Internal _
       | Agent_core.Error.Internal_carried _ ) as e) ->
    Error
      ( Panel_types.Provider_error
          (Panel_agent_core.provider_error_detail ~runtime_id:model
             (Agent_core.Error.to_string e))
      , Panel_types.unreported_usage )

let bridge_failure_of_error (error : Agent_core.Error.t) : Panel_types.panel_failure =
  match error with
  | Agent_core.Error.Api (Agent_core.Retry.Timeout _)
  | Agent_core.Error.Provider (Llm_provider.Error.Timeout _) -> Panel_types.Timeout
  | Agent_core.Error.Api (Llm_provider.Retry.RateLimited _ | (Llm_provider.Retry.Overloaded _ | (Llm_provider.Retry.ServerError _ | (Llm_provider.Retry.AuthError _ | (Llm_provider.Retry.AuthorizationError _ | (Llm_provider.Retry.PaymentRequired _ | (Llm_provider.Retry.InvalidRequest _ | (Llm_provider.Retry.NotFound _ | (Llm_provider.Retry.ContextOverflow _ | (Llm_provider.Retry.InputCapacity _ | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _))))))))))
  | Agent_core.Error.Provider (Llm_provider.Error.InvalidConfig _ | (Llm_provider.Error.ParseError _ | (Llm_provider.Error.ProviderWireError _ | (Llm_provider.Error.ProviderReportedError _ | (Llm_provider.Error.UnknownVariant _ | (Llm_provider.Error.ProviderUnavailable _ | (Llm_provider.Error.EmptyCompletion _ | ((Llm_provider.Error.RateLimit _ | (Llm_provider.Error.HardQuota _ | (Llm_provider.Error.CapacityExhausted _ | (Llm_provider.Error.AuthError _ | (Llm_provider.Error.AuthorizationError _ | (Llm_provider.Error.ServerError _ | (Llm_provider.Error.NetworkError _ | Llm_provider.Error.Connect_failed _ | (Llm_provider.Error.InvalidRequest _ | (Llm_provider.Error.NotFound _ | Llm_provider.Error.ProviderTerminal _)))))))))))))))))
  | Agent_core.Error.Agent _ | Agent_core.Error.Mcp _ | Agent_core.Error.Config _
  | Agent_core.Error.Serialization _ | Agent_core.Error.Io _ | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _
  | Agent_core.Error.Internal _ | Agent_core.Error.Internal_carried _ -> Panel_types.Bridge_error (Agent_core.Error.to_string error)

let panel_failure_of_route_failure : Panel_seat.route_failure -> Panel_types.panel_failure
  = function
  | Panel_seat.Unknown_route route -> Panel_types.Unknown_route route

let official_gap_trace ~panelist =
  { Panel_types.empty_tool_trace with
    gaps =
      [ { Panel_types.actor = Panel_types.Panel_actor panelist
        ; reason = Panel_types.Official_client_uninstrumented
        }
      ]
  }

type seat_result =
  { outcome : Panel_types.panel_outcome
  ; traces : Panel_types.tool_trace list  (** 시도 순서대로 *)
  ; route : Panel_types.seat_route
  }

let run ~base_dir ~sw ~net ~id:panelist ~(model : Panel_seat_graph.model) ~prompt =
  let route = model.order in
  let seat = Panel_types.Panel_seat panelist in
  match Panel_seat.resolve route with
  | Error failure ->
    { outcome =
        Panel_types.Failed
          { failed_model = panelist
          ; reason = panel_failure_of_route_failure failure
          ; usage = Panel_types.not_invoked
          }
    ; traces = []
    ; route = Panel_seat.unresolved_seat_route ~seat ~route
    }
  | Ok candidates ->
    let tools = if model.web_tools then Panel_agent_core.web_tool_bundle () else Ok [] in
    let traces = ref [] in
    let spec = model in
    let attempt_agent_core model =
      let observer = Panel_agent_core.create_tool_observer
          ~actor:(Panel_types.Panel_actor panelist) in
      let event_bus = Panel_agent_core.tool_observer_event_bus observer in
      let result =
        match
          Result.bind
            (Result.map_error
               (fun error -> Panel_types.Bridge_error (Tool_bridge.schema_error_to_string error))
               tools)
            (fun tools ->
              Panel_agent_core.build_agent ~net ~system_prompt:spec.instructions
                ~event_bus ~tools
                ?max_tokens:spec.max_output_tokens
                ?timeout_s:spec.timeout_s
                ~name:panelist model)
        with
        | Error reason -> Error (reason, Panel_types.not_invoked)
        | Ok agent ->
          (* [run_safe]는 예외/취소 관측 경계이며, timeout은 agent의 AGENT_CORE
             Provider transport가 소유한다. *)
          (match
             Masc_agent_core_bridge.run_safe ~caller:Masc_agent_core_bridge.Panel_seat
               (fun () ->
                  Ok
                    (Agent_core.Async_agent.all ~sw
                       ?clock:(Panel_agent_core.deadline_clock ())
                       [ agent, prompt ]))
           with
           | Ok [ (_name, res) ] -> attempt_of_result ~model res
           | Ok results ->
             Error
               ( Panel_types.Bridge_error
                   (Printf.sprintf "Async_agent.all returned %d results for one agent"
                      (List.length results))
               , Panel_types.unreported_usage )
           | Error error -> Error (bridge_failure_of_error error, Panel_types.unreported_usage))
      in
      traces := Panel_agent_core.finish_tool_observer observer :: !traces;
      result
    in
    (* official-client 후보. 그룹의 [timeout_s] 가 있으면 호출 전체가 그 시간에
       취소되고, 없으면 데드라인이 없다 — Agent_core 축의 [body_timeout_s] 처럼
       호출 전체 상한이다. 공식 클라이언트가 보고한 사용량은
       빈 응답 판정에서도 유지하고, 없는 사용량을 추정하지 않는다. *)
    let attempt_official model =
      traces := official_gap_trace ~panelist :: !traces;
      match
        Official_client_oneshot.run_panelist ~base_dir ~runtime_id:model
          ~system_prompt:spec.instructions ?timeout_s:spec.timeout_s ~prompt ()
      with
      | Error failure -> Error failure
      | Ok (text, usage) ->
        let answer = String.trim text in
        if String.length answer = 0
        then
          Error
            ( Panel_types.Empty_response (model ^ ": official client returned no text")
            , usage )
        else Ok (answer, usage)
    in
    let attempt model =
      if Official_client_oneshot.is_official_client ~runtime_id:model
      then attempt_official model
      else attempt_agent_core model
    in
    let walk = Panel_seat.walk candidates ~attempt in
    let failed_usage failed =
      List.fold_left
        (fun total (_model, (_reason, usage)) -> Panel_types.add_usage total usage)
        Panel_types.empty_usage failed
    in
    let outcome =
      match walk with
      | Panel_seat.Answered { answer = (answer, usage); failed; runtime = _ } ->
        Panel_types.Answered
          { model = panelist
          ; answer
          ; usage = Panel_types.add_usage (failed_usage failed) usage
          }
      | Panel_seat.Exhausted { last = (reason, _); failed } ->
        (* [failed] holds every attempt in order, the last one included, so
           the same sum the Answered arm uses covers the whole walk: burnt
           tokens stay attributed instead of vanishing with the seat. *)
        Panel_types.Failed
          { failed_model = panelist; reason; usage = failed_usage failed }
    in
    { outcome
    ; traces = List.rev !traces
    ; route =
        Panel_seat.seat_route ~seat ~route
          ~to_attempt_failure:(fun (reason, _usage) ->
            Panel_types.Panel_attempt_failed reason)
          walk
    }

module For_testing = struct
  let attempt_of_result = attempt_of_result
end
