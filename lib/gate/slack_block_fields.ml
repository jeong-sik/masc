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

let boolean path = function
  | `Bool _ -> Ok () | _ -> error path "requires a boolean"

let control_state path item =
  let opt = optional path item in
  let* () = opt "action_id" (bounded Limits.block_id_chars) in
  let* () = opt "disabled" boolean in
  opt "disabled_reason" (fun path reason ->
    if Wire.field "disabled" item = Some (`Bool true)
    then text ~plain:true Limits.button_disabled_reason_chars path reason
    else error path "requires disabled=true")

let button_label ~limit path item =
  let* () = optional path item "accessibility_label" (bounded Limits.button_label_chars) in
  let* () = optional path item "value" (bounded Limits.button_value_chars) in
  plain_label ~path ~key:"text" ~limit item

let button_text ~path item =
  let* () = if Wire.string "type" item = Some "button" then Ok ()
    else error (at path "type") "requires a button" in
  let* () = control_state path item in
  let opt = optional path item in
  let* () = opt "url" (bounded Limits.button_url_chars) in
  let* () = opt "style" (fun path -> function
    | `String ("primary" | "danger") -> Ok () | _ -> error path "requires primary or danger") in
  let* () = opt "agent_prompt" (bounded Limits.button_prompt_chars) in
  let* () = opt "agent_prompt_display" (fun path -> function
    | `String _ when has "agent_prompt" item -> Ok ()
    | _ -> error path "requires a string and agent_prompt") in
  button_label ~limit:Limits.button_label_chars path item

let button path item = Result.map ignore (button_text ~path item)

(* https://docs.slack.dev/reference/block-kit/blocks/context-actions-block/
   Feedback choices have values but no independent action ids. *)
let context_action path item =
  let feedback key =
    let path = at path key in
    match Wire.field key item with
    | None -> error path "requires a feedback button"
    | Some choice ->
      let* _ = required path choice "value" in
      let+ _ = button_label ~limit:Limits.button_label_chars path choice in ()
  in
  match Wire.string "type" item with
  | Some "feedback_buttons" ->
    let* () = control_state path item in
    let* () = feedback "positive_button" in
    feedback "negative_button"
  | Some "icon_button" ->
    let* () = control_state path item in
    let* () = if Wire.string "icon" item = Some "trash" then Ok ()
      else error (at path "icon") "requires trash" in
    let* _ = button_label ~limit:Limits.text_object_chars path item in
    let user path = function
      | `String id when Slack_wire_text.valid_user_id id -> Ok ()
      | _ -> error path "requires a Slack user ID" in
    optional path item "visible_to_user_ids" (array user)
  | Some _ | None -> error (at path "type") "requires feedback_buttons or icon_button"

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

let rich path block = Result.map ignore (Slack_rich_text.measure ~path block)

type placement = Accessory | Action | Input
type options = Static_menu | Choice_group | Overflow_menu

let option_item kind path item =
  let label = text ~plain:(kind <> Choice_group) Limits.option_label_chars in
  let* () = match Wire.field "text" item with
    | Some value -> label (at path "text") value
    | None -> error (at path "text") "requires a visible label" in
  let* value = required path item "value" in
  let* () = length Limits.option_value_chars (at path "value") value in
  let* () = optional path item "description" label in
  optional path item "url" (fun path url ->
    match kind with
    | Static_menu | Choice_group -> error path "only overflow options accept a URL"
    | Overflow_menu -> bounded Limits.option_url_chars path url)
;;

let options kind path item =
  let ordinary maximum = required_array ~maximum (option_item kind) path item "options" in
  match kind with
  | Choice_group -> ordinary Limits.choice_options
  | Overflow_menu -> ordinary Limits.overflow_options
  | Static_menu ->
    let group path group =
      let* _ = plain_label ~path ~key:"label" ~limit:Limits.option_label_chars group in
      required_array ~maximum:Limits.static_options (option_item kind) path group "options"
    in
    match has "options" item, has "option_groups" item with
    | true, false -> ordinary Limits.static_options
    | false, true -> required_array ~maximum:Limits.static_options group path item "option_groups"
    | true, true | false, false -> error path "requires exactly one of options and option_groups"
;;

let workflow_button path item =
  let* _ = required path item "action_id" in
  let* _ = plain_label ~path ~key:"text" ~limit:Limits.button_label_chars item in
  let* trigger = match Option.bind (Wire.field "workflow" item) (Wire.field "trigger") with
    | Some trigger -> Ok trigger
    | None -> error (at path "workflow.trigger") "requires a workflow link trigger" in
  let* url = required (at path "workflow.trigger") trigger "url" in
  match Slack_wire_text.web_link ~https_only:true url with
  | Some _ -> Ok ()
  | None -> error (at path "workflow.trigger.url") "requires an HTTPS trigger URL"
;;

(* Use the actual element types from Slack's SectionBlockAccessory,
   ActionsBlockElement and InputBlockElement unions. File uploads are
   restricted to modals, even though an input in a modal could use one.
   https://github.com/slackapi/node-slack-sdk/blob/main/packages/types/src/block-kit/blocks.ts *)
let control placement path item =
  let invalid detail = error (at path "type") detail in
  let* () = optional path item "action_id" (bounded Limits.block_id_chars) in
  match Wire.string "type" item, placement with
  | Some "button", (Accessory | Action) -> button path item
  | Some "workflow_button", (Accessory | Action) -> workflow_button path item
  | Some "image", Accessory -> image path item
  | Some "overflow", (Accessory | Action) -> options Overflow_menu path item
  | Some ("radio_buttons" | "checkboxes"), (Accessory | Action | Input) ->
    options Choice_group path item
  | Some ("static_select" | "multi_static_select"), (Accessory | Action | Input) ->
    options Static_menu path item
  | Some ("datepicker" | "timepicker" | "users_select" | "multi_users_select"
         | "channels_select" | "multi_channels_select" | "conversations_select"
         | "multi_conversations_select" | "external_select" | "multi_external_select"),
    (Accessory | Action | Input) -> Ok ()
  | Some "datetimepicker", (Action | Input) -> Ok ()
  | Some ("plain_text_input" | "email_text_input" | "url_text_input"), Input -> Ok ()
  | Some "number_input", Input ->
    (match Wire.field "is_decimal_allowed" item with
     | Some choice -> boolean (at path "is_decimal_allowed") choice
     | None -> error (at path "is_decimal_allowed") "requires a boolean")
  | Some "rich_text_input", (Action | Input) ->
    let* _ = required path item "action_id" in
    optional path item "initial_value" rich
  | Some ("icon_button" | "feedback_buttons"), (Accessory | Action | Input) ->
    invalid "use a context_actions block"
  | Some "file_input", (Accessory | Action | Input) -> invalid "file_input requires a modal"
  | Some _, Accessory -> invalid "is not a section accessory"
  | Some _, Action -> invalid "is not an actions element"
  | Some _, Input -> invalid "is not an input element"
  | None, (Accessory | Action | Input) -> invalid "requires an element type"
;;

let input path item =
  let* _ = plain_label ~path ~key:"label" ~limit:Limits.input_label_chars item in
  let opt = optional path item in
  let* () = opt "hint" (text ~plain:true Limits.input_label_chars) in
  let* () = opt "dispatch_action" boolean in
  let* () = opt "optional" boolean in
  let path = at path "element" in
  match Wire.field "element" item with
  | Some element -> control Input path element
  | None -> error path "requires an input element"

let section path item =
  let* () = if has "text" item || has "fields" item then Ok ()
    else error path "requires text or fields" in
  let* () = optional path item "text" (text Limits.section_text_chars) in
  let* () = optional path item "fields"
    (array ~maximum:Limits.section_fields (text Limits.section_field_chars)) in
  optional path item "accessory" (control Accessory)

let context path item =
  if Wire.string "type" item = Some "image" then image path item
  else text Limits.text_object_chars path item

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

let task ~in_plan path item =
  let* id = required path item "task_id" in
  let* _ = required path item "title" in
  let* () = match Wire.string "status" item with
    | Some ("in_progress" | "complete" | "error") -> Ok ()
    | Some "pending" when in_plan -> Ok ()
    | Some _ | None -> error (at path "status")
        (if in_plan then "requires pending, in_progress, complete or error"
         else "requires in_progress, complete or error") in
  let* () = optional path item "details" rich in
  let* () = optional path item "output" rich in
  let* () = optional path item "sources" (array source) in
  Ok id

let plan path item =
  let* _ = required path item "title" in
  let seen = Hashtbl.create 8 in
  let child path node =
    let* () = match Wire.field "type" node with
      | None when not (has "type" node) -> Ok ()
      | Some (`String "task_card") -> Ok ()
      | None | Some _ ->
        error (at path "type") "must be omitted or task_card inside a plan" in
    let* id = task ~in_plan:true path node in
    if Hashtbl.mem seen id then error (at path "task_id") "is repeated in this plan"
    else Ok (Hashtbl.add seen id ())
  in
  required_array ~maximum:Limits.plan_tasks child path item "tasks"

let validate ~path item =
  let* () = optional path item "block_id" (bounded Limits.block_id_chars) in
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
  | Some "task_card" -> Result.map ignore (task ~in_plan:false path item)
  | Some "plan" -> plan path item
  | Some "input" -> input path item
  | Some "actions" -> required_array ~maximum:Limits.actions (control Action) path item "elements"
  | Some "context_actions" -> required_array ~maximum:Limits.context_actions context_action path item "elements"
  | Some "file" -> error path "is a read-only remote file block. Use attachment_ids to upload a file"
  (* Their structure or shared message budget is checked by the tree walk. *)
  | Some ("layout" | "divider" | "table" | "data_table" | "markdown") -> Ok ()
  | Some other -> error (at path "type")
      (Printf.sprintf "%S is not a supported Slack message block" other)
  | None -> error (at path "type") "requires one block type"
;;
