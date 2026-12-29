open Result.Syntax
module Wire = Connector_choice.Wire
module Limits = Slack_limits

let error path detail = Error (path ^ " " ^ detail)
let at path key = path ^ "." ^ key
let has key = function `Assoc fields -> List.mem_assoc key fields | _ -> false

let required path item key =
  match Wire.string key item with
  | Some value -> Ok value
  | None -> error (at path key) "requires a non-empty string"

let optional path item key check =
  if not (has key item) then Ok ()
  else match Wire.field key item with
    | Some part -> check (at path key) part
    | None -> error (at path key) "must occur only once"

let rec each path f index = function
  | [] -> Ok ()
  | child :: rest ->
    let* () = f (Printf.sprintf "%s[%d]" path index) child in
    each path f (index + 1) rest

let array ?maximum check path = function
  | `List (_ :: _ as items) ->
    (match maximum with
     | Some max when List.compare_length_with items max > 0 ->
       error path (Printf.sprintf "accepts at most %d items" max)
     | None | Some _ -> each path check 0 items)
  | _ -> error path "requires a non-empty array"

let required_array ~maximum check path item key =
  match Wire.field key item with
  | Some items -> array ~maximum check (at path key) items
  | None -> error (at path key) "requires an array"

let length max path value =
  if String_util.utf8_length value <= max then Ok ()
  else error path (Printf.sprintf "exceeds %d characters" max)

let text ?(plain = false) max path item =
  match Wire.string "type" item, plain with
  | Some "plain_text", _ | Some "mrkdwn", false ->
    let* value = required path item "text" in
    length max (at path "text") value
  | (Some _ | None), _ ->
    error (at path "type") (if plain then "requires plain_text" else "requires plain_text or mrkdwn")

let image path item =
  let* () = match Wire.field "alt_text" item with
    | Some (`String alt) -> length Limits.alt_text_chars (at path "alt_text") alt
    | _ -> error (at path "alt_text") "requires an image description" in
  let* () = match Slack_file_object.image_source item with
    | Some (Public url) -> length Limits.image_url_chars (at path "image_url") url
    | Some (Hosted_id _ | Hosted_url) -> Ok ()
    | None -> error path "requires exactly one of image_url, slack_file.id or slack_file.url" in
  optional path item "title" (text ~plain:true Limits.image_title_chars)

let optional_image path item key =
  optional path item key (fun path child ->
    if Wire.string "type" child = Some "image" then image path child else Ok ())

let section path item =
  let* () = if has "text" item || has "fields" item then Ok ()
    else error path "requires text or fields" in
  let* () = optional path item "text" (text Limits.section_text_chars) in
  let* () = optional path item "fields"
    (array ~maximum:Limits.section_fields (text Limits.section_field_chars)) in
  optional_image path item "accessory"

let context path item =
  if Wire.string "type" item = Some "image" then image path item
  else text Limits.section_text_chars path item

let rich path block = Result.map ignore (Slack_rich_text.measure ~path block)

let card path item =
  let* () = if Wire.string "type" item = Some "card" then Ok ()
    else error (at path "type") "requires a card" in
  let* () = if List.exists (fun key -> has key item) ["title"; "body"; "hero_image"; "actions"]
    then Ok () else error path "requires a title, body, hero image or actions" in
  let* () = if has "icon" item && has "slack_icon" item then
      error path "cannot use both icon and slack_icon" else Ok () in
  let opt = optional path item in
  let* () = opt "title" (text Limits.heading_chars) in
  let* () = opt "subtitle" (text Limits.heading_chars) in
  let* () = opt "body" (text Limits.card_body_chars) in
  let* () = opt "subtext" (text Limits.card_body_chars) in
  let* () = opt "icon" image in
  let* () = opt "hero_image" image in
  opt "actions" (array ~maximum:Limits.card_actions (fun _ _ -> Ok ()))

let source path item =
  let* () = if Wire.string "type" item = Some "url" then Ok ()
    else error (at path "type") "requires a URL source" in
  let* _ = required path item "url" in
  let+ _ = required path item "text" in ()

let task path item =
  let* id = required path item "task_id" in
  let* _ = required path item "title" in
  let* () = match Wire.string "status" item with
    | Some ("in_progress" | "complete" | "error") -> Ok ()
    | Some _ | None -> error (at path "status") "requires in_progress, complete or error" in
  let* () = optional path item "details" rich in
  let* () = optional path item "output" rich in
  let* () = optional path item "sources" (array source) in
  Ok id

let plan path item =
  let* _ = required path item "title" in
  let seen = Hashtbl.create 8 in
  let child path node =
    let* () = if has "type" node then error (at path "type") "must be omitted inside a plan"
      else Ok () in
    let* id = task path node in
    if Hashtbl.mem seen id then error (at path "task_id") "is repeated in this plan"
    else Ok (Hashtbl.add seen id ())
  in
  required_array ~maximum:Limits.plan_tasks child path item "tasks"

let validate ~path item =
  let* () = optional path item "block_id" (fun path -> function
    | `String id -> length Limits.block_id_chars path id
    | _ -> error path "requires a string") in
  let controls maximum = required_array ~maximum (fun _ _ -> Ok ()) path item "elements" in
  match Wire.string "type" item with
  | Some "header" ->
    (match Wire.field "text" item with
     | Some title -> text ~plain:true Limits.heading_chars (at path "text") title
     | None -> error (at path "text") "requires a title")
  | Some "section" -> section path item
  | Some "context" -> required_array ~maximum:Limits.context_elements context path item "elements"
  | Some "image" -> image path item
  | Some "rich_text" -> rich path item
  | Some "container" ->
    let* () = optional path item "rich_text_title" rich in
    optional path item "icon" image
  | Some "card" -> card path item
  | Some "carousel" -> required_array ~maximum:Limits.carousel_cards card path item "elements"
  | Some "task_card" -> Result.map ignore (task path item)
  | Some "plan" -> plan path item
  | Some "actions" -> controls Limits.actions
  | Some "context_actions" -> controls Limits.context_actions
  | Some "file" -> error path "is a read-only remote file block. Use attachment_ids to upload a file"
  | Some _ -> Ok ()
  | None -> error (at path "type") "requires one block type"
;;
