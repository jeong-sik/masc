open Masc_tui_core
open Masc_tui_protocol

type form = Comment | Delete | Author

let matches_form form ~post_id = function
  | Nav.Board_author_form { post_id = target; _ } ->
      form = Author && String.equal post_id target
  | Nav.Board_comment { post_id = target; _ } ->
      form = Comment && String.equal post_id target
  | Nav.Board_delete_post { post_id = target; _ } ->
      form = Delete && String.equal post_id target
  | Nav.Btw_query
  | Nav.Gate_reject _
  | Nav.Verification_reject _
  | Nav.Harness_overrule _
  | Nav.Task_cancel _
  | Nav.Goal_drop _
  | Nav.Goal_measure_form _
  | Nav.Schedule_form
  | Nav.Connector_form
  | Nav.Repo_add_form
  | Nav.Board_new_post
  | Nav.Board_goal_proposal
  | Nav.Goal_confirm _
  | Nav.Memory_act_form
  | Nav.Wiki_edit_form
  | Nav.Ma_provider_login_form
  | Nav.Ma_provider_key_add_form
  | Nav.Ma_provider_key_replace_form _
  | Nav.Ma_provider_key_remove_confirm _
  | Nav.Ma_provider_verify_form _
  | Nav.Keeper_group_create_form
  | Nav.Ma_keeper_create_form
  | Nav.Ma_keeper_assign_form _
  | Nav.Ma_keeper_turn_form _
  | Nav.Code_finder_form
  | Nav.Code_search_form
  | Nav.Github_token_form _
  | Nav.Keeper_control_confirm _
  | Nav.Keeper_clear_form _
  | Nav.Keeper_operator_note_form _
  | Nav.Discord_reply_form _
  | Nav.Tool_execute_form _
  | Nav.Skill_create_form
  | Nav.Skill_edit_form _
  | Nav.Skill_delete_confirm _
  | Nav.Prompt_override_form _
  | Nav.Preset_create_form
  | Nav.Addon_decl_form _
  | Nav.Addon_act_form _
  | Nav.Browser_interact_form _
  | Nav.Task_create_form
  | Nav.Task_transition_form _
  | Nav.Task_link_goal _
  | Nav.Goal_upsert_form _
  | Nav.Keeper_lifecycle_form _
  | Nav.Keeper_purge_confirm _
  | Nav.Addon_attach_form
  | Nav.Addon_detach_confirm _
  | Nav.Addon_invoke_action _
  | Nav.Setup_login_input_form _ -> false

let settle_if_pending form ~post_id ~modal_submission_id result (m : Model.t) =
  match m.inline_modal with
  | Some modal when modal.submitting && Int.equal modal.submission_id modal_submission_id
                    && matches_form form ~post_id modal.kind -> (
      match result with
      | Ok () ->
          let nav =
            match m.nav.overlay with
            | Some (Nav.Inline_action kind) when Nav.equal_inline_action_kind modal.kind kind -> (
                match form with
                | Comment | Author -> { m.nav with overlay = None }
                | Delete -> { m.nav with overlay = m.nav.return_overlay; return_overlay = None })
            | Some (Nav.Inline_action _ | Nav.Palette | Nav.Account | Nav.Settings _
                   | Nav.Incidents | Nav.Queue_context _ | Nav.Ask_answer | Nav.Help
                   | Nav.System_gate _)
            | None -> m.nav
          in
          Some { m with nav; inline_modal = None }
      | Error detail ->
          let modal = { modal with submitting = false; error = Some detail } in
          Some { m with inline_modal = Some modal })
  | Some _ | None -> None

let settle_form form ~post_id ~modal_submission_id result m =
  settle_if_pending form ~post_id ~modal_submission_id result m
  |> Option.value ~default:m

let viewing_post ~post_id (m : Model.t) =
  Option.is_none (Model.active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
  && Option.equal String.equal (Knowledge_board_store.board_detail_post_id m.knowledge) (Some post_id)

let refresh_feed (m : Model.t) =
  Cmd.Http_get
    { epoch = m.epoch;
      req = Cmd.Get_board_feed
        { filter = Knowledge_board_store.board_filter m.knowledge } }

let refresh_thread ~post_id (m : Model.t) =
  Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_board_thread { post_id } }

let sending_post ~modal_submission_id (m : Model.t) =
  match m.inline_modal with
  | Some modal when modal.submitting && Int.equal modal.submission_id modal_submission_id
      && Nav.equal_inline_action_kind modal.kind Nav.Board_new_post -> Some modal
  | Some _ | None -> None

let settle_direct (m : Model.t) (modal : Model.inline_modal_state) board_draft error =
  let nav = { m.nav with dialog_scroll_offset = 0 } in
  { m with nav; inline_modal = Some { modal with board_draft; submitting = false; error } }

let recipients ~now ~modal_submission_id result (m : Model.t) =
  match sending_post ~modal_submission_id m with
  | Some ({ board_draft = Model.Direct_draft; _ } as modal) -> (
      let refuse detail (m : Model.t) =
        let error = Chat_secrets.scrub_secrets_in_text detail |> Text_util.sanitize_single_line in
        settle_direct m modal Model.Direct_draft (Some error)
      in
      match result with
      | Ok (Wire_board.Direct.Readers checked) ->
          (settle_direct m modal (Model.Direct_review (Model.Confirm_readers checked)) None, [])
      | Ok (Wire_board.Direct.Unavailable detail) -> (refuse detail m, [])
      | Error err ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m -> refuse (Msg.http_error_detail err) m)
            ~source:Health.Source_client_http ~ko:"지정 글 수신자 조회"
            ~en:"Direct post recipients lookup" err m)
  | Some { board_draft = (Model.Direct_review _ | Model.Workspace_post _
                         | Model.Attachment_conflict _); _ }
  | None -> (
      match result with
      | Ok _ -> (m, [])
      | Error err ->
          Update_reply_failure.stale_err_reply ~now
            ~source:Health.Source_client_http ~ko:"지정 글 수신자 조회"
            ~en:"Direct post recipients lookup" err m)

let settle_submission ~now ~modal_submission_id ~mode (attempt : Model.direct_attempt)
    result (m : Model.t) =
  let current = sending_post ~modal_submission_id m in
  (* Even a definite refusal of a lookup says nothing about the original
     write. Keep its number and readers until success or an explicit new draft. *)
  let retain ~refused detail =
    let detail = Chat_secrets.scrub_secrets_in_text detail |> Text_util.sanitize_single_line in
    let why, status, refresh =
      match mode, refused with
      | `Publish, true ->
          let why = Say.make ~ko:("게시하지 않았습니다 · " ^ detail)
              ~en:("Not posted · " ^ detail) in
          why, Model.Refused_direct why, false
      | `Publish, false | `Recover, _ ->
          let why = Say.make ~ko:("게시 여부를 확인하지 못했습니다 · " ^ detail)
              ~en:("Post not confirmed · " ^ detail) in
          why, Model.Unconfirmed_direct why, mode = `Publish
    in
    let m = { m with direct_attempt = Some { attempt with status } } in
    let next =
      match current with
      | None -> m
      | Some modal ->
          let m, modal = Model.resume_direct modal m in
          { m with nav = { m.nav with dialog_scroll_offset = 0 }; inline_modal = Some modal }
    in
    Model.with_toast ~now ~level:Model.Toast_warning why next,
    (if refresh then [refresh_feed next] else [])
  in
  match result with
  | Ok (Wire_board.Direct.Created id) ->
      let label =
        match mode with
        | `Publish -> Say.make ~ko:("지정 글 게시 · " ^ id) ~en:("Direct post sent · " ^ id)
        | `Recover -> Say.make ~ko:("지정 글 게시 확인 · " ^ id)
                        ~en:("Direct post confirmed · " ^ id)
      in
      let for_modal = Option.map (fun (modal : Model.inline_modal_state) -> modal.kind) current in
      Update_action_ack.apply ~now ~label ~ack_scope:Msg.Ack_close_modal_and_refresh
        ~for_modal (Ok ()) { m with direct_attempt = None }
  | Ok (Wire_board.Direct.Refused detail) -> retain ~refused:true detail
  | Ok (Wire_board.Direct.Unconfirmed detail) -> retain ~refused:false detail
  | Error (Msg.Workspace_mismatch _ as err) ->
      let detail =
        Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
        |> Text_util.sanitize_single_line
      in
      let status =
        match mode with
        | `Publish ->
            Model.Refused_direct
              (Say.make ~ko:("게시하지 않았습니다 · " ^ detail)
                 ~en:("Not posted · " ^ detail))
        | `Recover ->
            Model.Unconfirmed_direct
              (Say.make ~ko:("게시 여부를 확인하지 못했습니다 · " ^ detail)
                 ~en:("Post not confirmed · " ^ detail))
      in
      let next = { m with direct_attempt = Some { attempt with status } } in
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http
        ~context:(Say.make ~ko:"지정 글 게시" ~en:"Direct board post") err next
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) as err) ->
      (* A 2xx GraphQL envelope can itself report errors. An unreadable
         receipt cannot tell us whether the mutation took effect. *)
      let refused =
        match Msg.write_outcome err with
        | Msg.Write_refused -> true
        | Msg.Write_unknown -> false
      in
      let next, cmds = retain ~refused (Msg.http_error_detail err) in
      let next, inc_cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"지정 글 게시" ~en:"Direct board post") err next
      in
      let cmds = if Epoch.equal next.epoch m.epoch then cmds else [] in
      (next, inc_cmds @ cmds)

let direct ~now ~modal_submission_id result (m : Model.t) =
  let stale () =
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now
          ~source:Health.Source_client_http ~ko:"지정 글 게시"
          ~en:"Direct board post" err m
  in
  match m.direct_attempt with
  | None -> stale ()
  | Some attempt ->
      let settle mode ticket =
        if Int.equal ticket modal_submission_id then
          settle_submission ~now ~modal_submission_id ~mode attempt result m
        else stale ()
      in
      match attempt.status with
      | Model.Publishing_direct ticket -> settle `Publish ticket
      | Model.Recovering_direct ticket -> settle `Recover ticket
      | Model.Unconfirmed_direct _ | Model.Refused_direct _ -> stale ()

let invalidate_thread ~post_id (m : Model.t) =
  let knowledge = m.knowledge in
  if Knowledge_state.targets_post ~post_id knowledge then
    { m with knowledge =
        { knowledge with active_thread = Observed.invalidate knowledge.active_thread } }
  else m

(* A local check can share a pending read. A failed write needs a read
   started after its reply. The executor queues one behind an older read. *)
let read_visible_post ~after_write ~now ~post_id ((m, cmds) as outcome) =
  if not (viewing_post ~post_id m) then outcome else
  let waiting_or_refused =
    Knowledge_state.targets_post ~post_id m.knowledge
    && match m.knowledge.active_thread with
       | Observed.Loading read
       | Observed.Value { reading = Observed.Reading read; _ } ->
           not after_write && Observed.read_is_current ~epoch:m.epoch ~now read
       | Observed.Failed failure
       | Observed.Value { reading = Observed.Read_failed failure; _ } ->
           not failure.retryable
       | Observed.Value { reading = Observed.Idle; _ }
       | Observed.Absent | Observed.Unreported -> false
  in
  if waiting_or_refused then outcome
  else
    let m = if after_write then invalidate_thread ~post_id m else m in
    m, refresh_thread ~post_id m :: cmds

let recheck_post = read_visible_post ~after_write:false

let failed ~now ~context err m =
  let next, cmds =
    Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err m
  in
  Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds

let author ~now ~post_id ~modal_submission_id result (m : Model.t) =
  let settle answer = settle_form Author ~post_id ~modal_submission_id answer m in
  let message ~level notice answer =
    Model.with_toast ~now ~level notice (settle answer), []
  in
  let next, commands =
    match result with
    | Ok (Wire_board.Post_saved { unresolved_recipients = [] }) ->
        message ~level:Model.Toast_success
          (Say.make ~ko:"글을 변경했습니다." ~en:"Post updated.") (Ok ())
    | Ok (Wire_board.Post_saved { unresolved_recipients }) ->
        let names = String.concat ", " unresolved_recipients |> Text_util.sanitize_single_line in
        message ~level:Model.Toast_warning
          (Say.make ~ko:("저장했지만 알리지 못한 사람 · " ^ names)
             ~en:("Saved. Recipients not found · " ^ names)) (Ok ())
    | Ok Wire_board.Post_saved_without_readback ->
        message ~level:Model.Toast_warning
          (Say.make ~ko:"변경을 저장했습니다. 글을 다시 읽습니다."
             ~en:"Saved. Reading the post again.") (Ok ())
    | Ok (Wire_board.Post_refused reason) ->
        let detail = Chat_secrets.scrub_secrets_in_text reason |> Text_util.sanitize_single_line in
        message ~level:Model.Toast_warning (Say.literal detail) (Error detail)
    | Error err ->
        failed ~now ~context:(Say.make ~ko:"게시글 변경" ~en:"Update board post")
          err (settle (Error (Msg.http_error_detail err)))
  in
  (* Even a transport failure may follow a committed write. A retry needs
     the current author revision, and never redirects a different thread. *)
  let next = invalidate_thread ~post_id next in
  let reads =
    if viewing_post ~post_id next then [ refresh_thread ~post_id next; refresh_feed next ]
    else [ refresh_feed next ]
  in
  next, reads @ commands

let comment ~now ~post_id ~modal_submission_id result (m : Model.t) =
  match result with
  | Ok receipt ->
      let m = settle_form Comment ~post_id ~modal_submission_id (Ok ()) m in
      let level, notice = Update_action_ack.publication_notice
          (Say.make ~ko:"댓글이 등록되었습니다" ~en:"Comment posted") receipt in
      let next = Model.with_toast ~now ~level notice m in
      next, [refresh_thread ~post_id next; refresh_feed next]
  | Error err ->
      let level, notice, detail =
        match Msg.write_outcome err with
        | Msg.Write_refused -> Model.Toast_error, Msg.http_error_summary err, Msg.http_error_detail err
        | Msg.Write_unknown ->
            let notice = Say.make ~ko:"댓글 등록 미확인 · 다시 보내기 전에 댓글을 확인하세요"
                ~en:"Comment unconfirmed · check the thread before resubmitting" in
            Model.Toast_warning, notice, Say.resolve m.lang notice
      in
      let settled = settle_if_pending Comment ~post_id ~modal_submission_id (Error detail) m in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"댓글 등록" ~en:"Board comment") err (Option.value ~default:m settled)
      in
      let failure = Model.with_toast ~now ~level notice next, cmds in
      (* A generic refusal cannot tell us whether the post has closed.
         Only the current submission can request a read for its draft. *)
      match settled, err with
      | None, _ | Some _, (Msg.Workspace_mismatch _ | Msg.Http_error { status = (401 | 403 | 429); _ }) ->
          failure
      | Some _, (Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) ->
          read_visible_post ~after_write:true ~now ~post_id failure

let vote ~now ~post_id result m =
  match result with
  | Ok outcome ->
      let level, notice =
        match outcome with
        | Wire_board_mutation.Recorded ->
            Model.Toast_success, Say.make ~ko:"투표가 반영되었습니다" ~en:"Vote recorded"
        | Already_voted ->
            Model.Toast_info, Say.make ~ko:"이미 같은 방향으로 투표했습니다" ~en:"Already voted this way"
      in
      let next = Model.with_toast ~now ~level notice m in
      let thread = if viewing_post ~post_id next then [refresh_thread ~post_id next] else [] in
      next, refresh_feed next :: thread
  | Error err -> failed ~now ~context:(Say.make ~ko:"Board 투표" ~en:"Board vote") err m

let delete_post ~now ~post_id ~modal_submission_id result (m : Model.t) =
  match result with
  | Ok Wire_board_mutation.Decision_pending ->
      let notice = Say.make ~ko:"삭제 결정 대기 · 다시 요청하기 전에 게시판을 확인하세요"
          ~en:"Deletion pending · check the board before resubmitting" in
      let next = settle_form Delete ~post_id ~modal_submission_id (Ok ()) m
          |> Model.with_toast ~now ~level:Model.Toast_warning notice in
      read_visible_post ~after_write:true ~now ~post_id (next, [refresh_feed next])
  | Ok ((Deleted | Persistence_pending) as outcome) ->
      let nav, knowledge =
        if viewing_post ~post_id m then
          { m.nav with zoomed = false; pre_zoom_pane_index = None; pane_index = 0 },
          (m.knowledge |> Knowledge_board_store.reset_thread_view |> Knowledge_board_store.clear_armed_vote)
        else m.nav, m.knowledge
      in
      let knowledge =
        if Knowledge_state.targets_post ~post_id knowledge then
          { knowledge with active_thread = Observed.absent; active_thread_target = None }
        else knowledge
      in
      let level, notice =
        if outcome = Wire_board_mutation.Deleted then
          Model.Toast_success, Say.make ~ko:"게시글이 삭제되었습니다" ~en:"Board post deleted"
        else
          Model.Toast_warning, Say.make ~ko:"게시글 삭제 반영 · 디스크 기록 대기"
            ~en:"Post removed · persistence pending"
      in
      let next =
        settle_form Delete ~post_id ~modal_submission_id (Ok ()) { m with nav; knowledge }
        |> Model.with_toast ~now ~level notice
      in
      next, [refresh_feed next]
  | Error err ->
      let context = Say.make ~ko:"게시글 삭제" ~en:"Delete board post" in
      match Msg.write_outcome err with
      | Msg.Write_refused ->
          settle_form Delete ~post_id ~modal_submission_id (Error (Msg.http_error_detail err)) m
          |> failed ~now ~context err
      | Msg.Write_unknown ->
          let notice = Say.make ~ko:"게시글 삭제 미확인 · 다시 요청하기 전에 게시판을 확인하세요"
              ~en:"Deletion unconfirmed · check the board before resubmitting" in
          let settled = settle_if_pending Delete ~post_id ~modal_submission_id
              (Error (Say.resolve m.lang notice)) m in
          let next, cmds = Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context err (Option.value settled ~default:m) in
          let next = Model.with_toast ~now ~level:Model.Toast_warning notice next in
          match settled with
          | None -> next, cmds
          | Some _ ->
              read_visible_post ~after_write:true ~now ~post_id (next, refresh_feed next :: cmds)
