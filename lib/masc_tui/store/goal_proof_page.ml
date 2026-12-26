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
let rows ~lang ~width (modal : Model.inline_modal_state) : (tone * string) list =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let rows tone text =
    Chat_secrets.scrub_secrets_in_text text
    |> Chat_tool_output.wrap_plain_lines ~width
    |> List.map (fun line -> (tone, line))
  in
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
    | Some (Wire_goal_confirmation.Proven p) -> proof p
    | Some (Wire_goal_confirmation.Confirmed_unfinished p) ->
        rows `Warning
          (say
             ~ko:
               "확정은 기록됐지만 목표가 아직 완료되지 않았습니다. 다시 확정하면 \
                이어서 끝납니다."
             ~en:
               "The confirmation is recorded, but the Goal is not complete yet. \
                Confirming again finishes it.")
        @ proof p
    | Some Wire_goal_confirmation.Not_waiting ->
        rows `Hint
          (say
             ~ko:
               "이 Goal은 이제 확정을 기다리지 않습니다. 다른 사람이 확정했거나 \
                단계가 바뀌었습니다."
             ~en:
               "This Goal no longer waits for a confirmation: someone confirmed \
                it, or it moved to another phase.")
    | Some Wire_goal_confirmation.Unproven ->
        rows `Warning
          (say ~ko:"지금 기준으로 증명된 기록이 없어 확정할 수 없습니다."
             ~en:
               "Nothing proves the Goal under its current criterion, so it \
                cannot be confirmed.")
    | None when Option.is_some modal.error -> []
    | None ->
        rows `Waiting
          (Glyph.to_utf8 Glyph.Live_working ^ " "
          ^ say ~ko:"완료 증명을 읽는 중…" ~en:"Reading the proof…")
  in
  failure @ standing

let lay_out ~lang ~overlay modal =
  let w = Inline_card.width overlay in
  let rows = rows ~lang ~width:(Inline_card.text ~w ~h:3).w modal in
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
