open Masc_tui_core
open Masc_tui_protocol

(* A retraction's toast names neither the account nor the fact: it can be
   read after the view, and its rows, are gone. *)
let personal_retraction_toast : Wire_personal_memory.retraction_outcome -> _ =
  function
  | Wire_personal_memory.Recovery_required (Snapshot_pending _) ->
      ( Model.Toast_warning
      , Say.make ~ko:"철회를 기록했습니다. 스냅샷 복구가 필요합니다"
          ~en:"Retraction committed. Snapshot recovery is pending" )
  | Wire_personal_memory.Recovery_required Append_unconfirmed ->
      ( Model.Toast_warning
      , Say.make ~ko:"철회 여부를 확인하지 못했습니다. 복구 후 저널을 확인하세요"
          ~en:"Retraction unconfirmed. Check the journal after recovery" )
  | Wire_personal_memory.Retracted _ ->
      ( Model.Toast_success
      , Say.make ~ko:"개인 기억 항목을 철회했습니다"
          ~en:"Personal-memory fact retracted" )
  | Wire_personal_memory.Not_current ->
      ( Model.Toast_info
      , Say.make ~ko:"철회할 항목이 현재 기억에 없습니다"
          ~en:"The fact was not in Memory" )
  | Wire_personal_memory.Rejected status ->
      ( Model.Toast_error
      , Say.make
          ~ko:
            (Printf.sprintf "서버가 철회를 거절했습니다 (HTTP %d). 반영되지 않았습니다"
               status)
          ~en:
            (Printf.sprintf
               "The server refused the retraction (HTTP %d). Nothing written"
               status) )
  | Wire_personal_memory.Not_taken _ ->
      ( Model.Toast_error
      , Say.make ~ko:"기억 기록기가 철회를 처리하지 않았습니다"
          ~en:"The Memory writer did not take the retraction" )
  | Wire_personal_memory.Unconfirmed _ ->
      ( Model.Toast_warning
      , Say.make ~ko:"개인 기억 철회 결과 미확인. 목록에서 확인하세요"
          ~en:"Personal-memory retraction outcome unknown. Check the list" )

let apply_personal_retraction ~now (m : Model.t)
    (request : Wire_personal_memory.retraction_request) outcome =
  let level, text = personal_retraction_toast outcome in
  let next =
    { m with
      personal_memory =
        Personal_memory_store.answer request outcome m.personal_memory
    }
    |> Model.with_toast ~now ~level text
  in
  let next, reads =
    match Personal_memory_store.view next.personal_memory with
    | Some view
      when String.equal view.keeper request.keeper
           && Personal_memory_store.rereads_after outcome ->
        View_fetches.reread_personal_memory next
    | Some _ | None -> (next, [])
  in
  let next, probes =
    match outcome with
    | Wire_personal_memory.Rejected (401 | 403) -> Update_session.maybe_recheck_auth ~now next
    | Wire_personal_memory.Recovery_required _
    | Wire_personal_memory.Rejected _ | Wire_personal_memory.Retracted _
    | Wire_personal_memory.Not_current | Wire_personal_memory.Not_taken _
    | Wire_personal_memory.Unconfirmed _ ->
        (next, [])
  in
  (next, reads @ probes)

let memory_health_keeper ~now ~keeper
    (result : (Wire_keeper_memory_health.keeper_memory_health_row option,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok row ->
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      if not matches_keeper then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_memory_store.apply_memory_health_keeper ~observed_at:now ~keeper
                row m.knowledge;
          }
        , [] )
  | Error err -> (
      let active_keeper =
        match Model.active_inspector m with
        | Some _ ->
            None
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> Some name
            | None -> m.knowledge.memory_diff_keeper)
      in
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      let retryable =
        match err with
        | Msg.Http_error { status = 400 | 401 | 403 | 404; _ } -> false
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            true
      in
      let m_failed =
        if matches_keeper then
          {
            m with
            knowledge =
              Knowledge_memory_store.mark_memory_health_keeper_failed ~at:now
                ?active_keeper ~keeper ~reason:(Msg.http_error_detail err)
                ~retryable m.knowledge;
          }
        else m
      in
      match err with
      | Msg.Http_error { status = 403; _ } ->
          (* This Keeper's Memory is not the person's to read. The pane that
             asked says so, and nothing is wrong with the server. *)
          (m_failed, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let next, cmds =
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"Keeper 기억 상태 조회"
                   ~en:"Keeper memory health fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))

let workspace_memory_ledger ~now
    (result : (Wire_workspace_memory.workspace_memory_ledger,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok ledger ->
      ( {
          m with
          knowledge =
            Knowledge_memory_store.apply_workspace_memory_ledger ~observed_at:now ledger
              m.knowledge;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_memory_store.mark_workspace_memory_ledger_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:false
                  ~auth_denied:true m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let m_failed =
            {
              m with
              knowledge =
                Knowledge_memory_store.mark_workspace_memory_ledger_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:true
                  ~auth_denied:false m.knowledge;
            }
          in
          let next, cmds =
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"작업 공간 기억 원장 조회"
                   ~en:"Workspace memory ledger fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))

let workspace_memory_context ~now
    (result : (Wire_workspace_memory.workspace_memory_context,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok ctx ->
      ( {
          m with
          knowledge =
            Knowledge_memory_store.apply_workspace_memory_context ~observed_at:now ctx
              m.knowledge;
        }
      , [] )
  | Error err -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_memory_store.mark_workspace_memory_context_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:false
                  ~auth_denied:true m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let m_failed =
            {
              m with
              knowledge =
                Knowledge_memory_store.mark_workspace_memory_context_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:true
                  ~auth_denied:false m.knowledge;
            }
          in
          let next, cmds =
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"공유 기억 컨텍스트 조회"
                   ~en:"Workspace memory context fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))

let keeper_memory_journal ~now ~keeper
    (result : (Wire_keeper_memory_journal.keeper_memory_journal,
       Msg.http_error)
      result)
    (m : Model.t) =
  match result with
  | Ok journal ->
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      if not matches_keeper then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_memory_store.apply_keeper_memory_journal ~observed_at:now
                ~keeper journal m.knowledge;
          }
        , [] )
  | Error err -> (
      let active_keeper =
        match Model.active_inspector m with
        | Some _ ->
            None
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> Some name
            | None -> m.knowledge.memory_diff_keeper)
      in
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let knowledge =
            if matches_keeper then
              Knowledge_memory_store.mark_keeper_memory_journal_failed ~at:now
                ?active_keeper ~keeper ~reason:(Msg.http_error_detail err)
                ~retryable:false ~auth_denied:true m.knowledge
            else
              {
                m.knowledge with
                keeper_memory_journal_auth_denied =
                  Knowledge_state.String_set.add keeper
                    m.knowledge.keeper_memory_journal_auth_denied;
              }
          in
          ({ m with knowledge }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let m_failed =
            if matches_keeper then
              {
                m with
                knowledge =
                  Knowledge_memory_store.mark_keeper_memory_journal_failed ~at:now
                    ?active_keeper ~keeper ~reason:(Msg.http_error_detail err)
                    ~retryable:true ~auth_denied:false m.knowledge;
              }
            else m
          in
          let next, cmds =
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"Keeper 기억 저널 조회"
                   ~en:"Keeper memory journal fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))

let personal_memory ~now ~keeper ~generation
    ~(answer : (Wire_personal_memory.inventory, Wire_personal_memory.read_failure) result Msg.personal_memory_answer) (m : Model.t) =
  (* No incident is recorded for either private route: the view shows what
     happened, and nothing of a response is kept beyond it. *)
  match answer with
  | Msg.Refused_other_workspace
      { expected_instance; observed_instance; message } ->
      Update_incident.handle_workspace_mismatch ~now ~expected:expected_instance
        ~observed:observed_instance ~message m
  | Msg.Route_answered result -> (
      let next =
        { m with
          personal_memory =
            Personal_memory_store.observe ~keeper ~generation result
              m.personal_memory
        }
      in
      match result with
      | Error
          (Wire_personal_memory.Refused
             ( Wire_personal_memory.Not_authenticated
             | Wire_personal_memory.Not_permitted )) ->
          Update_session.maybe_recheck_auth ~now next
      | Error
          ( Wire_personal_memory.Refused Wire_personal_memory.Rate_limited
          | Wire_personal_memory.Http_status _
          | Wire_personal_memory.Unreachable _
          | Wire_personal_memory.Unreadable_answer _ )
      | Ok _ ->
          (next, []))

let personal_memory_retraction ~now ~(request : Wire_personal_memory.retraction_request)
    ~(answer : Wire_personal_memory.retraction_outcome Msg.personal_memory_answer) (m : Model.t) =
  match answer with
  | Msg.Route_answered outcome ->
      apply_personal_retraction ~now m request outcome
  | Msg.Refused_other_workspace
      { expected_instance; observed_instance; message } ->
      (* Refused before the route, so nothing was written. The request is
         answered first: the epoch that ends here must not report it as
         unanswered. *)
      let refused = Wire_personal_memory.Rejected 409 in
      let answered =
        { m with
          personal_memory =
            Personal_memory_store.answer request refused m.personal_memory
        }
      in
      let next, cmds =
        Update_incident.handle_workspace_mismatch ~now ~expected:expected_instance
          ~observed:observed_instance ~message answered
      in
      let level, text = personal_retraction_toast refused in
      (Model.with_toast ~now ~level text next, cmds)
