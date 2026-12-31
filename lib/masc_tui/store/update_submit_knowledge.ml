open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

let post_to_board (form : Form.t) =
  let title = Form.text form "title" and body = Form.text form "body" in
  let hearth = Form.optional_text form "hearth" in
  match form.modal.board_draft with
  | Model.Attachment_conflict _ | Model.Direct_review _ -> Ok (form.m, [])
  | Model.Direct_draft ->
      let request = Wire_board.Direct.Preview { title; body; hearth } in
      Form.post_numbered form (fun modal_submission_id ->
        Cmd.Post_board_direct { modal_submission_id; request })
  | Model.Workspace_post attachments ->
      if not (List.is_empty attachments.pending_uploads) then
        Form.warn form
          (Say.make ~ko:"첨부 파일 업로드가 완료될 때까지 기다려 주세요…"
             ~en:"Waiting for attachment upload to finish...")
      else
        let attachment_ids =
          List.map (fun (a : Wire_attachment.t) -> a.attachment_id) attachments.files
        in
        Form.post_numbered form (fun modal_submission_id ->
          Cmd.Post_board_create { modal_submission_id; title; body; hearth; attachment_ids })

let publish_direct (form : Form.t) =
  let module D = Wire_board.Direct in
  let send submission mode =
    (* Each HTTP reply has its own ticket. Only a new publication gets
       a new server-side submission id. *)
    let modal_submission_id, m = Model.next_modal_submission_id form.m in
    let status, request =
      match mode with
      | `Publish -> Model.Publishing_direct modal_submission_id, D.Publish submission
      | `Recover -> Model.Recovering_direct modal_submission_id, D.Recover submission
    in
    let direct_attempt = Some {
      Model.submission; status; draft_fields = form.modal.fields;
      draft_focus = form.modal.active_field
    } in
    let m, modal = Model.resume_direct form.modal { m with direct_attempt } in
    let req = Cmd.Post_board_direct { modal_submission_id; request } in
    Ok ({ m with inline_modal = Some modal }, [Cmd.Http_post { epoch = m.epoch; req }])
  in
  match form.modal.board_draft with
  | Model.Direct_review (Model.Confirm_readers checked) ->
      if Option.is_none form.m.direct_attempt then send (D.new_submission checked) `Publish
      else Ok (form.m, [])
  | Model.Direct_review (Model.Check_submission reviewed) -> (
      match form.m.direct_attempt with
      | Some { status = Model.Unconfirmed_direct _; submission; _ } ->
          if String.equal submission.id reviewed.id then send submission `Recover
          else Ok (form.m, [])
      | Some { status = (Model.Publishing_direct _ | Model.Recovering_direct _
                        | Model.Refused_direct _); _ }
      | None -> Ok (form.m, []))
  | Model.Workspace_post _ | Model.Attachment_conflict _ | Model.Direct_draft ->
      Ok (form.m, [])

let default_proposal_priority = 2

let propose_goal form =
  let* priority = Form.priority form "proposal_priority" in
  let priority = Option.value priority ~default:default_proposal_priority in
  let procedure =
    match Form.optional_text form "proposal_procedure" with
    | None -> ""
    | Some procedure -> "\nProcedure: " ^ procedure
  in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_board_create
        {
          modal_submission_id;
          title = "[Goal Proposal] " ^ Form.text form "proposal_title";
          body =
            Printf.sprintf "Priority: P%d\nMeasure: %s%s" priority
              (Form.text form "proposal_measure")
              procedure;
          hearth = Some "goals";
          attachment_ids = [];
        })

let comment (form : Form.t) ~post_id ~parent_id =
  let check message =
    let next = Model.with_toast ~now:form.now ~level:Model.Toast_warning message form.m in
    Ok (Update_board_mutation.recheck_post ~now:form.now ~post_id (next, []))
  in
  match Knowledge_board_store.comment_action ~post_id form.m.knowledge with
  | Post_unavailable ->
      let message = Say.make
          ~ko:"원글을 읽을 수 없어 보내지 않았습니다. Ctrl+Y로 초안을 복사할 수 있습니다."
          ~en:"Post unavailable. Comment not sent. Copy your draft with Ctrl+Y." in
      Ok (Model.with_toast ~now:form.now ~level:Model.Toast_warning message form.m, [])
  | Check_closed_post ->
      check (Say.make
        ~ko:"댓글을 보내지 않았습니다. 글이 다시 열리면 Enter로 보내세요."
        ~en:"Comment not sent. Press Enter to send once the post reopens.")
  | Check_post_update ->
      check (Say.make
        ~ko:"원글을 확인하고 있습니다. 보낸 댓글이 있는지 확인한 뒤 전송하세요."
        ~en:"Checking the post. Look for your comment before sending again.")
  | Send_comment ->
      Form.post_numbered form (fun modal_submission_id ->
          Cmd.Post_board_comment
            {
              modal_submission_id;
              post_id;
              content = Form.text form "content";
              parent_id;
            })

let author_change (form : Form.t) ~post_id ~node_id ~revision ~action =
  let say ~ko ~en = Say.resolve form.m.lang (Say.make ~ko ~en) in
  match Knowledge_board_store.author_read form.m.knowledge with
  | Needs_thread ->
      let* kept = Form.warn form
          (Say.make ~ko:"글을 다시 읽습니다. 내용을 확인한 뒤 전송하세요."
             ~en:"Reloading the post. Check it before submitting again.") in
      Ok (Update_board_mutation.recheck_post ~now:form.now ~post_id kept)
  | Reader_post ->
      Error (say ~ko:"글쓴이만 바꿀 수 있습니다." ~en:"Only the author can change this post.")
  | Author_post (post, version) ->
      let* () =
        Form.require
          (String.equal post.id post_id && String.equal version.node_id node_id
           && String.equal version.revision revision)
          (say ~ko:"글이 바뀌었습니다. 초안을 보관한 뒤 최신 글을 다시 여세요."
             ~en:"The post changed. Keep a copy of your draft and reopen the latest post.")
      in
      let* change =
        match action with
        | Nav.Edit_board_post original ->
            let title = Form.raw_text form "board_edit_title" in
            let body = Form.raw_text form "board_edit_body" in
            let* () = Form.require
                (not (String.equal title original.title && String.equal body original.body))
                (say ~ko:"수정한 내용이 없습니다." ~en:"No changes to save.") in
            Ok (Wire_board.Edit_post { title; body })
        | Nav.Close_board_post ->
            let summary = Form.text form "board_close_summary" in
            let successor = Form.optional_text form "board_successor" in
            Ok (Wire_board.Close_post { summary; successor })
        | Nav.Reopen_board_post -> Ok Wire_board.Reopen_post
      in
      Form.post_numbered form (fun modal_submission_id ->
        Cmd.Post_board_author { post_id; version; change; modal_submission_id })

let delete_post form ~post_id ~node_id =
  let typed = Form.text form "confirm_post_delete" in
  let* () =
    Form.require
      (String.equal (String.lowercase_ascii typed) "delete"
      || String.equal typed post_id)
      (Printf.sprintf
         "Type 'delete' or exact post ID '%s' to confirm deletion" post_id)
  in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_board_delete { post_id; node_id; modal_submission_id })

let skipped_item arg =
  match String.rindex_opt arg ':' with
  | None -> Error "skip_item requires <turn_log>:<line> argument"
  | Some colon -> (
      let turn_log = String.trim (String.sub arg 0 colon) in
      let line =
        String.sub arg (colon + 1) (String.length arg - colon - 1)
        |> String.trim |> int_of_string_opt
      in
      match line with
      | Some line when line >= 1 && not (String.equal turn_log "") ->
          Ok (Wire_world_memory.Act_skip_item { turn_log; line })
      | Some _ | None -> Error "skip_item requires <turn_log>:<positive_line>")

let recovery_act form =
  let observed ~act =
    Form.optional_text form "memory_arg"
    |> Option.to_result ~none:("Observed value is required for " ^ act)
  in
  match String.lowercase_ascii (Form.text form "memory_act") with
  | "resume" -> Ok Wire_world_memory.Act_resume
  | "adopt" as act ->
      let* observed = observed ~act in
      Ok (Wire_world_memory.Act_adopt { observed })
  | "restart_reading" as act ->
      let* observed = observed ~act in
      Ok (Wire_world_memory.Act_restart_reading { observed })
  | "skip_item" -> skipped_item (Form.text form "memory_arg")
  | "skip_line" -> (
      match int_of_string_opt (Form.text form "memory_arg") with
      | Some offset when offset >= 0 ->
          Ok (Wire_world_memory.Act_skip_line { offset })
      | Some _ | None -> Error "skip_line requires a non-negative byte offset")
  | _ ->
      Error
        "Unsupported act (use: resume | adopt | restart_reading | skip_item | \
         skip_line)"

let recover_memory form =
  let* act = recovery_act form in
  let keeper = Form.text form "memory_keeper" in
  let m, req = Update_memory_recovery.begin_request ~keeper ~act form.m in
  Form.close_and_post { form with m }
    (Say.make
       ~ko:("사서 기억 복구 전송 중: " ^ keeper)
       ~en:("Submitting memory recovery act: " ^ keeper))
    req

let default_wiki_note = "TUI inline edit"

let save_wiki_page (form : Form.t) =
  let slug = Form.text form "wiki_slug" in
  (* The save names the page the form opened on, not the one the slot holds
     now: a page read again while the form is open must not let the old text
     pass the server's check. A slug typed over the base's makes a new page,
     which the server refuses if one exists. *)
  let replaces, source, tags =
    match form.m.knowledge.wiki_edit_base with
    | Some base when String.equal base.slug slug ->
        (base.replaces, base.source, base.tags)
    | Some _ | None -> (None, Wire_wiki.Source_observation, [])
  in
  let save : Wire_wiki.wiki_save =
    {
      slug;
      replaces;
      title = Form.text form "wiki_title";
      summary = Form.text form "wiki_summary";
      source;
      tags;
      body = Form.text form "wiki_body";
      note =
        Option.value
          (Form.optional_text form "wiki_note")
          ~default:default_wiki_note;
    }
  in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_wiki_page { save; modal_submission_id = Some modal_submission_id })
