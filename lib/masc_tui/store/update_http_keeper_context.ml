open Masc_tui_core
open Masc_tui_protocol

let on_runtime f (m : Model.t) = { m with runtime = f m.runtime }

let operator_note_prefill ~keeper (m : Model.t) =
  Option.bind m.inline_modal (fun (modal : Model.inline_modal_state) ->
      if Nav.equal_inline_action_kind modal.kind (Nav.Keeper_operator_note_form keeper)
      then modal.note_prefill_id
      else None)

let reread_operator_note ~keeper (m : Model.t) =
  let m, modal_prefill_id =
    match operator_note_prefill ~keeper m, m.inline_modal with
    | Some _, Some modal ->
        let id, next = Model.next_modal_submission_id m in
        { next with inline_modal = Some { modal with note_prefill_id = Some id } }, Some id
    | None, _ | Some _, None -> m, None
  in
  m, [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_operator_note { keeper; modal_prefill_id } }]

let apply_operator_note_read ~now ~keeper ~modal_prefill_id ~requested_at result (m : Model.t) =
  let context =
    Say.concat ~sep:" " [ Say.Keeper.next_turn_words; Say.make ~ko:"조회" ~en:"fetch" ] in
  let source = Health.Source_keeper keeper in
  let owns_prefill =
    Option.is_some modal_prefill_id
    && Option.equal Int.equal modal_prefill_id (operator_note_prefill ~keeper m)
  in
  let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
  let finish_prefill ~text ~error (m : Model.t) =
    match m.inline_modal with
    | Some modal when owns_prefill ->
        let modal = Modal_form.modal_update_active_field (fun _ -> text) modal in
        { m with
          nav = { m.nav with modal_edit_cursor = String.length text };
          inline_modal = Some { modal with error } }
    | Some _ | None -> m
  in
  match result with
  | Error (Msg.Workspace_mismatch _ as err) -> Update_incident.record_http_incident ~now ~source ~context err m
  | _ when Option.is_some modal_prefill_id && not owns_prefill -> m, []
  | _ when (match ks.operator_note_writes with
            | Keeper_context_store.One_note_write | Keeper_context_store.Overlapping_note_writes _ -> true
            | Keeper_context_store.No_note_writes -> false) ->
      (* A read may see the previous value until the pending save settles. *)
      m, []
  | _ when Clock.Mono.compare requested_at ks.operator_note_read_after < 0 ->
      if owns_prefill then reread_operator_note ~keeper m else m, []
  | Ok note ->
      let keeper_context =
        Keeper_context_store.apply_operator_note ~observed_at:now ~requested_at ~keeper note
          m.keeper_context
      in
      let text = match note.delivery with Pending -> note.text | Consumed _ -> "" in
      finish_prefill ~text ~error:None { m with keeper_context }, []
  | Error (Msg.Http_error { status = 404; _ }) ->
      let keeper_context =
        Keeper_context_store.mark_operator_note_absent ~requested_at ~keeper m.keeper_context
      in
      finish_prefill ~text:"" ~error:None { m with keeper_context }, []
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) as err) ->
      let reason = Msg.http_error_detail err in
      let keeper_context =
        Keeper_context_store.mark_operator_note_failed ~at:now ~requested_at ~keeper
          ~reason ~retryable:(Msg.http_error_retryable err) m.keeper_context
      in
      Update_incident.record_http_incident ~now ~source ~context err
        (finish_prefill ~text:"" ~error:(Some reason) { m with keeper_context })

let apply_operator_note_save ~now ~keeper ~modal_submission_id result (m : Model.t) =
  let context =
    Say.concat ~sep:" " [ Say.Keeper.next_turn_words; Say.make ~ko:"저장" ~en:"save" ] in
  let source = Health.Source_keeper keeper in
  let owns_modal (modal : Model.inline_modal_state) =
    modal.submitting
    && Option.equal Int.equal modal_submission_id (Some modal.submission_id)
    && Nav.equal_inline_action_kind modal.kind (Nav.Keeper_operator_note_form keeper)
  in
  let owned = Option.exists owns_modal m.inline_modal in
  let keeper_context, settlement =
    (* A re-read sends Get_keeper_operator_note for this keeper; its modal
       prefill id does not change the request's timeout. *)
    let reread =
      Cmd.read_of_get ~epoch:m.epoch ~now
        (Cmd.Get_keeper_operator_note { keeper; modal_prefill_id = None })
    in
    Keeper_context_store.settle_operator_note_write ~now ~reread ~keeper m.keeper_context
  in
  let m = { m with keeper_context } in
  let followup m =
    match settlement with
    | Keeper_context_store.Reread_note -> reread_operator_note ~keeper m
    | Keeper_context_store.Isolated_note_write when Option.is_some (operator_note_prefill ~keeper m) ->
        reread_operator_note ~keeper m
    | Keeper_context_store.Isolated_note_write | Keeper_context_store.Await_note_writes -> m, []
  in
  match result with
  | Error (Msg.Workspace_mismatch _ as err) -> Update_incident.record_http_incident ~now ~source ~context err m
  | Ok note ->
      let m = if owned then { m with nav = { m.nav with overlay = None }; inline_modal = None } else m in
      (match settlement with
       | Keeper_context_store.Isolated_note_write ->
           let keeper_context =
             Keeper_context_store.apply_operator_note ~observed_at:now ~requested_at:now ~keeper note
               m.keeper_context
           in
           let m = { m with keeper_context } in
           let m =
             if owned || Option.is_none modal_submission_id then
               Model.with_toast ~now ~level:Model.Toast_success
                 (Say.concat ~sep:" · "
                    [ Say.Keeper.next_turn_words
                    ; Say.literal keeper
                    ; Say.make ~ko:"저장됨" ~en:"saved"
                    ]) m
             else m
           in
           followup m
       | Keeper_context_store.Await_note_writes | Keeper_context_store.Reread_note ->
           followup m)
  | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err) ->
      let level, notice, detail =
        match Msg.write_outcome err with
        | Msg.Write_refused -> Model.Toast_error, Msg.http_error_summary err, Msg.http_error_detail err
        | Msg.Write_unknown ->
            let notice = Say.make ~ko:"메모 저장 미확인 · 다시 보내기 전에 저장된 메모를 확인하세요"
                ~en:"Note save unconfirmed · check the saved note before sending again" in
            Model.Toast_warning, notice, Say.resolve m.lang notice
      in
      let inline_modal = Option.map (fun (modal : Model.inline_modal_state) ->
          if owned then { modal with submitting = false; error = Some detail }
          else modal) m.inline_modal in
      let m, cmds = Update_incident.record_http_incident ~now ~source ~context err { m with inline_modal } in
      let m =
        if owned || Option.is_none modal_submission_id then
          Model.with_toast ~now ~level notice m
        else m
      in
      let m, read_cmds = followup m in
      m, read_cmds @ cmds

let keeper_context_turn_records ~now ~keeper
    (result : (Wire_turn_records.turn_records_page, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok page ->
      let keeper_context =
        Keeper_context_store.apply_turn_records ~observed_at:now ~keeper page
          m.keeper_context
      in
      let next = { m with keeper_context } in
      (next, View_fetches.fetches_for_current_view next)
  | Error err -> (
      let reason = Msg.http_error_detail err in
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_turn_records_failed ~at:now ~keeper
                  ~reason ~retryable:false m.keeper_context;
            }
          , [] )
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_turn_records_failed ~at:now ~keeper
                    ~reason ~retryable:false m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"Keeper 턴 기록 조회"
            ~en:"Keeper turn records fetch" err m
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_turn_records_failed ~at:now ~keeper
                    ~reason ~retryable:true m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"Keeper 턴 기록 조회"
            ~en:"Keeper turn records fetch" err m)

let keeper_provider_input ~now ~keeper ~turn_ref
    (result : (Wire_turn_records.provider_input_manifest, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok manifest ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_provider_input ~observed_at:now ~keeper
              ~turn_ref manifest m.keeper_context;
        }
      , [] )
  | Error err ->
      let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
      let matches =
        Option.equal String.equal (Keeper_context_store.selected_turn_ref st)
          (Some turn_ref)
      in
      if not matches then
        Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
          ~ko:"제공자 입력 조회" ~en:"Provider input fetch" err m
      else (
        match err with
        | Msg.Http_error { status = 401 | 403; _ } ->
            ( {
                m with
                keeper_context =
                  Keeper_context_store.mark_provider_input_denied ~at:now ~keeper
                    ~turn_ref ~reason:(Msg.http_error_detail err) m.keeper_context;
              }
            , [] )
        | Msg.Http_error { status = 404; _ } ->
            ( {
                m with
                keeper_context =
                  Keeper_context_store.mark_provider_input_absent ~keeper
                    ~turn_ref m.keeper_context;
              }
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            let on_kc f (m : Model.t) =
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper (f st)
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } }
            in
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_kc (fun s ->
                     { s with provider_input = settle_failed_read s.provider_input })))
              ~source:(Health.Source_keeper keeper) ~ko:"제공자 입력 조회"
              ~en:"Provider input fetch" err m)

let keeper_provider_input_part ~now ~keeper ~turn_ref ~(part : Wire_turn_records.provider_input_part)
    (result : (Wire_turn_records.provider_input_part_content,
       Msg.http_error)
      result)
    (m : Model.t) =
  let index = part.part_index in
  match result with
  | Ok content ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_provider_input_part ~observed_at:now
              ~keeper ~turn_ref ~part content m.keeper_context;
        }
      , [] )
  | Error err ->
      let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
      let turn_matches =
        Option.equal String.equal (Keeper_context_store.selected_turn_ref st)
          (Some turn_ref)
      in
      let part_matches =
        match Keeper_context_store.selected_provider_part st with
        | Some current -> Wire_turn_records.equal_provider_input_part current part
        | None -> false
      in
      if not (turn_matches && part_matches) then
        Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
          ~ko:"입력 파트 본문 조회" ~en:"Provider input part fetch" err m
      else (
        match err with
        | Msg.Http_error { status = 401 | 403; _ } ->
            ( {
                m with
                keeper_context =
                  Keeper_context_store.mark_provider_input_part_denied ~at:now
                    ~keeper ~turn_ref ~index ~reason:(Msg.http_error_detail err)
                    m.keeper_context;
              }
            , [] )
        | Msg.Http_error { status = 404; _ } -> (m, [])
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            Update_reply_failure.read_err_reply ~now
              ~fail:(fun { settle_failed_read } m ->
                let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
                let by_keeper =
                  Keeper_context_store.String_map.add keeper
                    { st with part_content = settle_failed_read st.part_content }
                    m.keeper_context.by_keeper
                in
                { m with keeper_context = { m.keeper_context with by_keeper } })
              ~source:(Health.Source_keeper keeper) ~ko:"입력 파트 본문 조회"
              ~en:"Provider input part fetch" err m)

let keeper_cache_outcome ~now ~keeper ~turn_ref
    (result : (Keeper_cache_outcome_reading.reading, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok reading ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_cache_outcome ~observed_at:now ~keeper
              ~turn_ref reading m.keeper_context;
        }
      , [] )
  | Error err ->
      let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
      let matches =
        Option.equal String.equal (Keeper_context_store.selected_turn_ref st)
          (Some turn_ref)
      in
      if not matches then
        Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
          ~ko:"캐시 진단 조회" ~en:"Cache outcome fetch" err m
      else (
        match err with
        | Msg.Http_error { status = 404; _ } ->
            ( {
                m with
                keeper_context =
                  Keeper_context_store.mark_cache_outcome_absent ~keeper ~turn_ref
                    m.keeper_context;
              }
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            Update_reply_failure.read_err_reply ~now
              ~fail:(fun { settle_failed_read } m ->
                let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
                let by_keeper =
                  Keeper_context_store.String_map.add keeper
                    { st with cache_outcome = settle_failed_read st.cache_outcome }
                    m.keeper_context.by_keeper
                in
                { m with keeper_context = { m.keeper_context with by_keeper } })
              ~source:(Health.Source_keeper keeper) ~ko:"캐시 진단 조회"
              ~en:"Cache outcome fetch" err m)

let keeper_next_request ~now ~keeper
    (result : (Wire_turn_forecast.next_request_forecast, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok forecast ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_next_request ~observed_at:now ~keeper
              forecast m.keeper_context;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_next_request_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with next_request = settle_failed_read st.next_request }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"다음 요청 예측 조회"
            ~en:"Next request forecast fetch" err m)

let keeper_prompt_captures ~now ~keeper ~generation
    (result : (Wire_prompt_capture.prompt_capture_index, Msg.http_error) result) (m : Model.t) =
  let current =
    Keeper_context_store.prompt_read_current ~keeper ~generation Prompt_index
      m.keeper_context
  in
  match result with
  | Ok _ when not current -> m, []
  | Error err when not current ->
      Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
        ~ko:"프롬프트 기록 목록 조회" ~en:"Prompt captures index fetch" err m
  | Ok idx ->
      if not (String.equal keeper idx.pci_keeper) then m, []
      else
        let keeper_context = Keeper_context_store.apply_prompt_captures ~observed_at:now ~keeper idx m.keeper_context in
        let next, transcript = View_fetches.refresh_memory_reading ~keeper ~previous:m {m with keeper_context} in
        next, transcript @ View_fetches.fetches_for_current_view next
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context = Keeper_context_store.mark_prompt_capture_denied ~at:now ~keeper
            ~reason:(Msg.http_error_detail err) m.keeper_context in
          View_fetches.refresh_memory_reading ~keeper ~previous:m {m with keeper_context}
      | Msg.Http_error { status = 404; _ } ->
          let keeper_context = Keeper_context_store.mark_prompt_captures_absent ~keeper m.keeper_context in
          View_fetches.refresh_memory_reading ~keeper ~previous:m {m with keeper_context}
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let next, effects = Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with prompt_captures = settle_failed_read st.prompt_captures }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"프롬프트 기록 목록 조회"
            ~en:"Prompt captures index fetch" err m in
          let next, transcript = View_fetches.refresh_memory_reading ~keeper ~previous:m next in
          next, effects @ transcript)

let keeper_prompt_capture ~now ~keeper ~generation ~turn_ref
    (result : (Wire_prompt_capture.prompt_capture, Msg.http_error) result) (m : Model.t) =
  let current =
    Keeper_context_store.prompt_read_current ~keeper ~generation (Prompt_detail turn_ref)
      m.keeper_context
  in
  match result with
  | Ok _ when not current -> m, []
  | Error err when not current ->
      Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
        ~ko:"프롬프트 턴 캡처 조회" ~en:"Prompt turn capture fetch" err m
  | Ok capture ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_prompt_capture ~observed_at:now ~keeper
              ~turn_ref capture m.keeper_context;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_absent ~keeper
                  ~turn_ref m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_prompt_capture_failed ~at:now
                    ~keeper ~turn_ref ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"프롬프트 턴 캡처 조회"
            ~en:"Prompt turn capture fetch" err m)

let keeper_prompt_diff ~now ~keeper ~generation ~from_ref ~to_ref
    (result : (Wire_prompt_capture.prompt_diff, Msg.http_error) result) (m : Model.t) =
  let current =
    Keeper_context_store.prompt_read_current ~keeper ~generation (Prompt_comparison (from_ref, to_ref))
      m.keeper_context
  in
  match result with
  | Ok _ when not current -> m, []
  | Error err when not current ->
      Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
        ~ko:"프롬프트 턴 비교 조회" ~en:"Prompt turn diff fetch" err m
  | Ok diff ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_prompt_diff ~observed_at:now ~keeper
              ~from_ref ~to_ref diff m.keeper_context;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_diff_absent ~keeper ~from_ref
                  ~to_ref m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_prompt_diff_failed ~at:now ~keeper
                    ~from_ref ~to_ref ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"프롬프트 턴 비교 조회"
            ~en:"Prompt turn diff fetch" err m)

let keeper_turn_transcript ~now ~keeper ~turn_ref
    (result : (Wire_turn_records.turn_transcript, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok tr ->
      let transcript = if tr.found then Knowledge_state.Turn_read tr else Turn_absent in
      let knowledge = Knowledge_memory_reading.settle_reading_turn ~keeper ~turn_ref transcript m.knowledge in
      ({m with knowledge; keeper_context =
        Keeper_context_store.apply_turn_transcript ~observed_at:now ~keeper ~turn_ref tr m.keeper_context}, [])
  | Error err ->
      (match err with
       | Msg.Http_error { status = 404; _ } ->
           let knowledge = Knowledge_memory_reading.settle_reading_turn ~keeper ~turn_ref Turn_absent m.knowledge in
           ({m with knowledge; keeper_context =
             Keeper_context_store.mark_turn_transcript_absent ~keeper ~turn_ref m.keeper_context}, [])
       | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
           Update_reply_failure.read_err_reply ~now ~fail:(fun {settle_failed_read} m ->
             let knowledge = Knowledge_memory_reading.settle_reading_turn ~keeper ~turn_ref
               (Turn_failed (Msg.http_error_detail err)) m.knowledge in
             let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
             let keeper_context =
               match Keeper_context_store.selected_turn_ref st with
               | Some selected when String.equal selected turn_ref ->
                   let by_keeper = Keeper_context_store.String_map.add keeper
                     {st with turn_transcript = settle_failed_read st.turn_transcript}
                     m.keeper_context.by_keeper in
                   {m.keeper_context with by_keeper}
               | Some _ | None -> m.keeper_context in
             {m with knowledge; keeper_context})
             ~source:(Health.Source_keeper keeper) ~ko:"턴 전사 조회" ~en:"Turn transcript fetch" err m)

let keeper_tool_stats ~now ~keeper
    (result : (Wire_keeper_tool_calls.keeper_tool_stats, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok stats ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_tool_stats ~observed_at:now ~keeper stats
              m.keeper_context;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_stats_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with tool_stats = settle_failed_read st.tool_stats }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"Keeper 도구 통계 조회"
            ~en:"Keeper tool stats fetch" err m)

let keeper_tool_calls ~now ~keeper ~turn_ref
    (result : (Wire_keeper_tool_calls.keeper_tool_calls_page,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok page ->
      let keeper_context =
        match turn_ref with
        | Some tr ->
            Keeper_context_store.apply_call_evidence ~observed_at:now ~keeper
              ~turn_ref:tr page.entries m.keeper_context
        | None ->
            Keeper_context_store.apply_tool_calls ~observed_at:now ~keeper page
              m.keeper_context
      in
      ({ m with keeper_context }, [])
  | Error err ->
      let module K = Keeper_context_store in
      let st = K.get_keeper ~keeper m.keeper_context in
      let stale_turn =
        match turn_ref, K.selected_turn_ref st with
        | Some requested, Some selected -> not (String.equal requested selected)
        | Some _, None -> true
        | None, (Some _ | None) -> false
      in
      if stale_turn then
        Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
          ~ko:"Keeper 도구 호출 조회" ~en:"Keeper tool calls fetch" err m
      else (
        match err with
        | Msg.Http_error { status = 401 | 403; _ } ->
            let reason = Msg.http_error_detail err in
            let keeper_context =
              match turn_ref with
              | Some tr ->
                  K.mark_call_evidence_denied ~at:now ~keeper ~turn_ref:tr ~reason
                    m.keeper_context
              | None ->
                  K.mark_tool_calls_denied ~at:now ~keeper ~reason m.keeper_context
            in
            ({ m with keeper_context }, [])
        | Msg.Http_error { status = 404; _ } ->
            let keeper_context =
              match turn_ref with
              | Some tr ->
                  K.mark_call_evidence_absent ~keeper ~turn_ref:tr m.keeper_context
              | None -> K.mark_tool_calls_absent ~keeper m.keeper_context
            in
            ({ m with keeper_context }, [])
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            Update_reply_failure.read_err_reply ~now
              ~fail:(fun { settle_failed_read } m ->
                (* GraphQL can refuse a private field inside HTTP 200. A decode
                   error cannot distinguish that refusal from malformed data. *)
                let settle slot =
                  match err with
                  | Msg.Decode_error _ ->
                      settle_failed_read (Observed.without_value slot)
                  | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ ->
                      settle_failed_read slot
                in
                let st =
                  match turn_ref with
                  | Some _ -> { st with call_evidence = settle st.call_evidence }
                  | None -> { st with tool_calls = settle st.tool_calls }
                in
                let by_keeper =
                  K.String_map.add keeper st m.keeper_context.by_keeper
                in
                { m with keeper_context = { m.keeper_context with by_keeper } })
              ~source:(Health.Source_keeper keeper) ~ko:"Keeper 도구 호출 조회"
              ~en:"Keeper tool calls fetch" err m)

let keeper_turn_flow ~now ~generation ~keeper ~turn_ref
    (result : (Wire_turn_records.turn_flow, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok _ when not (Keeper_context_store.flow_request_current ~keeper ~turn_ref ~generation m.keeper_context) ->
      (m, [])
  | Error err when not (Keeper_context_store.flow_request_current ~keeper ~turn_ref ~generation m.keeper_context) ->
      Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
        ~ko:"턴 흐름 트레이스 조회" ~en:"Turn flow trace fetch" err m
  | Error (Msg.Http_error { status = 409; _ }) when Option.is_some (Keeper_context_store.get_keeper ~keeper m.keeper_context).flow_cursor ->
      let keeper_context = Keeper_context_store.restart_turn_flow ~keeper m.keeper_context in
      let next = Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"보관 파일이 바뀌어 최신 실행 기록을 다시 조회합니다."
                    ~en:"Trace files changed. Reloading the latest page.") { m with keeper_context } in
      (next, View_fetches.fetches_for_current_view next)
  | Ok flow ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_turn_flow ~observed_at:now ~keeper
              ~turn_ref flow m.keeper_context;
        }
      , [] )
  | Error (Msg.Http_error { status = 404; _ }) ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.mark_turn_flow_absent ~keeper ~turn_ref
              m.keeper_context;
        }
      , [] )
  | Error
      ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _)
       as err) ->
      Update_reply_failure.err_reply ~now
        ~fail:(fun m ->
          {
            m with
            keeper_context =
              Keeper_context_store.mark_turn_flow_failed ~at:now ~keeper
                ~turn_ref ~reason:(Msg.http_error_detail err)
                ~retryable:(Msg.http_error_retryable err) m.keeper_context;
          })
        ~source:(Health.Source_keeper keeper) ~ko:"턴 흐름 트레이스 조회"
        ~en:"Turn flow trace fetch" err m

let keeper_causal_waterfall ~now ~keeper ~turn_ref ~generation
    (result : (Wire_causal_waterfall.waterfall, Msg.http_error) result)
    (m : Model.t) =
  let current =
    Keeper_context_store.causal_waterfall_request_current ~keeper ~turn_ref
      ~generation m.keeper_context
  in
  match result with
  | Ok _ when not current -> (m, [])
  | Error err when not current ->
      Update_reply_failure.stale_err_reply ~now
        ~source:(Health.Source_keeper keeper) ~ko:"인과 트리 조회"
        ~en:"Causal waterfall fetch" err m
  | Ok waterfall ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_causal_waterfall ~observed_at:now ~keeper
              ~turn_ref waterfall m.keeper_context;
        }
      , [] )
  | Error (Msg.Http_error { status = 401 | 403; _ } as err) ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.mark_causal_waterfall_denied ~at:now ~keeper
              ~turn_ref ~reason:(Msg.http_error_detail err) m.keeper_context;
        }
      , [] )
  | Error
      (( Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
       | Msg.Decode_error _ ) as err) ->
      Update_reply_failure.err_reply ~now
        ~fail:(fun m ->
          {
            m with
            keeper_context =
              Keeper_context_store.mark_causal_waterfall_failed ~at:now ~keeper
                ~turn_ref ~reason:(Msg.http_error_detail err)
                ~retryable:(Msg.http_error_retryable err) m.keeper_context;
          })
        ~source:(Health.Source_keeper keeper) ~ko:"인과 트리 조회"
        ~en:"Causal waterfall fetch" err m

let keeper_checkpoints ~now ~keeper
    (result : (Wire_keeper_checkpoints.keeper_checkpoints_inventory,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok inv ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_checkpoints ~observed_at:now ~keeper inv
              m.keeper_context;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_checkpoints_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_checkpoints_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_checkpoints_failed ~at:now ~keeper
                    ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"Keeper 체크포인트 조회"
            ~en:"Keeper checkpoints fetch" err m)

let keeper_operator_note_loaded ~now ~keeper ~modal_prefill_id ~(requested_at : Clock.Mono.t)
    (result : (Wire_keeper_control.keeper_operator_note, Msg.http_error) result) (m : Model.t) =
  apply_operator_note_read ~now ~keeper ~modal_prefill_id ~requested_at result m

let keeper_operator_note_saved ~now ~keeper ~modal_submission_id
    (result : (Wire_keeper_control.keeper_operator_note, Msg.http_error) result) (m : Model.t) =
  apply_operator_note_save ~now ~keeper ~modal_submission_id result m

let keeper_tool_result ~now ~keeper ~execution_id
    (result : (Wire_keeper_tool_calls.tool_result_response, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok res ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_tool_result ~observed_at:now ~keeper
              ~execution_id res m.keeper_context;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_result_denied ~at:now ~keeper
                  ~execution_id ~reason:(Msg.http_error_detail err)
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_result_absent ~keeper
                  ~execution_id m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 409; _ } ->
          (* Source rotated mid-pagination: preserve any loaded page while
             recording Page_source_changed so the next retry restarts cleanly
             from offset=0, source_id=None. *)
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_result_conflict ~at:now ~keeper
                  ~execution_id ~reason:(Msg.http_error_detail err)
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_tool_result_failed ~at:now ~keeper
                    ~execution_id ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"도구 실행 결과 조회"
            ~en:"Tool result fetch" err m)

let keeper_metrics ~now ~keeper
    (result : (Wire_keeper_metrics.keeper_metrics_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_metrics ~observed_at:now ~keeper snap
              m.keeper_context;
        }
      , [] )
  | Error err ->
      let retryable =
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } -> false
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            true
      in
      let m_failed =
        {
          m with
          keeper_context =
            Keeper_context_store.mark_metrics_failed ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) ~retryable m.keeper_context;
        }
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"Keeper 지표 조회" ~en:"Keeper metrics fetch")
          err m_failed
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let keeper_sandbox_logs ~now ~keeper
    (result : (Wire_keeper_metrics.keeper_sandbox_logs, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok logs ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_sandbox_logs ~observed_at:now ~keeper logs
              m.keeper_context;
        }
      , [] )
  | Error err ->
      let retryable =
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } -> false
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            true
      in
      let m_failed =
        {
          m with
          keeper_context =
            Keeper_context_store.mark_sandbox_logs_failed ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) ~retryable m.keeper_context;
        }
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:"Keeper 샌드박스 로그 조회"
               ~en:"Keeper sandbox logs fetch")
          err m_failed
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let keeper_board_attention_status ~now ~keeper
    (result : (Wire_board_attention.board_attention_status, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok status ->
      let runtime =
        Runtime_tools_store.apply_keeper_board_attention_status ~observed_at:now ~keeper
          status m.runtime
      in
      ({ m with runtime }, [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            on_runtime
              (Runtime_tools_store.update_keeper_board_attention_status ~keeper
                 (fun obs -> settle_failed_read obs)))
        ~source:(Health.Source_keeper keeper) ~ko:"Board 판단 상태 조회"
        ~en:"Board judging status fetch" err m

let keeper_git_checkouts ~now ~keeper ~generation
    (result : (Wire_keeper_git_changes.work_folders, Msg.http_error) result)
    (m : Model.t) =
  let active_keeper = Model.selected_keeper_name m in
  match result with
  | Ok wf -> (
      match
        Keeper_changes_store.apply_checkouts ~observed_at:now ~active_keeper
          ~keeper ~generation wf m.keeper_changes
      with
      | Keeper_changes_store.Stale_ignored keeper_changes ->
          ({ m with keeper_changes }, [])
      | Keeper_changes_store.Applied keeper_changes ->
          let next = { m with keeper_changes } in
          (next, View_fetches.keeper_files_fetches next))
  | Error err ->
      if
        not
          (Keeper_changes_store.is_current_checkouts ~active_keeper ~keeper
             ~generation m.keeper_changes)
      then
        let keeper_changes =
          Keeper_changes_store.release_stale_checkouts ~active_keeper ~keeper
            ~generation m.keeper_changes
        in
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_keeper keeper) ~ko:"작업 폴더 목록 조회"
          ~en:"Keeper git checkouts fetch" err { m with keeper_changes }
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } (model : Model.t) ->
              match
                Keeper_changes_store.fail_checkouts ~active_keeper ~keeper
                  ~generation ~settle:settle_failed_read model.keeper_changes
              with
              | Keeper_changes_store.Applied keeper_changes
              | Keeper_changes_store.Stale_ignored keeper_changes ->
                  { model with keeper_changes })
          ~source:(Health.Source_keeper keeper) ~ko:"작업 폴더 목록 조회"
          ~en:"Keeper git checkouts fetch" err m

let keeper_git_changes ~now ~keeper ~folder ~generation
    (result : (Wire_keeper_git_changes.folder_changes, Msg.http_error) result)
    (m : Model.t) =
  let active_keeper = Model.selected_keeper_name m in
  let applied =
    Result.bind result (fun fc ->
        Keeper_changes_store.apply_changes ~observed_at:now ~active_keeper
          ~keeper ~folder ~generation fc m.keeper_changes
        |> Result.map_error (fun reason -> Msg.Decode_error reason))
  in
  match applied with
  | Ok (Keeper_changes_store.Stale_ignored keeper_changes)
  | Ok (Keeper_changes_store.Applied keeper_changes) ->
      ({ m with keeper_changes }, [])
  | Error err ->
      if
        not
          (Keeper_changes_store.is_current_changes ~active_keeper ~keeper ~folder
             ~generation m.keeper_changes)
      then
        let keeper_changes =
          Keeper_changes_store.release_stale_changes ~active_keeper ~keeper
            ~folder ~generation m.keeper_changes
        in
        Update_reply_failure.stale_err_reply ~now
          ~source:(Health.Source_keeper keeper) ~ko:"변경 파일 조회"
          ~en:"Keeper git changes fetch" err { m with keeper_changes }
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } (model : Model.t) ->
              match
                Keeper_changes_store.fail_changes ~active_keeper ~keeper ~folder
                  ~generation ~settle:settle_failed_read model.keeper_changes
              with
              | Keeper_changes_store.Applied keeper_changes
              | Keeper_changes_store.Stale_ignored keeper_changes ->
                  { model with keeper_changes })
          ~source:(Health.Source_keeper keeper) ~ko:"변경 파일 조회"
          ~en:"Keeper git changes fetch" err m

let keeper_waiting_inventory ~now ~keeper
    (result : (Wire_keeper_waiting.keeper_waiting_inventory, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok inv ->
      let expected_keeper =
        match m.nav.workspace with
        | Nav.Keepers -> (
            match Model.target_keeper m with
            | Some _ as k -> k
            | None -> Model.selected_keeper_name m)
        | Nav.Runtime
          when Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_tools_usage
               && Runtime_state.equal_tools_subview m.runtime.tools_subview
                    Runtime_state.Tools_quality_gate ->
            Model.tools_surface_keeper m
        | Nav.Runtime | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra -> None
      in
      let runtime =
        if Option.equal String.equal expected_keeper (Some keeper) then
          Runtime_tools_store.apply_keeper_waiting_inventory ~observed_at:now ~keeper
            inv m.runtime
        else Runtime_tools_store.clear_keeper_waiting_inventory_absent ~keeper m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      let expected_keeper =
        match m.nav.workspace with
        | Nav.Keepers -> (
            match Model.target_keeper m with
            | Some _ as k -> k
            | None -> Model.selected_keeper_name m)
        | Nav.Runtime
          when Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_tools_usage
               && Runtime_state.equal_tools_subview m.runtime.tools_subview
                    Runtime_state.Tools_quality_gate ->
            Model.tools_surface_keeper m
        | Nav.Runtime | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra -> None
      in
      let is_expected = Option.equal String.equal expected_keeper (Some keeper) in
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                let x =
                  Runtime_tools_store.mark_keeper_waiting_inventory_absent ~keeper x
                in
                if is_expected then
                  { x with keeper_waiting_inventory = Observed.absent }
                else x)
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          if not is_expected then
            Update_reply_failure.stale_err_reply ~now
              ~source:(Health.Source_keeper keeper) ~ko:"Keeper 대기 인벤토리 조회"
              ~en:"Keeper waiting inventory fetch" err m
          else
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_state.t) ->
                     {
                       x with
                       keeper_waiting_inventory =
                         settle_failed_read x.keeper_waiting_inventory;
                     })))
              ~source:(Health.Source_keeper keeper) ~ko:"Keeper 대기 인벤토리 조회"
              ~en:"Keeper waiting inventory fetch" err m)
