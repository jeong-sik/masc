open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui
module Note = Shared_types.Study_notes

type t = {
  lines : Markdown.rendered_line list;
  height : int;
  max_scroll : int;
  offset : int;
}

let empty = { lines = []; height = 0; max_scroll = 0; offset = 0 }

let prompt_markdown ~compact (ask : Wire_approvals.ask_row)
    (q : Wire_approvals.ask_question) : string =
  let ctx_opt =
    match ask.context with
    | Some c ->
        let t = String.trim c in
        if String.equal t "" then None else Some t
    | None -> None
  in
  let hdr = String.trim q.header in
  let pr = String.trim q.prompt in
  if compact then
    let head_line =
      if String.equal hdr "" then pr
      else if String.equal pr "" then Printf.sprintf "**%s**" hdr
      else Printf.sprintf "**%s** — %s" hdr pr
    in
    match ctx_opt with
    | Some c -> head_line ^ "\n" ^ c
    | None -> head_line
  else
    let main =
      if String.equal hdr "" then pr
      else if String.equal pr "" then Printf.sprintf "**%s**" hdr
      else Printf.sprintf "**%s**\n%s" hdr pr
    in
    match ctx_opt with
    | Some c -> main ^ "\n\n> " ^ c
    | None -> main

(* Never splice a note into the question's Markdown. Preserve indentation and
   line breaks, stripping terminal controls before measuring the text. *)
let with_notes ~theme ~lang ~width (modal : Model.ask_modal) (q : Wire_approvals.ask_question) prompt =
  match modal.study_notes with
  | [] -> prompt
  | notes ->
    let say ko en = Say.resolve lang (Say.make ~ko ~en) in
    let literal style text =
      Chat_secrets.scrub_secrets_in_text text
      |> String.split_on_char '\n'
      |> List.concat_map (fun line ->
          Markdown_line.literal ~width ~base_style:style (Text_util.sanitize_literal_line line)) in
    let heading = literal (Typography.accent ~bold:true theme) in
    let topics = List.map (fun (n : Note.t) -> n.topic) notes |> Text_util.unique_strings in
    let scope = heading (say "시험 범위" "Scope" ^ " · " ^ String.concat " / " topics) in
    if not modal.notes_open then prompt @ scope
    else
      let current, others = List.mapi (fun i n -> i + 1, n) notes
        |> List.partition (fun (_, (n : Note.t)) -> String.equal n.question_id q.question_id) in
      let entries = current @ others in
      let by_topic = Hashtbl.create (List.length topics) in
      List.iter (fun (i, (n : Note.t)) -> Hashtbl.add by_topic n.topic (i, n)) (List.rev entries);
      let text = literal (Typography.primary theme) in
      let quote excerpt = literal (Typography.structure theme) ("“" ^ excerpt ^ "”") in
      let section (number, (n : Note.t)) =
        let label = say (string_of_int number ^ "번") ("Q" ^ string_of_int number) in
        text (label ^ " · " ^ n.summary) @ List.concat_map quote n.quotes in
      let chapter topic =
        heading topic @ List.concat_map section (Hashtbl.find_all by_topic topic) in
      let ordered = List.map (fun (_, (n : Note.t)) -> n.topic) entries |> Text_util.unique_strings in
      List.concat_map chapter ordered @ scope @ prompt

let layout ~theme ~lang ~width ~available ~rows (modal : Model.ask_modal) q =
  let reserve = Int.min (Int.max 2 rows) (Int.max 2 ((available + 1) / 2)) in
  let room = Int.max 0 (available - reserve) in
  let height = if modal.notes_open then room else Int.min room (Int.max 2 (available / 3)) in
  if height = 0 || width <= 0 then empty
  else
    let lines = prompt_markdown ~compact:(height <= 4) modal.ask q
      |> Markdown.render_lines ~theme ~width ~osc8:Masc_tui_term.Presenter.default_capabilities.osc8_hyperlinks
      |> with_notes ~theme ~lang ~width modal q in
    let max_scroll = Int.max 0 (List.length lines - height) in
    { lines; height; max_scroll; offset = Int.max 0 (Int.min max_scroll modal.prompt_scroll) }

let for_viewport (m : Model.t) (modal : Model.ask_modal) =
  match Ask_modal_draft.ask_modal_current_question modal with
  | None -> empty
  | Some q ->
      let rect_w = Int.max 0 m.viewport.cols in
      let rect_h = Int.max 0 (m.viewport.rows - 2) in
      let rect = Rect.make ~x:0 ~y:1 ~w:rect_w ~h:rect_h in
      let inner = Masc_tui_ui.Card.inner_rect (Study_layout.modal_rect ~rect) in
      let inner_w = inner.w and inner_h = inner.h in
      if inner_w <= 0 || inner_h <= 0 then empty
      else
        let pad_x = if inner_w >= 48 then 2 else 1 in
        let content_w = Int.max 1 (inner_w - (2 * pad_x)) in
        let banner_h =
          match Ask_modal_draft.ask_live_status m modal with
          | Model.Ask_live_closed | Model.Ask_live_in_flight -> 1
          | Model.Ask_live_open ->
              if modal.submitting || Option.is_some modal.error then 1 else 0
        in
        let chips_h = if modal.ask.questions <> [] then 2 else 0 in
        let rem0 = Int.max 0 (inner_h - banner_h - chips_h) in
        let footer_h = if rem0 >= 5 then 1 else 0 in
        let body_h = Int.max 0 (rem0 - footer_h) in
        let sep_h = if body_h >= 6 then 1 else 0 in
        let available = Int.max 0 (body_h - sep_h) in
        layout ~theme:(Theme.of_preset m.theme_preset) ~lang:m.lang ~width:content_w
          ~available ~rows:(List.length (Ask_modal_draft.ask_modal_rows q)) modal q
