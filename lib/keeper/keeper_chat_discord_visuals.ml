module B = Keeper_chat_blocks
module Rest = Discord_rest_client

type coverage = Complete_text | Table_in_upload

type answer =
  { content : string
  ; files : Rest.upload list
  ; coverage : coverage
  }

(* The preview follows an open chart only to the opening fence. Closed
   charts show the title while their image waits for the selected answer. *)
let has_fence s = String.contains s '`' || String.contains s '~'

let preview source =
  if not (has_fence source) then source
  else
    let text = Buffer.create (String.length source) in
    let copy start stop = Buffer.add_substring text source start (stop-start) in
    let rec walk cursor = function
      | [] -> copy cursor (String.length source)
      | B.Open_chart { first } :: _ -> copy cursor first
      | Closed_chart { first; stop; chart = Some chart } :: rest ->
        copy cursor first;
        Buffer.add_string text chart.title;
        walk stop rest
      | Closed_chart { chart = None; _ } :: rest | Pipe_table _ :: rest -> walk cursor rest
    in
    walk 0 (B.visual_spans source);
    Buffer.contents text

(* Count display columns for monospaced rows, independently from Discord's
   scalar limit. Formatting never pads a large table into a quadratic string. *)
let columns text =
  let rec count pos n =
    if pos >= String.length text then n
    else
      let decoded = String.get_utf_8_uchar text pos in
      let cols = Uucp.Break.tty_width_hint (Uchar.utf_decode_uchar decoded) in
      count (pos + Uchar.utf_decode_length decoded) (n + max 0 cols)
  in
  count 0 0

let inline_table (table : B.table_block) =
  let rows = table.head :: table.rows in
  let widths = Array.make (List.length table.head) 0 in
  let strings = List.map (List.map B.table_cell_text) rows in
  List.iter (List.iteri (fun i cell -> widths.(i) <- max widths.(i) (columns cell))) strings;
  let width = Array.fold_left ( + ) 0 widths + (Array.length widths - 1)*3 in
  let count = List.length rows + 1 in
  if width <= 0 || width > Rest.message_content_limit / count
     || List.exists (List.exists (fun value -> String.contains value '`' || String.contains value '\t')) strings
  then None
  else (
    let row entries =
      List.mapi (fun i cell ->
        if i+1 = Array.length widths then cell
        else cell ^ String.make (widths.(i) - columns cell) ' ') entries
      |> String.concat " │ "
    in
    let divider = Array.to_list widths
      |> List.map (fun length -> String.concat "" (List.init length (fun _ -> "─")))
      |> String.concat "─┼─"
    in
    match List.map row strings with
    | [] -> None
    | head :: body ->
      let rendered = "```\n" ^ String.concat "\n" (head :: divider :: body) ^ "\n```" in
      if String_util.utf8_length rendered <= Rest.message_content_limit then Some rendered else None)

let next_name names ~prefix ~extension =
  let rec choose n =
    let filename = Printf.sprintf "%s-%d.%s" prefix n extension in
    if List.mem filename names then choose (n+1) else filename
  in
  choose 1

type edit =
  { first : int
  ; stop : int
  ; replacement : string
  ; file : Rest.upload option
  }

type plan =
  { edits : edit list
  ; names : string list
  ; remaining : int
  ; characters : int
  ; coverage : coverage
  }

let render ~filenames ~available_bytes source =
  let length = String_util.utf8_length in
  (* Chart summaries may grow beyond the length of the JSON, even after
     a table. Fit inline fences against all summaries and all prior edits,
     then emit text and attachments in their original order. *)
  let charts, tables = List.partition (function
    | B.Open_chart _ | Closed_chart _ -> true
    | Pipe_table _ -> false) (B.visual_spans source) in
  let plan_span plan span =
    let capacity = plan.remaining > 0 && List.length plan.names < Rest.max_files_per_message in
    let projected ~first ~stop replacement =
      plan.characters - length (String.sub source first (stop-first)) + length replacement
    in
    let attach ~first ~stop ~prefix ~extension ~media_type ~summary ~coverage bytes =
      let size = String.length bytes in
      if size > plan.remaining then plan
      else
        let filename = next_name plan.names ~prefix ~extension in
        let description, _ = Rest.split_at_codepoint summary ~limit:Rest.upload_description_limit in
        match Rest.upload ~filename ~media_type ~description bytes with
        | Error _ -> plan
        | Ok upload ->
          { edits = { first; stop; replacement = summary; file = Some upload } :: plan.edits
          ; names = filename :: plan.names
          ; remaining = plan.remaining - size
          ; characters = projected ~first ~stop summary
          ; coverage }
    in
    match span with
    | B.Open_chart _ | Closed_chart { chart = None; _ } | Pipe_table { table = None; _ } -> plan
    | Closed_chart { first; stop; chart = Some chart } ->
      if not capacity then plan
      else
        (match Keeper_chat_plot.draw chart with
         | Error _ -> plan
         | Ok { png; summary } ->
           attach ~first ~stop ~prefix:"chart" ~extension:"png" ~media_type:"image/png"
             ~summary ~coverage:plan.coverage png)
    | Pipe_table { first; stop; table = Some table } ->
      let inline =
        if stop - first <= 4 * Rest.message_content_limit then inline_table table else None
      in
      match inline with
      | Some replacement when projected ~first ~stop replacement <= Rest.message_content_limit ->
        { plan with edits = { first; stop; replacement; file = None } :: plan.edits
                  ; characters = projected ~first ~stop replacement }
      | Some _ | None when capacity ->
        let heading = List.map B.table_cell_text table.head |> String.concat " · " in
        let summary = Printf.sprintf "%s (%d)" heading (List.length table.rows) in
        attach ~first ~stop ~prefix:"table" ~extension:"txt" ~media_type:"text/plain"
          ~summary ~coverage:Table_in_upload (String.sub source first (stop-first))
      | Some _ | None -> plan
  in
  let initial =
    { edits = []; names = filenames; remaining = available_bytes
    ; characters = length source; coverage = Complete_text }
  in
  let plan = List.fold_left plan_span (List.fold_left plan_span initial charts) tables in
  let edits = List.sort (fun a b -> Int.compare a.first b.first) plan.edits in
  let text = Buffer.create (String.length source) in
  let copy start stop = Buffer.add_substring text source start (stop-start) in
  let cursor = List.fold_left (fun cursor edit ->
    copy cursor edit.first;
    Buffer.add_string text edit.replacement;
    edit.stop) 0 edits in
  copy cursor (String.length source);
  { content = Buffer.contents text; files = List.filter_map (fun edit -> edit.file) edits
  ; coverage = plan.coverage }

let project ~filenames ~available_bytes source =
  if has_fence source || String.contains source '|' then
    Systhread_host.run ~label:__FUNCTION__ (fun () -> render ~filenames ~available_bytes source)
  else { content = source; files = []; coverage = Complete_text }
