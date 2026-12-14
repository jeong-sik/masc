open Masc_tui_core
open Masc_tui_protocol

(* A decision POST that failed leaves its attention item actionable again,
   records an incident, and toasts the failure. *)
let fail_decision_post ~now ~attention_id ~context err (m : Model.t) =
  let attention =
    match attention_id with
    | Some id -> Attention.clear_in_flight ~id m.attention
    | None -> m.attention
  in
  let next, cmds =
    Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err
      { m with attention }
  in
  ( Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err)
      next,
    cmds )

let verification_evidence_matches_active (m : Model.t) verification_id =
  match Model.active_inspector m with
  | Some (Nav.Verification_inspector vid) ->
      String.equal vid verification_id
  | Some
      ( Nav.Tool_inspector _
      | Nav.Skill_inspector _
      | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
  | None ->
      true

let on_work f (m : Model.t) = { m with work = f m.work }

let planning_goals ~now (goals : Wire_work.goal list) (m : Model.t) =
  let work =
    Work_store.apply_planning_goals ~observed_at:now goals m.work
    |> Work_store.await_planning_tasks
         ~read:(Cmd.read_of_get ~epoch:m.epoch ~now Cmd.Get_planning)
  in
  (Model.rebuild_attention { m with work }, [])

let planning ~now
    (result : (Wire_work.planning_snapshot, Msg.planning_failure) result)
    (m : Model.t) =
  match result with
  | Ok planning ->
      let work = Work_store.apply_planning_tasks ~observed_at:now planning m.work in
      ({ m with work } |> Model.sync_effective_scorecard ~now, [])
  | Error (Msg.Planning_goals_failed error) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun work ->
               let planning =
                 match work.planning with
                 | Observed.Loading _ -> Observed.unreported
                 (* The tasks call never goes out: the planning read ends here. *)
                 | Observed.Value _ as read -> settle_failed_read read
                 | (Observed.Unreported | Observed.Absent | Observed.Failed _) as read ->
                     read
               in
               { work with
                 planning;
                 planning_goals = settle_failed_read (Work_store.goals_read work) })))
        ~source:Health.Source_client_http ~ko:"목표 조회" ~en:"Goals fetch" error m
  | Error (Msg.Planning_tasks_failed error) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun work ->
               { work with planning = settle_failed_read work.planning })))
        ~source:Health.Source_client_http ~ko:"연결 작업 조회"
        ~en:"Linked tasks fetch" error m

let planning_backlog ~now
    (counts : Wire_work.task_backlog_counts)
    (m : Model.t) =
  let work = Work_store.apply_backlog_counts counts m.work in
  ({ m with work } |> Model.sync_effective_scorecard ~now, [])

let verifications ~now
    ~(view : [ `All | `Pending ])
    ~(generation : int)
    (result : (Wire_work.verification_snapshot, Msg.http_error) result)
    (m : Model.t) =
  let current =
    view = m.work.verification_view && generation = m.work.verification_generation
  in
  let request = Say.make ~ko:"검증 목록 조회" ~en:"Verifications fetch" in
  (match result with
  | Error (Msg.Workspace_mismatch _ as err) ->
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context:request err m
  | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err) ->
      if not current then (m, [])
      else
        let failure = Msg.read_failure ~request ~at:now err in
        Update_reply_failure.err_reply ~now ~fail:(on_work (Work_store.fail_verifications failure))
          ~source:Health.Source_client_http ~ko:request.ko ~en:request.en err m
  | Ok { requests; coverage } ->
      if not current then (m, [])
      else
        match coverage.backlog_issue with
        | Some (Backlog_unreadable raw) ->
            let reason = Chat_transcript.scrub_secrets_in_text raw in
            let failure = Observed.failure ~reason ~retryable:true ~at:now in
            let work = Work_store.fail_verifications ~coverage failure m.work in
            let incidents, _ =
              Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
                ~source:Health.Source_client_http
                ~summary:(Say.make ~ko:"검증 대기열 읽기 실패" ~en:"Verification backlog read failed")
                ~detail:reason ~status:Health.Resolved m.incidents
            in
            ({ m with work; incidents }, [])
        | Some (Backlog_recovered _) | None ->
            ( { m with work = Work_store.apply_verifications ~coverage ~observed_at:now requests m.work }
              |> Model.sync_effective_scorecard ~now
            , [] ))

let schedules ~now
    (result : (Wire_work.schedule_row list * string option, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok scheds ->
      ( { m with work = Work_store.apply_schedules ~observed_at:now scheds m.work }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with schedules = settle_failed_read x.schedules })))
        ~source:Health.Source_client_http ~ko:"일정 조회"
        ~en:"Schedules fetch" err m

let schedule_page ~now
    (query : Wire_work.schedule_page_query)
    (result : (Wire_work.schedule_page, Msg.http_error) result)
    (m : Model.t) =
  if not (Int.equal query.generation m.work.schedule_query.generation) then (m, [])
  else
    (match result with
    | Ok page ->
        let current = Work_store.selected_schedule m.work in
        let work =
          { m.work with schedule_page =
              Observed.settle (Observed.answer ~observed_at:now page) m.work.schedule_page }
        in
        if not (Nav.equal_work_tab work.active_tab Nav.Work_schedules
                && Nav.equal_workspace m.nav.workspace Nav.Work)
        then ({ m with work }, [])
        else
          let rows = Work_store.filtered_schedules work in
          let index =
            Option.bind current (fun (row : Wire_work.schedule_row) ->
                List.find_index
                  (fun (candidate : Wire_work.schedule_row) ->
                    String.equal row.schedule_instance_id candidate.schedule_instance_id)
                  rows)
            |> Option.value ~default:(min work.selected_index (max 0 (List.length rows - 1)))
          in
          let next = { m with work = { work with selected_index = index } } in
          let cmds =
            if Observed.is_stale work.schedule_page then View_fetches.fetches_for_current_view next
            else []
          in
          (next, cmds)
    | Error err ->
        Update_reply_failure.read_err_reply ~now
          ~fail:(fun { settle_failed_read } ->
            on_work (fun (x : Work_store.t) ->
                { x with schedule_page = settle_failed_read x.schedule_page }))
          ~source:Health.Source_client_http ~ko:"예약 원장 조회"
          ~en:"Schedule ledger fetch" err m)

let schedule_history ~now
    (query : Wire_work.schedule_history_query)
    (result : (Wire_work.schedule_history, Msg.http_error) result)
    (m : Model.t) =
  (match m.work.schedule_history with
  | Some (current, row, view) when Int.equal current.generation query.generation ->
      (match result with
      | Ok history ->
          let view = Observed.settle (Observed.answer ~observed_at:now history) view in
          let work = { m.work with schedule_history = Some (current, row, view) } in
          let next = { m with work } in
          let cmds =
            if Observed.is_stale view && Nav.equal_workspace m.nav.workspace Nav.Work
               && Nav.equal_work_tab work.active_tab Nav.Work_schedules
            then View_fetches.fetches_for_current_view next
            else []
          in
          (next, cmds)
      | Error err ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } ->
              on_work (fun (x : Work_store.t) ->
                  { x with schedule_history = Some (current, row, settle_failed_read view) }))
            ~source:Health.Source_client_http ~ko:"회차 원장 조회"
            ~en:"Schedule run history fetch" err m)
  | Some _ | None -> (m, []))

let asks ~now
    (result : (Wire_work.ask_row list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok asks ->
      let work = Work_store.apply_asks ~observed_at:now asks m.work in
      (Model.rebuild_attention { m with work }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with asks = settle_failed_read x.asks })))
        ~source:Health.Source_client_http ~ko:"질문 목록 조회"
        ~en:"Asks fetch" err m

let tool_approvals ~now
    (result : (Wire_work.held_tool_approval list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok approvals ->
      let work =
        Work_store.apply_tool_approvals ~observed_at:now approvals m.work
      in
      (Model.rebuild_attention { m with work }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with tool_approvals = settle_failed_read x.tool_approvals })))
        ~source:Health.Source_client_http ~ko:"도구 승인 대기 조회"
        ~en:"Tool approvals fetch" err m

let shop_receipts ~now
    ~(target : Wire_wardrobe.target)
    ~(generation : int)
    ~(before_seq : int option)
    (result : (Wire_wardrobe.receipt_page, Msg.http_error) result)
    (m : Model.t) =
  (match Work_store.receipt_book_for target m.work with
   | Some book when generation = m.work.receipt_generation
                    && Model.wardrobe_target ~keeper:target.keeper m = Some target ->
       (* A receipt event that arrived while this read was out asks a newer
          question; the read deferred it, so its answer must ask again. *)
       let noticed = Observed.noticed book.receipts in
       let book =
         match result with
         | Ok page -> Work_store.settle_receipt_page ~observed_at:now ~before_seq page book
         | Error err ->
           let book =
             match err with
             | Msg.Http_error { status = (401 | 403); _ } | Msg.Workspace_mismatch _ ->
               { book with receipts = Observed.unreported;
                 selected_receipt = None; next_before_seq = None }
             | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ -> book
           in
           let failure = match err with
             | Msg.Http_error { status = 503; body; _ } when Wire_wardrobe.receipts_rebuilding body ->
                 let reason = Say.resolve m.lang (Say.make ~ko:"영수증 이력을 복구하고 있습니다."
                     ~en:"Purchase receipts are being rebuilt.") in
                 Observed.failure ~reason ~retryable:true ~at:now
             | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
                 Msg.read_failure ~request:(Say.make ~ko:"구매 영수증" ~en:"Purchase receipts") ~at:now err
           in
           { book with receipts = Observed.settle (Observed.answer_failed failure) book.receipts }
       in
       let next = { m with work = { m.work with receipt_book = Some book } } in
       let follow_up =
         match result with
         | Ok _ ->
             if Observed.is_stale book.receipts
             then View_fetches.fetches_for_current_view next else []
         | Error (Msg.Http_error { status = (401 | 403); _ } | Msg.Workspace_mismatch _) -> []
         | Error (Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) ->
             (* Once: a failure with no notice behind it asks nothing more. *)
             if noticed then View_fetches.shop_receipt_fetches next else []
       in
       next, follow_up
   | Some _ | None -> m, [])

let keeper_items ~now
    ~(target : Wire_wardrobe.target)
    ~(generation : int)
    (result : (Wire_wardrobe.t, Msg.http_error) result)
    (m : Model.t) =
  (match m.work.wardrobe with
   | Some (held, obs) when target = held && generation = m.work.wardrobe_generation
                          && Model.wardrobe_target ~keeper:target.keeper m = Some target ->
       let answer = match result with
         | Ok value -> Observed.answer ~observed_at:now value
         | Error err -> Observed.answer_failed (Msg.read_failure
             ~request:(Say.make ~ko:"장신구 조회" ~en:"Wardrobe") ~at:now err)
       in
       let obs = Observed.settle answer (Observed.without_value obs) in
       let next = { m with work = { m.work with wardrobe = Some (held, obs) } } in
       (next, if Observed.is_stale obs && Result.is_ok result then View_fetches.fetches_for_current_view next else [])
   | Some _ | None -> (m, []))

let candle_ledger ~now
    (result : (Wire_work.candle_ledger, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok ledger ->
      ( {
          m with
          work = Work_store.apply_candle_ledger ~observed_at:now ledger m.work;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with candle_ledger = settle_failed_read x.candle_ledger })))
        ~source:Health.Source_client_http ~ko:"캔들 원장 조회"
        ~en:"Candle ledger fetch" err m

let work_mutation ~now
    ~(label : Say.t)
    ~(attention_id : string option)
    ~(decision_kind : Work_store.decision_kind option)
    ~(target_id : string option)
    ~(keeper : string option)
    (result : (unit, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok () ->
      let attention_query =
        if
          Option.is_none m.nav.inspector
          && Nav.equal_workspace m.nav.workspace Nav.Work
          && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
        then m.work.filter_query
        else ""
      in
      let attention =
        match attention_id with
        | Some id ->
            Attention.advance_after_resolution ~query:attention_query
              ~resolved_id:id m.attention
        | None -> m.attention
      in
      let work =
        match decision_kind, target_id with
        | Some kind, Some tid ->
            Work_store.record_decision ~at_unix:m.freshness.last_wall_unix ~kind
              ~target_id:tid ~keeper ~summary:(Say.resolve m.lang label) m.work
        | None, _ | Some _, None -> m.work
      in
      let nav, ask_modal =
        match m.ask_modal, attention_id with
        | Some modal, Some id
          when String.equal id ("ask:" ^ modal.ask.ask_id) ->
            let nav =
              match m.nav.overlay with
              | Some Nav.Ask_answer -> { m.nav with overlay = None }
              | Some
                  ( Nav.Palette
                  | Nav.Account
                  | Nav.Settings _
                  | Nav.Incidents
                  | Nav.Queue_context _
                  | Nav.Inline_action _
                  | Nav.Help
                  | Nav.System_gate _ )
              | None ->
                  m.nav
            in
            (nav, None)
        | Some _, _ | None, _ -> (m.nav, m.ask_modal)
      in
      let work, follow_cmds =
        match decision_kind with
        | Some
            ( Work_store.Decision_gate_approved
            | Work_store.Decision_gate_rejected ) ->
            ( Work_store.invalidate_gate work,
              [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_gate_pending } ] )
        | Some (Work_store.Decision_verification_approved | Work_store.Decision_verification_rejected) ->
            let work =
              Work_store.invalidate_verifications work |> Work_store.invalidate_planning
            in
            work,
            [ Cmd.Http_get { epoch = m.epoch; req = View_fetches.verification_requests_read work };
              Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_planning } ]
        | Some
            ( Work_store.Decision_ask_answered
            | Work_store.Decision_tool_approved
            | Work_store.Decision_tool_denied
            | Work_store.Decision_goal_confirmed )
        | None ->
            work, []
      in
      let next =
        { m with nav; ask_modal; attention; work }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      in
      (next, follow_cmds)
  | Error err ->
      let failed, cmds =
        fail_decision_post ~now ~attention_id ~context:label err m
      in
      let ask_modal =
        match err, failed.ask_modal, attention_id with
        | Msg.Workspace_mismatch _, _, _ -> None
        | ( (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _)
          , Some modal
          , Some id )
          when String.equal id ("ask:" ^ modal.ask.ask_id) ->
            Some
              {
                modal with
                submitting = false;
                error = Some (Msg.http_error_summary err);
              }
        | (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _), _, _ ->
            failed.ask_modal
      in
      ({ failed with ask_modal }, cmds)

let tool_approval ~now
    ~(keeper : string)
    ~(approval_id : string)
    ~(attention_id : string)
    ~(decision : Wire_work.tool_approval_decision)
    (result : (Wire_work.tool_approval_outcome, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok outcome -> (
      let decision_kind, settled_label, noun_ko, noun_en =
        match decision with
        | Wire_work.Tool_approve ->
            ( Work_store.Decision_tool_approved,
              Say.make ~ko:"도구 호출 승인됨" ~en:"Tool call approved",
              "승인",
              "approval" )
        | Wire_work.Tool_deny ->
            ( Work_store.Decision_tool_denied,
              Say.make ~ko:"도구 호출 거절됨" ~en:"Tool call denied",
              "거절",
              "denial" )
      in
      let resolve ~level label =
        let work =
          Work_store.record_decision ~at_unix:m.freshness.last_wall_unix
            ~kind:decision_kind ~target_id:approval_id ~keeper:(Some keeper)
            ~summary:(Say.resolve m.lang label) m.work
        in
        let attention_query =
          if
            Option.is_none m.nav.inspector
            && Nav.equal_workspace m.nav.workspace Nav.Work
            && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
          then m.work.filter_query
          else ""
        in
        let attention =
          Attention.advance_after_resolution ~query:attention_query
            ~resolved_id:attention_id m.attention
        in
        ({ m with attention; work } |> Model.with_toast ~now ~level label, [])
      in
      match outcome with
      | Wire_work.Tool_approval_settled ->
          resolve ~level:Model.Toast_success settled_label
      | Wire_work.Tool_approval_remembered ->
          resolve ~level:Model.Toast_info
            (Say.make
               ~ko:
                 ("기다림이 끝난 호출이라 같은 호출을 다시 할 때 " ^ noun_ko
                ^ "이 적용됩니다")
               ~en:
                 ("The call had stopped waiting; the " ^ noun_en
                ^ " applies when the same call is retried"))
      | Wire_work.Tool_approval_no_waiting_call ->
          (* Nothing received the decision, so no decision is recorded and
             the held approvals are read again instead of dropping the item
             here. *)
          let next =
            {
              m with
              attention = Attention.clear_in_flight ~id:attention_id m.attention;
            }
            |> on_work (fun (x : Work_store.t) ->
                   { x with tool_approvals = Observed.invalidate x.tool_approvals })
            |> Model.with_toast ~now ~level:Model.Toast_warning
                 (Say.make
                    ~ko:("기다리는 호출이 없어 " ^ noun_ko ^ "이 적용되지 않았습니다")
                    ~en:
                      ("No call was waiting, so the " ^ noun_en
                     ^ " was not applied"))
          in
          (next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_tool_approvals } ]))
  | Error err ->
      let context =
        match decision with
        | Wire_work.Tool_approve ->
            Say.make ~ko:"도구 호출 승인" ~en:"Tool call approval"
        | Wire_work.Tool_deny -> Say.make ~ko:"도구 호출 거절" ~en:"Tool call denial"
      in
      fail_decision_post ~now ~attention_id:(Some attention_id) ~context err m

let harness_health_started (since_ns : Clock.Mono.t) (m : Model.t) =
  ( { m with
      work =
        Work_store.start_harness_read
          ~read:(Cmd.read_of_get ~epoch:m.epoch ~now:since_ns Cmd.Get_harness_health)
          m.work }
  , [] )

let harness_health ~now
    (result : (Wire_work.harness_health, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok hh ->
      ( {
          m with
          work = Work_store.apply_harness_health ~observed_at:now hh m.work;
        }
      , [] )
  | Error err ->
      let request = Say.make ~ko:"하네스 상태 조회" ~en:"Harness health fetch" in
      let failure = Msg.read_failure ~request ~at:now err in
      Update_reply_failure.err_reply ~now ~fail:(on_work (Work_store.fail_harness_read failure))
        ~source:Health.Source_client_http ~ko:request.ko ~en:request.en err m

let verification_evidence ~now
    ~(verification_id : string)
    (result : (Wire_work.verification_evidence_bundle, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok bundle ->
      if not (verification_evidence_matches_active m verification_id) then
        (m, [])
      else
        ( {
            m with
            work =
              Work_store.apply_verification_evidence ~observed_at:now
                ~verification_id bundle m.work;
          }
        , [] )
  | Error err -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          Update_reply_failure.err_reply ~now ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"검증 증거 조회" ~en:"Verification evidence fetch" err m
      | Msg.Http_error { status = 401 | 403; _ } ->
          if not (verification_evidence_matches_active m verification_id) then
            (m, [])
          else
            let work =
              Work_store.mark_verification_evidence_denied ~at:now
                ~reason:(Msg.http_error_detail err) m.work
            in
            ({ m with work }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (verification_evidence_matches_active m verification_id) then
            (m, [])
          else
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_work (fun (x : Work_store.t) ->
                     {
                       x with
                       verification_evidence =
                         settle_failed_read x.verification_evidence;
                     })))
              ~source:Health.Source_client_http ~ko:"검증 증거 조회"
              ~en:"Verification evidence fetch" err m)

let verification_summary ~now
    (result : (Wire_work.verification_summary, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok summary ->
      ( {
          m with
          work =
            Work_store.apply_verification_summary ~observed_at:now summary m.work;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_summary = settle_failed_read x.verification_summary;
               })))
        ~source:Health.Source_client_http ~ko:"검증 요약 조회"
        ~en:"Verification summary fetch" err m

let accepts_verification_reply (m : Model.t) generation =
  let pending =
    match m.work.verification_specs with
    | Observed.Loading read | Value { reading = Reading read; _ } ->
        Some (read.epoch, m.work.verification_specs_generation)
    | Value { reading = Idle | Read_failed _; _ }
    | Absent | Unreported | Failed _ -> None
  in
  let same (epoch, id) (other, incoming) = Epoch.equal epoch other && Int.equal id incoming in
  Verification_report_laws.Reply.accepts same pending (m.epoch, generation)

let verification_specs ~now ~generation
    (result : (Wire_work.verification_specs, Msg.http_error) result)
    (m : Model.t) =
  let request = Say.make ~ko:"Rocq 검증 및 외부 명세 조회" ~en:"Verification specs fetch" in
  match result with
  | Error (Msg.Workspace_mismatch _ as err) ->
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context:request err m
  | Ok _ | Error _ when not (accepts_verification_reply m generation) -> (m, [])
  | Ok specs ->
      ( {
          m with
          work =
            Work_store.apply_verification_specs ~observed_at:now specs m.work;
        }
      , [] )
  | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_specs = settle_failed_read x.verification_specs;
               })))
        ~source:Health.Source_client_http ~ko:request.ko ~en:request.en err m

let verification_tlc_results ~now
    (result : (Wire_work.verification_tlc_results, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok tlc ->
      ( {
          m with
          work =
            Work_store.apply_verification_tlc_results ~observed_at:now tlc m.work;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_tlc_results =
                   settle_failed_read x.verification_tlc_results;
               })))
        ~source:Health.Source_client_http ~ko:"TLC 결과 조회"
        ~en:"TLC results fetch" err m

let gate_snapshot ~now
    (result : (Wire_work.gate_snapshot, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok snap ->
      let work = Work_store.apply_gate_snapshot ~observed_at:now snap m.work in
      (Model.rebuild_attention { m with work }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 gate_snapshot = settle_failed_read x.gate_snapshot;
                 gate_pending = settle_failed_read x.gate_pending;
               })))
        ~source:Health.Source_client_http ~ko:"게이트 스냅샷 조회"
        ~en:"Gate snapshot fetch" err m

let tool_approval_modes ~now
    (result : (Wire_work.tool_approval_modes_snapshot, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok modes ->
      let work =
        Work_store.apply_tool_approval_modes ~observed_at:now modes m.work
      in
      ({ m with work }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  tool_approval_modes = Observed.absent;
                  tool_approval_modes_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_work (fun (x : Work_store.t) ->
                   {
                     x with
                     tool_approval_modes = settle_failed_read x.tool_approval_modes;
                   })))
            ~source:Health.Source_client_http ~ko:"키퍼 도구 승인 모드 조회"
            ~en:"Tool approval modes fetch" err m)

let late_approval_journal_fault_reason = function
  | Wire_work.Late_journal_corrupt ->
      "the late-approval journal is corrupt and stays fenced"
  | Wire_work.Late_journal_unavailable ->
      "the late-approval journal is unavailable"

let late_approval_attempts ~now
    (result : (Wire_work.late_approval_read, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok (Wire_work.Late_approval_attempts attempts) ->
      let work =
        Work_store.apply_late_approval_attempts ~observed_at:now attempts m.work
      in
      ({ m with work }, [])
  | Ok (Wire_work.Late_approval_journal_fault fault) ->
      ( on_work
          (fun (x : Work_store.t) ->
            {
              x with
              late_approval_attempts =
                Update_reply_failure.settle_failed ~now
                  ~reason:(late_approval_journal_fault_reason fault)
                  ~retryable:false x.late_approval_attempts;
            })
          m
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  late_approval_attempts = Observed.absent;
                  late_approval_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  late_approval_attempts = Observed.unreported;
                  late_approval_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_work (fun (x : Work_store.t) ->
                   {
                     x with
                     late_approval_attempts =
                       settle_failed_read x.late_approval_attempts;
                   })))
            ~source:Health.Source_client_http ~ko:"늦은 승인 시도 조회"
            ~en:"Late-approval attempts fetch" err m)

let gate_mutation ~now
    ~(label : Say.t)
    ~(refresh_gate : bool)
    ~(refresh_modes : bool)
    ~(refresh_late : bool)
    (result : (unit, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok () ->
      let m = if refresh_gate then { m with work = Work_store.invalidate_gate m.work } else m in
      let cmds =
        (if refresh_gate then
           [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_gate_pending } ]
         else [])
        @ (if refresh_modes then
             [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_tool_approval_modes } ]
           else [])
        @
        if refresh_late then
          [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_late_approval_attempts } ]
        else []
      in
      (Model.with_toast ~now ~level:Model.Toast_success label m, cmds)
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:label err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
