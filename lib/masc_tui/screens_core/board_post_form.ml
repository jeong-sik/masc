open Masc_tui_core
open Masc_tui_store

let title ~lang state =
  Say.resolve lang
    (match state with
     | Model.Workspace_post _ ->
         Say.make ~ko:"새 글 · 구성원 모두" ~en:"New post · Workspace"
     | Model.Attachment_conflict _ ->
         Say.make ~ko:"첨부 있음 · 게시 보류" ~en:"Files attached · Posting paused"
     | Model.Direct_draft ->
         Say.make ~ko:"지정 글 · @수신자" ~en:"Direct post · @recipients"
     | Model.Direct_review (Model.Confirm_readers _) ->
         Say.make ~ko:"지정 글 · 수신자 확인" ~en:"Direct post · Check recipients"
     | Model.Direct_review (Model.Check_submission _) ->
         Say.make ~ko:"지정 글 · 게시 여부 확인" ~en:"Direct post · Check publication")

let keys ~lang (modal : Model.inline_modal_state) =
  Say.resolve lang
    (if modal.submitting then Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close"
     else
       match modal.board_draft with
       | Model.Workspace_post _ ->
           Say.make ~ko:"[Ctrl+D] 수신자 지정 · [Enter] 모두에게 게시 · [Tab] 이동"
             ~en:"[Ctrl+D] Direct · [Enter] Post to workspace · [Tab] Next"
       | Model.Direct_draft ->
           Say.make ~ko:"[Enter] 수신자 확인 · [Tab] 이동 · [Ctrl+O] 전체 공개로 전환"
             ~en:"[Enter] Check readers · [Tab] Next · [Ctrl+O] Switch to workspace"
       | Model.Direct_review (Model.Confirm_readers _) ->
           Say.make ~ko:"[Ctrl+P] 이 수신자에게 게시 · [Esc] 수정"
             ~en:"[Ctrl+P] Post to these readers · [Esc] Edit"
       | Model.Direct_review (Model.Check_submission _) ->
           Say.make ~ko:"[Ctrl+P] 게시 여부 확인 · [Ctrl+N] 새 초안 · [Esc] 닫기"
             ~en:"[Ctrl+P] Check status · [Ctrl+N] New draft · [Esc] Close"
       | Model.Attachment_conflict _ ->
           Say.make ~ko:"[Esc] 취소 · [Ctrl+O] 전체 공개로 전환"
             ~en:"[Esc] Cancel · [Ctrl+O] Switch to workspace")

let hint ~lang = function
  | Model.Direct_draft | Model.Direct_review _ ->
      Say.resolve lang
        (Say.make ~ko:"제목이나 본문에 @주소를 적으세요. 내 Keeper에서는 [B]로 시작합니다. 첨부는 불가합니다."
           ~en:"Type @names or start with [B] in Personal Keepers. Text only.")
  | Model.Attachment_conflict _ ->
      Say.resolve lang
        (Say.make ~ko:"첨부한 글은 수신자를 지정할 수 없습니다."
           ~en:"A post with files cannot be sent to selected readers.")
  | Model.Workspace_post files ->
      let chips = List.map Masc_tui_protocol.Wire_attachment.format_chip files.files in
      let pending = List.length files.pending_uploads in
      let uploading =
        if pending = 0 then []
        else [Say.resolve lang
                (Say.make ~ko:(Printf.sprintf "업로드 중(%d)…" pending)
                   ~en:(Printf.sprintf "Uploading(%d)…" pending))]
      in
      match chips @ uploading with
      | [] ->
          Say.resolve lang
            (Say.make ~ko:"@로 불러도 모두 읽습니다. [Ctrl+V] 이미지 첨부 · [Ctrl+Y] 이 칸 복사"
               ~en:"@mentions are visible to all. [Ctrl+V] Attach image · [Ctrl+Y] Copy field")
      | parts -> "📎 " ^ String.concat " " parts ^ " · [Ctrl+V]"
