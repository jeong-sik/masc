open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_store

type t = { notice : (Theme.status_token * string) option; hints : Keymap.footer_hint list }

type notice = {
  tone : Theme.status_token;
  shortcut : string;
  summary : string;
  title : string;
  review : string;
}

let addon_notice (model : Model.t) ~compact =
  let say ko en = Say.resolve model.lang (Say.make ~ko ~en) in
  if Option.is_some model.nav.overlay || Option.is_some (Model.active_machine_view model)
     || not (Rbac.can_admin model.auth_session)
  then None
  else
    let available = Study_window.available model in
    let shortcut = if available then "[" ^ Keymap.question_key ^ "]" else "" in
    let review_key = "[" ^ Keymap.review_key ^ "]" in
    let review = review_key ^ " " ^ say "복습" "Review" in
    match Study_window.announced model with
    | Some ask ->
        let tag, tone =
          match ask.study with
          | Some Masc_tui_protocol.Wire_lane_addons.Study_disabled ->
              say "꺼진 퀴즈" "Quiz off", Theme.Status_attention
          | Some (Serving _ | Waiting_for_worker) -> say "퀴즈" "Quiz", Theme.Status_ai
          | None -> say "질문" "Ask", Theme.Status_attention
        in
        let key = if available then shortcut ^ " " else "" in
        let summary = Printf.sprintf "%s%s %d" key tag (List.length ask.questions) in
        let title = if compact then "" else ask.title in
        let review =
          if not compact && available && Option.is_some ask.study then "   " ^ review else ""
        in
        Some { tone; shortcut; summary; title; review }
    | None -> (
        match model.runtime.study_session.page with
        | Study_session.Loading | Grades _ | Failed _ when available ->
            Some { tone = Theme.Status_ai; shortcut = review_key; summary = review;
                   title = ""; review = "" }
        | Dormant | Loading | Grades _ | Failed _ | No_answers -> None)

let expand message ~spare =
  let review_width = Grapheme.display_width message.review in
  let review, spare =
    if review_width <= spare then message.review, spare - review_width else "", spare
  in
  let gap = "  " in
  let room = spare - Grapheme.display_width gap in
  (* Leave room for one wide character and an ellipsis. *)
  let title =
    if room < 3 || String.equal message.title "" then ""
    else gap ^ Grapheme.truncate_to_width ~max_width:room message.title
  in
  message.tone, message.summary ^ title ^ review

let fit ~model ~compact ~width ~notice_gap ~pair_gap ~max_pairs candidates =
  (* Reserve only the action and count. Choose whole hints in priority
     order before spending any extra columns on the title or review. *)
  let notice, budget =
    match addon_notice model ~compact with
    | None -> None, width
    | Some message ->
        let left = width - Grapheme.display_width message.summary - notice_gap in
        if left >= 0 then Some message, left
        else
          let left = width - Grapheme.display_width message.shortcut - notice_gap in
          if left < 0 || String.equal message.shortcut "" then None, width
          else Some { message with summary = message.shortcut; title = ""; review = "" }, left
  in
  let rec pack count free hints = function
    | [] -> List.rev hints, free
    | _ when count >= max_pairs -> List.rev hints, free
    | (hint : Keymap.footer_hint) :: rest ->
        (* The keycap has a space on either side and one before the label. *)
        let columns = Grapheme.display_width hint.key_display + 3 + Grapheme.display_width hint.label in
        let needed = columns + (if count = 0 then 0 else pair_gap) in
        if needed > free then pack count free hints rest
        else pack (count + 1) (free - needed) (hint :: hints) rest
  in
  let hints, spare = pack 0 budget [] candidates in
  { notice = Option.map (expand ~spare) notice; hints }
