open Masc_tui_core
open Masc_tui_protocol

type tone = [ `Broken | `Hint | `Text | `Waiting | `Warning ]

type t = {
  card_h : int;
  text_h : int;
  rows : (tone * string) list;
}

(* The server's text is masked before it is wrapped, so a secret that spans two
   rows is masked too. *)
let wrap ~width tone text : (tone * string) list =
  Chat_secrets.scrub_secrets_in_text text
  |> Chat_tool_output.wrap_plain_lines ~width
  |> List.map (fun line -> (tone, line))

let goal_rows ~lang ~width (modal : Model.inline_modal_state) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let rows = wrap ~width in
  let proof (p : Wire_goal_confirmation.proof) =
    rows `Hint
      (say
         ~ko:
           (Printf.sprintf "검증: %s · %s · 검증 실행 %s" p.actor p.recorded_at
              p.verification_run_id)
         ~en:
           (Printf.sprintf "Verified by %s · %s · run %s" p.actor p.recorded_at
              p.verification_run_id))
    @ rows `Text p.evidence
  in
  let failure =
    match modal.error with
    | Some error -> rows `Broken (Glyph.to_utf8 Glyph.Live_failing ^ " " ^ error)
    | None -> []
  in
  let standing =
    match modal.goal_standing with
    | Model.Goal_standing (Wire_goal_confirmation.Proven p) -> proof p
    | Model.Goal_standing (Wire_goal_confirmation.Confirmed_unfinished p) ->
        rows `Warning
          (say
             ~ko:
               "확정은 기록됐지만 목표가 아직 완료되지 않았습니다. 다시 확정하면 \
                이어서 끝납니다."
             ~en:
               "The confirmation is recorded, but the Goal is not complete yet. \
                Confirming again finishes it.")
        @ proof p
    | Model.Goal_standing Wire_goal_confirmation.Not_waiting ->
        rows `Hint
          (say
             ~ko:
               "이 Goal은 이제 확정을 기다리지 않습니다. 다른 사람이 확정했거나 \
                단계가 바뀌었습니다."
             ~en:
               "This Goal no longer waits for a confirmation: someone confirmed \
                it, or it moved to another phase.")
    | Model.Goal_standing Wire_goal_confirmation.Unproven ->
        rows `Warning
          (say ~ko:"지금 기준으로 증명된 기록이 없어 확정할 수 없습니다."
             ~en:
               "Nothing proves the Goal under its current criterion, so it \
                cannot be confirmed.")
    | Model.No_goal_read when Option.is_some modal.error -> []
    | Model.No_goal_read ->
        rows `Warning (say ~ko:"완료 증명을 조회하지 않았습니다." ~en:"The proof has not been requested.")
    | Model.Reading_goal_proof _ ->
        rows `Waiting
          (Glyph.to_utf8 Glyph.Live_working ^ " "
          ^ say ~ko:"완료 증명을 읽는 중…" ~en:"Reading the proof…")
  in
  failure @ standing

let reader_rows ~lang ~width (checked : Wire_board.Direct.checked) =
  let rows = wrap ~width in
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let count = List.length checked.targets in
  rows `Warning
    (say ~ko:(Printf.sprintf "수신자 %d명 · 작성자와 해당 Keeper의 소유자도 읽습니다." count)
       ~en:(Printf.sprintf "%d recipients. The author and Keeper owners can also read." count))
  @ List.concat_map (fun name -> rows `Text ("@" ^ name)) checked.targets
  @ (match checked.draft.hearth with
     | Some hearth -> rows `Hint (say ~ko:"게시 위치 · " ~en:"Post in · " ^ hearth)
     | None -> [])
  @ rows `Text checked.draft.title
  @ rows `Text checked.draft.body

let submission_rows ~lang ~width (modal : Model.inline_modal_state) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  if modal.submitting then
    wrap ~width `Waiting
      (say ~ko:"응답을 기다립니다. 닫아도 글쓰기에서 다시 확인할 수 있습니다."
         ~en:"Waiting for the server. Reopen New post to check after closing.")
  else
    let reason =
      match modal.error with
      | Some detail -> detail
      | None -> say ~ko:"게시 여부를 확인하지 못했습니다." ~en:"Post not confirmed."
    in
    wrap ~width `Warning
      (say ~ko:"[Ctrl+P]는 게시 여부만 확인합니다. [Ctrl+N]으로 새 초안을 열어 게시하면 중복될 수 있습니다."
         ~en:"[Ctrl+P] only checks this post. [Ctrl+N] starts a new draft. Posting it may create a duplicate.")
    @ wrap ~width `Broken reason

let lay_out ~lang ~overlay (modal : Model.inline_modal_state) =
  let w = Inline_card.width overlay in
  let width = (Inline_card.text ~w ~h:3).w in
  let rows =
    match modal.board_draft with
    | Model.Direct_review (Model.Confirm_readers checked) -> reader_rows ~lang ~width checked
    | Model.Direct_review (Model.Check_submission submission) ->
        submission_rows ~lang ~width modal @ reader_rows ~lang ~width submission.checked
    | Model.Workspace_post _ | Model.Attachment_conflict _ | Model.Direct_draft ->
        goal_rows ~lang ~width modal
  in
  let card_h =
    Inline_card.height overlay ~wanted:(Int.max 7 (List.length rows + 2))
  in
  { card_h; text_h = (Inline_card.text ~w ~h:card_h).h; rows }

(* A page that does not hold every row keeps one to say where it stands. *)
let rows_on_a_page t = Int.max 1 (t.text_h - 1)

let max_scroll t =
  let total = List.length t.rows in
  if total <= t.text_h then 0 else total - rows_on_a_page t

let shown ~lang ~scroll t =
  match max_scroll t with
  | 0 -> t.rows
  | last ->
      let above = Int.min last scroll in
      let page = List.take (rows_on_a_page t) (List.drop above t.rows) in
      let total = List.length t.rows in
      let until = above + List.length page in
      page
      @ [
          ( (if above < last then `Warning else `Hint)
          , Say.resolve lang
              (Say.make
                 ~ko:
                   (Printf.sprintf "%d줄 중 %d–%d줄 · [↑↓] 스크롤" total
                      (above + 1) until)
                 ~en:
                   (Printf.sprintf "Rows %d–%d of %d · [↑↓] Scroll" (above + 1)
                      until total)) );
        ]
