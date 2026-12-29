module Wire = Connector_choice.Wire
open Result.Syntax

type style =
  { bold : bool; italic : bool; strike : bool; code : bool
  ; underline : bool; highlight : bool; unlink : bool }

type content =
  | Literal of string
  | Link of { url : string; label : string option }
  | Mention of string
  | Unread of string

type span = { content : content; style : style }

type row =
  | Section of span list
  | Quote of span list
  | Preformatted of { language : string option; spans : span list }
  | Listing of { ordered : bool; offset : int; indent : int; items : span list list }
  | Unread_row of string

type purpose = Display | Post

let plain =
  { bold = false; italic = false; strike = false; code = false
  ; underline = false; highlight = false; unlink = false }

let kind item = Option.value (Wire.string "type" item) ~default:"untyped"
let error path message = Error (path ^ " " ^ message)
let field_path path key = path ^ "." ^ key

let required path key item =
  match Wire.string key item with
  | Some value -> Ok value
  | None -> error (field_path path key) "requires a non-empty string"

let style path item =
  match Wire.field "style" item with
  | None -> Ok plain
  | Some (`Assoc fields) ->
    let* () = List.fold_left (fun result (key,value) ->
      let* () = result in
      match value with
      | `Bool _ -> Ok ()
      | _ -> error (path ^ ".style." ^ key) "requires a boolean") (Ok ()) fields in
    let has name = List.assoc_opt name fields = Some (`Bool true) in
    Ok { bold = has "bold"; italic = has "italic"; strike = has "strike"; code = has "code"
       ; underline = has "underline"; highlight = has "highlight" || has "client_highlight"
       ; unlink = has "unlink" }
  | Some _ -> error (path ^ ".style") "requires a style object"

let as_link ~label url =
  Link { url = Slack_wire_text.decode_entities url; label }

let timestamp path item =
  match Wire.field "timestamp" item with
  | Some (`Int seconds) -> Ok seconds
  | Some _ | None -> error (path ^ ".timestamp") "requires a Unix time in seconds"

let date_label purpose path item =
  let* seconds = timestamp path item in
  let* format = match purpose with
    | Post -> required path "format" item
    | Display -> Ok (Option.value (Wire.string "format" item) ~default:"") in
  match Wire.string "fallback" item with
  | Some label -> Ok label
  | None ->
    match Time_codec.rfc3339_of_unix_checked (float_of_int seconds) with
    | Ok time -> Ok time
    | Error _ when format <> "" -> Ok format
    | Error _ -> error (path ^ ".timestamp") "cannot be displayed"

let date purpose path item =
  let* label =
    match purpose, Wire.string "fallback" item with
    | Display, Some label -> Ok label
    | (Display | Post), _ -> date_label purpose path item
  in
  match Wire.string "url" item with
  | Some url -> Ok (as_link ~label:(Some label) url)
  | None -> Ok (Literal label)

(* Only visible labels enter the transcript. A citation's details, workflow
   trigger, attachment URL or Salesforce record ID never become a link or
   an instruction to download another file. *)
let inline purpose path item =
  let need key = required path key item in
  let authored keys =
    match purpose with
    | Display -> Ok ()
    | Post ->
      List.fold_left (fun check key -> let* () = check in Result.map ignore (need key))
        (Ok ()) keys
  in
  let mention prefix key valid =
    let* id = need key in
    if valid id then Ok (Mention ("<" ^ prefix ^ id ^ ">"))
    else error (field_path path key) "is not a Slack ID"
  in
  let label () = Result.map (fun text -> Literal text) (need "text") in
  let title = Wire.string "text" item in
  let reference label keys =
    let* () = authored keys in
    Ok (Literal (Option.value title ~default:label))
  in
  match kind item with
  | "text" ->
    (* A run consisting entirely of spaces separates styled words. *)
    (match Wire.field "text" item with
     | Some (`String text) -> Ok (Literal text)
     | Some _ | None -> error (path ^ ".text") "requires a string")
  | "tag" -> label ()
  | "link" ->
    let* url = need "url" in
    if Wire.field "unsafe" item = Some (`Bool true)
    then Ok (Literal (Option.value title ~default:"[unsafe link]"))
    else Ok (as_link ~label:title url)
  | "emoji" -> let+ name = need "name" in Literal (":" ^ name ^ ":")
  | "user" | "canvas_user_mention" -> mention "@" "user_id" Slack_wire_text.valid_user_id
  | "channel" -> mention "#" "channel_id" Slack_wire_text.valid_channel_id
  | "usergroup" -> mention "!subteam^" "usergroup_id" Slack_wire_text.valid_subteam_id
  | "broadcast" ->
    (match Wire.string "range" item with
     | Some ("here" | "channel" | "everyone" as audience) -> Ok (Mention ("<!" ^ audience ^ ">"))
     | Some _ | None -> error (path ^ ".range") "requires here, channel or everyone")
  | "team" -> let+ team = need "team_id" in Literal ("@" ^ team)
  | "color" -> let+ text = need "value" in Literal text
  | "date" -> date purpose path item
  | "file" | "canvas" | "list_record" as typ ->
    let* id = need "file_id" in
    if not (Slack_file_object.valid_id id) then error (path ^ ".file_id") "requires a file ID"
    else
      let title = if typ = "canvas" then
          match Wire.string "label" item with Some _ as label -> label | None -> title
        else title in
      Ok (Literal (Option.value title ~default:("[" ^ typ ^ " " ^ id ^ "]")))
  | "attachment_mention" -> reference "[attachment]" ["url"]
  | "message_mention" -> reference "[Slack message]" ["channel_id"; "message_ts"]
  | "canvas_message_unfurl" ->
    let* channel = need "root_message_channel" in
    let+ ts = need "root_message_ts" in
    Literal ("[Slack message " ^ channel ^ " " ^ ts ^ "]")
  | "citation" ->
    let* () = authored ["url"] in
    (match purpose, Wire.field "details" item with
     | Post, Some (`Assoc _) | Display, _ -> label ()
     | Post, _ -> error (path ^ ".details") "requires citation details")
  | "work_object_mention" ->
    let* () = authored ["entity_id"; "app_id"; "url"] in label ()
  | "workflow_mention" ->
    let* () = authored ["workflow_id"; "function_trigger_id"] in label ()
  | "salesforce_data_field" ->
    let* () = authored ["salesforce_record_id"] in
    (match Wire.field "salesforce_include_field_label" item, Wire.string "salesforce_field_label" item with
     | Some (`Bool true), Some label -> Ok (Literal label)
     | _ -> Ok (Literal "[Salesforce field]"))
  | _ -> error (path ^ ".type") "is not a rich text inline element"

let elements path item f =
  let rec loop index acc = function
    | [] -> Ok (List.rev acc)
    | child :: rest ->
      let* value = f (Printf.sprintf "%s.elements[%d]" path index) child in
      loop (index + 1) (value :: acc) rest
  in
  match Wire.items "elements" item with
  | Some (_ :: _ as items) -> loop 0 [] items
  | Some [] | None -> error (path ^ ".elements") "requires a non-empty array"

let spans purpose ~code path item =
  elements path item @@ fun path item ->
  let parse () =
    let* () = match kind item with
      | "text" | "link" -> Ok ()
      | _ when code -> error (path ^ ".type") "preformatted text accepts only text and link"
      | _ -> Ok () in
    let* content = inline purpose path item in
    let+ style = style path item in
    { content; style }
  in
  match purpose with
  | Post -> parse ()
  | Display ->
    match parse () with
    | Ok span -> Ok span
    | Error _ -> Ok {content = Unread (kind item); style = plain}

let row purpose path item =
  let number key =
    match Wire.field key item with
    | None -> Ok 0
    | Some (`Int n) when n >= 0 -> Ok n
    | Some _ -> error (field_path path key) "requires a non-negative integer"
  in
  let* () = match Wire.field "border" item with
    | None | Some (`Int (0 | 1)) -> Ok ()
    | Some _ -> error (path ^ ".border") "requires 0 or 1" in
  let line = spans purpose ~code:false in
  match kind item with
  | "rich_text_section" when purpose = Display && Wire.items "elements" item = Some [] ->
    Ok (Section [])
  | "rich_text_section" -> let+ values = line path item in Section values
  | "rich_text_quote" -> let+ values = line path item in Quote values
  | "rich_text_preformatted" ->
    let* language =
      match Wire.field "language" item with
      | None -> Ok None
      | Some (`String name) when not (String.exists (fun c ->
          Char.Ascii.is_control c || Char.equal c '`') name) -> Ok (Some name)
      | Some _ -> error (path ^ ".language") "requires a one-line language name" in
    let+ spans = spans purpose ~code:true path item in
    Preformatted { language; spans }
  | "rich_text_list" ->
    let* ordered = match Wire.string "style" item with
      | Some "bullet" -> Ok false
      | Some "ordered" -> Ok true
      | Some _ | None -> error (path ^ ".style") "requires bullet or ordered" in
    let* offset = number "offset" in
    let* indent = number "indent" in
    let+ items = elements path item (fun path child ->
      let parsed =
        if kind child = "rich_text_section" then line path child
        else error (path ^ ".type") "a list item must be a rich_text_section"
      in
      match purpose, parsed with
      | Display, Error _ -> Ok [{content = Unread (kind child); style = plain}]
      | Display, (Ok _ as result) -> result
      | Post, result -> result) in
    Listing { ordered; offset; indent; items }
  | _ -> error (path ^ ".type") "requires a section, quote, list or preformatted element"

let read block =
  let display path item =
    Ok (row Display path item |> Result.value ~default:(Unread_row (kind item))) in
  elements "block" block display |> Result.value ~default:[Unread_row (kind block)]

let measure ~path block =
  let units total { content; style = _ } =
    let text = match content with
      | Literal text | Mention text -> text
      | Link {url; label} -> Option.value label ~default:url
      | Unread _ -> "" in
    total + Slack_limits.utf_16_units text
  in
  let count = List.fold_left units in
  let* () = if kind block = "rich_text" then Ok ()
    else error (path ^ ".type") "requires rich_text" in
  let+ rows = elements path block (row Post) in
  List.fold_left (fun total -> function
    | Section spans | Quote spans | Preformatted {spans; _} -> count total spans
    | Listing {items; _} -> List.fold_left count total items
    | Unread_row _ -> total) 0 rows
;;
