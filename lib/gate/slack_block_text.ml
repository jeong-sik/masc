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

open Option.Syntax

let map_all f xs =
  let rec loop rev = function
    | [] -> Some (List.rev rev)
    | x :: rest ->
      (match f x with None -> None | Some value -> loop (value::rev) rest)
  in
  loop [] xs

(* What a piece says of the message it stands in. *)
type standing =
  | Whole
  | Partial
      (* Some of it is of a kind this reader does not know, or lacks what it
         shows. Its type stands in its place. *)
  | Beside (* A link to press. It says nothing of the message. *)

type reading = { text : string; standing : standing }

let known text = { text; standing = Whole }

let unread item =
  let kind = Option.value (string "type" item) ~default:"untyped" in
  { text = Printf.sprintf "[unread Slack content: %s]" kind; standing = Partial }

let known_or_unread item = function
  | Some text -> known text
  | None -> unread item

let texts = List.map (fun reading -> reading.text)

let whole reading =
  match reading.standing with Whole -> true | Partial | Beside -> false

let partial reading =
  match reading.standing with Partial -> true | Whole | Beside -> false

let says_something reading = Option.is_some (nonempty reading.text)

let map f reading = { reading with text = f reading.text }

(* One piece made of several. *)
let made_of readings text =
  { text; standing = (if List.exists partial readings then Partial else Whole) }

let concat separator readings = made_of readings (String.concat separator (texts readings))

(* A text object, or an item whose [text] is one. [mrkdwn] is wire text:
   its mentions and links are escapes. Every other kind is as written. *)
let rec get_text ~render (item : Yojson.Safe.t) =
  match field "text" item with
  | Some (`String text) ->
    Some (if string "type" item = Some "mrkdwn" then render text else text)
  | Some (`Assoc _ as object_) -> get_text ~render object_
  | _ -> None

let public_link raw =
  match Url_text.read raw with
  | None -> None
  | Some uri ->
  match Uri.scheme uri, Uri.host uri, Uri.userinfo uri with
  | Some ("https" | "http"), Some host, None
    when host <> "" && not (String.exists (function
      | '<' | '>' | '\\' | '\127' -> true | c -> c <= ' ') raw) -> Some raw
  | _ -> None

(* Slack may escape an address in a block, and never the words beside it. *)
let address key item = Option.map Slack_wire_text.decode_entities (string key item)

let public_address key item = Option.bind (address key item) public_link

let visible_link ~render item =
  let label = get_text ~render item in
  match public_address "url" item, label with
  | Some url, Some label -> Some (label ^ " (" ^ url ^ ")")
  | Some url, None -> Some url
  | None, label -> label

(* CommonMark requires a delimiter longer than any run in the content. *)
let backticks ~at_least text =
  let run, _ = String.fold_left (fun (longest, run) -> function
    | '`' -> let next = run + 1 in max longest next, next
    | _ -> longest, 0) (0, 0) text in
  String.make (max at_least (run + 1)) '`'

let code_span text =
  let fence = backticks ~at_least:1 text in
  let pad = if String.starts_with ~prefix:"`" text || String.ends_with ~suffix:"`" text
               || (String.starts_with ~prefix:" " text && String.ends_with ~suffix:" " text
                   && String.trim text <> "") then " " else "" in
  fence ^ pad ^ text ^ pad ^ fence

let code_block text =
  let fence = backticks ~at_least:3 text in
  String.concat "\n" [fence; text; fence]

(* CommonMark reads a marker beside a space as text, so the spaces at
   either end of the styled text stay outside it. *)
let emphasis marker text =
  let blank = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false in
  let length = String.length text in
  let rec first i = if i < length && blank text.[i] then first (i + 1) else i in
  let rec last i = if i > 0 && blank text.[i - 1] then last (i - 1) else i in
  let start = first 0 and stop = last length in
  if start >= stop then text
  else
    String.concat marker
      [ String.sub text 0 start; String.sub text start (stop - start)
      ; String.sub text stop (length - stop) ]

type rich_format = Markdown | Plain

let style format item text =
  match format, field "style" item with
  | Plain, _ | Markdown, None -> text
  | Markdown, Some style ->
    let has key = field key style = Some (`Bool true) in
    let wrap key marker s = if has key then emphasis marker s else s in
    (if has "code" then code_span text else text)
    |> wrap "bold" "**" |> wrap "italic" "*" |> wrap "strike" "~~"

let date item =
  match string "fallback" item, field "timestamp" item with
  | Some fallback, _ -> Some fallback
  | None, Some (`Int timestamp) ->
    Time_codec.rfc3339_of_unix_checked (float_of_int timestamp) |> Result.to_option
  | None, (None | Some _) -> None

let link ~render format item =
  let label = Option.bind (get_text ~render item) nonempty in
  match address "url" item, label, format with
  | None, _, (Markdown | Plain) -> label
  | Some url, _, Markdown -> Some (Slack_wire_text.markdown_link ~url ~label)
  | Some url, Some label, Plain when not (String.equal label url) ->
    Some (label ^ " (" ^ url ^ ")")
  | Some url, (Some _ | None), Plain -> Some url

(* An element that names someone by id is written as Slack's own escape for
   them and read by [render], as the same mention in a [mrkdwn] text is. *)
let inline ~render format item =
  let get_text = get_text ~render in
  let read = known_or_unread item in
  let mention opening key =
    read (Option.map (fun id -> render ("<" ^ opening ^ id ^ ">")) (string key item)) in
  match string "type" item with
  | Some "link" -> read (link ~render format item)
  | Some "emoji" -> read (Option.map (fun name -> ":" ^ name ^ ":") (string "name" item))
  | Some ("user" | "canvas_user_mention") -> mention "@" "user_id"
  | Some "channel" -> mention "#" "channel_id"
  | Some "usergroup" -> mention "!subteam^" "usergroup_id"
  | Some "broadcast" -> mention "!" "range"
  | Some "team" -> read (Option.map (( ^ ) "@") (string "team_id" item))
  | Some "color" -> read (string "value" item)
  | Some "date" -> read (date item)
  | Some "canvas" ->
    read (match string "label" item with Some _ as label -> label | None -> get_text item)
  | Some "salesforce_data_field" when field "salesforce_include_field_label" item = Some (`Bool true) ->
    read (string "salesforce_field_label" item)
  | Some ("text" | "tag" | "attachment_mention" | "citation" | "file" | "list_record"
          | "message_mention" | "work_object_mention" | "workflow_mention") ->
    (* A mention can carry app and workflow IDs and execution URLs. The
       displayed label is sufficient, and never becomes a wire mention. *)
    read (get_text item)
  | Some _ | None -> unread item

let section ~render format item =
  list "elements" item
  |> List.map (fun item -> map (style format item) (inline ~render format item))
  |> concat ""

let prefix_lines prefix text =
  String.split_on_char '\n' text |> List.map (( ^ ) prefix) |> String.concat "\n"

let unless_blank f text = if Option.is_none (nonempty text) then "" else f text

let nonnegative key item =
  match field key item with Some (`Int n) when n >= 0 -> n | Some _ | None -> 0

let rich_text ?(format = Markdown) ~render (item : Yojson.Safe.t) =
  let section = section ~render in
  let row index part =
    match string "type" part with
    | Some "rich_text_list" ->
      let ordered = string "style" part = Some "ordered" in
      let offset = nonnegative "offset" part in
      (* Indentation describes the list's parents. It cannot have more
         parents than preceding elements, regardless of an input integer. *)
      let depth = min index (nonnegative "indent" part) in
      let indent = String.make (2 * depth) ' ' in
      list "elements" part
      |> List.mapi (fun i item ->
        let marker = if ordered then
            Int64.(to_string (add (of_int offset) (of_int (i+1)))) ^ ". "
          else "- " in
        map (fun text -> indent ^ marker ^ text) (section format item))
      |> concat "\n"
    | Some "rich_text_quote" ->
      map (unless_blank (prefix_lines "> ")) (section format part)
    | Some "rich_text_preformatted" ->
      let shown = match format with Markdown -> code_block | Plain -> Fun.id in
      map (unless_blank shown) (section Plain part)
    | Some "rich_text_section" -> section format part
    | Some _ | None -> unread part
  in
  list "elements" item |> List.mapi row |> List.filter says_something |> concat "\n"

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

let cell ~render item =
  match string "type" item with
  | Some ("raw_text" | "raw_number") -> known_or_unread item (get_text ~render item)
  | Some "rich_text" -> rich_text ~format:Plain ~render item
  | Some "action_cell" ->
    known_or_unread item
      (Option.map (fun action -> Option.value (visible_link ~render action) ~default:"")
         (field "element" item))
  | Some _ | None -> unread item

let table ~render item =
  let row = function `List cells -> Some (List.map (cell ~render) cells) | _ -> None in
  let* rows = map_all row (list "rows" item) in
  let cells = List.concat rows in
  match List.map texts rows with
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
    let text =
      match Option.bind (string "caption" item) nonempty with
      | None -> table
      | Some caption -> caption ^ "\n\n" ^ table
    in
    Some (made_of cells text)
  | [] -> None

let image item =
  let alt = Option.value (string "alt_text" item) ~default:"" in
  match public_address "image_url" item with
  | None when Option.is_some (field "slack_file" item)
              && Option.is_none (Slack_file_object.of_image item) ->
    Some (String.concat " " (Option.to_list (nonempty alt) @ ["[Slack image reference unavailable]"]))
  | None -> nonempty alt
  | Some url -> Some (Printf.sprintf "![%s](<%s>)" (Connector_markdown.escape_cell alt) url)

let optional project key item = Option.bind (field key item) project |> Option.to_list

(* One piece of a block. *)
let element ~render item =
  match string "type" item with
  | Some "image" -> List.map known (Option.to_list (image item))
  | Some ("mrkdwn" | "plain_text" | "markdown" | "header") ->
    List.map known (Option.to_list (get_text ~render item))
  | Some "rich_text" -> [rich_text ~render item]
  | Some _ | None -> [unread item]

type projection = Posted | Received

(* A button that opens an address is a link. What only takes input is no
   content, whatever its type, but our copy of a post keeps the label of its
   buttons. *)
let control ~render projection item =
  let button () =
    Option.to_list (visible_link ~render item)
    |> List.map (fun text -> { text; standing = Beside }) in
  match string "type" item, projection with
  | Some "image", (Posted | Received) -> List.map known (Option.to_list (image item))
  | Some "button", Posted -> button ()
  | Some "button", Received when Option.is_some (public_address "url" item) -> button ()
  | (Some _ | None), (Posted | Received) -> []

let controls ~render projection key item =
  List.concat_map (control ~render projection) (list key item)

let card ~render projection item =
  List.map known
    (optional image "hero_image" item @ optional image "icon" item
     @ List.concat_map (fun key -> optional (get_text ~render) key item)
         ["title"; "subtitle"; "body"; "subtext"])
  @ controls ~render projection "actions" item

let video ~render item =
  (* Only the title links to the watch page. Slack's video_url embeds an
     iframe and is neither a public link nor a media download. *)
  let title = Option.bind (field "title" item) (get_text ~render) in
  let title =
    match title, public_address "title_url" item with
    | Some title, Some url -> Some (title ^ " (" ^ url ^ ")")
    | Some _ as title, None -> title
    | None, _ -> string "alt_text" item
  in
  Option.to_list title @ optional (get_text ~render) "description" item

let task ~render item =
  let title =
    if field "hide_title" item = Some (`Bool true) then None else string "title" item in
  let status =
    match string "status" item with
    | Some ("in_progress" | "complete" | "error" as status) -> Some status
    | Some _ | None -> None in
  let heading = List.filter_map Fun.id [title; status] |> String.concat " · " in
  let written key =
    match field key item with None -> [] | Some part -> element ~render part in
  let details = written "details" in
  let output = written "output" in
  List.map known (Option.to_list (nonempty heading)) @ details @ output

let leaf ~render projection item =
  let get_text = get_text ~render in
  let figure reading = [Option.value reading ~default:(unread item)] in
  match string "type" item with
  | Some ("data_table" | "table") -> figure (table ~render item)
  | Some "data_visualization" -> figure (Option.map known (chart item))
  | Some "card" -> card ~render projection item
  | Some "carousel" -> List.concat_map (card ~render projection) (list "elements" item)
  | Some "video" -> List.map known (video ~render item)
  | Some "task_card" -> task ~render item
  | Some "plan" ->
    List.map known (Option.to_list (string "title" item))
    @ List.concat_map (task ~render) (list "tasks" item)
  | Some "section" ->
    let text = Option.to_list (get_text item) in
    let fields = List.filter_map get_text (list "fields" item) in
    let accessory =
      match field "accessory" item with
      | None -> []
      | Some accessory -> control ~render projection accessory in
    List.map known (text @ fields) @ accessory
  | Some "image" ->
    List.map known (optional get_text "title" item @ Option.to_list (image item))
  | Some "input" ->
    List.map known (optional get_text "label" item @ optional get_text "hint" item)
  | Some ("actions" | "context_actions") -> controls ~render projection "elements" item
  | Some "context" -> List.concat_map (element ~render) (list "elements" item)
  | Some ("divider" | "file") -> []
  | Some _ | None -> element ~render item

let rec parts ~render projection (node : Slack_block_structure.t) =
  let children = List.concat_map (parts ~render projection) in
  match node with
  | Leaf { block; path = (_ : string) } -> leaf ~render projection block
  | Layout { label; children = nodes } ->
    List.map known (Option.to_list label) @ children nodes
  | Container { title; subtitle; icon; children = nodes } ->
    let title = element ~render title in
    let subtitle = List.concat_map (element ~render) (Option.to_list subtitle) in
    List.map known (Option.to_list (Option.bind icon image)) @ title @ subtitle @ children nodes

(* Decode geometry once per message. Re-rendering mentions or reading
   attached files always uses the same visible tree. *)
type block = (Slack_block_structure.t, reading) result

let parse blocks : block list =
  List.map (fun block ->
    Slack_block_structure.read block |> Result.map_error (fun _ -> unread block)) blocks

let read ~render projection blocks =
  List.concat_map (function
    | Ok node -> parts ~render projection node
    | Error note -> [note]) blocks
  |> List.filter says_something

let document blocks =
  read ~render:Fun.id Posted (parse blocks) |> texts |> String.concat "\n\n"

type t =
  { blocks : block list
  ; attached : block list
  }

let none = { blocks = []; attached = [] }

let of_message item =
  { blocks = parse (list "blocks" item)
  ; attached = List.concat_map (fun a -> parse (list "blocks" a)) (list "attachments" item)
  }

(* Only image blocks and the documented image-element slots can introduce
   a reference. Never search arbitrary JSON for an id. *)
let rec images (node : Slack_block_structure.t) =
  let module Wire = Connector_choice.Wire in
  let image = Slack_file_object.of_image in
  let slot key item = Option.to_list (Option.bind (Wire.field key item) image) in
  let card item = slot "hero_image" item @ slot "icon" item in
  match node with
  | Layout { children; _ } -> List.concat_map images children
  | Container { icon; children; _ } ->
    Option.to_list (Option.bind icon image) @ List.concat_map images children
  | Leaf { block; _ } ->
    match Wire.string "type" block with
    | Some "image" -> Option.to_list (image block)
    | Some "section" -> slot "accessory" block
    | Some "card" -> card block
    | Some "carousel" ->
      List.concat_map (fun item -> if Wire.string "type" item = Some "card" then card item else [])
        (Option.value (Wire.items "elements" block) ~default:[])
    | Some "context" ->
      List.filter_map image (Option.value (Wire.items "elements" block) ~default:[])
    | Some _ | None -> []

let with_files item =
  let tree = of_message item in
  let declared = List.filter_map Slack_file_object.decode (list "files" item) in
  let visible = List.concat_map (function Ok node -> images node | Error _ -> []) in
  let seen = Hashtbl.create 8 in
  let distinct (file : Slack_file_object.t) =
    if Hashtbl.mem seen file.if_id then false
    else (Hashtbl.add seen file.if_id (); true)
  in
  tree, List.filter distinct (declared @ visible tree.blocks @ visible tree.attached)

(* Slack writes the name of what a message mentions in its [text] alone. The
   same mention in a block is an id. *)
let as_named_in text =
  let named =
    List.filter_map (function
      | Slack_wire_text.User_mention { user_id; label = Some _; raw } ->
        Some ("<@" ^ user_id ^ ">", raw)
      | Channel_mention { channel_id; label = Some _; raw } -> Some ("<#" ^ channel_id ^ ">", raw)
      | Usergroup_mention { usergroup_id; label = Some _; raw } ->
        Some ("<!subteam^" ^ usergroup_id ^ ">", raw)
      | User_mention { label = None; _ } | Channel_mention { label = None; _ }
      | Usergroup_mention { label = None; _ } | Text _ | Broadcast _ | Date _ | Link _
      | Unknown_special _ -> None)
      (Slack_wire_text.pieces text)
  in
  fun wire -> Option.value (List.assoc_opt wire named) ~default:wire

let shown ~render ~text { blocks; attached } =
  let render =
    let as_named = as_named_in text in
    fun wire -> render (as_named wire) in
  let body = read ~render Received blocks in
  let attached = read ~render Received attached in
  let said = texts (body @ attached) in
  if List.exists whole body && not (List.exists partial body) then said
  else Option.to_list (nonempty (render text)) @ said
