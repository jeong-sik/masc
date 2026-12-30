open Masc_tui_core
open Masc_tui_protocol

let on_fleet f (m : Model.t) = { m with fleet = f m.fleet }

let release_keeper_interrupt ~now ~keeper ~target (m : Model.t) =
  match target with
  | `Turn_token interrupt_token ->
      {
        m with
        fleet = Fleet_turn_interrupts.clear_turn_interrupting ~keeper ~interrupt_token m.fleet;
      }
  | `Operation_id operation_id ->
      {
        m with
        fleet =
          Fleet_turn_interrupts.set_operation_interrupting ~keeper ~operation_id
            ~interrupting:false m.fleet;
        drafts =
          Drafts.set_operation_interrupting ~now ~keeper ~operation_id
            ~interrupting:false m.drafts;
      }

let continue_turn_refresh (m : Model.t) (next, cmds) =
  if m.fleet.turns_refresh_queued && Epoch.equal next.Model.epoch m.epoch then
    (next, Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns } :: cmds)
  else (next, cmds)

let expected_keeper_observer (m : Model.t) =
  match m.server_identity.observer_instance_id with
  | Some _ as owner -> owner
  | None -> Fleet_roster.roster_observer_instance_id m.fleet

let roster_updated (m : Model.t) (fleet : Fleet_state.t) =
  let runtime =
    Runtime_spend_store.sync_keeper_companies (Fleet_state.keepers_list fleet) m.runtime
  in
  let drafts =
    match m.drafts.active_keeper, fleet.selected_keeper with
    | None, Some name -> Drafts.set_active_keeper name m.drafts
    | Some _, _ | None, None -> m.drafts
  in
  let infra, changed_target =
    Infra_store.sync_sandbox_roster ~previous:m.fleet ~fleet m.infra
  in
  let next =
    { m with fleet; runtime; drafts; infra }
    |> Nav_jump.sync_config_for_keeper_view
    |> Pulse_scorecard.sync_effective_scorecard
  in
  (* A name can leave and rejoin before its previous GET finishes.
     Forget its outstanding or settled surface even outside Tools. *)
  let next =
    match Tool_dashboard.current_surface next.runtime.tools_dashboard with
    | Observed.Unreported -> next
    | Value _ | Loading _ | Absent | Failed _ ->
        let tools_dashboard = Tool_dashboard.select ~keeper:(Model.tools_surface_keeper next)
            next.runtime.tools_dashboard in
        {next with runtime = {next.runtime with tools_dashboard}}
  in
  (* A roster change can mean a finished turn, which leaves the Context
     tab's turn records stale; the drawer opens over any view. *)
  let cmds =
    if Fleet_roster.roster_refresh_required fleet then
      [Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keepers_roster }]
    else if
      Nav.equal_workspace next.nav.workspace Nav.Keepers
      && Option.is_none next.nav.inspector
      && Option.is_some fleet.selected_keeper
    then View_fetches.fetches_for_current_view next
    else
      let detail =
        if changed_target && Nav.equal_workspace next.nav.workspace Nav.Infra
        then View_fetches.sandbox_detail_fetch next
        else []
      in
      detail @ View_fetches.tools_roster_reads ~before:m next @ View_fetches.overlay_fetches next
  in
  (next, cmds)

let dashboard_shell ~now
    (result : (Wire_dashboard_shell.dashboard_shell, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok shell ->
      let freshness, fleet0 =
        match shell.generated_at_unix with
        | Some ts when ts > m.freshness.last_wall_unix ->
            ( { m.freshness with last_wall_unix = ts }
            , Fleet_roster.set_wall_unix ts m.fleet )
        | Some _ | None -> (m.freshness, m.fleet)
      in
      let m1 =
        {
          m with
          freshness;
          fleet = Fleet_roster.apply_shell ~observed_at:now shell fleet0;
        }
        |> Pulse_scorecard.sync_effective_scorecard
      in
      (m1, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_state.t) ->
               { x with shell = settle_failed_read x.shell })))
        ~source:Health.Source_client_http ~ko:"대시보드 셸 조회"
        ~en:"Dashboard shell fetch" err m

let keepers_roster ~now ~(started_at : Clock.Mono.t)
    (result : (Wire_keepers_roster.keepers_roster * Wire_keepers_roster.keeper_roster_extras option * string option,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok _ when not (Fleet_roster.current_roster_read ~started_at m.fleet) -> (m, [])
  | Error err when not (Fleet_roster.current_roster_read ~started_at m.fleet) ->
      Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
        ~ko:"Keeper 목록 조회" ~en:"Keepers roster fetch" err m
  | Ok (roster, extras, observer_instance_id) ->
      (match expected_keeper_observer m, observer_instance_id with
       | Some previous, Some observed when not (String.equal previous observed) ->
           Update_incident.handle_workspace_mismatch ~now ~expected:(expected_keeper_observer m) ~observed:observer_instance_id
             ~message:"Keeper roster workspace changed" m
       | None, (Some _ | None) | Some _, (Some _ | None) ->
           let replace_turns = Fleet_turns.turns_owner_changed ~observer_instance_id m.fleet in
           let fleet =
             if replace_turns then Fleet_turns.clear_turns_scope ~since:now m.fleet
             else m.fleet
           in
           let next, cmds = roster_updated m
             (Fleet_roster.observe_roster ~observer_instance_id ~started_at
                ~observed_at:now roster extras fleet) in
           if replace_turns then
             next, Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keeper_turns } :: cmds
           else next, cmds)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_state.t) ->
               { x with keepers = settle_failed_read x.keepers })))
        ~source:Health.Source_client_http ~ko:"Keeper 목록 조회"
        ~en:"Keepers roster fetch" err m

let keeper_row ~now ~keeper ~observer_instance_id ~(started_at : Clock.Mono.t)
    (result : (Wire_keepers_roster.named_roster_row * Wire_keepers_roster.candle_observation option,
       Msg.http_error)
      result)
    (m : Model.t) =
  let stale =
    not (Option.equal String.equal (Some observer_instance_id)
           (Fleet_roster.roster_observer_instance_id m.fleet))
    || Option.exists (fun current -> not (String.equal observer_instance_id current))
         m.server_identity.observer_instance_id
    || not (Fleet_roster.current_keeper_row_read ~keeper ~started_at m.fleet)
  in
  match result with
  | Ok _ when stale -> (m, [])
  | Error err when stale ->
      Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
        ~ko:"Keeper 행 조회" ~en:"Keeper row fetch" err m
  | Ok row ->
      roster_updated m (Fleet_roster.observe_keeper_row ~keeper ~started_at row m.fleet)
  | Error err ->
      let next, cmds = Update_reply_failure.err_reply ~now
        ~fail:(on_fleet (Fleet_roster.require_roster_read ~since:started_at))
        ~source:Health.Source_client_http ~ko:"Keeper 행 조회" ~en:"Keeper row fetch" err m in
      (match err with
       | Msg.Workspace_mismatch _ -> (next, cmds)
       | Msg.Http_error _ | Msg.Decode_error _ | Msg.Transport _ ->
           (next, Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keepers_roster } :: cmds))

let keeper_turns ~now ~(started_at : Clock.Mono.t)
    (result : (Wire_keeper_turns.keeper_turn_row list * string option,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok _ when not (Fleet_turns.current_turns_scope ~started_at m.fleet) -> (m, [])
  | Error err when not (Fleet_turns.current_turns_scope ~started_at m.fleet) ->
      Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
        ~ko:"Keeper 턴 상태 조회" ~en:"Keeper turns fetch" err m
  | Ok (rows, observer_instance_id) ->
      let expected =
        match expected_keeper_observer m with
        | Some _ as owner -> owner
        | None -> m.fleet.turns_observer_instance_id
      in
      (match expected, observer_instance_id with
       | Some previous, Some observed when not (String.equal previous observed) ->
           Update_incident.handle_workspace_mismatch ~now ~expected ~observed:observer_instance_id
             ~message:"Keeper turns workspace changed" m
       | None, (Some _ | None) | Some _, (Some _ | None) ->
           (* The Owner slot may be idle while this client's operation still has
              unread chunks. Its stream and journal settle the exact request. *)
           continue_turn_refresh m
             ({ m with fleet = Fleet_turns.apply_turns ?observer_instance_id ~observed_at:now rows m.fleet }, []))
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_state.t) ->
               { x with
                 turns = settle_failed_read x.turns;
                 turns_background_refresh = false;
                 turns_refresh_queued = false;
               })))
        ~source:Health.Source_client_http ~ko:"Keeper 턴 상태 조회"
        ~en:"Keeper turns fetch" err m
      |> continue_turn_refresh m

let keeper_turn_records ~now ~keeper
    (result : (Wire_turn_context_fill.keeper_turn_records, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok records ->
      ( {
          m with
          fleet =
            Fleet_transcript_view.set_turn_records ~keeper
              (Observed.settle
                 (Observed.answer ~observed_at:now records)
                 (Fleet_transcript_view.turn_records_for ~keeper m.fleet))
              m.fleet;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_state.t) ->
               Fleet_transcript_view.set_turn_records ~keeper
                 (settle_failed_read (Fleet_transcript_view.turn_records_for ~keeper x))
                 x)))
        ~source:(Health.Source_keeper keeper) ~ko:"턴 기록 조회"
        ~en:"Turn records fetch" err m

let turn_interrupt ~now ~keeper ~(target : Cmd.keeper_turn_interrupt_target)
    (result : (Wire_turn_interrupt.turn_interrupt_response, Msg.http_error) result) (m : Model.t) =
  let open Wire_turn_interrupt in
  (* Only a fresh turns read can replace current control. A late receipt
     cannot release a different operation or announce it as stopped. *)
  let current = Chat_live_phase.interrupt_target_pending ~model:m ~keeper target in
  let notice ~level text model =
    if not current then model
    else Model.with_toast ~now ~level
        (Say.concat ~sep:" · " [ Say.literal (Text_util.sanitize_single_line keeper); text ]) model
  in
  let release () = release_keeper_interrupt ~now ~keeper ~target m in
  let refresh (next : Model.t) cmds =
    let read req = Cmd.Http_get { epoch = next.epoch; req } in
    next, cmds @ [ read (Cmd.recent_chat_history ~keeper); read Cmd.Get_keeper_turns ]
  in
  match result with
  | Ok response ->
      let next =
        match response with
        | Signal_sent ->
            notice ~level:Model.Toast_info
              (Say.make ~ko:"턴 중단 신호 전송됨 · 종료 대기 중" ~en:"Signal sent · waiting for turn to end") m
        | Pending_control_invalidated ->
            notice ~level:Model.Toast_info
              (Say.make ~ko:"이전 제어 요청은 만료됐습니다. 메시지는 대기열에 남을 수 있습니다."
                 ~en:"Earlier control expired. The message may still be queued.") (release ())
        | Not_signalled reason ->
            let explanation = match reason with
              | Skipped_not_current -> Say.make ~ko:"중단 대상이 바뀌었습니다." ~en:"The target changed."
              | Skipped_settling -> Say.make ~ko:"이미 마무리 중입니다." ~en:"Already settling."
              | Skipped_maintenance_running ->
                  Say.make ~ko:"정리 작업 중이라 중단하지 않았습니다." ~en:"Maintenance in progress. No signal sent."
              | Skipped_held_by_autonomous_turn ->
                  Say.make ~ko:"자율 실행 중인 다른 턴은 중단하지 않았습니다."
                    ~en:"A different autonomous turn is running. No signal sent."
            in
            notice ~level:Model.Toast_warning explanation (release ())
        | Interrupt_failed { detail; incident_id } ->
            let public value = Chat_secrets.scrub_secrets_in_text value |> Text_util.sanitize_single_line |> Say.literal in
            notice ~level:Model.Toast_error (Say.concat ~sep:" · " [ public detail; public incident_id ]) (release ())
      in
      refresh next []
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:(Say.make ~ko:"턴 중단 요청" ~en:"Turn interrupt") err (release ())
      in
      (match err with
       | Msg.Workspace_mismatch _ -> next, cmds
       | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
           let level, text = match Msg.write_outcome err with
             | Msg.Write_refused -> Model.Toast_error, Msg.http_error_summary err
             | Msg.Write_unknown ->
                 Model.Toast_warning, Say.make
                   ~ko:"중단 결과 미확인 · 다시 요청하기 전에 현재 턴을 확인하세요."
                   ~en:"Interrupt unconfirmed · check the current turn before retrying."
           in
           refresh (notice ~level text next) cmds)

let keeper_run_next ~now ~keeper (result : (Wire_keeper_control.priority_receipt, Msg.http_error) result) (m : Model.t) =
  let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
  let refresh_req = Cmd.Get_chat_queue { keeper } in
  let read =
    Observed.supersede (Cmd.read_of_get ~epoch:m.epoch ~now refresh_req)
      (Fleet_chat_stream.queue_read_slot queue)
  in
  let queue = { queue with read } in
  let fleet = Fleet_chat_stream.set_chat_queue ~keeper queue m.fleet in
  let refresh = Cmd.Http_get { epoch = m.epoch; req = refresh_req } in
  let next = { m with fleet } in
  (match result with
   | Ok receipt ->
       let level, notice =
         match receipt with
         | Wire_keeper_control.Prioritized ->
             Model.Toast_info, Say.make ~ko:"대기열 맨 앞으로 이동 · 현재 턴은 중단하지 않았습니다"
               ~en:"Moved to the front of the queue · no turn interrupted"
         | Interrupt_signalled ->
             Model.Toast_info, Say.make ~ko:"대기열 맨 앞으로 이동 · 중단 신호 전달, 턴 종료 대기"
               ~en:"Moved to the front of the queue · interrupt sent, waiting for the turn to settle"
         | Interrupt_failed { incident_id } ->
             let id = Chat_secrets.scrub_secrets_in_text incident_id |> Text_util.sanitize_single_line in
             Model.Toast_warning, Say.make ~ko:("대기열 맨 앞으로 이동 · 현재 턴 중단 실패 · " ^ id)
               ~en:("Moved to the front of the queue · interrupt failed · " ^ id)
       in
       ( Model.with_toast ~now ~level notice next
       , [ refresh; Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns } ] )
   | Error err ->
       let next, cmds = Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper)
           ~context:(Say.make ~ko:"대기 메시지 우선순위 변경" ~en:"Prioritize queued message") err next in
       let level, notice, reads = match Msg.write_outcome err with
         | Msg.Write_refused -> Model.Toast_error, Msg.http_error_summary err, [refresh]
         | Msg.Write_unknown ->
             Model.Toast_warning,
             Say.make ~ko:"우선순위 변경 미확인 · 대기열과 현재 턴을 확인하세요"
               ~en:"Priority unconfirmed · check the queue and current turn",
             [refresh; Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns }]
       in
       Model.with_toast ~now ~level notice next, reads @ cmds)
