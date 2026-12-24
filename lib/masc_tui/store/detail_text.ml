open Masc_tui_core

let markdown_max_scroll ~theme ~width ~height ?embeds text =
  if width <= 0 || height <= 0 then 0
  else
    let lines = Masc_tui_ui.Markdown.render_lines ~width ~theme ?embeds text in
    max 0 (List.length lines - height)

let approval_lines_uncached ~key ~width raw =
  Approval_input.masked_json ~key raw
  |> Masc_tui_ui.Json_tree.flatten ~max_depth:max_int ~redact_secrets:false
  |> List.map (fun (line : Masc_tui_ui.Json_tree.line) ->
         match line.value with
         | String_val "[REDACTED]" -> { line with value = Redacted_secret }
         | String_val _ | String_row _ | Object_node _ | Array_node _ | Redacted_secret
         | Int_val _ | Float_val _ | Bool_val _ | Null_val -> line)
  |> Masc_tui_ui.Json_tree.wrap_strings ~width

(* Every frame asks for these rows twice, to draw them and to measure their scroll,
   and a held call can carry a whole file. *)
let last_approval_lines = Atomic.make None

let approval_lines ~key ~width raw =
  match Atomic.get last_approval_lines with
  | Some (key', width', raw', lines)
    when Int.equal width width' && String.equal key key' && String.equal raw raw' ->
      lines
  | Some _ | None ->
      let lines = approval_lines_uncached ~key ~width raw in
      Atomic.set last_approval_lines (Some (key, width, raw, lines));
      lines

let strip_trailing_colon_store s =
  let t = String.trim s in
  let len = String.length t in
  if len > 0 && Char.equal t.[len - 1] ':' then
    String.trim (String.sub t 0 (len - 1))
  else t

let max_embedded_json_bytes_store = 262_144
let max_embedded_json_attempts_store = 8

let extract_embedded_json_store s =
  let trimmed = String.trim s in
  let len = String.length trimmed in
  if len < 2 || len > max_embedded_json_bytes_store then None
  else
    let rec try_from attempts i =
      if i >= len || attempts >= max_embedded_json_attempts_store then None
      else if Char.equal trimmed.[i] '{' || Char.equal trimmed.[i] '[' then
        let candidate = String.sub trimmed i (len - i) in
        match Yojson.Safe.from_string candidate with
        | (`Assoc _ | `List _) as json ->
            let prefix =
              if i = 0 then ""
              else strip_trailing_colon_store (String.sub trimmed 0 i)
            in
            Some (prefix, json)
        | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
            try_from (attempts + 1) (i + 1)
        | exception Yojson.Json_error _ -> try_from (attempts + 1) (i + 1)
      else try_from attempts (i + 1)
    in
    try_from 0 0

let extract_embedded_json s =
  match extract_embedded_json_store s with
  | Some (prefix, json) ->
      let prefix_opt = if String.equal prefix "" then None else Some prefix in
      Some (prefix_opt, json)
  | None -> None

let ops_pad_content ~bp (r : Rect.t) =
  Masc_tui_ui.Card.pad_inner
    ~pad_x:(Masc_tui_ui.Layout.card_pad_x_for_width bp r.w)
    ~pad_y:0 r

let split_dive_with_json_store ~bp ~(model : Model.t) ~(show_raw_json : bool)
    (rect : Rect.t) =
  if show_raw_json && rect.w >= 88 then
    let ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.58 model
    in
    match
      Masc_tui_ui.Layout.split_h_bp bp rect
        [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ l; r ] -> (l, r)
    | _ -> (rect, Rect.empty)
  else if show_raw_json then (Rect.empty, rect)
  else (rect, Rect.empty)

let wrap_lines ~width text =
  Chat_tool_output.wrap_plain_lines ~width:(max 1 width) text

let wrap_prefixed_lines = Chat_tool_output.wrap_prefixed_lines

type line_tone =
  | Line_plain
  | Line_selected
  | Line_section
  | Line_ok
  | Line_warn
  | Line_error
  | Line_accent

type styled_line = {
  tone : line_tone;
  text : string;
}

let styled_line ?(tone = Line_plain) text = { tone; text }
