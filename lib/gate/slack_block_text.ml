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

let unread_kind kind = { text = Printf.sprintf "[unread Slack content: %s]" kind; standing = Partial }
let unread item = unread_kind (Option.value (string "type" item) ~default:"untyped")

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

let code_block language text =
  let fence = backticks ~at_least:3 text in
  String.concat "\n" [fence ^ Option.value language ~default:""; text; fence]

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

let style format (flags : Slack_rich_text.style) text =
  match format with
  | Plain -> text
  | Markdown ->
    let wrap enabled marker text = if enabled then emphasis marker text else text in
    let tag enabled name text =
      if enabled then "<" ^ name ^ ">" ^ text ^ "</" ^ name ^ ">" else text in
    (if flags.code then code_span text else text)
    |> wrap flags.bold "**" |> wrap flags.italic "*" |> wrap flags.strike "~~"
    |> tag flags.underline "u" |> tag flags.highlight "mark"

let inline ~render format ({ content; style = flags } : Slack_rich_text.span) =
  let visible =
    match content with
    | Literal text -> known text
    | Mention wire -> known (render wire)
    | Unread kind -> unread_kind kind
    | Link {url; label} when flags.unlink -> known (Option.value label ~default:url)
    | Link {url; label} ->
      (match format, label with
       | Markdown, _ -> known (Slack_wire_text.markdown_link ~url ~label)
       | Plain, Some label when not (String.equal label url) -> known (label ^ " (" ^ url ^ ")")
       | Plain, (Some _ | None) -> known url)
  in
  map (style format flags) visible

let prefix_lines prefix text =
  String.split_on_char '\n' text |> List.map (( ^ ) prefix) |> String.concat "\n"

let unless_blank f text = if Option.is_none (nonempty text) then "" else f text

let rich_text ?(format = Markdown) ~render item =
  let line format spans = List.map (inline ~render format) spans |> concat "" in
  (* A single wire integer can request unbounded whitespace. Keep the
     stated level explicit if spaces alone would exceed a message. *)
  let space_budget = ref Slack_limits.markdown_text_chars in
  let indentation depth =
    if depth > !space_budget / 2 then Printf.sprintf "[indent %d] " depth
    else begin
      space_budget := !space_budget - (2 * depth);
      String.make (2 * depth) ' '
    end
  in
  let row = function
    | Slack_rich_text.Listing { ordered; offset; indent; items } ->
      items |> List.mapi (fun i spans ->
        let marker = if ordered then
            Int64.(to_string (add (of_int offset) (of_int (i+1)))) ^ ". "
          else "- " in
        let prefix = indentation indent ^ marker in
        map (fun text -> prefix ^ text) (line format spans))
      |> concat "\n"
    | Quote spans -> map (unless_blank (prefix_lines "> ")) (line format spans)
    | Preformatted {language; spans} ->
      let shown = match format with Markdown -> code_block language | Plain -> Fun.id in
      map (unless_blank shown) (line Plain spans)
    | Section spans -> line format spans
    | Unread_row kind -> unread_kind kind
  in
  Slack_rich_text.read item |> List.map row |> List.filter says_something |> concat "\n"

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
  if List.compare_lengths data labels <> 0 then None
  else
    let by_label = Hashtbl.create (List.length labels) in
    List.iter (fun (label, point) -> Hashtbl.replace by_label label point) data;
    (* Categories are unique. A repeated point leaves a category missing. *)
    let* points = map_all (Hashtbl.find_opt by_label) labels in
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
  match Slack_file_object.image_source item with
  | Some Hosted_url ->
    Some (String.concat " " (Option.to_list (nonempty alt) @ ["[Slack image without a file ID]"]))
  | None | Some (Hosted_id _) -> nonempty alt
  | Some (Public raw) ->
    match public_link (Slack_wire_text.decode_entities raw) with
    | Some url -> Some (Printf.sprintf "![%s](<%s>)" (Connector_markdown.escape_cell alt) url)
    | None -> nonempty alt

let optional project key item = Option.bind (field key item) project |> Option.to_list

(* One piece of a block. *)
let element ~render item =
  match string "type" item with
  | Some "image" -> List.map known (Option.to_list (image item))
  | Some ("mrkdwn" | "plain_text" | "markdown" | "header") ->
    List.map known (Option.to_list (get_text ~render item))
  | Some "rich_text" -> [rich_text ~render item]
  | Some _ | None -> [unread item]

type projection = Posted | Received | Notifications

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
  | (Some _ | None), (Posted | Received | Notifications) -> []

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
  let sources =
    List.filter_map (fun source ->
      if string "type" source = Some "url" then Option.map known (visible_link ~render source)
      else None) (list "sources" item) in
  List.map known (Option.to_list (nonempty heading)) @ details @ output @ sources

let leaf ~render projection item =
  let get_text = get_text ~render in
  let figure reading = [Option.value reading ~default:(unread item)] in
  match string "type" item with
  | Some "markdown" when projection = Notifications ->
    List.map (fun text -> known (render text)) (Option.to_list (string "text" item))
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
  | Some "file" -> [{text = "[Slack remote file]"; standing = Beside}]
  | Some "divider" -> []
  | Some _ | None -> element ~render item

let rec parts ~render projection (node : Slack_block_structure.t) =
  let children = List.concat_map (parts ~render projection) in
  match node with
  | Leaf { block; path = (_ : string) } -> leaf ~render projection block
  | Layout { label; children = nodes; fallback } ->
    List.map known (Option.to_list label) @ children nodes
    @ (match projection with Notifications -> children fallback | Posted | Received -> [])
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

(* Share the exact mrkdwn and rich-mention slots used to read a message.
   Searching the serialized JSON would call people named only by an
   example, button value, callback, plain label or code sample. *)
let notification_targets blocks =
  let called = ref [] and broadcast = ref false in
  let render wire =
    List.iter (function
      | Slack_wire_text.User_mention {user_id; _} -> called := user_id :: !called
      | Usergroup_mention {usergroup_id; _} -> called := usergroup_id :: !called
      | Broadcast _ -> broadcast := true
      | Channel_mention _ | Text _ | Unknown_special _ | Date _ | Link _ -> ())
      (Slack_wire_text.pieces wire);
    wire
  in
  let (_ : reading list) = read ~render Notifications (parse blocks) in
  if !broadcast then Error "A Slack block cannot notify a whole channel. Name the intended recipients."
  else Ok (List.sort_uniq String.compare !called)
;;

(* Old secondary attachments can carry blocks and text together.
   Only these visible fields participate in the projection. In particular
   [callback_id], action payloads and private preview media do not.
   https://docs.slack.dev/legacy/legacy-messaging/legacy-secondary-message-attachments/ *)
type written = Verbatim of string | Formatted of string | Field of string * written
type secondary =
  { before : written list; body : block list; footer : string option; fallback : string option }

let secondary item =
  let text key item = Option.bind (string key item) nonempty in
  let formatting = list "mrkdwn_in" item in
  let write key value =
    if List.mem (`String key) formatting then Formatted value else Verbatim value in
  let field item =
    match text "title" item, text "value" item with
    | Some key, Some value -> [Field (key, write "fields" value)]
    | Some key, None -> [Verbatim key]
    | None, Some value -> [write "fields" value]
    | None, None -> [] in
  let title =
    match text "title" item, public_address "title_link" item with
    | Some label, Some url -> Some (Slack_wire_text.markdown_link ~url ~label:(Some label))
    | label, _ -> label
  in
  let before =
    List.filter_map Fun.id
      [ Option.map (write "pretext") (text "pretext" item)
      ; Option.map (fun s -> Verbatim s) (text "author_name" item)
      ; Option.map (fun s -> Verbatim s) title
      ; Option.map (write "text") (text "text" item) ]
    @ List.concat_map field (list "fields" item) in
  let body = parse (list "blocks" item) in
  let footer = text "footer" item and fallback = text "fallback" item in
  match before, body, footer, fallback with
  | [], [], None, None -> None
  | _ -> Some { before; body; footer; fallback }
;;

let read_secondary ~render { before; body; footer; fallback } =
  let rec written = function
    | Verbatim text -> text
    | Formatted wire -> render wire
    | Field (key, value) -> key ^ " — " ^ written value in
  let parts = List.map written before @ texts (read ~render Received body) @ Option.to_list footer in
  match parts with [] -> Option.to_list fallback | _ :: _ -> parts
;;

type t = { blocks : block list; attached : secondary list }

let none = { blocks = []; attached = [] }
let has_secondary_content tree = tree.attached <> []

let of_message item =
  { blocks = parse (list "blocks" item)
  ; attached = List.filter_map secondary (list "attachments" item)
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
  let attached = List.concat_map (fun item -> visible item.body) tree.attached in
  tree, List.filter distinct (declared @ visible tree.blocks @ attached)

(* Slack writes the name of what a message mentions in its [text] alone. The
   same mention in a block is an id. *)
let as_named_in text =
  let named = Hashtbl.create 8 in
  let add key raw = if not (Hashtbl.mem named key) then Hashtbl.add named key raw in
  List.iter (function
    | Slack_wire_text.User_mention { user_id; label = Some _; raw } ->
      add ("<@" ^ user_id ^ ">") raw
    | Channel_mention { channel_id; label = Some _; raw } -> add ("<#" ^ channel_id ^ ">") raw
    | Usergroup_mention { usergroup_id; label = Some _; raw } -> add ("<!subteam^" ^ usergroup_id ^ ">") raw
    | User_mention { label = None; _ } | Channel_mention { label = None; _ }
    | Usergroup_mention { label = None; _ } | Text _ | Broadcast _ | Date _ | Link _
    | Unknown_special _ -> ())
    (Slack_wire_text.pieces text);
  fun wire -> Option.value (Hashtbl.find_opt named wire) ~default:wire

let shown ~render ~text { blocks; attached } =
  let render =
    let as_named = as_named_in text in
    fun wire -> render (as_named wire) in
  let body = read ~render Received blocks in
  let said = texts body @ List.concat_map (read_secondary ~render) attached in
  if List.exists whole body && not (List.exists partial body) then said
  else Option.to_list (nonempty (render text)) @ said
