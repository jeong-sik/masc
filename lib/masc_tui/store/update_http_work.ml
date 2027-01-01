open Masc_tui_core
open Masc_tui_protocol

(* The server can refuse a decision inside a 200 answer, and that arrives as a
   [Decode_error] that carries the server's reason. The dialog it was sent from
   may be closed by then, so the toast says the reason. *)
let failure_notice err =
  match err with
  | Msg.Decode_error reason ->
      Say.literal
        (Text_util.sanitize_single_line (Chat_secrets.scrub_secrets_in_text reason))
  | Msg.Transport _ | Msg.Http_error _ | Msg.Workspace_mismatch _ ->
      Msg.http_error_summary err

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
  (Model.with_toast ~now ~level:Model.Toast_error (failure_notice err) next, cmds)

let verification_evidence_matches_active (m : Model.t) verification_id =
  match Model.active_inspector m with
  | Some (Nav.Verification_inspector vid) ->
      String.equal vid verification_id
  | Some
      ( Nav.Tool_inspector _
      | Nav.Skill_inspector _
      | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
  | None ->
      false

let on_work f (m : Model.t) = { m with work = f m.work }

let planning_goals ~now (goals : Wire_goals.goal list) (m : Model.t) =
  let work =
    Work_store.apply_planning_goals ~observed_at:now goals m.work
    |> Work_store.await_planning_tasks
         ~read:(Cmd.read_of_get ~epoch:m.epoch ~now Cmd.Get_planning)
  in
  (Model.rebuild_attention { m with work }, [])

let planning ~now
    (result : (Wire_planning.planning_snapshot, Msg.planning_failure) result)
    (m : Model.t) =
  match result with
  | Ok planning ->
      let work = Work_store.apply_planning_tasks ~observed_at:now planning m.work in
      ({ m with work } |> Pulse_scorecard.sync_effective_scorecard, [])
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

let planning_backlog
    (counts : Wire_planning.task_backlog_counts)
    (m : Model.t) =
  let work = Work_store.apply_backlog_counts counts m.work in
  ({ m with work } |> Pulse_scorecard.sync_effective_scorecard, [])

let verifications ~now
    ~(view : [ `All | `Pending ])
    ~(generation : int)
    (result : (Wire_verification.verification_snapshot, Msg.http_error) result)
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
            Update_reply_failure.rejected_read ~now ~source:Health.Source_client_http
              ~summary:(Say.make ~ko:"검증 대기열 읽기 실패" ~en:"Verification backlog read failed")
              ~retryable:true
              ~fail:(fun failure -> on_work (Work_store.fail_verifications ~coverage failure))
              raw m
        | Some (Backlog_recovered _) | None ->
            ( { m with work = Work_store.apply_verifications ~coverage ~observed_at:now requests m.work }
              |> Pulse_scorecard.sync_effective_scorecard
            , [] ))

let schedules ~now
    (result : (Wire_schedules.schedule_row list * string option, Msg.http_error) result)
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
        ~source:Health.Source_client_http ~ko:"예약 조회"
        ~en:"Schedules fetch" err m

let schedule_page ~now
    (query : Wire_schedules.schedule_page_query)
    (result : (Wire_schedules.schedule_page, Msg.http_error) result)
    (m : Model.t) =
  if not (Int.equal query.generation m.work.schedule_query.generation) then
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now
          ~source:Health.Source_client_http ~ko:"예약 원장 조회"
          ~en:"Schedule ledger fetch" err m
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
            Option.bind current (fun (row : Wire_schedules.schedule_row) ->
                List.find_index
                  (fun (candidate : Wire_schedules.schedule_row) ->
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
    (query : Wire_schedules.schedule_history_query)
    (result : (Wire_schedules.schedule_history, Msg.http_error) result)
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
  | Some _ | None ->
      (match result with
      | Ok _ -> (m, [])
      | Error err ->
          Update_reply_failure.stale_err_reply ~now
            ~source:Health.Source_client_http ~ko:"회차 원장 조회"
            ~en:"Schedule run history fetch" err m))

let asks ~now ~generation
    (result : (Wire_approvals.ask_row list, Msg.http_error) result)
    (m : Model.t) =
  if not (Int.equal generation m.attention.ask_reads.generation) then
    match result with
    | Ok _ -> m, []
    | Error err ->
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"질문 목록 조회" ~en:"Asks fetch" err m
  else match result with
  | Ok asks ->
      let work = Work_store.apply_asks ~observed_at:now asks m.work in
      let attention =
        if Observed.is_stale work.asks then m.attention
        else { m.attention with ask_reads = Attention.confirmed_read m.attention.ask_reads }
      in
      (Model.rebuild_attention { m with work; attention }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with asks = settle_failed_read x.asks })))
        ~source:Health.Source_client_http ~ko:"질문 목록 조회"
        ~en:"Asks fetch" err m

let tool_approvals ~now ~generation
    (result : (Wire_approvals.held_tool_approval list, Msg.http_error) result)
    (m : Model.t) =
  if not (Int.equal generation m.attention.tool_reads.generation) then
    match result with
    | Ok _ -> m, []
    | Error err ->
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"도구 승인 대기 조회" ~en:"Tool approvals fetch" err m
  else match result with
  | Ok approvals ->
      let work =
        Work_store.apply_tool_approvals ~observed_at:now approvals m.work
      in
      let attention =
        if Observed.is_stale work.tool_approvals then m.attention
        else { m.attention with tool_reads = Attention.confirmed_read m.attention.tool_reads }
      in
      (Model.rebuild_attention { m with work; attention }, [])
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
       (match result with
        | Ok page ->
            let book =
              Work_store.settle_receipt_page ~observed_at:now ~before_seq page book
            in
            let next = { m with work = { m.work with receipt_book = Some book } } in
            let follow_up =
              if Observed.is_stale book.receipts
              then View_fetches.fetches_for_current_view next else []
            in
            (next, follow_up)
        | Error (Msg.Workspace_mismatch _ as err) ->
            Update_reply_failure.err_reply ~now ~fail:Fun.id
              ~source:Health.Source_client_http ~ko:"구매 영수증 조회"
              ~en:"Purchase receipts fetch" err m
        | Error (Msg.Http_error { status = (401 | 403); _ } as err) ->
            let failure =
              Msg.read_failure ~request:(Say.make ~ko:"구매 영수증" ~en:"Purchase receipts") ~at:now err
            in
            let book =
              { book with
                receipts = Observed.settle (Observed.answer_failed failure) Observed.unreported;
                selected_receipt = None;
                next_before_seq = None;
              }
            in
            ({ m with work = { m.work with receipt_book = Some book } }, [])
        | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) as err) ->
            let failure = match err with
              | Msg.Http_error { status = 503; body; _ } when Wire_wardrobe.receipts_rebuilding body ->
                  let reason = Say.resolve m.lang (Say.make ~ko:"영수증 이력을 복구하고 있습니다."
                      ~en:"Purchase receipts are being rebuilt.") in
                  Observed.failure ~reason ~retryable:true ~at:now
              | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
                  Msg.read_failure ~request:(Say.make ~ko:"구매 영수증" ~en:"Purchase receipts") ~at:now err
            in
            let book =
              { book with receipts = Observed.settle (Observed.answer_failed failure) book.receipts }
            in
            let next, inc_cmds =
              Update_reply_failure.err_reply ~now
                ~fail:(on_work (fun (x : Work_store.t) -> { x with receipt_book = Some book }))
                ~source:Health.Source_client_http ~ko:"구매 영수증 조회"
                ~en:"Purchase receipts fetch" err m
            in
            (* Once: a failure with no notice behind it asks nothing more. *)
            let follow_up =
              if noticed && Epoch.equal next.epoch m.epoch
              then View_fetches.shop_receipt_fetches next else []
            in
            (next, inc_cmds @ follow_up))
   | Some _ | None ->
       (match result with
        | Ok _ -> (m, [])
        | Error err ->
            Update_reply_failure.stale_err_reply ~now
              ~source:Health.Source_client_http ~ko:"구매 영수증 조회"
              ~en:"Purchase receipts fetch" err m))

let keeper_items ~now
    ~(target : Wire_wardrobe.target)
    ~(generation : int)
    (result : (Wire_wardrobe.t, Msg.http_error) result)
    (m : Model.t) =
  (match m.work.wardrobe with
   | Some (held, obs) when target = held && generation = m.work.wardrobe_generation
                          && Model.wardrobe_target ~keeper:target.keeper m = Some target ->
       (match result with
        | Ok value ->
            let obs =
              Observed.settle (Observed.answer ~observed_at:now value) (Observed.without_value obs)
            in
            let next = { m with work = { m.work with wardrobe = Some (held, obs) } } in
            (next, if Observed.is_stale obs then View_fetches.fetches_for_current_view next else [])
        | Error err ->
            Update_reply_failure.read_err_reply ~now
              ~fail:(fun { settle_failed_read } ->
                on_work (fun (x : Work_store.t) ->
                  { x with wardrobe = Some (held, settle_failed_read (Observed.without_value obs)) }))
              ~source:Health.Source_client_http ~ko:"장신구 조회"
              ~en:"Wardrobe" err m)
   | Some _ | None ->
       (match result with
        | Ok _ -> (m, [])
        | Error err ->
            Update_reply_failure.stale_err_reply ~now
              ~source:Health.Source_client_http ~ko:"장신구 조회"
              ~en:"Wardrobe" err m))

let candle_ledger ~now
    (result : (Wire_candle.candle_ledger, Msg.http_error) result)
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
        ~source:Health.Source_client_http ~ko:"Candle 원장 조회"
        ~en:"Candle ledger fetch" err m

let decision_needs_refresh = function
  | Msg.Transport _ | Msg.Decode_error _ -> true
  | Msg.Http_error { status; _ } -> status = 408 || status = 409 || status >= 500
  | Msg.Workspace_mismatch _ -> false

(* Retire the old reservation as well as its replies. Otherwise an earlier
   notice can mark the first post-decision read stale, or its pending GET
   can block the read that needs to observe the write. *)
let refresh_asks ~check (m : Model.t) cmds =
  let attention =
    { m.attention with ask_reads = Attention.after_decision ~check m.attention.ask_reads }
  in
  let work = { m.work with asks = Observed.settle Observed.answer_not_ready m.work.asks } in
  let next = { m with attention; work } in
  next, Cmd.Http_get { epoch = m.epoch; req = View_fetches.asks_read next } :: cmds

let refresh_tools ~check (m : Model.t) cmds =
  let attention =
    { m.attention with tool_reads = Attention.after_decision ~check m.attention.tool_reads }
  in
  let work =
    { m.work with
      tool_approvals = Observed.settle Observed.answer_not_ready m.work.tool_approvals }
  in
  let next = { m with attention; work } in
  next, Cmd.Http_get { epoch = m.epoch; req = View_fetches.tool_approvals_read next } :: cmds

let refresh_verdict ~epoch work =
  let work = Work_store.invalidate_verifications work |> Work_store.invalidate_planning in
  work,
  [ Cmd.Http_get { epoch; req = View_fetches.verification_requests_read work };
    Cmd.Http_get { epoch; req = Cmd.Get_planning } ]

let work_mutation ?(level = Model.Toast_success) ~now
    ~(label : Say.t)
    ~(attention_id : string option)
    ~(decision_kind : Work_store.decision_kind option)
    ~(target_id : string option)
    ~(keeper : string option)
    (result : (unit, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok () ->
      let m =
        match decision_kind, target_id with
        | Some Work_store.Decision_ask_answered, Some ask_id ->
            (match keeper with
             | Some name ->
                 let keep (row : Wire_approvals.ask_row) =
                   not (String.equal row.keeper name && String.equal row.ask_id ask_id
                        && row.resolution = Wire_approvals.Ask_open)
                 in
                 let work = { m.work with asks = Observed.map (List.filter keep) m.work.asks } in
                 Ask_modal_draft.forget_ask ~owner:(Answer_guard.Keeper name) ~ask_id
                   { m with work }
             | None -> m)
        | Some Work_store.Decision_ask_answered, None
        | Some
            ( Work_store.Decision_tool_approved
            | Work_store.Decision_tool_denied
            | Work_store.Decision_gate_approved
            | Work_store.Decision_gate_rejected
            | Work_store.Decision_goal_confirmed
            | Work_store.Decision_verification_approved
            | Work_store.Decision_verification_rejected )
          , (Some _ | None)
        | None, (Some _ | None) ->
            m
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
          when Option.is_none modal.lane_addon_declaration_id
               && String.equal id (Attention.ask_id ~keeper:modal.ask.keeper ~ask_id:modal.ask.ask_id) ->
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
            refresh_verdict ~epoch:m.epoch work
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
        |> Model.with_toast ~now ~level label
      in
      if decision_kind = Some Work_store.Decision_ask_answered then
        refresh_asks ~check:None next follow_cmds
      else next, follow_cmds
  | Error err ->
      let context = Say.make ~ko:"결정 기록 확인" ~en:"Check decision recording" in
      let failed, cmds =
        fail_decision_post ~now ~attention_id ~context err m
      in
      let ask_modal =
        match err, failed.ask_modal, attention_id with
        | Msg.Workspace_mismatch _, _, _ -> None
        | ( (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _)
          , Some modal
          , Some id )
          when Option.is_none modal.lane_addon_declaration_id
               && String.equal id (Attention.ask_id ~keeper:modal.ask.keeper ~ask_id:modal.ask.ask_id) ->
            Some
              {
                modal with
                submitting = false;
                error = Some (Msg.http_error_summary err);
              }
        | (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _), _, _ ->
            failed.ask_modal
      in
      let failed = { failed with ask_modal } in
      (match decision_kind with
       | Some (Work_store.Decision_verification_approved | Work_store.Decision_verification_rejected)
         when decision_needs_refresh err && Rbac.can_admin failed.auth_session ->
           let work, reads = refresh_verdict ~epoch:failed.epoch failed.work in
           let notice =
             Say.make ~ko:"검증 판정 결과 미확인. 다시 보내기 전에 Task와 검증 요청을 확인해 주세요."
               ~en:"Verdict unconfirmed. Check the Task and submission before sending again."
           in
           let failed = Model.with_toast ~now ~level:Model.Toast_warning notice { failed with work } in
           failed, cmds @ reads
       | Some Work_store.Decision_ask_answered
         when decision_needs_refresh err && Rbac.is_authenticated failed.auth_session ->
           refresh_asks ~check:attention_id failed cmds
       | None
       | Some (Decision_ask_answered | Decision_tool_approved | Decision_tool_denied
              | Decision_gate_approved | Decision_gate_rejected | Decision_goal_confirmed
              | Decision_verification_approved | Decision_verification_rejected) ->
           failed, cmds)

let gate_audit_note = function
  | Wire_gate.No_audit_issue -> None
  | Audit_unconfirmed -> Some (Say.make ~ko:"감사 기록 미확인" ~en:"Audit status unavailable")
  | Audit_write_failed -> Some (Say.make ~ko:"감사 기록 저장 실패" ~en:"Audit write failed")
  | Audit_cleanup_failed -> Some (Say.make ~ko:"감사 기록 정리 실패" ~en:"Audit cleanup failed")

let goal_confirmation_sent ~now ~goal_id ~submission_id result (m : Model.t) =
  let pending = m.work.pending_goal_confirmations in
  if List.assoc_opt goal_id pending = Some submission_id then
    let work = { m.work with pending_goal_confirmations = List.remove_assoc goal_id pending } in
    let label = Say.make ~ko:("목표 완료 확정됨 · " ^ goal_id) ~en:("Goal confirmed · " ^ goal_id) in
    work_mutation ~now ~label ~attention_id:(Some ("goal:" ^ goal_id))
      ~decision_kind:(Some Work_store.Decision_goal_confirmed) ~target_id:(Some goal_id)
      ~keeper:None result { m with work }
  else
    match result with
    | Ok () -> m, []
    | Error err ->
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"목표 완료 확정" ~en:"Goal confirmation" err m

let gate_resolution ~now ~id ~approved
    (result : (Wire_gate.resolution, Msg.http_error) result) (m : Model.t) =
  let attention_id = Some ("gate:" ^ id) in
  let decision_kind, label =
    if approved then
      Work_store.Decision_gate_approved, Say.make ~ko:"게이트 승인됨" ~en:"Gate approved"
    else
      Work_store.Decision_gate_rejected, Say.make ~ko:"게이트 거절됨" ~en:"Gate rejected"
  in
  match result with
  | Error err ->
      let context = Say.make ~ko:"게이트 결정 확인" ~en:"Check gate decision" in
      let failed, cmds = fail_decision_post ~now ~attention_id ~context err m in
      if decision_needs_refresh err then
        ( { failed with work = Work_store.invalidate_gate failed.work }
        , Cmd.Http_get { epoch = failed.epoch; req = Cmd.Get_gate_pending } :: cmds )
      else failed, cmds
  | Ok { rule; audit } ->
      let rule_note =
        match rule with
        | Wire_gate.No_rule_requested -> None
        | Rule_confirmed _ -> Some (Say.make ~ko:"승인 규칙 확인됨" ~en:"Approval rule confirmed")
        | Rule_unconfirmed -> Some (Say.make ~ko:"승인 규칙 확인 필요" ~en:"Check the approval rule")
      in
      let audit_note = gate_audit_note audit in
      let level =
        if Option.is_some audit_note || rule = Wire_gate.Rule_unconfirmed
        then Model.Toast_warning else Model.Toast_success
      in
      let label = Say.concat ~sep:" · " (label :: List.filter_map Fun.id [ rule_note; audit_note ]) in
      work_mutation ~level ~now ~label ~attention_id ~decision_kind:(Some decision_kind)
        ~target_id:(Some id) ~keeper:None (Ok ()) m

let tool_approval ~now
    ~(keeper : string)
    ~(approval_id : string)
    ~(attention_id : string)
    ~(decision : Wire_approvals.tool_approval_decision)
    (result : (Wire_approvals.tool_approval_outcome, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok outcome -> (
      let decision_kind, settled_label, noun_ko, noun_en =
        match decision with
        | Wire_approvals.Tool_approve ->
            ( Work_store.Decision_tool_approved,
              Say.make ~ko:"도구 호출 승인됨" ~en:"Tool call approved",
              "승인",
              "approval" )
        | Wire_approvals.Tool_deny ->
            ( Work_store.Decision_tool_denied,
              Say.make ~ko:"도구 호출 거절됨" ~en:"Tool call denied",
              "거절",
              "denial" )
      in
      let resolve ~level label =
        (* An unrelated read can rebuild attention from these same rows. *)
        let keep (row : Wire_approvals.held_tool_approval) =
          let id = Attention.tool_id ~keeper:row.keeper ~tool_call_id:row.tool_call_id
                     ~approval_id:row.approval_id in
          not (String.equal id attention_id)
        in
        let tool_approvals = Observed.map (List.filter keep) m.work.tool_approvals in
        let work =
          Work_store.record_decision ~at_unix:m.freshness.last_wall_unix
            ~kind:decision_kind ~target_id:approval_id ~keeper:(Some keeper)
            ~summary:(Say.resolve m.lang label) { m.work with tool_approvals }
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
        let next = Model.with_toast ~now ~level label { m with attention; work } in
        refresh_tools ~check:None next []
      in
      match outcome with
      | Wire_approvals.Tool_approval_settled ->
          resolve ~level:Model.Toast_success settled_label
      | Wire_approvals.Tool_approval_remembered ->
          resolve ~level:Model.Toast_info
            (Say.make
               ~ko:
                 ("기다림이 끝난 호출이라 같은 호출을 다시 할 때 " ^ noun_ko
                ^ "이 적용됩니다")
               ~en:
                 ("The call had stopped waiting; the " ^ noun_en
                ^ " applies when the same call is retried"))
      | Wire_approvals.Tool_approval_no_waiting_call ->
          (* Nothing received the decision, so no decision is recorded and
             the held approvals are read again instead of dropping the item
             here. *)
          let next =
            {
              m with
              attention = Attention.clear_in_flight ~id:attention_id m.attention;
            }
            |> Model.with_toast ~now ~level:Model.Toast_warning
                 (Say.make
                    ~ko:("기다리는 호출이 없어 " ^ noun_ko ^ "이 적용되지 않았습니다")
                    ~en:
                      ("No call was waiting, so the " ^ noun_en
                     ^ " was not applied"))
          in
          refresh_tools ~check:(Some attention_id) next [])
  | Error err ->
      let context =
        match decision with
        | Wire_approvals.Tool_approve ->
            Say.make ~ko:"도구 호출 승인" ~en:"Tool call approval"
        | Wire_approvals.Tool_deny -> Say.make ~ko:"도구 호출 거절" ~en:"Tool call denial"
      in
      let failed, cmds = fail_decision_post ~now ~attention_id:(Some attention_id) ~context err m in
      if decision_needs_refresh err && Rbac.is_authenticated failed.auth_session then
        refresh_tools ~check:(Some attention_id) failed cmds
      else failed, cmds

let harness_health_started (since_ns : Clock.Mono.t) (m : Model.t) =
  ( { m with
      work =
        Work_store.start_harness_read
          ~read:(Cmd.read_of_get ~epoch:m.epoch ~now:since_ns Cmd.Get_harness_health)
          m.work }
  , [] )

let harness_health ~now
    (result : (Wire_verification.harness_health, Msg.http_error) result)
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
    (result : (Wire_verification.verification_evidence_bundle, Msg.http_error) result)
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
              Work_store.mark_verification_evidence_denied ~verification_id
                ~at:now ~reason:(Msg.http_error_detail err) m.work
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
                     let held =
                       match Observed.to_option x.verification_evidence with
                       | Some (vid, _) when not (String.equal vid verification_id) ->
                           Observed.unreported
                       | Some _ | None -> x.verification_evidence
                     in
                     {
                       x with
                       verification_evidence = settle_failed_read held;
                       verification_evidence_target = Some verification_id;
                     })))
              ~source:Health.Source_client_http ~ko:"검증 증거 조회"
              ~en:"Verification evidence fetch" err m)

let verification_summary ~now
    (result : (Wire_verification.verification_summary, Msg.http_error) result)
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
    match m.work.verification_rocq with
    | Observed.Loading read | Value { reading = Reading read; _ } ->
        Some (read.epoch, m.work.verification_rocq_generation)
    | Value { reading = Idle | Read_failed _; _ }
    | Absent | Unreported | Failed _ -> None
  in
  let same (epoch, id) (other, incoming) = Epoch.equal epoch other && Int.equal id incoming in
  Verification_report_laws.Reply.accepts same pending (m.epoch, generation)

let verification_rocq ~now ~generation
    (result : (Wire_verification.verification_rocq, Msg.http_error) result)
    (m : Model.t) =
  let request = Say.make ~ko:"Rocq 검증 결과 조회" ~en:"Rocq verification request" in
  match result with
  | Error (Msg.Workspace_mismatch _ as err) ->
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context:request err m
  | Ok _ | Error _ when not (accepts_verification_reply m generation) -> (m, [])
  | Ok observation ->
      ( {
          m with
          work =
            Work_store.apply_verification_rocq ~observed_at:now observation m.work;
        }
      , [] )
  | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err) ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_rocq = settle_failed_read x.verification_rocq;
               })))
        ~source:Health.Source_client_http ~ko:request.ko ~en:request.en err m

let gate_snapshot ~now
    (result : (Wire_gate.gate_snapshot, Msg.http_error) result)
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
    (result : (Wire_gate.tool_approval_modes_snapshot, Msg.http_error) result)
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
            ~source:Health.Source_client_http ~ko:"Keeper 도구 승인 모드 조회"
            ~en:"Tool approval modes fetch" err m)

let late_approval_journal_fault_reason = function
  | Wire_gate.Late_journal_corrupt ->
      "the late-approval journal is corrupt and stays fenced"
  | Wire_gate.Late_journal_unavailable ->
      "the late-approval journal is unavailable"

let late_approval_attempts ~now
    (result : (Wire_gate.late_approval_read, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok (Wire_gate.Late_approval_attempts attempts) ->
      let work =
        Work_store.apply_late_approval_attempts ~observed_at:now attempts m.work
      in
      ({ m with work }, [])
  | Ok (Wire_gate.Late_approval_journal_fault fault) ->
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

let gate_receipt_notice label (receipt : Wire_gate_mutation.mutation_receipt) =
  let open Wire_gate_mutation in
  let note ~warn detail =
    ( (if warn then Model.Toast_warning else Model.Toast_success)
    , Say.concat ~sep:" · " [ detail; label ] )
  in
  let remaining count =
    Say.make ~ko:(Printf.sprintf "결과 미확인 %d건" count)
      ~en:(Printf.sprintf "%d uncertain" count)
  in
  match receipt with
  | Retry_requested -> Model.Toast_success, label
  | Audited_change audit ->
      (match gate_audit_note audit with
       | Some warning -> note ~warn:true warning
       | None -> Model.Toast_success, label)
  | Late_uncertain_remaining n ->
      if n = 0 then Model.Toast_success, label else note ~warn:true (remaining n)
  | Journal_restored { uncertain; skipped } ->
      if uncertain = 0 && skipped = 0 then Model.Toast_success, label
      else
        note ~warn:true
          (Say.concat ~sep:" · "
             [ Say.make ~ko:(Printf.sprintf "건너뜀 %d행" skipped)
                 ~en:(Printf.sprintf "%d rows skipped" skipped)
             ; remaining uncertain ])
  | Mode_changed { recovery; replaced_unreadable } ->
      let warning, notes =
        match recovery with
        | Recovery_not_requested -> false, []
        | Recovery_failed -> true, [ Say.make ~ko:"대기 요청 복구 실패" ~en:"Recovery failed" ]
        | Recovery_unconfirmed ->
            true, [ Say.make ~ko:"대기 요청 복구 미확인" ~en:"Recovery unconfirmed" ]
        | Recovery_progress { started; queued; failed; blockers } ->
            ( failed > 0 || blockers > 0 || queued > 0
            , [ Say.make
                  ~ko:(Printf.sprintf "복구 실패 %d · 대기 %d · 차단 %d · 시작 %d" failed queued blockers started)
                  ~en:(Printf.sprintf "Recovery: %d failed, %d queued, %d blocked, %d started"
                         failed queued blockers started) ] )
      in
      let notes =
        if replaced_unreadable then
          Say.make ~ko:"이전 모드 읽기 실패" ~en:"Previous mode unreadable" :: notes
        else notes
      in
      ( (if warning || replaced_unreadable then Model.Toast_warning else Model.Toast_success)
      , Say.concat ~sep:" · " (notes @ [ label ]) )

let gate_mutation ~now ~(label : Say.t) ~(reread : Msg.gate_read) result (m : Model.t) =
  let refresh (m : Model.t) cmds =
    let next, req =
      match reread with
      | Gate_requests -> ({ m with work = Work_store.invalidate_gate m.work }, Cmd.Get_gate_pending)
      | Approval_modes -> (m, Cmd.Get_tool_approval_modes)
      | Late_approvals -> (m, Cmd.Get_late_approval_attempts)
    in
    next, cmds @ [ Cmd.Http_get { epoch = next.epoch; req } ]
  in
  match result with
  | Ok receipt ->
      let level, notice = gate_receipt_notice label receipt in
      refresh (Model.with_toast ~now ~level notice m) []
  | Error err ->
      let context = Say.make ~ko:"Gate 변경 확인" ~en:"Check Gate change" in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context err m
      in
      if decision_needs_refresh err then
        let notice =
          Say.make ~ko:"Gate 변경 결과 미확인 · 다시 보내기 전에 현재 상태를 확인하세요"
            ~en:"Gate change unconfirmed. Check the current state before submitting again."
        in
        refresh (Model.with_toast ~now ~level:Model.Toast_warning notice next) cmds
      else
        (Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds)
