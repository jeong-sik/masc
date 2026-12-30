open Masc_tui_core
open Masc_tui_protocol

let on_fleet f (m : Model.t) = { m with fleet = f m.fleet }

let confirm_pending_txs_from_history ~now ~keeper
    (page : Wire_chat_history.chat_history_page) drafts =
  let open Fleet_state in
  let inputs, terminals =
    List.fold_left
      (fun (inputs, terminals) (row : Wire_chat_history.chat_message) ->
        match Wire_chat_history.accepted_input_operation row, Wire_chat_history.terminal_operation row with
        | Some op, _ -> (String_map.add op row.content inputs, terminals)
        | None, Some op -> (inputs, String_set.add op terminals)
        | None, None -> (inputs, terminals))
      (String_map.empty, String_set.empty) page.messages
  in
  List.fold_left
    (fun acc (tx : Drafts.pending_message) ->
      let op = Option.value tx.operation_id ~default:tx.request_id in
      if String_set.mem op terminals then Drafts.remove_tx ~request_id:tx.request_id acc
      else if (tx.state = Drafts.Sending ||
               (tx.state = Drafts.No_operation_record && Option.is_none tx.operation_id)) &&
              Option.equal String.equal (String_map.find_opt op inputs) (Some tx.body)
      then Drafts.mark_accepted ~now ~request_id:tx.request_id ~operation_id:(Some op) acc
      else acc)
    drafts (Drafts.pending_txs_for_keeper ~keeper drafts)

let discord_reply ~now ~(request : Wire_discord_reply.request) ~(workspace : Wire_common.expected_workspace)
    (result : (Wire_discord_reply.state, Msg.http_error) result) (m : Model.t) =
  if Model.expected_workspace_of m <> Some workspace then
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:"Discord 답장" ~en:"Discord reply" err m
  else
    match result with
    | Error (Msg.Workspace_mismatch _ as err) ->
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"Discord 답장" ~en:"Discord reply") err m
    | (Ok _ | Error (Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _)) as non_mismatch ->
        let observed =
          match non_mismatch, request with
          | Error (Msg.Http_error { status = 404; _ }), Wire_discord_reply.Status _ ->
              Error `Absent
          | Error (Msg.Http_error { status = (400 | 401 | 403 | 404 | 409 | 413); _ } as error),
            Wire_discord_reply.Send _ ->
              Error (`Rejected (Msg.http_error_summary error))
          | Error ((Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _
                   | Msg.Http_error _) as error),
            (Wire_discord_reply.Send _ | Wire_discord_reply.Status _) ->
              Error (`Unobserved (Msg.http_error_summary error))
          | Ok state, (Wire_discord_reply.Send _ | Wire_discord_reply.Status _) ->
              Ok state
        in
        (match Discord_reply_store.observe ~epoch:m.epoch ~workspace request observed m.discord_replies with
         | None -> (m, [])
         | Some discord_replies ->
             let target, _ = Wire_discord_reply.identity request in
             let attempt =
               Discord_reply_store.find ~epoch:m.epoch ~workspace target discord_replies
             in
             let inline_modal, nav, discord_replies =
               match m.inline_modal with
               | Some modal when
                   Option.exists
                     (fun (shown, owner) ->
                       owner = workspace && Wire_discord_reply.equal_target target shown)
                     (Discord_reply_store.target_of_form modal.kind) ->
                   let fields =
                     Discord_reply_draft.discord_reply_fields attempt (Modal_form.inline_modal_for modal.kind)
                   in
                   (* The fields are rebuilt, so the focus goes back to the text. *)
                   let modal =
                     { modal with fields; active_field = 0; submitting = false }
                   in
                   let modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal) in
                   (* A reply refused at its first send gets its files back
                      with its text. *)
                   let discord_replies =
                     Discord_reply_store.open_form ~epoch:m.epoch ~workspace target
                       discord_replies
                   in
                   Some modal, { m.nav with modal_edit_cursor }, discord_replies
               | other -> other, m.nav, discord_replies
             in
             let next = { m with discord_replies; inline_modal; nav } in
             (match non_mismatch, request with
              | Ok _, (Wire_discord_reply.Send _ | Wire_discord_reply.Status _)
              | Error (Msg.Http_error { status = 404; _ }), Wire_discord_reply.Status _ ->
                  (next, [])
              | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _
                        | Msg.Workspace_mismatch _) as err),
                (Wire_discord_reply.Send _ | Wire_discord_reply.Status _) ->
                  Update_incident.record_http_incident ~now ~source:Health.Source_client_http
                    ~context:(Say.make ~ko:"Discord 답장" ~en:"Discord reply") err next))

let chat_queue ~now ~keeper ~(requested_at : Clock.Mono.t) ~(operations : Wire_chat_operations.chat_operation list) ~(running_batch : Wire_chat_operations.running_chat_batch option)
    (result : (unit, Msg.http_error) result option) (m : Model.t) =
  let prior = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
  let previous = match prior.read with
    | Observed.Loading { since_ns; _ } -> Some since_ns
    | Observed.Value { observed_at; _ } -> Some observed_at
    | Observed.Failed { at; _ } -> Some at
    | Observed.Unreported | Observed.Absent -> None in
  if Option.fold ~none:false ~some:(fun stamp -> Clock.Mono.compare stamp requested_at > 0) previous
  then
    match result with
    | Some (Error err) ->
        Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_keeper keeper)
          ~ko:"대기열 조회" ~en:"Chat queue read" err m
    | Some (Ok ()) | None -> (m, [])
  else
    let store ~operations ~running_batch read drafts =
      { m with drafts; fleet = Fleet_chat_stream.set_chat_queue ~keeper { operations; running_batch; read } m.fleet }
    in
    let store_received read =
      (* A later inventory can positively identify a submission whose exact
         lookup previously found no operation. Replayed rows from an older
         read cannot displace that newer absence observation. *)
      let drafts = match operations with
        | [] -> m.drafts
        | _ :: _ ->
            let recorded = List.fold_left (fun ids (operation : Wire_chat_operations.chat_operation) ->
              Fleet_state.String_set.add (Keeper_chat_operation.Operation_id.to_string operation.id) ids)
              Fleet_state.String_set.empty operations in
            Drafts.recover_queued_operations ~now ~requested_at ~keeper
              ~is_queued:(fun id -> Fleet_state.String_set.mem id recorded) m.drafts in
      store ~operations ~running_batch read drafts in
    (match result with
     | None ->
         (* A partial page: the read that began at [requested_at] is still
            out, and the executor gives the next page a timeout of its own. *)
         let next_page = Cmd.read_of_get ~epoch:m.epoch ~now (Cmd.Get_chat_queue { keeper }) in
         let read =
           Observed.read ~epoch:m.epoch ~since_ns:requested_at
             ~deadline_ns:next_page.deadline_ns
         in
         (store_received (Observed.extend read (Fleet_chat_stream.queue_read_slot prior)), [])
     | Some (Ok ()) ->
         ( store_received (Observed.settle (Observed.answer ~observed_at:requested_at ()) prior.read),
           [] )
     | Some (Error err) ->
         let read =
           Observed.settle
             (Observed.answer_failed
                (Msg.read_failure ~request:(Say.make ~ko:"대화 대기열 조회" ~en:"Chat queue fetch")
                   ~at:requested_at err))
             (Fleet_chat_stream.queue_read_slot prior)
         in
         let next =
           match err with
           | Msg.Workspace_mismatch _ | Msg.Http_error { status = (401 | 403); _ } ->
               store ~operations:[] ~running_batch:None read m.drafts
           | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
               (match operations with
                | [] -> store ~operations:prior.operations ~running_batch:prior.running_batch read m.drafts
                (* The terminal snapshot can replace an undrained partial
                   page. Its received rows still confirm those submissions. *)
                | _ :: _ -> store_received read)
         in
         Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper)
           ~context:(Say.make ~ko:"대기열 조회" ~en:"Chat queue read") err next)

let chat_absence ~now ~keeper ~operation_id ~(requested_at : Clock.Mono.t) (m : Model.t) =
  let drafts = Drafts.mark_operation_absent ~keeper ~operation_id ~now ~requested_at m.drafts in
  ({ m with drafts }, [])

let chat_status ~now ~keeper ~operation_id ~(requested_at : Clock.Mono.t)
    (result : (Wire_chat_operations.chat_operation, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok operation ->
      let tx = Drafts.pending_txs_for_keeper ~keeper m.drafts
        |> List.find_opt (fun (tx : Drafts.pending_message) ->
             String.equal operation_id (Option.value tx.operation_id ~default:tx.request_id)) in
      (match tx with
       | None -> (m, [])
       | Some tx ->
           let request_id = tx.request_id in
           let accepted = Drafts.mark_accepted ~now ~request_id ~operation_id:(Some operation_id) in
           let drafts = match operation.state with
             | Keeper_chat_operation.State_name.Succeeded ->
                 Drafts.mark_delivered ~now ~request_id ~keeper ~body:tx.body m.drafts
             | Failed ->
                 let reason = Option.value operation.failure_detail ~default:"Operation failed" in
                 Drafts.mark_failed_retryable ~now ~request_id ~reason (accepted m.drafts)
             | Cancelled ->
                 Drafts.mark_failed_retryable ~now ~request_id ~reason:"Operation cancelled"
                   (accepted m.drafts)
             | Queued | Running when tx.state = Drafts.No_operation_record &&
                                     Clock.Mono.compare requested_at tx.updated_at < 0 -> m.drafts
             | Queued -> Drafts.mark_queued ~now ~request_id ~operation_id:(Some operation_id) m.drafts
             | Running -> accepted m.drafts in
           let drafts =
             match operation.batch_execution_id with
             | Some id when String.equal operation_id (Keeper_chat_operation.Operation_id.to_string operation.id) ->
                 Drafts.note_batch_execution ~request_id id drafts
             | Some _ | None -> drafts
           in
           ({ m with drafts }, []))
  | Error err ->
      Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper)
        ~context:(Say.make ~ko:"대화 요청 상태 조회" ~en:"Chat operation read") err m

let chat_history ~now ~keeper
    (result : (Wire_chat_history.chat_history_page, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok page ->
      let fleet =
        Fleet_chat_stream.apply_chat_history ~observed_at:now ~keeper page m.fleet
      in
      let drafts =
        confirm_pending_txs_from_history ~now ~keeper page m.drafts
      in
      let next = { m with fleet; drafts } in
      (* The failure rows of a cut reply are known only once the history has
         landed, so the reply asks for their journals. If tools are already
         expanded, also hydrate recent visible tool results on demand. *)
      let next, tool_cmds =
        View_fetches.hydrate_chat_tool_results ~keeper next
      in
      (next, View_fetches.cut_reply_fetches ~keeper next @ tool_cmds)
  | Error err ->
      let request = Say.make ~ko:"대화 이력 조회" ~en:"Chat history fetch" in
      let failure = Msg.read_failure ~request ~at:now err in
      let fleet = Fleet_transcript_view.mark_chat_history_failed ~keeper ~failure m.fleet in
      Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper)
        ~context:request err { m with fleet }

let chat_operation_events ~now ~keeper ~operation_id ~(from : Wire_chat_journal.from)
    (result : (Wire_chat_journal.page, Msg.http_error) result) (m : Model.t) =
  (
  let slot = Fleet_transcript_view.cut_reply_for ~keeper ~operation_id m.fleet in
  (* A page counts only as the answer to the page the slot waits for. A
     second request for the same page, sent before the first answered,
     must not append its text again. *)
  let answers_slot =
    match Cut_reply.pending_page slot with
    | Some pending -> Wire_chat_journal.equal_from pending from
    | None -> false
  in
  let set_slot obs (m : Model.t) =
    if answers_slot then
      on_fleet (Fleet_transcript_view.set_cut_reply ~keeper ~operation_id obs) m
    else m
  in
  match result with
  | Ok page ->
      if answers_slot then
        let prev =
          Option.value (Observed.to_option slot) ~default:Cut_reply.start
        in
        match Cut_reply.apply_page_checked page prev with
        | Ok cut ->
            let next =
              set_slot
                (Observed.settle (Observed.answer ~observed_at:now cut) slot)
                m
            in
            let cmds =
              match Cut_reply.next_page cut with
              | Some from ->
                  [
                    Cmd.Http_get
                      {
                        epoch = next.epoch;
                        req =
                          Cmd.Get_chat_operation_events
                            { keeper; operation_id; from };
                      };
                  ]
              | None -> []
            in
            (next, cmds)
        | Error err ->
            let detail = Cut_reply.page_error_to_string err in
            let http_err = Msg.Transport (Health.Protocol_error detail) in
            Update_reply_failure.err_reply ~now
              ~fail:
                (set_slot
                   (Observed.failed ~reason:detail ~retryable:false ~at:now))
              ~source:(Health.Source_keeper keeper) ~ko:"끊긴 답장 조회"
              ~en:"Cut reply fetch" http_err m
      else (m, [])
  (* 410 is the route's [journal_pruned]: the operation ended and the
     server keeps no journal for it, so there is nothing to show now or
     later (Server_keeper_chat_public_error.status maps only
     Journal_pruned to Gone). *)
  | Error (Msg.Http_error { status = 410; _ }) ->
      ( set_slot
          (Observed.settle
             (Observed.answer ~observed_at:now Cut_reply.no_journal)
             slot)
          m,
        [] )
  | Error
      (( Msg.Http_error _
       | Msg.Transport _
       | Msg.Workspace_mismatch _
       | Msg.Decode_error _ ) as err) ->
      (* A reply for a page the slot no longer waits for changes nothing
         and records no incident. A workspace mismatch is the exception:
         it is about the workspace, not about this slot. *)
      let about_workspace =
        match err with
        | Msg.Workspace_mismatch _ -> true
        | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ -> false
      in
      if answers_slot || about_workspace then
        let continuation_refused =
          match from, err with
          | Wire_chat_journal.After _, Msg.Http_error { status = 400; body; _ } ->
            String.length body <= Wire_common.max_error_json_parse_bytes
            && Option.is_some (Keeper_chat_operation_read.cursor_refusal_of_body body)
          | Wire_chat_journal.From_start, _
          | Wire_chat_journal.After _, (Msg.Http_error _ | Msg.Transport _
              | Msg.Workspace_mismatch _ | Msg.Decode_error _) -> false
        in
        (* The failure replaces the slot, partial read included. A
           failed fetch that kept the partial read stale would ask the
           same page again after every trigger, so a page that fails for
           good would never stop. A retryable failure asks again from the
           start, and the partial read draws nothing meanwhile. *)
        Update_reply_failure.err_reply ~now
          ~fail:
            (set_slot
               (Observed.failed ~reason:(Msg.http_error_detail err)
                  ~retryable:(continuation_refused || Msg.http_error_retryable err) ~at:now))
          ~source:(Health.Source_keeper keeper) ~ko:"끊긴 답장 조회"
          ~en:"Cut reply fetch" err m
      else (m, []))
