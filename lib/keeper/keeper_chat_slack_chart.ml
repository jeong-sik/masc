module Blocks = Keeper_chat_blocks

let charts_per_message = Slack_limits.charts_per_message

open Result.Syntax

(* Keep short decimals readable without rounding distinct points together. *)
let number value =
  let short = Printf.sprintf "%.16g" value in
  if Float.equal (float_of_string short) value then short else Printf.sprintf "%.17g" value
;;

let axis_label = function
  | Some text when String.trim text <> "" -> Some text
  | Some _ | None -> None
;;

(* Keep the prose lazy so a streaming prefix only builds the wire block.
   Authored blocks and charts drawn from fences obey [Slack_chart]'s rules. *)
let visualization (chart : Blocks.chart_block) =
  let title = chart.title in
  let axes kind =
    let categories = Blocks.chart_categories chart in
    let x_label = axis_label chart.x_label and y_label = axis_label chart.y_label in
    let series = List.map (fun (s : Blocks.chart_series) ->
      s.label, List.map (fun v -> `Float v) s.values) chart.series in
    let describe () =
      let title = match y_label with
        | None -> title | Some unit -> title ^ " (" ^ unit ^ ")" in
      let columns = String.concat ", " categories in
      let heading = match x_label with
        | None -> columns | Some label -> label ^ " · " ^ columns in
      let row (s : Blocks.chart_series) =
        s.label ^ " = " ^ String.concat ", " (List.map number s.values) in
      String.concat "\n" (title :: heading :: List.map row chart.series)
    in
    Slack_chart.Axis {kind; categories; series; x_label; y_label}, describe
  in
  let plot, describe =
    match chart.chart_type with
    | Some Blocks.Chart_pie ->
      let slices = Blocks.pie_slices chart in
      let describe () =
        let lines = List.map (fun (label, v) -> label ^ " = " ^ number v) slices in
        String.concat "\n" (title :: lines)
      in
      Slack_chart.Pie (List.map (fun (k, v) -> k, `Float v) slices), describe
    | Some Blocks.Chart_bar -> axes Bar
    | Some Blocks.Chart_area -> axes Area
    | Some Blocks.Chart_line | None -> axes Line
  in
  let+ block = Slack_chart.block ~title plot in
  describe, block
;;

let data_visualization chart = Result.map snd (visualization chart)

type open_fence =
  | Hold
  | Keep

type split =
  { text : string
  ; visuals : Yojson.Safe.t list
  ; visual_fallback : string
  }

let note reason = Printf.sprintf "\n\n_Slack did not draw this chart: %s._" reason

(* https://docs.slack.dev/reference/block-kit/blocks/data-table-block/
   The text budget applies across all tables in a message. Keep numeric
   strings as supplied. A pipe table has no author-provided numeric type. *)
let table_chars = Slack_limits.data_table_chars
let max_columns = Slack_limits.max_columns
let max_body_rows = Slack_limits.data_table_rows - 1

let row_chars =
  List.fold_left (fun count cell -> count + Slack_limits.utf_16_units (Blocks.table_cell_text cell)) 0
;;

(* A data table shows [<@U1>] as written. Markdown shows the name. *)
let calls_nobody text =
  not (String.contains text '<') || List.for_all
    (function
      | Slack_wire_text.Text _ -> true
      | User_mention _ | Channel_mention _ | Usergroup_mention _ | Broadcast _ | Date _ | Link _
      | Unknown_special _ -> false)
    (Slack_wire_text.pieces text)
;;

let valid_table (table : Blocks.table_block) =
  let columns = List.length table.head in
  let valid_cell cell =
    let text = Blocks.table_cell_text cell in
    String.trim text <> "" && calls_nobody text
  in
  let valid_row row = List.length row = columns && List.for_all valid_cell row in
  columns > 0 && columns <= max_columns && table.rows <> []
  && valid_row table.head && List.for_all valid_row table.rows
;;

(* The characters of a table that one block can hold. *)
let drawable_chars (table : Blocks.table_block) =
  if not (valid_table table) || List.compare_length_with table.rows max_body_rows > 0 then None
  else
    let chars = List.fold_left (fun total row -> total + row_chars row) 0 (table.head :: table.rows) in
    if chars > table_chars then None else Some chars
;;

let data_table (table : Blocks.table_block) =
  let cell value =
    `Assoc [ "type", `String "raw_text"; "text", `String (Blocks.table_cell_text value) ]
  in
  let caption = List.map Blocks.table_cell_text table.head |> String.concat " · " in
  `Assoc [ "type", `String "data_table"
         ; "caption", `String caption
         ; "page_size", `Int (min Slack_limits.data_table_page_size (List.length table.rows))
         ; "rows", `List (List.map (fun row -> `List (List.map cell row)) (table.head :: table.rows)) ]
;;

(* Cmarkit tables have exactly one physical line per row. Reuse those
   lines verbatim, including escapes, code spans and separator alignment. *)
let table_pages ~fallback_chars ~fallback_limit ~source (table : Blocks.table_block) =
  if not (valid_table table) then None
  else
    match String.split_on_char '\n' (String.map (function '\r' -> '\n' | c -> c) source)
          |> List.filter (fun line -> line <> "") with
    | head :: separator :: lines when List.compare_lengths lines table.rows = 0 ->
      let heading = head ^ "\n" ^ separator in
      let cells_left = table_chars - row_chars table.head in
      let text_left = fallback_limit - fallback_chars heading in
      let page rev = String.concat "\n" (heading :: List.rev rev) in
      let rec pack pages rev count cells text = function
        | [] -> Some (List.rev (page rev :: pages))
        | (line, row) :: rest as pending ->
          let cell_cost = row_chars row and text_cost = 1 + fallback_chars line in
          if count < max_body_rows && cell_cost <= cells && text_cost <= text then
            pack pages (line :: rev) (count + 1) (cells - cell_cost) (text - text_cost) rest
          else if count = 0 then None
          else pack (page rev :: pages) [] 0 cells_left text_left pending
      in
      pack [] [] 0 cells_left text_left (List.combine lines table.rows)
    | _ -> None
;;

type audience = Message | Notification

(* A partial row is a paragraph to Cmarkit until its closing pipe arrives.
   Complete a possible last row for the parser only. A table spanning those
   extra bytes is still open, including the preceding rows it could change.
   This also lets the parser rule out pipes in code, lists and paragraphs. *)
let preview_spans source =
  let length = String.length source in
  let rec line_start pos =
    if pos = 0 || source.[pos - 1] = '\n' || source.[pos - 1] = '\r' then pos
    else line_start (pos - 1)
  in
  let rec possible_row pos =
    if pos = length then true
    else match source.[pos] with
      | ' ' | '\t' -> possible_row (pos + 1)
      | '|' -> true
      | _ -> false
  in
  Blocks.visual_spans (if possible_row (line_start length) then source ^ "||" else source)
;;

type part =
  | Chart of ((unit -> string) * Yojson.Safe.t)
  | Table of { table : Blocks.table_block; chars : int }
  | Words of { note : string }

(* Blocks come after the whole text. A chart carries its title there. A table
   is only its rows, so one with text after it keeps its place as Markdown,
   even when the caller must send it as a page of its own. *)
let drawn ~audience ~block_budget ~fits ~open_fence source =
  let length = String.length source in
  (* Where the text ends, and the parts before it from the last one back.
     A stream ends before a part that can still change, and before a table
     spanning messages: sending its source now would require deleting the
     stream at settlement. *)
  let rec parts slots charts rev = function
    | [] -> length, slots, rev
    | Blocks.Open_chart { first } :: _ ->
      (match open_fence with Hold -> first | Keep -> length), slots, rev
    | Blocks.Closed_chart { first; stop; _ } :: _ when open_fence = Hold && stop >= length ->
      first, slots, rev
    | Blocks.Closed_chart { first; stop; chart = None } :: rest ->
      parts slots charts ((first, stop, Words { note = "" }) :: rev) rest
    | Blocks.Closed_chart { first; stop; chart = Some chart } :: rest ->
      let block =
        if charts >= charts_per_message
        then Error (Printf.sprintf "a Slack message takes %d charts, and this is one more" charts_per_message)
        else if slots <= 0 then Error "there is no room for another block"
        else visualization chart
      in
      (match block with
       | Ok visual -> parts (slots - 1) (charts + 1) ((first, stop, Chart visual) :: rev) rest
       | Error reason -> parts slots charts ((first, stop, Words { note = note reason }) :: rev) rest)
    | Blocks.Pipe_table { first; stop; _ } :: _ when stop > length -> first, slots, rev
    | Blocks.Pipe_table { first; stop; table } :: rest ->
      let words = Words { note = "" } in
      (match audience, table with
       | Notification, _ | Message, None -> parts slots charts ((first, stop, words) :: rev) rest
       | Message, Some table ->
         match drawable_chars table with
         | Some chars -> parts slots charts ((first, stop, Table { table; chars }) :: rev) rest
         | None when open_fence = Hold && valid_table table -> first, slots, rev
         | None -> parts slots charts ((first, stop, words) :: rev) rest)
  in
  let spans = match open_fence with Hold -> preview_spans source | Keep -> Blocks.visual_spans source in
  let text_end, slots, rev_parts = parts block_budget 0 [] spans in
  (* The tables that nothing but blocks follow, as many as Slack takes. *)
  let rec last_tables from slots chars_left = function
    | (first, stop, part) :: before when String.trim (String.sub source stop (from - stop)) = "" ->
      (match part with
       | Chart _ -> last_tables first slots chars_left before
       | Table { chars; _ } when slots > 0 && chars <= chars_left ->
         last_tables first (slots - 1) (chars_left - chars) before
       | Table _ | Words _ -> from)
    | _ :: _ | [] -> from
  in
  let last_from = last_tables text_end slots table_chars rev_parts in
  let text = Buffer.create length in
  let copy first stop = Buffer.add_substring text source first (stop - first) in
  let rec past_line_breaks pos =
    if pos < length && (source.[pos] = '\n' || source.[pos] = '\r')
    then past_line_breaks (pos + 1)
    else pos
  in
  let rec write cursor rev = function
    | [] ->
      copy cursor text_end;
      List.rev rev
    | (_, stop, Words { note }) :: rest ->
      copy cursor stop;
      Buffer.add_string text note;
      write stop rev rest
    | (first, stop, Chart visual) :: rest ->
      copy cursor first;
      (match audience with
       | Message -> write (past_line_breaks stop) (visual :: rev) rest
       | Notification ->
         (* Keep each description between the paragraphs it explains.
            Slack screen readers may only read the top-level text. *)
         Buffer.add_string text (fst visual ());
         write stop rev rest)
    | (first, stop, Table { table; _ }) :: rest ->
      if first < last_from then write cursor rev rest
      else (
        copy cursor first;
        let rows () = String.sub source first (stop - first) in
        write (past_line_breaks stop) ((rows, data_table table) :: rev) rest)
  in
  let render parts =
    let visuals = write 0 [] parts in
    Buffer.contents text, visuals
  in
  let parts = List.rev rev_parts in
  let prose, visuals = render parts in
  let annotated = function
    | _, _, Words { note } -> note <> ""
    | _, _, (Table _ | Chart _) -> false
  in
  (* A generated note must never push the author's last sentence off a
     page. Reuse the parsed spans, including the original chart fences. *)
  if List.exists annotated parts && not (fits prose) then (
    Buffer.clear text;
    render (List.map (function
      | first, stop, Words _ -> first, stop, Words { note = "" }
      | (_, _, (Table _ | Chart _)) as part -> part) parts))
  else prose, visuals
;;

let describe_visuals visuals =
  String.concat "\n\n" (List.map (fun (describe, _) -> describe ()) visuals)
;;

let split ?(block_budget = Tool_shard_types.max_rich_blocks) ?(fits = fun _ -> true) ~open_fence source =
  let text, visuals = drawn ~audience:Message ~block_budget ~fits ~open_fence source in
  { text; visuals = List.map snd visuals; visual_fallback = describe_visuals visuals }
;;

let prose source =
  fst (drawn ~audience:Message ~block_budget:Tool_shard_types.max_rich_blocks
         ~fits:(fun _ -> true) ~open_fence:Keep source)
;;

let fallback_text ?(fits = fun _ -> true) source =
  fst (drawn ~audience:Notification ~block_budget:Tool_shard_types.max_rich_blocks ~fits
         ~open_fence:Keep source)
;;
