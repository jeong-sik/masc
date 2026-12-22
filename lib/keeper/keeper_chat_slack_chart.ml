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

let row_chars =
  List.fold_left (fun count cell -> count + utf_16_units (Blocks.table_cell_text cell)) 0
;;

let valid_table (table : Blocks.table_block) =
  let columns = List.length table.head in
  let valid_row row =
    List.length row = columns &&
    List.for_all (fun cell -> String.trim (Blocks.table_cell_text cell) <> "") row
  in
  columns > 0 && columns <= max_columns && table.rows <> []
  && valid_row table.head && List.for_all valid_row table.rows
;;

let data_table ~remaining (table : Blocks.table_block) =
  if not (valid_table table) || List.compare_length_with table.rows max_body_rows > 0 then None
  else
    let rows = table.head :: table.rows in
    let chars = List.fold_left (fun total row -> total + row_chars row) 0 rows in
    if chars > remaining then None
    else
      let cell value =
        `Assoc [ "type", `String "raw_text"; "text", `String (Blocks.table_cell_text value) ]
      in
      let caption = List.map Blocks.table_cell_text table.head |> String.concat " · " in
      Some (remaining - chars,
        `Assoc [ "type", `String "data_table"
               ; "caption", `String caption
               ; "rows", `List (List.map (fun row -> `List (List.map cell row)) rows) ])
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

let drawn ~audience ~block_budget ~open_fence source =
  let text = Buffer.create (String.length source) in
  let copy first stop = Buffer.add_substring text source first (stop - first) in
  let rec past_line_breaks pos =
    if pos < String.length source && (source.[pos] = '\n' || source.[pos] = '\r')
    then past_line_breaks (pos + 1)
    else pos
  in
  let rec walk cursor slots remaining charts rev = function
    | [] ->
      copy cursor (String.length source);
      List.rev rev
    | Blocks.Open_chart { first } :: _ ->
      copy cursor (match open_fence with Hold -> first | Keep -> String.length source);
      List.rev rev
    | Blocks.Pipe_table { first; stop; _ } :: _ when stop > String.length source ->
      copy cursor first;
      List.rev rev
    | Blocks.Pipe_table { first; stop; table } :: rest ->
      let block =
        if slots <= 0 || audience = Notification then None
        else Option.bind table (data_table ~remaining)
      in
      (match block with
       | None when open_fence = Hold && Option.fold ~none:false ~some:valid_table table ->
         (* A table spanning messages ends this message's preview. Sending
            its source now would require deleting the stream at settlement. *)
         copy cursor first;
         List.rev rev
       | None -> walk cursor slots remaining charts rev rest
       | Some (remaining, block) ->
         copy cursor first;
         let fallback () = String.sub source first (stop - first) in
         walk (past_line_breaks stop) (slots - 1) remaining charts ((fallback, block) :: rev) rest)
    | Blocks.Closed_chart { first; stop; _ } :: _
      when open_fence = Hold && stop >= String.length source ->
      copy cursor first;
      List.rev rev
    | Blocks.Closed_chart { chart = None; _ } :: rest ->
      walk cursor slots remaining charts rev rest
    | Blocks.Closed_chart { first; stop; chart = Some chart } :: rest ->
      let block =
        if charts >= charts_per_message
        then Error (Printf.sprintf "a Slack message takes %d charts, and this is one more" charts_per_message)
        else if slots <= 0 then Error "there is no room for another block"
        else visualization chart
      in
      (match block with
       | Ok visual ->
         copy cursor first;
         walk (past_line_breaks stop) (slots - 1) remaining (charts + 1)
           (visual :: rev) rest
       | Error reason ->
         copy cursor stop;
         Buffer.add_string text (note reason);
         walk stop slots remaining charts rev rest)
  in
  let spans = match open_fence with Hold -> preview_spans source | Keep -> Blocks.visual_spans source in
  let visuals = walk 0 block_budget table_chars 0 [] spans in
  Buffer.contents text, visuals
;;

let describe_visuals visuals =
  String.concat "\n\n" (List.map (fun (describe, _) -> describe ()) visuals)
;;

let split ?(block_budget = Tool_shard_types.max_rich_blocks) ~open_fence source =
  let text, visuals = drawn ~audience:Message ~block_budget ~open_fence source in
  { text; visuals = List.map snd visuals; visual_fallback = describe_visuals visuals }
;;

let fallback_text source =
  match drawn ~audience:Notification ~block_budget:Tool_shard_types.max_rich_blocks
          ~open_fence:Keep source with
  | text, _ when String.trim text <> "" -> text
  | text, [] -> text
  | _, charts -> describe_visuals charts
;;
