open Masc_tui_core
open Masc_tui_protocol

let on_runtime f (m : Model.t) = { m with runtime = f m.runtime }

let mcp_call_owns_modal ~rpc_id (m : Model.t) =
  match (m.runtime.mcp_call_form, m.inline_modal) with
  | Some (pending_id, original), Some { kind; submitting = true; _ } ->
      Int.equal pending_id rpc_id && Nav.equal_inline_action_kind original kind
  | Some _, (Some _ | None) | None, _ -> false

let runtime_accounts ~now
    (result : (Wire_account_usage.provider_usage_windows, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok uw ->
      ( {
          m with
          runtime =
            Runtime_accounts_store.apply_usage_windows ~observed_at:now uw m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with usage_windows = settle_failed_read x.usage_windows })))
        ~source:(Health.Source_runtime "usage") ~ko:"제공자 한도 조회"
        ~en:"Provider usage fetch" err m

let keeper_costs ~now
    (result : (Wire_keeper_costs.keeper_costs_window, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok costs ->
      ( {
          m with
          runtime =
            Runtime_spend_store.apply_keeper_costs ~observed_at:now costs m.runtime;
        }
        |> Pulse_scorecard.sync_effective_scorecard
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with keeper_costs = settle_failed_read x.keeper_costs })))
        ~source:(Health.Source_runtime "costs") ~ko:"Keeper 비용 조회"
        ~en:"Keeper costs fetch" err m

let efficiency ~now
    (result : (Wire_keeper_efficiency.efficiency_month, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok eff ->
      ( {
          m with
          runtime = Runtime_spend_store.apply_efficiency ~observed_at:now eff m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with efficiency = settle_failed_read x.efficiency })))
        ~source:(Health.Source_runtime "efficiency") ~ko:"효율 지표 조회"
        ~en:"Efficiency fetch" err m

let models_metrics ~now
    (result : (Wire_model_metrics.models_metrics_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok mm ->
      ( {
          m with
          runtime =
            Runtime_spend_store.apply_models_metrics ~observed_at:now mm m.runtime;
        }
        |> Pulse_scorecard.sync_effective_scorecard
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with models_metrics = settle_failed_read x.models_metrics })))
        ~source:(Health.Source_runtime "models_metrics")
        ~ko:"모델 메트릭 조회" ~en:"Model metrics fetch" err m

let runtime_metrics ~now
    (result : (Wire_runtime_metrics.runtime_metrics_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok rm ->
      ( {
          m with
          runtime =
            Runtime_spend_store.apply_runtime_metrics ~observed_at:now rm m.runtime;
        }
        |> Pulse_scorecard.sync_effective_scorecard
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              runtime_metrics =
                Update_reply_failure.settle_failed ~now ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.runtime_metrics;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   { x with runtime_metrics = settle_failed_read x.runtime_metrics })))
            ~source:(Health.Source_runtime "runtime_metrics")
            ~ko:"런타임 메트릭 조회" ~en:"Runtime metrics fetch" err m)

let runtime_resolved ~now
    (result : (Wire_runtime_resolved.runtime_resolved_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok resolved ->
      ( {
          m with
          runtime =
            Runtime_spend_store.apply_runtime_resolved ~observed_at:now resolved
              m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with runtime_resolved = settle_failed_read x.runtime_resolved })))
        ~source:(Health.Source_runtime "resolved") ~ko:"런타임 현황 조회"
        ~en:"Runtime overview fetch" err m

let reliability_scorecard ~now
    (result : (Wire_reliability_scorecard.scorecard, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok scorecard ->
      ( {
          m with
          runtime =
            Pulse_scorecard.apply_reliability_scorecard ~observed_at:now
              scorecard m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            on_runtime (fun (x : Runtime_state.t) ->
                {
                  x with
                  reliability_scorecard =
                    settle_failed_read x.reliability_scorecard;
                }))
        ~source:(Health.Source_runtime "reliability_scorecard")
        ~ko:"신뢰성 스코어카드 조회" ~en:"Reliability scorecard fetch" err m

let exact_lane_runs ~now
    (result : (Wire_lane_runs.exact_lane_run list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok runs ->
      ( {
          m with
          runtime =
            Runtime_lane_runs_store.apply_exact_lane_runs ~observed_at:now runs m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with exact_lane_runs = settle_failed_read x.exact_lane_runs })))
        ~source:(Health.Source_runtime "exact") ~ko:"내부 작업 기록 조회"
        ~en:"Internal job runs fetch" err m

let patchbay_runs ~now
    (result : (Wire_patchbay_runs.snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snapshot ->
      ( {
          m with
          runtime =
            Runtime_lane_runs_store.apply_patchbay_runs ~observed_at:now snapshot
              m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            on_runtime (fun (x : Runtime_state.t) ->
                { x with patchbay_runs = settle_failed_read x.patchbay_runs }))
        ~source:(Health.Source_runtime "patchbay") ~ko:"Patchbay 체크 실행 조회"
        ~en:"Patchbay check runs fetch" err m

let tool_series ~now ~(query : Tool_usage.request) ~(started_at : Clock.Mono.t)
    (result : (Wire_tool_series.summary, Msg.http_error) result) (m : Model.t) =
  let inspector = Model.inspected_tool_backend m in
  let set usage (runtime : Runtime_state.t) = { runtime with tool_usage = usage } in
  (match Tool_usage.receive ~started_at ~observed_at:now ~inspector query result
           m.runtime.tool_usage with
   | Ignored ->
       (match result with
        | Ok _ -> (m, [])
        | Error err ->
            Update_reply_failure.stale_err_reply ~now
              ~source:(Health.Source_runtime "tools") ~ko:"도구 시계열 조회"
              ~en:"Tool series fetch" err m)
   | Received usage -> ({ m with runtime = set usage m.runtime }, [])
   | Failed (error, apply) ->
       Update_reply_failure.read_err_reply ~now
         ~fail:(fun { settle_failed_read } -> on_runtime (set (apply settle_failed_read)))
         ~source:(Health.Source_runtime "tools") ~ko:"도구 시계열 조회"
         ~en:"Tool series fetch" error m)

let tools_dashboard ~now ~keeper ~(started_at : Clock.Mono.t)
    (result : (Wire_tool_catalog.tools_dashboard_snapshot, Msg.http_error) result) (m : Model.t) =
  (
  let selected = Model.tools_surface_keeper m in
  let receive result =
    Tool_dashboard.receive ~keeper ~selected ~started_at ~observed_at:now
      result m.runtime.tools_dashboard
  in
  match result with
  | Error err ->
    let ko = "도구 대시보드 조회" and en = "Tools dashboard fetch" in
    let failure = Msg.read_failure ~request:(Say.make ~ko ~en) ~at:now err in
    let kind = match err with
      | Msg.Http_error {status = (401 | 403); _} -> `Denied
      | Transport _ | Decode_error _ | Http_error _ | Workspace_mismatch _ -> `Failure
    in
    let tools_dashboard = receive (Error (failure, kind)) in
    (* An older response can still invalidate the current session. *)
    let affects_session = match err with
      | Msg.Workspace_mismatch _ | Http_error {status = (401 | 403); _} -> true
      | Transport _ | Decode_error _ | Http_error _ -> false
    in
    if not affects_session && tools_dashboard == m.runtime.tools_dashboard then m, []
    else
      Update_reply_failure.err_reply ~now ~source:(Health.Source_runtime "tools") ~ko ~en
        ~fail:(on_runtime (fun rt -> {rt with tools_dashboard})) err m
  | Ok snap ->
    let runtime = {m.runtime with tools_dashboard = receive (Ok snap)} in
    let next = { m with runtime } in
    (* The catalog and an exact-name series can arrive in either order.
       A new binding invalidates the old slot before the new read is reserved. *)
    let follow =
      match Model.inspected_tool_backend m, Model.inspected_tool_backend next with
      | Some before, Some after when not (String.equal before after) ->
        (match Tool_usage.for_tool runtime.tool_usage after with
         | Some query -> [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_tool_series query }]
         | None -> [])
      | _ -> []
    in
    next, follow)

let skills ~now
    (result : (Wire_skills.skills_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      let next =
        {
          m with
          runtime = Runtime_skills_store.apply_skills ~observed_at:now snap m.runtime;
        }
      in
      let followup =
        match Model.active_inspector next with
        | Some (Nav.Skill_inspector _) ->
            View_fetches.fetches_for_current_view next
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
        | None ->
            []
      in
      (next, followup)
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let skills = Observed.settle Observed.answer_absent m.runtime.skills in
          ({ m with runtime = { m.runtime with skills } }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   { x with skills = settle_failed_read x.skills })))
            ~source:(Health.Source_runtime "skills") ~ko:"스킬 스냅샷 조회"
            ~en:"Skills snapshot fetch" err m)

let mcp_clients ~now
    (result : (Wire_mcp_clients.mcp_clients_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      ( {
          m with
          runtime =
            Runtime_mcp_store.apply_mcp_clients ~observed_at:now snap m.runtime;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_state.t) ->
               { x with mcp_clients = settle_failed_read x.mcp_clients })))
        ~source:(Health.Source_runtime "clients") ~ko:"클라이언트 조회"
        ~en:"MCP clients fetch" err m

let gate_tool_events ~now
    (result : (Wire_gate.gate_tool_events_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok ev ->
      let runtime =
        Runtime_tools_store.apply_gate_tool_events ~observed_at:now ev m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  gate_tool_events = Observed.absent;
                  gate_tool_events_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   {
                     x with
                     gate_tool_events = settle_failed_read x.gate_tool_events;
                   })))
            ~source:Health.Source_client_http ~ko:"게이트 도구 거절 지표 조회"
            ~en:"Gate tool events fetch" err m)

let tool_quality ~now
    (result : (Wire_tool_quality.tool_quality_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok tq ->
      let runtime =
        Runtime_tools_store.apply_tool_quality ~observed_at:now tq m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  tool_quality = Observed.absent;
                  tool_quality_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   { x with tool_quality = settle_failed_read x.tool_quality })))
            ~source:Health.Source_client_http ~ko:"도구 품질 통계 조회"
            ~en:"Tool quality fetch" err m)

let mcp_tools_list ~now
    (result : (Wire_mcp_tools.mcp_tool_schema_entry list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok tools ->
      let runtime =
        Runtime_mcp_store.apply_mcp_tools_list ~observed_at:now tools m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  mcp_tools_list =
                    Update_reply_failure.settle_failed ~now
                      ~reason:
                        (Chat_secrets.scrub_secrets_in_text
                           (Msg.http_error_detail err))
                      ~retryable:false x.mcp_tools_list;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   {
                     x with
                     mcp_tools_list = settle_failed_read x.mcp_tools_list;
                   })))
            ~source:Health.Source_client_http ~ko:"MCP 도구 스키마 조회"
            ~en:"MCP tools/list fetch" err m)

let mcp_tools_call ~now ~rpc_id ~tool_name
    (result : (Wire_mcp_tools.mcp_tool_call_result, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok res ->
      let owns_modal = mcp_call_owns_modal ~rpc_id m in
      let runtime =
        Runtime_mcp_store.apply_mcp_call_result ~observed_at:now res m.runtime
      in
      let runtime =
        if owns_modal then { runtime with mcp_call_form = None }
        else runtime
      in
      let level, toast_msg =
        if res.is_error then
          let detail =
            (match res.raw_error with
            | Some e -> e
            | None -> (
                match res.content_texts with
                | first :: _ -> first
                | [] -> "tool returned isError=true"))
            |> Chat_secrets.scrub_secrets_in_text
          in
          ( Model.Toast_error
          , Say.make
              ~ko:(Printf.sprintf "MCP 도구 오류 (%s): %s" tool_name detail)
              ~en:(Printf.sprintf "MCP tool error (%s): %s" tool_name detail) )
        else
          ( Model.Toast_success
          , Say.make ~ko:("MCP 도구 실행 완료: " ^ tool_name)
              ~en:("MCP tool executed: " ^ tool_name) )
      in
      let next =
        { m with runtime } |> Model.with_toast ~now ~level toast_msg
      in
      let insp = Nav.Tool_inspector tool_name in
      if not owns_modal then (next, [])
      else if Option.equal Nav.equal_inspector (Model.active_inspector m) (Some insp) then
        ({ next with nav = { next.nav with overlay = None }; inline_modal = None }, [])
      else Nav_open.open_inspector next insp
  | Error err ->
      let clean_err =
        Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let owns_modal = mcp_call_owns_modal ~rpc_id m in
      let inline_modal =
        if owns_modal then
          Option.map
            (fun (modal : Model.inline_modal_state) ->
              { modal with submitting = false; error = Some clean_err })
            m.inline_modal
        else m.inline_modal
      in
      let runtime =
        {
          m.runtime with
          mcp_call_form =
            (if owns_modal then None else m.runtime.mcp_call_form);
          mcp_call_result =
            Update_reply_failure.settle_failed ~now ~reason:clean_err
              ~retryable:(Msg.http_error_retryable err) m.runtime.mcp_call_result;
        }
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("MCP 도구 실행: " ^ tool_name)
               ~en:("MCP tool call: " ^ tool_name))
          err { m with inline_modal; runtime }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let exact_lane_run_detail ~now ~run_id
    (result : (Wire_lane_runs.exact_lane_run_detail, Msg.http_error) result) (m : Model.t) =
  match result with
  (* ── Wave 4 Layer 4 Replies ── *)
  | Ok detail ->
      let matches_dive =
        match Model.active_inspector m with
        | Some (Nav.Exact_run_inspector cur) ->
            String.equal cur run_id
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Skill_inspector _
            | Nav.File_inspector _ )
        | None ->
            false
      in
      if not matches_dive then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_lane_runs_store.apply_exact_run_detail ~observed_at:now ~run_id
                detail m.runtime;
          }
        , [] )
  | Error err -> (
      let matches_dive =
        match Model.active_inspector m with
        | Some (Nav.Exact_run_inspector cur) ->
            String.equal cur run_id
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Skill_inspector _
            | Nav.File_inspector _ )
        | None ->
            false
      in
      if not matches_dive then
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_runtime "lanes")
          ~ko:("내부 작업 기록 상세: " ^ run_id)
          ~en:("Internal job run detail: " ^ run_id) err m
      else
        let clean_err =
          Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } ->
            ( on_runtime
                (fun (x : Runtime_state.t) ->
                  {
                    x with
                    exact_run_detail =
                      Update_reply_failure.settle_failed ~now ~reason:clean_err
                        ~retryable:false x.exact_run_detail;
                  })
                m
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_state.t) ->
                     {
                       x with
                       exact_run_detail = settle_failed_read x.exact_run_detail;
                     })))
              ~source:(Health.Source_runtime "lanes")
              ~ko:("내부 작업 기록 상세: " ^ run_id)
              ~en:("Internal job run detail: " ^ run_id) err m)
