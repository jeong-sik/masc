module Blocks = Keeper_chat_blocks

(* Slack's limits on a data_visualization block, in characters
   (https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block). *)
let title_chars = 50
let axis_label_chars = 50
let name_chars = 20
let max_series = 12
let max_points = 20
let max_pie_segments = 12

(* A message takes two; Slack refuses a third with [invalid_blocks]
   (RFC a-keeper-answers-slack-with-rich-blocks-and-files §6). *)
let charts_per_message = 2

(* Slack does not say which unit its limits count. A character past the
   Basic Multilingual Plane, such as most emoji, is one code point and two
   UTF-16 units, so counting UTF-16 units keeps a name within the limit
   under either reading. A refused chart would fail the whole answer. *)
let utf_16_units text =
  let rec walk pos count =
    if pos >= String.length text then count
    else
      let decoded = String.get_utf_8_uchar text pos in
      let units = if Uchar.to_int (Uchar.utf_decode_uchar decoded) > 0xFFFF then 2 else 1 in
      walk (pos + Int.max 1 (Uchar.utf_decode_length decoded)) (count + units)
  in
  walk 0 0
;;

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

(* The name the dashboard draws for a point with no label: #1, #2, ... *)
let unlabelled index = Printf.sprintf "#%d" (index + 1)

let label_at labels index =
  match Option.bind labels (fun labels -> List.nth_opt labels index) with
  | Some label -> label
  | None -> unlabelled index
;;

let pie_segments (chart : Blocks.chart_block) =
  let slices =
    match chart.series with
    | [ only ] when List.length only.values > 1 ->
      List.mapi (fun index value -> label_at chart.labels index, value) only.values
    | series ->
      List.map
        (fun (series : Blocks.chart_series) ->
           series.label, List.fold_left (fun sum value -> sum +. Float.max 0. value) 0. series.values)
        series
  in
  match List.filter (fun (_, value) -> value > 0.) slices with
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
    Ok (`Assoc [ "type", `String "pie"; "segments", `List segments ])
;;

let axis_chart ~kind (chart : Blocks.chart_block) =
  let points = List.fold_left (fun most (s : Blocks.chart_series) -> Int.max most (List.length s.values)) 0 chart.series in
  let categories =
    match chart.labels with
    | Some labels -> labels
    | None -> List.init points unlabelled
  in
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
  let optional_label key = function
    | None -> Ok []
    | Some text when String.trim text = "" -> Ok []
    | Some text ->
      let* text = within ~what:key ~limit:axis_label_chars text in
      Ok [ key, `String text ]
  in
  let* x_label = optional_label "x_label" chart.x_label in
  let* y_label = optional_label "y_label" chart.y_label in
  Ok
    (`Assoc
        [ "type", `String kind
        ; "series", `List series
        ; ( "axis_config"
          , `Assoc
              ([ "categories", `List (List.map (fun label -> `String label) categories) ]
               @ x_label
               @ y_label) )
        ])
;;

let data_visualization (chart : Blocks.chart_block) =
  let* title = name ~what:"the title" ~limit:title_chars chart.title in
  let* body =
    match chart.chart_type with
    | Some Blocks.Chart_pie -> pie_segments chart
    | Some Blocks.Chart_bar -> axis_chart ~kind:"bar" chart
    | Some Blocks.Chart_area -> axis_chart ~kind:"area" chart
    | Some Blocks.Chart_line | None -> axis_chart ~kind:"line" chart
  in
  Ok (`Assoc [ "type", `String "data_visualization"; "title", `String title; "chart", body ])
;;

type open_fence =
  | Hold
  | Keep

type split =
  { text : string
  ; charts : Yojson.Safe.t list
  }

let note reason = Printf.sprintf "\n\n_Slack did not draw this chart: %s._" reason

(* The text with its charts taken out, and each drawn chart's title. *)
let drawn ~open_fence source =
  let piece first stop = String.sub source first (stop - first) in
  (* A drawn chart takes its fence and the line breaks under it, so the
     blank lines around it do not pile up. A stream cut at a word's end
     never sees half of those breaks. *)
  let rec past_line_breaks pos =
    if pos < String.length source && (source.[pos] = '\n' || source.[pos] = '\r')
    then past_line_breaks (pos + 1)
    else pos
  in
  let rec walk ~cursor ~kept ~charts = function
    | [] -> kept @ [ piece cursor (String.length source) ], charts
    | Blocks.Open_chart { first } :: _ ->
      (match open_fence with
       | Hold -> kept @ [ piece cursor first ], charts
       | Keep -> kept @ [ piece cursor (String.length source) ], charts)
    (* A stream sees "```" at its end before it knows whether the line goes
       on ("``` x" does not close a fence), so a fence closes for it only
       once a line break follows. *)
    | Blocks.Closed_chart { first; stop; chart = _ } :: _
      when open_fence = Hold && stop >= String.length source ->
      kept @ [ piece cursor first ], charts
    | Blocks.Closed_chart { first = _; stop; chart = None } :: rest ->
      walk ~cursor:stop ~kept:(kept @ [ piece cursor stop ]) ~charts rest
    | Blocks.Closed_chart { first; stop; chart = Some chart } :: rest ->
      let block =
        if List.length charts >= charts_per_message
        then
          Error
            (Printf.sprintf "a Slack message takes %d charts, and this is one more" charts_per_message)
        else data_visualization chart
      in
      (match block with
       | Ok block ->
         walk ~cursor:(past_line_breaks stop) ~kept:(kept @ [ piece cursor first ])
           ~charts:(charts @ [ chart.title, block ]) rest
       | Error reason ->
         walk ~cursor:stop ~kept:(kept @ [ piece cursor stop; note reason ]) ~charts rest)
  in
  let kept, charts = walk ~cursor:0 ~kept:[] ~charts:[] (Blocks.chart_fences source) in
  String.concat "" kept, charts
;;

let split ~open_fence source =
  let text, charts = drawn ~open_fence source in
  { text; charts = List.map snd charts }
;;

let fallback_text source =
  match drawn ~open_fence:Keep source with
  | text, _ when String.trim text <> "" -> text
  | text, [] -> text
  | _, charts -> String.concat "\n" (List.map fst charts)
;;
