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

let text_value ~plain max path item =
  match Wire.string "type" item, plain with
  | Some "plain_text", _ | Some "mrkdwn", false ->
    let* value = required path item "text" in
    let+ () = length max (at path "text") value in value
  | (Some _ | None), _ ->
    error (at path "type") (if plain then "requires plain_text" else "requires plain_text or mrkdwn")

let text ?(plain = false) max path item =
  Result.map ignore (text_value ~plain max path item)

let plain_label ~path ~key ~limit item =
  let path = at path key in
  match Wire.field key item with
  | Some label -> text_value ~plain:true limit path label
  | None -> error path "requires a plain text label"

let bounded limit path = function
  | `String value -> length limit path value
  | _ -> error path "requires a string"

let button_text ~path item =
  let* () = if Wire.string "type" item = Some "button" then Ok ()
    else error (at path "type") "requires a button" in
  let* label = plain_label ~path ~key:"text" ~limit:Limits.button_label_chars item in
  let opt = optional path item in
  let* () = opt "accessibility_label" (bounded Limits.button_label_chars) in
  let* () = opt "action_id" (bounded Limits.block_id_chars) in
  let* () = opt "url" (bounded Limits.button_url_chars) in
  let* () = opt "value" (bounded Limits.button_value_chars) in
  let* () = opt "style" (fun path -> function
    | `String ("primary" | "danger") -> Ok () | _ -> error path "requires primary or danger") in
  let* () = opt "agent_prompt" (bounded Limits.button_prompt_chars) in
  let* () = opt "agent_prompt_display" (fun path -> function
    | `String _ when has "agent_prompt" item -> Ok ()
    | _ -> error path "requires a string and agent_prompt") in
  let* () = opt "disabled" (fun path -> function
    | `Bool _ -> Ok () | _ -> error path "requires a boolean") in
  let+ () = opt "disabled_reason" (fun path reason ->
    if Wire.field "disabled" item = Some (`Bool true)
    then text ~plain:true Limits.button_disabled_reason_chars path reason
    else error path "requires disabled=true") in
  label

let button path item = Result.map ignore (button_text ~path item)

let video path item =
  let url ~https_only path = function
    | `String s when Option.is_some (Slack_wire_text.web_link ~https_only s) -> Ok ()
    | _ -> error path (if https_only then "requires an HTTPS URL" else "requires an HTTP(S) URL")
  in
  let* _ = required path item "alt_text" in
  let* _ = plain_label ~path ~key:"title" ~limit:Limits.video_text_chars item in
  let* thumbnail = required path item "thumbnail_url" in
  let* () = url ~https_only:false (at path "thumbnail_url") (`String thumbnail) in
  let* embed = required path item "video_url" in
  let* () = url ~https_only:true (at path "video_url") (`String embed) in
  let* () = optional path item "title_url" (url ~https_only:true) in
  let* () = optional path item "description" (text ~plain:true Limits.video_text_chars) in
  optional path item "author_name" (bounded Limits.video_credit_chars)

let image path item =
  let* () = match Wire.field "alt_text" item with
    | Some (`String alt) -> length Limits.alt_text_chars (at path "alt_text") alt
    | _ -> error (at path "alt_text") "requires an image description" in
  let* () = match Slack_file_object.image_source item with
    | Some (Public url) -> length Limits.image_url_chars (at path "image_url") url
    | Some (Hosted_id _ | Hosted_url) -> Ok ()
    | None -> error path "requires exactly one of image_url, slack_file.id or slack_file.url" in
  optional path item "title" (text ~plain:true Limits.image_title_chars)

let control path item =
  match Wire.string "type" item with
  | Some "button" -> button path item
  | Some "image" -> image path item
  | Some _ -> Ok ()
  | None -> error (at path "type") "requires an element type"

let section path item =
  let* () = if has "text" item || has "fields" item then Ok ()
    else error path "requires text or fields" in
  let* () = optional path item "text" (text Limits.section_text_chars) in
  let* () = optional path item "fields"
    (array ~maximum:Limits.section_fields (text Limits.section_field_chars)) in
  optional path item "accessory" control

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
  opt "actions" (array ~maximum:Limits.card_actions button)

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
  let* () = optional path item "block_id" (bounded Limits.block_id_chars) in
  let controls maximum = required_array ~maximum control path item "elements" in
  match Wire.string "type" item with
  | Some "data_visualization" -> Slack_chart.validate ~path item
  | Some "video" -> video path item
  | Some "header" -> Result.map ignore (plain_label ~path ~key:"text" ~limit:Limits.heading_chars item)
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
