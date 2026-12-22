module Blocks = Keeper_chat_blocks

(* Slack's limits on a data_visualization block, in characters
   (https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block). *)
let title_chars = 50
let axis_label_chars = 50
let name_chars = 20
let max_series = 12
let max_points = 20
let max_pie_segments = 12

let utf_16_units = Slack_limits.utf_16_units
let charts_per_message = Slack_limits.charts_per_message

let ( let* ) = Result.bind

let within ~what ~limit text =
  let count = utf_16_units text in
  if count <= limit
  then Ok text
  else Error (Printf.sprintf "%s is %d characters; Slack takes %d" what count limit)
;;

(* A title and every name Slack needs to hold a character. *)
let name ~what ~limit text =
  if String.trim text = ""
  then Error (Printf.sprintf "%s is empty" what)
  else within ~what ~limit text
;;

let rec all_ok = function
  | [] -> Ok []
  | Ok value :: rest ->
    let* rest = all_ok rest in
    Ok (value :: rest)
  | Error reason :: _ -> Error reason
;;

(* Keep short decimals readable without rounding distinct points together. *)
let number value =
  let short = Printf.sprintf "%.16g" value in
  if Float.equal (float_of_string short) value then short else Printf.sprintf "%.17g" value
;;

let axis_label = function
  | Some text when String.trim text <> "" -> Some text
  | Some _ | None -> None
;;

(* Descriptions use the validated slices and categories that go to Slack.
   Defer number formatting when only the block or the prose is needed. *)
let pie_segments (chart : Blocks.chart_block) =
  match Blocks.pie_slices chart with
  | [] -> Error "a pie needs a slice above zero"
  | slices when List.exists (fun (_, value) -> not (Float.is_finite value)) slices ->
    Error "a slice adds up past the largest number Slack can take"
  | slices when List.length slices > max_pie_segments ->
    Error
      (Printf.sprintf "a pie has %d slices; Slack takes %d" (List.length slices) max_pie_segments)
  | slices ->
    let* segments =
      all_ok
        (List.map
           (fun (label, value) ->
              let* label = name ~what:"a slice name" ~limit:name_chars label in
              Ok (`Assoc [ "label", `String label; "value", `Float value ]))
           slices)
    in
    let describe () =
      let lines = List.map (fun (label, value) -> label ^ " = " ^ number value) slices in
      String.concat "\n" (chart.title :: lines)
    in
    Ok (`Assoc [ "type", `String "pie"; "segments", `List segments ], describe)
;;

let axis_chart ~kind (chart : Blocks.chart_block) =
  let categories = Blocks.chart_categories chart in
  let names = List.map (fun (s : Blocks.chart_series) -> s.label) chart.series in
  let* () =
    if List.length chart.series > max_series
    then
      Error
        (Printf.sprintf "the chart has %d series; Slack takes %d" (List.length chart.series) max_series)
    else Ok ()
  in
  let* () =
    if List.length categories > max_points
    then
      Error
        (Printf.sprintf "the chart has %d points; Slack takes %d" (List.length categories) max_points)
    else Ok ()
  in
  let* () =
    if List.length (List.sort_uniq String.compare names) <> List.length names
    then Error "two series share a name; Slack needs each name once"
    else Ok ()
  in
  let* () =
    if List.length (List.sort_uniq String.compare categories) <> List.length categories
    then Error "two points share a label; Slack needs each label once"
    else Ok ()
  in
  let* categories =
    all_ok (List.map (name ~what:"a point label" ~limit:name_chars) categories)
  in
  let* series =
    all_ok
      (List.map
         (fun (s : Blocks.chart_series) ->
            let* series_name = name ~what:"a series name" ~limit:name_chars s.label in
            if List.length s.values <> List.length categories
            then
              Error
                (Printf.sprintf
                   "series %S has %d values for %d labels; Slack needs one value per label"
                   s.label (List.length s.values) (List.length categories))
            else
              Ok
                (`Assoc
                    [ "name", `String series_name
                    ; ( "data"
                      , `List
                          (List.map2
                             (fun label value ->
                                `Assoc [ "label", `String label; "value", `Float value ])
                             categories s.values) )
                    ]))
         chart.series)
  in
  (* An empty axis title draws as no title, so it is left out. *)
  let optional_label key label =
    match axis_label label with
    | None -> Ok []
    | Some text ->
      let* text = within ~what:key ~limit:axis_label_chars text in
      Ok [ key, `String text ]
  in
  let* x_label = optional_label "x_label" chart.x_label in
  let* y_label = optional_label "y_label" chart.y_label in
  let describe () =
    (* Print the shared labels once, even for a full 12 by 20 chart.
       Repeating escaped labels per point can exceed the post limit. *)
    let title = match axis_label chart.y_label with
      | None -> chart.title
      | Some unit -> chart.title ^ " (" ^ unit ^ ")"
    in
    let columns = String.concat ", " categories in
    let heading = match axis_label chart.x_label with
      | None -> columns
      | Some label -> label ^ " · " ^ columns
    in
    let row (s : Blocks.chart_series) =
      s.label ^ " = " ^ String.concat ", " (List.map number s.values)
    in
    String.concat "\n" (title :: heading :: List.map row chart.series)
  in
  Ok
    (`Assoc
        [ "type", `String kind
        ; "series", `List series
        ; ( "axis_config"
          , `Assoc
              ([ "categories", `List (List.map (fun label -> `String label) categories) ]
               @ x_label
               @ y_label) )
        ], describe)
;;

let visualization (chart : Blocks.chart_block) =
  let* title = name ~what:"the title" ~limit:title_chars chart.title in
  let* body, describe =
    match chart.chart_type with
    | Some Blocks.Chart_pie -> pie_segments chart
    | Some Blocks.Chart_bar -> axis_chart ~kind:"bar" chart
    | Some Blocks.Chart_area -> axis_chart ~kind:"area" chart
    | Some Blocks.Chart_line | None -> axis_chart ~kind:"line" chart
  in
  let block = `Assoc [ "type", `String "data_visualization"; "title", `String title; "chart", body ] in
  Ok (describe, block)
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

(* Slack shows five rows and a pager when the page size is left out. *)
let rows_per_page = 20

let row_chars =
  List.fold_left (fun count cell -> count + utf_16_units (Blocks.table_cell_text cell)) 0
;;

(* A data table shows [<@U1>] as written. Markdown shows the name. *)
let calls_nobody text =
  List.for_all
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
         ; "page_size", `Int (Int.min rows_per_page (List.length table.rows))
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
   while the Markdown allowance lasts. *)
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
       | Table _ | Words _ -> from, slots, chars_left)
    | _ :: _ | [] -> from, slots, chars_left
  in
  let last_from, slots, chars_left = last_tables text_end slots table_chars rev_parts in
  let text = Buffer.create length in
  let copy first stop = Buffer.add_substring text source first (stop - first) in
  let rec past_line_breaks pos =
    if pos < length && (source.[pos] = '\n' || source.[pos] = '\r')
    then past_line_breaks (pos + 1)
    else pos
  in
  (* Keep a running width. A stream can present a succession of short
     tables; copying and counting its whole prefix at each table is
     quadratic, even before the next streaming update. *)
  let rec write cursor width slots chars_left rev = function
    | [] ->
      copy cursor text_end;
      List.rev rev
    | (_, stop, Words { note }) :: rest ->
      let words = String.sub source cursor (stop - cursor) in
      Buffer.add_string text words;
      Buffer.add_string text note;
      write stop (width + utf_16_units words + utf_16_units note) slots chars_left rev rest
    | (first, stop, Chart visual) :: rest ->
      let words = String.sub source cursor (first - cursor) in
      Buffer.add_string text words;
      (match audience with
       | Message ->
         write (past_line_breaks stop) (width + utf_16_units words) slots chars_left (visual :: rev) rest
       | Notification ->
         (* Keep each description between the paragraphs it explains.
            Slack screen readers may only read the top-level text. *)
         let description = fst visual () in
         Buffer.add_string text description;
         write stop (width + utf_16_units words + utf_16_units description) slots chars_left rev rest)
    | (first, stop, Table { table; chars }) :: rest ->
      let words = String.sub source cursor (first - cursor) in
      Buffer.add_string text words;
      let width = width + utf_16_units words in
      let rows () = String.sub source first (stop - first) in
      let below slots chars_left =
        write (past_line_breaks stop) width slots chars_left ((rows, data_table table) :: rev) rest
      in
      if first >= last_from then below slots chars_left
      else
        let source_rows = rows () in
        let in_place = width + utf_16_units source_rows in
        if in_place > Slack_limits.markdown_text_chars && slots > 0 && chars <= chars_left
        then below (slots - 1) (chars_left - chars)
        else (
          Buffer.add_string text source_rows;
          write stop in_place slots chars_left rev rest)
  in
  let render parts =
    let visuals = write 0 0 slots chars_left [] parts in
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

let fallback_text ?(fits = fun _ -> true) source =
  fst (drawn ~audience:Notification ~block_budget:Tool_shard_types.max_rich_blocks ~fits
         ~open_fence:Keep source)
;;
