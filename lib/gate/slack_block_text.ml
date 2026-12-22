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
  | Some ("https" | "http"), Some host, None
    when host <> "" && not (String.exists (function
      | '<' | '>' | '\\' | '\127' -> true | c -> c <= ' ') raw) -> Some raw
  | _ -> None

let visible_link item =
  let label = get_text item in
  match Option.bind (string "url" item) public_link, label with
  | Some url, Some label -> Some (label ^ " (" ^ url ^ ")")
  | Some url, None -> Some url
  | None, label -> label

let code_span text =
  (* CommonMark requires a delimiter longer than any run in the content. *)
  let run, _ = String.fold_left (fun (longest, run) -> function
    | '`' -> let next = run + 1 in max longest next, next
    | _ -> longest, 0) (0, 0) text in
  let fence = String.make (run + 1) '`' in
  let pad = if String.starts_with ~prefix:"`" text || String.ends_with ~suffix:"`" text
               || (String.starts_with ~prefix:" " text && String.ends_with ~suffix:" " text
                   && String.trim text <> "") then " " else "" in
  fence ^ pad ^ text ^ pad ^ fence

type rich_format = Markdown | Slack_mrkdwn | Plain

let style format item text =
  match format, field "style" item with
  | Plain, _ | (Markdown | Slack_mrkdwn), None -> text
  | (Markdown | Slack_mrkdwn), Some style ->
    let has key = field key style = Some (`Bool true) in
    let wrap key marker s = if has key then marker ^ s ^ marker else s in
    let text = if has "code" then code_span text else text in
    if format = Slack_mrkdwn then
      text |> wrap "bold" "*" |> wrap "italic" "_" |> wrap "strike" "~"
    else
      text |> wrap "bold" "**" |> wrap "italic" "*" |> wrap "strike" "~~"

let date item =
  match string "fallback" item, field "timestamp" item with
  | Some fallback, _ -> Some fallback
  | None, Some (`Int timestamp) ->
    Time_codec.rfc3339_of_unix_checked (float_of_int timestamp) |> Result.to_option
  | None, (None | Some _) -> None

let inline item =
  let prefixed prefix key = Option.map (( ^ ) prefix) (string key item) in
  match string "type" item with
  | Some "link" -> visible_link item
  | Some "emoji" -> Option.map (fun name -> ":" ^ name ^ ":") (string "name" item)
  | Some ("user" | "canvas_user_mention") -> prefixed "@" "user_id"
  | Some "channel" -> prefixed "#" "channel_id"
  | Some "usergroup" -> prefixed "@" "usergroup_id"
  | Some "team" -> prefixed "@" "team_id"
  | Some "broadcast" -> prefixed "@" "range"
  | Some "color" -> string "value" item
  | Some "date" -> date item
  | Some "canvas" ->
    (match string "label" item with Some _ as label -> label | None -> get_text item)
  | Some "salesforce_data_field" when field "salesforce_include_field_label" item = Some (`Bool true) ->
    string "salesforce_field_label" item
  | Some ("text" | "tag" | "attachment_mention" | "citation" | "file" | "list_record"
          | "message_mention" | "work_object_mention" | "workflow_mention") ->
    (* A mention can carry app and workflow IDs and execution URLs. The
       displayed label is sufficient, and never becomes a wire mention. *)
    get_text item
  | Some _ | None -> None

let section format item =
  list "elements" item |> List.filter_map (fun item ->
    Option.map (style format item) (inline item))
  |> String.concat ""

let prefix_lines prefix text =
  String.split_on_char '\n' text |> List.map (( ^ ) prefix) |> String.concat "\n"

let nonnegative key item =
  match field key item with Some (`Int n) when n >= 0 -> n | Some _ | None -> 0

let rich_text ?(format = Markdown) item =
  let row index part =
    match string "type" part with
    | Some "rich_text_list" ->
      let ordered = string "style" part = Some "ordered" in
      let offset = nonnegative "offset" part in
      (* Indentation describes the list's parents. It cannot have more
         parents than preceding elements, regardless of an input integer. *)
      let depth = min index (nonnegative "indent" part) in
      let indent = String.make (2 * depth) ' ' in
      list "elements" part |> List.mapi (fun i item ->
        let marker = if ordered then
            Int64.(to_string (add (of_int offset) (of_int (i+1)))) ^ ". "
          else "- " in
        indent ^ marker ^ section format item)
      |> String.concat "\n" |> nonempty
    | Some "rich_text_quote" -> nonempty (section format part) |> Option.map (prefix_lines "> ")
    | Some "rich_text_preformatted" ->
      nonempty (section Plain part)
      |> Option.map (fun text ->
        if format = Slack_mrkdwn then "```" ^ text ^ "```" else prefix_lines "    " text)
    | Some "rich_text_section" -> nonempty (section format part)
    | Some _ | None -> None
  in
  list "elements" item |> List.mapi row |> List.filter_map Fun.id |> String.concat "\n"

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
  | Some "rich_text" -> Some (rich_text ~format:Plain item)
  | Some "action_cell" ->
    Option.map (fun action -> Option.value (get_text action) ~default:"") (field "element" item)
  | Some _ | None -> None

let table item =
  let row = function `List cells -> map_all cell cells | _ -> None in
  let* rows = map_all row (list "rows" item) in
  match rows with
  | header :: rows ->
    let* table =
      match Connector_markdown.table ~header ~rows with
      | Some _ as table -> table
      | None when string "type" item = Some "table" ->
        (* Slack permits header-only and uneven plain tables. Keep the
           exact rows instead of adding invented cells to a pipe table. *)
        let line cells = String.concat " | " (List.map Connector_markdown.escape_cell cells) in
        List.map line (header :: rows) |> String.concat "\n" |> nonempty
      | None -> None
    in
    (match Option.bind (string "caption" item) nonempty with
     | None -> Some table
     | Some caption -> Some (caption ^ "\n\n" ^ table))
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
  | Some url -> Some (Printf.sprintf "![%s](<%s>)" (Connector_markdown.escape_cell alt) url)

type projection = Posted | Received

let basic projection item =
  match string "type" item with
  | Some "image" -> image item
  | Some "button" -> (match projection with Posted -> visible_link item | Received -> None)
  | Some ("mrkdwn" | "plain_text" | "markdown" | "header") -> get_text item
  | Some "rich_text" -> nonempty (rich_text item)
  | Some _ | None -> None

let optional project key item = Option.bind (field key item) project |> Option.to_list

let card projection item =
  optional image "hero_image" item
  @ List.concat_map (fun key -> optional get_text key item) ["title"; "subtitle"; "body"; "subtext"]
  @ List.filter_map (basic projection) (list "actions" item)

let video item =
  (* Only the title links to the watch page. Slack's video_url embeds an
     iframe and is neither a public link nor a media download. *)
  let title = Option.bind (field "title" item) get_text in
  let title =
    match title, Option.bind (string "title_url" item) public_link with
    | Some title, Some url -> Some (title ^ " (" ^ url ^ ")")
    | Some _ as title, None -> title
    | None, _ -> string "alt_text" item
  in
  Option.to_list title @ optional get_text "description" item

let task item =
  let title =
    if field "hide_title" item = Some (`Bool true) then None else string "title" item in
  let status =
    match string "status" item with
    | Some ("in_progress" | "complete" | "error" as status) -> Some status
    | Some _ | None -> None in
  let heading = List.filter_map Fun.id [title; status] |> String.concat " · " in
  Option.to_list (nonempty heading)
  @ optional (basic Received) "details" item
  @ optional (basic Received) "output" item

let leaf projection item =
  let element = basic projection in
  match string "type" item with
  | Some ("data_table" | "table" | "data_visualization") -> Option.to_list (figure item)
  | Some "card" -> card projection item
  | Some "carousel" -> List.concat_map (card projection) (list "elements" item)
  | Some "video" -> video item
  | Some "task_card" -> task item
  | Some "plan" ->
    Option.to_list (string "title" item) @ List.concat_map task (list "tasks" item)
  | Some "section" ->
    Option.to_list (get_text item) @ List.filter_map get_text (list "fields" item)
    @ optional element "accessory" item
  | Some "image" -> optional get_text "title" item @ Option.to_list (image item)
  | Some ("actions" | "context_actions") ->
    (match projection with
     | Received -> []
     | Posted -> List.filter_map element (list "elements" item))
  | Some "context" -> List.filter_map element (list "elements" item)
  | Some _ | None -> Option.to_list (element item)

let rec parts projection (node : Slack_block_structure.t) =
  match node with
  | Leaf { block; _ } -> leaf projection block
  | Layout { label; children } ->
    Option.to_list label @ List.concat_map (parts projection) children
  | Container { title; subtitle; children } ->
    Option.to_list (basic projection title)
    @ Option.to_list (Option.bind subtitle (basic projection))
    @ List.concat_map (parts projection) children

let document blocks =
  Slack_block_structure.read blocks |> List.concat_map (parts Posted)
  |> List.filter_map nonempty |> String.concat "\n\n"

(* Compare the notification text with the composer block using the same
   identifiers and link labels as [inline]. This projection never supplies
   mentions or control codes to the sender gate. *)
let comparable_wire_text text =
  Slack_wire_text.pieces text |> List.map (function
    | Slack_wire_text.Text text | Unknown_special text -> text
    | User_mention { user_id; _ } -> "@" ^ user_id
    | Channel_mention { channel_id; _ } -> "#" ^ channel_id
    | Usergroup_mention { usergroup_id; _ } -> "@" ^ usergroup_id
    | Broadcast Here -> "@here"
    | Broadcast Channel_members -> "@channel"
    | Broadcast Everyone -> "@everyone"
    | Date { fallback } -> fallback
    | Link { url; label = None } -> url
    | Link { url; label = Some label } -> label ^ " (" ^ url ^ ")")
  |> String.concat ""

let figures item =
  let authored = Option.bind (string "text" item) nonempty in
  let wire = Option.map comparable_wire_text authored in
  (* The composer's [text] repeats [rich_text] with Slack's own spelling
     of lists, quotes and line breaks. An app can post on behalf of a user
     with independent notification text. Keep its distinct body. *)
  let typed_by_a_person =
    Option.is_some (Option.bind (string "user" item) nonempty)
    && List.for_all (fun key -> Option.is_none (field key item)) ["bot_id"; "bot_profile"; "app_id"]
  in
  let supplementary (block : Slack_block_structure.t) =
    match block, wire with
    | Leaf { block = rich; _ }, Some text
      when string "type" rich = Some "rich_text"
           && (typed_by_a_person
               || String.equal text (rich_text ~format:Slack_mrkdwn rich)
               || String.equal text (rich_text ~format:Plain rich)) -> []
    | (Leaf _ | Layout _ | Container _), _ -> parts Received block in
  let attachments = list "attachments" item |> List.concat_map (fun attachment ->
    list "blocks" attachment |> Slack_block_structure.read |> List.concat_map (parts Received)) in
  let body = list "blocks" item |> Slack_block_structure.read |> List.concat_map supplementary in
  body @ attachments |> List.filter_map nonempty
  |> List.filter (fun part -> Some part <> authored)
