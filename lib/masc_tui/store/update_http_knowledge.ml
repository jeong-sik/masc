open Masc_tui_core
open Masc_tui_protocol

let on_knowledge f (m : Model.t) = { m with knowledge = f m.knowledge }

let shows_filter filter (m : Model.t) =
  Wire_board.Feed_filter.equal filter
    (Knowledge_board_store.board_filter m.knowledge)

let board_feed ~now ~filter
    (result : (Wire_board.board_feed, Msg.http_error) result)
    (m : Model.t) =
  if not (shows_filter filter m) then (m, []) else
  match result with
  | Ok feed ->
      let next0 =
        {
          m with
          knowledge = Knowledge_board_store.apply_board ~observed_at:now feed m.knowledge;
        }
        |> Pulse_scorecard.sync_effective_scorecard
      in
      let next, thread_cmds =
        if
          Option.is_none (Model.active_inspector next0)
          && Nav.equal_workspace next0.nav.workspace Nav.Knowledge
          && Nav.equal_knowledge_tab next0.knowledge.active_tab
               Nav.Knowledge_board
        then
          (* Settle the post the detail shows, so a feed that still lacks an
             uncached jump target keeps that target instead of the list
             selection. *)
          match Knowledge_board_store.board_detail_post_id next0.knowledge with
          | None -> (next0, [])
          | Some post_id ->
              let already_settled =
                match next0.knowledge.active_thread with
                | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
                    String.equal tp.id post_id
                | Observed.Failed { retryable = false; _ }
                | Observed.Loading { invalidated = false; _ } ->
                    Option.equal String.equal
                      next0.knowledge.active_thread_target (Some post_id)
                (* A notice came during the first read, so its answer may be
                   the older one. *)
                | Observed.Loading { invalidated = true; _ }
                | Observed.Value { freshness = Observed.Stale; _ }
                | Observed.Absent
                | Observed.Unreported
                | Observed.Failed { retryable = true; _ } ->
                    false
              in
              if already_settled then (next0, [])
              else
                let req = Cmd.Get_board_thread { post_id } in
                let knowledge =
                  Knowledge_board_store.mark_thread_loading ~post_id
                    ~read:(Cmd.read_of_get ~epoch:m.epoch ~now req) next0.knowledge
                in
                ({ next0 with knowledge }, [ Cmd.Http_get { epoch = m.epoch; req } ])
        else (next0, [])
      in
      (next, thread_cmds)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               { x with board = settle_failed_read x.board })))
        ~source:Health.Source_client_http ~ko:"Board 피드 조회"
        ~en:"Board feed fetch" err m

let board_thread ~now
    ~(post_id : string)
    (result : ( Wire_board.board_post * Wire_board.board_comment list , Msg.http_error ) result)
    (m : Model.t) =
  (* The tabs share one list position, so on another tab it can point at
     another post. The slot still waits on this read. *)
  let awaited =
    Option.equal String.equal m.knowledge.active_thread_target (Some post_id)
  in
  match result with
  | Ok ((tp, _) as thread) ->
      let matches_active =
        awaited
        ||
        match Knowledge_board_store.board_detail_post_id m.knowledge with
        | Some id -> String.equal id post_id || String.equal id tp.id
        | None -> true
      in
      if not matches_active then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_board_store.apply_thread ~observed_at:now thread m.knowledge
              |> Knowledge_board_store.restore_thread_comment ~post_id:tp.id
                   ~previous:m.knowledge;
          }
        , [] )
  | Error err ->
      let matches_active =
        awaited
        ||
        match Knowledge_board_store.board_detail_post_id m.knowledge with
        | Some id -> String.equal id post_id
        | None -> true
      in
      if not matches_active then (m, [])
      else
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        Update_reply_failure.err_reply ~now
          ~fail:
            (on_knowledge (fun (x : Knowledge_state.t) ->
                 Knowledge_board_store.mark_thread_failed ~target:post_id ~at:now
                   ~reason:(Msg.http_error_detail err) ~retryable x))
          ~source:Health.Source_client_http ~ko:"Board 스레드 조회"
          ~en:"Board thread fetch" err m

let board_hearths ~now
    (result : (Wire_board.board_hearth_entry list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok hs ->
      ( {
          m with
          knowledge =
            Knowledge_board_store.apply_board_hearths ~observed_at:now hs m.knowledge;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          let board_hearths =
            Observed.settle Observed.answer_absent m.knowledge.board_hearths
          in
          ({ m with knowledge = { m.knowledge with board_hearths } }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_state.t) ->
                   { x with board_hearths = settle_failed_read x.board_hearths })))
            ~source:Health.Source_client_http ~ko:"서브 Board 목록 조회"
            ~en:"Board hearths fetch" err m)

let wiki_index ~now
    (result : (Wire_wiki.wiki_index, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok idx ->
      let next =
        {
          m with
          knowledge =
            Knowledge_documents_store.apply_wiki_index ~observed_at:now idx m.knowledge;
        }
      in
      let selection_changed =
        not (Option.equal String.equal
          (Knowledge_documents_store.selected_wiki_slug m.knowledge)
          (Knowledge_documents_store.selected_wiki_slug next.knowledge))
      in
      (* A jump asks for its detail before the index arrives. The index only
         starts a detail read when it selects a different page. *)
      (next, if selection_changed then View_fetches.selected_wiki_page_fetch next else [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               { x with wiki_index = settle_failed_read x.wiki_index })))
        ~source:Health.Source_client_http ~ko:"Wiki 색인 조회"
        ~en:"Wiki index fetch" err m

let wiki_page ~now
    ~(page : string)
    (result : (Wire_wiki.wiki_page_detail, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok detail ->
      let matches_pending =
        Option.equal String.equal m.knowledge.pending_wiki_edit_slug (Some page)
      in
      let knowledge =
        Knowledge_documents_store.set_wiki_page ~slug:page
          (Observed.settle
             (Observed.answer ~observed_at:now detail)
             (Knowledge_documents_store.wiki_page_for ~slug:page m.knowledge))
          m.knowledge
      in
      let knowledge =
        if matches_pending then Knowledge_documents_store.clear_pending_wiki_edit knowledge
        else knowledge
      in
      let next = { m with knowledge } in
      let next =
        if matches_pending && Wiki_edit_modal.is_viewing_wiki_slug ~slug:page next then
          Wiki_edit_modal.open_wiki_edit_modal_for_detail detail next
        else next
      in
      (* The selected page that landed may embed an artifact, whose title
         needs the artifact list. Its slot is now fresh, so only that list can
         be asked for. Another page landing leaves the selected page's own
         read alone: it may still be in flight. *)
      let landed_selected =
        Option.equal String.equal
          (Knowledge_documents_store.selected_wiki_slug next.knowledge) (Some page)
      in
      (next, if landed_selected then View_fetches.selected_wiki_page_fetch next else [])
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               let x =
                 Knowledge_documents_store.set_wiki_page ~slug:page
                   (settle_failed_read (Knowledge_documents_store.wiki_page_for ~slug:page x))
                   x
               in
               if Option.equal String.equal x.pending_wiki_edit_slug (Some page)
               then Knowledge_documents_store.clear_pending_wiki_edit x
               else x)))
        ~source:Health.Source_client_http ~ko:"Wiki 문서 조회"
        ~en:"Wiki page fetch" err m

let wiki_log ~now
    (result : (Wire_wiki.wiki_log_response, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok log ->
      ( {
          m with
          knowledge =
            Knowledge_documents_store.apply_wiki_log ~observed_at:now log m.knowledge;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               { x with wiki_log = settle_failed_read x.wiki_log })))
        ~source:Health.Source_client_http ~ko:"Wiki 변경 이력 조회"
        ~en:"Wiki log fetch" err m

let wiki_search ~now
    (result : (Wire_wiki.wiki_search_response, Msg.http_error) result)
    (m : Model.t) =
  let cur_q = String.lowercase_ascii (String.trim m.knowledge.filter_query) in
  match result with
  | Ok search ->
      let resp_q = String.lowercase_ascii (String.trim search.query) in
      if String.equal cur_q "" || not (String.equal resp_q cur_q) then (m, [])
      else
        let next =
          {
            m with
            knowledge =
              Knowledge_documents_store.apply_wiki_search ~observed_at:now search
                m.knowledge;
          }
        in
        (next, View_fetches.selected_wiki_page_fetch next)
  | Error err ->
      let already_has_fresh_match =
        String.equal cur_q ""
        || Option.is_some
             (Knowledge_documents_store.wiki_search_matching_query m.knowledge)
      in
      if already_has_fresh_match then (m, [])
      else
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_knowledge (fun (x : Knowledge_state.t) ->
                 { x with wiki_search = settle_failed_read x.wiki_search })))
          ~source:Health.Source_client_http ~ko:"Wiki 검색"
          ~en:"Wiki search" err m

let wiki_lint ~now
    (result : (Wire_wiki.wiki_lint_report, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok lint ->
      ( {
          m with
          knowledge =
            Knowledge_documents_store.apply_wiki_lint ~observed_at:now lint m.knowledge;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               { x with wiki_lint = settle_failed_read x.wiki_lint })))
        ~source:Health.Source_client_http ~ko:"Wiki 린트 조회"
        ~en:"Wiki lint fetch" err m

let wiki_put ~now
    ~(page : string)
    (result : (Wire_wiki.wiki_put_result, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok saved ->
      (* The answer names the revision written but no rendered page, so the
         stored page and index are marked stale and the current view reads
         them again instead of patching them. *)
      let knowledge =
        let k = m.knowledge in
        Knowledge_documents_store.set_wiki_page ~slug:page
          (Observed.invalidate (Knowledge_documents_store.wiki_page_for ~slug:page k))
          { k with wiki_index = Observed.invalidate k.wiki_index }
      in
      let done_ko, done_en =
        match saved.action with
        | Wire_wiki.Wiki_page_created -> ("Wiki 생성 완료", "Created Wiki")
        | Wire_wiki.Wiki_page_updated -> ("Wiki 저장 완료", "Saved Wiki")
      in
      let level, warning_note =
        match saved.warnings with
        | [] -> (Model.Toast_success, "")
        | warnings -> (Model.Toast_warning, " · " ^ String.concat "; " warnings)
      in
      let saved_page = Printf.sprintf "%s (rev %d)" page saved.revision in
      let next =
        { m with knowledge }
        |> Model.with_toast ~now ~level
             (Say.make
                ~ko:(done_ko ^ ": " ^ saved_page ^ warning_note)
                ~en:(done_en ^ ": " ^ saved_page ^ warning_note))
      in
      (next, View_fetches.fetches_for_current_view next)
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("Wiki 저장: " ^ page) ~en:("Save Wiki: " ^ page))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let artifacts ~now
    ~(generation : int)
    (result : (Wire_artifacts.artifact_entry list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok items
    when generation <> m.knowledge.artifact_list_generation -> (
      match m.knowledge.artifacts with
      | Observed.Value _ | Observed.Failed _ -> (m, [])
      | Observed.Unreported | Observed.Absent | Observed.Loading _ ->
          let knowledge =
            Knowledge_documents_store.apply_artifacts ~freshness:Observed.Stale ~observed_at:now items m.knowledge
          in
          ({ m with knowledge }, []))
  | Ok items ->
      let knowledge =
        Knowledge_documents_store.apply_artifacts ~observed_at:now items m.knowledge
      in
      let next = { m with knowledge } in
      let detail_cmds =
        let target_artifact_opt =
          match Model.active_inspector next with
          | Some _ -> None
          | None ->
              if
                Nav.equal_workspace next.nav.workspace Nav.Knowledge
                && Nav.equal_knowledge_tab next.knowledge.active_tab
                     Nav.Knowledge_artifacts
              then Knowledge_documents_store.selected_artifact next.knowledge
              else None
        in
        match target_artifact_opt with
        | Some a ->
            let already_settled =
              match Knowledge_documents_store.artifact_observation_for_entry a next.knowledge with
              | Observed.Value _ | Observed.Failed { retryable = false; _ } -> true
              | Observed.Loading _
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed { retryable = true; _ } ->
                  false
            in
            if already_settled then []
            else
              [
                Cmd.Http_get
                  { epoch = next.epoch; req = View_fetches.artifact_detail_req a next };
              ]
        | None -> []
      in
      (next, detail_cmds)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               if generation = x.artifact_list_generation then
                 { x with artifacts = settle_failed_read x.artifacts }
               else x)))
        ~source:Health.Source_client_http ~ko:"산출물 목록 조회"
        ~en:"Artifacts fetch" err m

let artifact_detail ~now ~requested_at
    ~(id : string)
    (result : (Wire_artifacts.published_artifact_detail, Msg.http_error) result)
    (m : Model.t) =
  let can_refresh_share =
    Knowledge_documents_store.artifact_read_after_share ~id ~epoch:m.epoch
      ~requested_at m.knowledge
  in
  match result with
  | Ok detail ->
      (* Guard against stale out-of-order responses after selection changed. *)
      let matches_active =
        match Knowledge_documents_store.selected_artifact m.knowledge with
        | Some sel -> String.equal sel.id id
        | None -> true
      in
      let matches_rev =
        Knowledge_documents_store.matches_pending_artifact_revision
          ~id:detail.artifact.id ~revision:detail.artifact.revision m.knowledge
      in
      if not (String.equal id detail.artifact.id && matches_active && matches_rev)
      then (m, [])
      else
        let apply =
          if can_refresh_share then Knowledge_documents_store.apply_artifact_detail
          else Knowledge_documents_store.apply_earlier_artifact_body
        in
        ({ m with knowledge = apply ~observed_at:now detail m.knowledge }, [])
  | Error _ when not can_refresh_share -> (m, [])
  | Error err ->
      let matches_active =
        match Knowledge_documents_store.selected_artifact m.knowledge with
        | Some sel -> String.equal sel.id id
        | None -> false
      in
      if not matches_active then (m, [])
      else
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        let knowledge =
          Knowledge_documents_store.mark_artifact_detail_failed ~target:id ~at:now
            ~reason:(Msg.http_error_detail err) ~retryable m.knowledge
        in
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"산출물 본문 조회" ~en:"Artifact detail fetch")
          err { m with knowledge }

let artifact_checks ~now
    (result : (Wire_artifacts.artifact_check_listing, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok listing ->
      ( {
          m with
          knowledge =
            Knowledge_documents_store.apply_artifact_checks ~observed_at:now listing
              m.knowledge;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          let artifact_checks =
            Observed.settle Observed.answer_absent m.knowledge.artifact_checks
          in
          ({ m with knowledge = { m.knowledge with artifact_checks } }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_state.t) ->
                   { x with artifact_checks = settle_failed_read x.artifact_checks })))
            ~source:Health.Source_client_http ~ko:"산출물 확인 체크 조회"
            ~en:"Artifact checks fetch" err m)

let artifact_check ~now
    (result : (Wire_artifacts.artifact_check, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok chk ->
      let knowledge =
        Knowledge_documents_store.apply_artifact_check_update ~observed_at:now chk
          m.knowledge
      in
      let msg =
        if chk.checked then
          Say.make ~ko:"산출물 확인 체크됨 (✓)" ~en:"Artifact marked checked (✓)"
        else
          Say.make ~ko:"산출물 확인 체크 해제됨" ~en:"Artifact check cleared"
      in
      (Model.with_toast ~now ~level:Model.Toast_success msg { m with knowledge }, [])
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"산출물 확인 체크" ~en:"Artifact check update")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let artifact_share ~now
    ~(id : string)
    (result : (Wire_artifacts.artifact_share_result, Msg.http_error) result)
    (m : Model.t) =
  let knowledge =
    Knowledge_documents_store.note_artifact_share_change ~id
      (Knowledge_state.Share_answered_at now) m.knowledge
  in
  let for_document message = Say.concat ~sep:" · " [ Say.literal id; message ] in
  let selected =
    match Update_action_reads.active_artifact_target m with
    | Some art when String.equal art.id id -> Some art
    | Some _ | None -> None
  in
  match result with
  | Ok res -> (
      match
        Knowledge_documents_store.apply_artifact_share_result ~observed_at:now
          res knowledge
      with
      | None -> (m, [])
      | Some knowledge ->
          let next = { m with knowledge } in
          match res.outcome with
          | `Conflict ->
              let refresh =
                match selected with
                | None -> []
                | Some art ->
                    [ Cmd.Http_get
                        { epoch = m.epoch; req = View_fetches.artifact_detail_req art next } ]
              in
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (for_document
                     (Say.make ~ko:"공유 상태가 바뀌어 요청을 적용하지 않았습니다."
                        ~en:"Sharing changed before this request could apply."))
                  next
              , refresh )
          | `Applied ->
              let message =
                match res.current.access with
                | Wire_artifacts.Shared_at _ when Option.is_some selected ->
                    Say.make ~ko:"외부 공유 중입니다. [Y]로 링크를 복사하세요."
                      ~en:"External sharing is on. Press [Y] to copy the link."
                | Shared_at _ ->
                    Say.make ~ko:"외부 공유 중입니다." ~en:"External sharing is on."
                | Shared_without_address ->
                    Say.make ~ko:"외부 공유 중입니다. 공개 주소는 설정하지 않았습니다."
                      ~en:"Sharing is on. There is no configured public address."
                | Private ->
                    Say.make ~ko:"외부 공유를 껐습니다." ~en:"External sharing is off."
              in
              (Model.with_toast ~now ~level:Model.Toast_success (for_document message) next, []))
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(for_document (Say.make ~ko:"산출물 외부 공유" ~en:"Artifact share toggle"))
          err { m with knowledge }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (for_document (Msg.http_error_summary err)) next
      , cmds )

let world_memory ~now
    (result : (Wire_world_memory.world_memory, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok wm ->
      ( {
          m with
          knowledge =
            Knowledge_memory_store.apply_world_memory ~observed_at:now wm m.knowledge;
        }
      , [] )
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               { x with world_memory = settle_failed_read x.world_memory })))
        ~source:Health.Source_client_http ~ko:"세계 기억 조회"
        ~en:"World memory fetch" err m

let memory_diff ~now
    ~(keeper : string option)
    ~(window : Knowledge_state.memory_diff_window)
    (result : (Wire_memory_diff.memory_diff, Msg.http_error) result)
    (m : Model.t) =
  let on_error err =
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_state.t) ->
               Knowledge_memory_store.set_memory_diff ~keeper ~window
                 (settle_failed_read
                    (Knowledge_memory_store.memory_diff_for ~keeper ~window x))
                 x)))
        ~source:Health.Source_client_http ~ko:"기억 변화 조회"
        ~en:"Memory diff fetch" err m
  in
  match result with
  | Ok diff ->
      (* A diff is stored for the scope it was asked about. One whose scope
         differs from the request is not stored. *)
      let scope_ok =
        match keeper, diff.scope with
        | None, Wire_memory_diff.Scope_world -> true
        | Some kp, Wire_memory_diff.Scope_keeper dk -> String.equal kp dk
        | None, Wire_memory_diff.Scope_keeper _
        | Some _, Wire_memory_diff.Scope_world ->
            false
      in
      if scope_ok then
        ( {
            m with
            knowledge =
              Knowledge_memory_store.set_memory_diff ~keeper ~window
                (Observed.settle
                   (Observed.answer ~observed_at:now diff)
                   (Knowledge_memory_store.memory_diff_for ~keeper ~window m.knowledge))
                m.knowledge;
          }
        , [] )
      else on_error (Msg.Decode_error "memory diff reply does not match the request")
  | Error err -> on_error err

let keeper_memory_os_internals ~now
    ~(keeper : string)
    (result : (Wire_keeper_memory_journal.memory_os_internals, Msg.http_error) result)
    (m : Model.t) =
  let on_error err = (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_memory_store.set_memory_os_internals ~keeper
                  (Observed.settle Observed.answer_absent
                     (Knowledge_memory_store.memory_os_internals_for ~keeper m.knowledge))
                  m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_state.t) ->
                   Knowledge_memory_store.set_memory_os_internals ~keeper
                     (settle_failed_read
                        (Knowledge_memory_store.memory_os_internals_for ~keeper x))
                     x)))
            ~source:Health.Source_client_http ~ko:"메모리 OS 내부 상태 조회"
            ~en:"Memory OS internals fetch" err m)
  in
  match result with
  | Ok internals ->
      (* Internals are stored for the keeper they were asked about. An answer
         that names another keeper is not stored. *)
      if String.equal internals.keeper keeper then
        ( {
            m with
            knowledge =
              Knowledge_memory_store.set_memory_os_internals ~keeper
                (Observed.settle
                   (Observed.answer ~observed_at:now internals)
                   (Knowledge_memory_store.memory_os_internals_for ~keeper m.knowledge))
                m.knowledge;
          }
        , [] )
      else on_error (Msg.Decode_error "memory internals reply does not match the request")
  | Error err -> on_error err

let keeper_memory_facts ~now
    ~(keeper : string)
    (result : (Wire_keeper_memory.keeper_memory_facts, Msg.http_error) result)
    (m : Model.t) =
  let on_error err = (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_memory_store.mark_keeper_memory_facts_failed ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) ~retryable:false
                  ~auth_denied:true m.knowledge;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_memory_store.set_keeper_memory_facts ~keeper
                  (Observed.settle Observed.answer_absent
                     (Knowledge_memory_store.keeper_memory_facts_for ~keeper m.knowledge))
                  m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_state.t) ->
                   Knowledge_memory_store.set_keeper_memory_facts ~keeper
                     (settle_failed_read
                        (Knowledge_memory_store.keeper_memory_facts_for ~keeper x))
                     x)))
            ~source:(Health.Source_keeper keeper)
            ~ko:("Keeper 기억 사실 조회: " ^ keeper)
            ~en:("Keeper memory facts fetch: " ^ keeper)
            err m)
  in
  match result with
  | Ok facts ->
      (* Facts land on the keeper they were asked about. An answer that names
         another keeper is not stored. *)
      if String.equal facts.keeper keeper then
        let knowledge = Knowledge_memory_store.set_keeper_memory_facts ~keeper
          (Observed.settle (Observed.answer ~observed_at:now facts)
             (Knowledge_memory_store.keeper_memory_facts_for ~keeper m.knowledge)) m.knowledge in
        View_fetches.refresh_memory_reading ~keeper ~previous:m {m with knowledge}
      else on_error (Msg.Decode_error "memory facts reply does not match the request")
  | Error err -> on_error err

let keeper_memory_activity ~now
    ~(keeper : string)
    (result : (Wire_keeper_memory.keeper_memory_activity, Msg.http_error) result)
    (m : Model.t) =
  let on_error err = (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_memory_store.set_keeper_memory_activity ~keeper
                  (Observed.settle Observed.answer_absent
                     (Knowledge_memory_store.keeper_memory_activity_for ~keeper m.knowledge))
                  m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_state.t) ->
                   Knowledge_memory_store.set_keeper_memory_activity ~keeper
                     (settle_failed_read
                        (Knowledge_memory_store.keeper_memory_activity_for ~keeper x))
                     x)))
            ~source:(Health.Source_keeper keeper)
            ~ko:("Keeper 기억 변천 조회: " ^ keeper)
            ~en:("Keeper memory activity fetch: " ^ keeper)
            err m)
  in
  match result with
  | Ok activity ->
      if String.equal activity.keeper keeper then
        ( {
            m with
            knowledge =
              Knowledge_memory_store.set_keeper_memory_activity ~keeper
                (Observed.settle
                   (Observed.answer ~observed_at:now activity)
                   (Knowledge_memory_store.keeper_memory_activity_for ~keeper m.knowledge))
                m.knowledge;
          }
        , [] )
      else on_error (Msg.Decode_error "memory activity reply does not match the request")
  | Error err -> on_error err

let keeper_memory_health ~now
    (result : (Wire_keeper_memory_health.keeper_memory_health_row list, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok fleet ->
      ( {
          m with
          knowledge =
            Knowledge_memory_store.apply_keeper_memory_health ~observed_at:now fleet
              m.knowledge;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          let knowledge =
            {
              m.knowledge with
              keeper_memory_health =
                Observed.settle Observed.answer_absent
                  m.knowledge.keeper_memory_health;
            }
          in
          ({ m with knowledge }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let retryable =
            match err with
            | Msg.Transport _ -> true
            | Msg.Http_error { status; _ } when status >= 500 && status <= 599
              ->
                true
            | Msg.Http_error _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
                false
          in
          let knowledge =
            Knowledge_memory_store.fail_keeper_memory_health
              ~reason:(Msg.http_error_detail err) ~retryable ~at:now m.knowledge
          in
          Update_incident.record_http_incident ~now ~source:Health.Source_client_http
            ~context:
              (Say.make ~ko:"Keeper 기억 상태 지표 조회"
                 ~en:"Keeper memory health fetch")
            err { m with knowledge })

let memory_act ~now
    ~(keeper : string)
    (result : (Wire_world_memory.memory_act_answer, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok ans ->
      let knowledge =
        Knowledge_memory_store.record_memory_act_answer ~keeper ans m.knowledge
      in
      let level, msg =
        match ans with
        | Wire_world_memory.Memory_act_done _ ->
            ( Model.Toast_success
            , Say.make
                ~ko:("사서 복구 실행 완료: " ^ keeper)
                ~en:("Memory recovery applied: " ^ keeper) )
        | Wire_world_memory.Memory_act_refused { code; _ } ->
            ( Model.Toast_warning
            , Say.make
                ~ko:("사서 복구 거절: " ^ code)
                ~en:("Memory recovery refused: " ^ code) )
        | Wire_world_memory.Memory_act_invalid detail ->
            ( Model.Toast_error
            , Say.make
                ~ko:("잘못된 사서 복구 요청: " ^ detail)
                ~en:("Invalid memory act: " ^ detail) )
        | Wire_world_memory.Memory_act_no_writer ->
            ( Model.Toast_info
            , Say.make ~ko:"실행 중인 기억 기록기 없음"
                ~en:"No active memory writer" )
      in
      (Model.with_toast ~now ~level msg { m with knowledge }, [])
  | Error err ->
      let next, cmds =
        Update_reply_failure.err_reply ~now
          (* A recovery act is a write: the incident carries the failure. *)
          ~fail:Fun.id
          ~source:(Health.Source_keeper keeper) ~ko:"사서 기억 복구"
          ~en:"Memory recovery act" err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
