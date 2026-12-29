module Limits = Slack_limits
module Wire = Connector_choice.Wire

type number = [ `Int of int | `Float of float ]
type axis_kind = Bar | Area | Line
type plot =
  | Pie of (string * number) list
  | Axis of
      { kind : axis_kind
      ; categories : string list
      ; series : (string * number list) list
      ; x_label : string option
      ; y_label : string option
      }

let kind_name = function Bar -> "bar" | Area -> "area" | Line -> "line"
let kind_of_name = function
  | "bar" -> Some Bar | "area" -> Some Area | "line" -> Some Line | _ -> None

let finite : number -> bool = function
  | `Int _ -> true
  | `Float f -> Float.is_finite f

let positive : number -> bool = function
  | `Int n -> n > 0
  | `Float f -> f > 0.

let title_fields x_label y_label =
  List.filter_map (fun (key, label) -> Option.map (fun s -> key, `String s) label)
    ["x_label", x_label; "y_label", y_label]

open Result.Syntax

let name what limit text =
  let count = Limits.utf_16_units text in
  if String.trim text = "" then Error (what ^ " is empty")
  else if count > limit then Error (Printf.sprintf "%s is %d characters; Slack takes %d" what count limit)
  else Ok ()

let size what limit items =
  let n = List.length items in
  if n = 0 || n > limit then
    Error (Printf.sprintf "the chart needs 1 to %d %s, got %d" limit what n)
  else Ok ()

let rec each check = function
  | [] -> Ok ()
  | item :: rest -> let* () = check item in each check rest

let check ~title plot =
  let* () = name "the title" Limits.chart_title_chars title in
  match plot with
  | Pie [] -> Error "a pie needs a slice above zero"
  | Pie segments ->
    let* () = size "slices" Limits.chart_slices segments in
    each (fun (label, value) ->
      let* () = name "a slice name" Limits.chart_name_chars label in
      if not (finite value) then Error "a slice adds up past the largest number Slack can take"
      else if not (positive value) then Error "each pie slice must be greater than zero"
      else Ok ()) segments
  | Axis { categories; series; x_label; y_label; _ } ->
    let* () = size "series" Limits.chart_series series in
    let* () = size "points" Limits.chart_points categories in
    let* () = each (name "a point label" Limits.chart_name_chars) categories in
    let* () = each (name "an axis title" Limits.chart_axis_label_chars)
      (List.filter_map Fun.id [x_label; y_label]) in
    if not (Connector_choice.distinct categories) then Error "two points share a label; Slack needs each label once"
    else if not (Connector_choice.distinct (List.map fst series)) then
      Error "two series share a name; Slack needs each name once"
    else each (fun (label, values) ->
      let* () = name "a series name" Limits.chart_name_chars label in
      if List.compare_lengths values categories <> 0 then
        Error (Printf.sprintf "series %S has %d values for %d labels; Slack needs one value per label"
                 label (List.length values) (List.length categories))
      else if not (List.for_all finite values) then Error "a point must be a finite number"
      else Ok ()) series

let labels xs = `List (List.map (fun s -> `String s) xs)

let block ~title plot =
  let+ () = check ~title plot in
  let point label (value : number) =
    `Assoc ["label", `String label; "value", (value :> Yojson.Safe.t)] in
  let body =
    match plot with
    | Pie slices ->
      `Assoc ["type", `String "pie"; "segments", `List (List.map (fun (k, v) -> point k v) slices)]
    | Axis {kind; categories; series; x_label; y_label} ->
      let row (label, values) =
        `Assoc ["name", `String label; "data", `List (List.map2 point categories values)] in
      `Assoc ["type", `String (kind_name kind); "series", `List (List.map row series);
              "axis_config", `Assoc (("categories", labels categories) :: title_fields x_label y_label)]
  in
  `Assoc ["type", `String "data_visualization"; "title", `String title; "chart", body]

(* Read by label, never by wire position. A duplicate leaves a category
   missing even when the number of observations looks right. *)
let decode item =
  let open Option.Syntax in
  let items key project item =
    let* values = Wire.items key item in
    match values with [] -> None | _ :: _ -> Wire.traverse project values
  in
  let point item =
    let* label = Wire.string "label" item in
    match Wire.field "value" item with
    | Some (`Int n) -> Some (label, `Int n)
    | Some (`Float f) when Float.is_finite f -> Some (label, `Float f)
    | _ -> None
  in
  let* title = Wire.string "title" item in
  let* chart = Wire.field "chart" item in
  let* kind = Wire.string "type" chart in
  match kind with
  | "pie" ->
    let+ segments = items "segments" point chart in
    title, Pie segments
  | name ->
    let* kind = kind_of_name name in
    let* axis = Wire.field "axis_config" chart in
    let* categories = items "categories" (function `String s -> Some s | _ -> None) axis in
    let* x_label = Wire.optional "x_label" axis in
    let* y_label = Wire.optional "y_label" axis in
    if not (Connector_choice.distinct categories) then None else
    let series item =
      let* label = Wire.string "name" item in
      let* data = items "data" point item in
      if List.compare_lengths data categories <> 0 then None else
      let by_label = Hashtbl.create (List.length categories) in
      List.iter (fun (k, v) -> Hashtbl.replace by_label k v) data;
      let+ values = Wire.traverse (Hashtbl.find_opt by_label) categories in
      label, values
    in
    let+ series = items "series" series chart in
    title, Axis {kind; categories; series; x_label; y_label}

let validate ~path item =
  match decode item with
  | None -> Error (path ^ " requires a chart title and labelled pie slices or a series with one value per category")
  | Some (title, plot) -> Result.map_error (fun reason -> path ^ " " ^ reason) (check ~title plot)

let fence item =
  let open Option.Syntax in
  let+ title, plot = decode item in
  let kind, categories, series, axes =
    match plot with
    | Pie slices ->
      let keys, values = List.split slices in
      (* With just one value the dashboard uses the series name as
         the only slice's label. *)
      let series_name = match keys with [single] -> single | [] | _ :: _ :: _ -> title in
      "pie", keys, [series_name, values], []
    | Axis {kind; categories; series; x_label; y_label} ->
      kind_name kind, categories, series, title_fields x_label y_label
  in
  let row (name, values : string * number list) =
    `Assoc ["label", `String name; "values", `List (values :> Yojson.Safe.t list)] in
  let data = `Assoc (["type", `String kind; "title", `String title;
                     "labels", labels categories; "series", `List (List.map row series)] @ axes) in
  "```chart\n" ^ Yojson.Safe.to_string data ^ "\n```"
