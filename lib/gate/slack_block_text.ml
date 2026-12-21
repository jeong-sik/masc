(* The event gateway and the history reader must see the same body.
   A button label may be visible. Its value, callback ids and response
   endpoints are never message content. *)
let field key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let string key value = match field key value with
  | Some (`String text) -> Some text
  | _ -> None

let list key value = match field key value with
  | Some (`List values) -> values
  | _ -> []

let nonempty text = if String.trim text = "" then None else Some text
let get_text item =
  match field "text" item with
  | Some (`String text) -> Some text
  | Some (`Assoc _ as object_) -> string "text" object_
  | _ -> None

let public_link raw =
  let uri = Uri.of_string raw in
  match Uri.scheme uri, Uri.host uri, Uri.userinfo uri with
  | Some ("https" | "http"), Some host, None when host <> "" -> Some raw
  | _ -> None

let visible_link item =
  let label = get_text item in
  match Option.bind (string "url" item) public_link, label with
  | Some url, Some label -> Some (label ^ " (" ^ url ^ ")")
  | Some url, None -> Some url
  | None, label -> label

let inline item =
  match string "type" item with
  | Some "text" -> get_text item
  | Some "link" -> visible_link item
  | Some "emoji" -> Option.map (fun name -> ":" ^ name ^ ":") (string "name" item)
  | Some "user" -> Option.map (fun id -> "@" ^ id) (string "user_id" item)
  | Some "channel" -> Option.map (fun id -> "#" ^ id) (string "channel_id" item)
  | Some "usergroup" -> Option.map (fun id -> "@" ^ id) (string "usergroup_id" item)
  | Some "date" -> string "fallback" item
  | Some _ | None -> None

let section item = list "elements" item |> List.filter_map inline |> String.concat ""

let rich_text item =
  let row part =
    match string "type" part with
    | Some "rich_text_list" ->
      let ordered = string "style" part = Some "ordered" in
      list "elements" part |> List.mapi (fun i item ->
        (if ordered then string_of_int (i+1) ^ ". " else "- ") ^ section item)
      |> String.concat "\n" |> nonempty
    | Some "rich_text_quote" -> Some ("> " ^ section part)
    | Some "rich_text_preformatted" -> Some ("    " ^ section part)
    | Some "rich_text_section" -> nonempty (section part)
    | Some _ | None -> None
  in
  list "elements" item |> List.filter_map row |> String.concat "\n"

let map_all f xs =
  let rec loop rev = function
    | [] -> Some (List.rev rev)
    | x :: rest ->
      (match f x with None -> None | Some value -> loop (value::rev) rest)
  in
  loop [] xs

let ( let* ) = Option.bind

(* Slack's data is labelled. Order each series by the categories, never
   silently zip differently ordered observations onto the wrong labels. *)
let data_point point =
  let* label = string "label" point in
  match field "value" point with
  | Some (`Int _ as number) -> Some (label, number)
  | Some (`Float f as number) when Float.is_finite f -> Some (label, number)
  | _ -> None

let axis_series labels item =
  let* name = string "name" item in
  let* data = map_all data_point (list "data" item) in
  if List.length data <> List.length labels then None
  else
    let* points = map_all (fun label -> List.assoc_opt label data) labels in
    Some (`Assoc ["label", `String name; "values", `List points])

let as_text = function `String s -> Some s | _ -> None

let chart item =
  let* title = string "title" item in
  let* chart = field "chart" item in
  let* kind = string "type" chart in
  let* labels, series, axes =
    match kind with
    | "pie" ->
      let* slices = map_all data_point (list "segments" chart) in
      let labels, values = List.split slices in
      Some (labels, [`Assoc ["label", `String title; "values", `List values]], [])
    | "line" | "area" | "bar" ->
      let* axis = field "axis_config" chart in
      let* labels = map_all as_text (list "categories" axis) in
      if List.length (List.sort_uniq String.compare labels) <> List.length labels then None
      else
        let* series = map_all (axis_series labels) (list "series" chart) in
        let axes = List.filter_map (fun k ->
          Option.map (fun s -> k, `String s) (string k axis)) ["x_label";"y_label"] in
        Some (labels, series, axes)
    | _ -> None
  in
  if labels = [] || series = [] then None else
    let data = `Assoc (["type", `String kind; "title", `String title
      ; "labels", `List (List.map (fun s -> `String s) labels); "series", `List series] @ axes) in
    Some ("```chart\n" ^ Yojson.Safe.to_string data ^ "\n```")

let cell item =
  match string "type" item with
  | Some ("raw_text" | "raw_number") -> get_text item
  | Some "rich_text" -> Some (rich_text item)
  | Some "action_cell" ->
    Option.map (fun action -> Option.value (get_text action) ~default:"") (field "element" item)
  | Some _ | None -> None

let escape_cell value =
  let out = Buffer.create (String.length value) in
  String.iter (function
    | '\n' | '\r' -> Buffer.add_char out ' '
    | ('\\' | '|' | '`' | '<' | '>' | '[' | ']' | '*' | '_' | '~' | '&') as ch ->
      Buffer.add_char out '\\'; Buffer.add_char out ch
    | ch -> Buffer.add_char out ch) value;
  Buffer.contents out

let table item =
  let row = function `List cells -> map_all cell cells | _ -> None in
  let* rows = map_all row (list "rows" item) in
  match rows with
  | (_ :: _ as head) :: (_ :: _ as body) ->
    let columns = List.length head in
    if List.exists (fun row -> List.length row <> columns) body then None
    else
      let line cells = "| " ^ String.concat " | " (List.map escape_cell cells) ^ " |" in
      let caption = Option.to_list (string "caption" item) in
      Some (String.concat "\n" (caption @ [line head; line (List.map (fun _ -> "---") head)]
                                @ List.map line body))
  | _ -> None

let figure item =
  match string "type" item with
  | Some ("table" | "data_table") -> table item
  | Some "data_visualization" -> chart item
  | Some _ | None -> None

let image item =
  let alt = Option.value (string "alt_text" item) ~default:"" in
  match Option.bind (string "image_url" item) public_link with
  | None -> nonempty alt
  | Some url -> Some (Printf.sprintf "![%s](<%s>)" (escape_cell alt) url)

let basic item =
  match string "type" item with
  | Some "image" -> image item
  | Some "button" -> visible_link item
  | Some ("mrkdwn" | "plain_text" | "markdown" | "header") -> get_text item
  | Some "rich_text" -> nonempty (rich_text item)
  | Some _ | None -> None

let card item =
  let field_text key = Option.bind (field key item) get_text in
  List.filter_map field_text ["title";"subtitle";"body"]
  @ List.filter_map basic (list "actions" item)

let document blocks =
  let parts item =
    match string "type" item with
    | Some ("data_table" | "table" | "data_visualization") -> Option.to_list (figure item)
    | Some "card" -> card item
    | Some "carousel" -> List.concat_map card (list "elements" item)
    | Some "section" ->
      Option.to_list (get_text item) @ List.filter_map get_text (list "fields" item)
      @ Option.to_list (Option.bind (field "accessory" item) basic)
    | Some ("actions" | "context" | "context_actions") -> List.filter_map basic (list "elements" item)
    | Some _ | None -> Option.to_list (basic item)
  in
  List.concat_map parts blocks |> List.filter (fun text -> String.trim text <> "")
  |> String.concat "\n\n"

let message ~text item =
  (* Control redemption and mention admission use whole authored text.
     An element label must never become a standalone command. *)
  let blocks = list "blocks" item in
  match List.filter_map figure blocks with
    | [] -> text
    | details ->
      let figures = String.concat "\n\n" details in
      if text = "" || String.equal text figures then figures
      else text ^ "\n\n" ^ figures
