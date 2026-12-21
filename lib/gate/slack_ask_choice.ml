(* Slack Block Kit, actions / button / option / static select. *)
let max_choices = 25
let max_options = 100
let label_limit = 75
let block_id_limit = 255
let block_prefix = "masc_ask:"
let select_id = "masc_ask_select"
let multi_id = "masc_ask_multi"
let submit_id = "masc_ask_submit"

let action_id position = Printf.sprintf "masc_ask_choice:%d" position

let position_of_action_id text =
  List.init max_choices succ
  |> List.find_opt (fun position -> String.equal text (action_id position))
;;

(* Slack nests interactive elements (a section's accessory, an actions block's
   elements), and a JSON object may repeat a key, so every member is read. *)
let rec first_action_id (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    List.find_map
      (fun (key, value) ->
         match key, value with
         | "action_id", `String text when Option.is_some (position_of_action_id text)
                  || List.exists (String.equal text) [ select_id; multi_id; submit_id ] ->
           Some text
         | _, value -> first_action_id value)
      fields
  | `List items -> List.find_map first_action_id items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> None
;;

let layout ~multiple ~labels =
  let count = List.length labels in
  let fits =
    count > 0 && count <= max_options && Connector_choice.distinct labels
    && List.for_all
         (fun s -> String.trim s <> "" && String_util.utf8_length s <= label_limit)
         labels
  in
  Connector_laws.draw multiple (fits && count <= max_choices) fits
;;

let plain text = `Assoc [ "type", `String "plain_text"; "text", `String text; "emoji", `Bool false ]

let button ~id ~label ~value =
  `Assoc [ "type", `String "button"; "action_id", `String id
         ; "text", plain label; "value", `String value ]
;;

let blocks ~ask_id ~body ~multiple ~labels =
  let block_id = block_prefix ^ ask_id in
  let panel elements =
    Some
      [ `Assoc [ "type", `String "section"; "text", plain body ]
      ; `Assoc [ "type", `String "actions"; "block_id", `String block_id
               ; "elements", `List elements ] ]
  in
  if String.trim ask_id = "" || String.length block_id > block_id_limit
     || String.trim body = "" || String_util.utf8_length body > Slack_limits.section_text_chars
  then None
  else
    match layout ~multiple ~labels with
    | Dashboard -> None
    | Buttons ->
      panel (List.mapi (fun i label ->
        button ~id:(action_id (succ i)) ~label ~value:(string_of_int (succ i))) labels)
    | Menu ->
      let options = List.mapi (fun i label ->
        `Assoc [ "text", plain label; "value", `String (string_of_int (succ i)) ]) labels
      in
      let menu =
        `Assoc [ "type", `String (if multiple then "multi_static_select" else "static_select")
               ; "action_id", `String (if multiple then multi_id else select_id)
               ; "placeholder", plain "답 선택"; "options", `List options ]
      in
      if multiple
      then panel [ menu; button ~id:submit_id ~value:submit_id ~label:"답 보내기" ]
      else panel [ menu ]
;;

type press = {
  ask_id : string;
  body : string;
  team_id : string;
  channel_id : string;
  message_ts : string;
  thread_ts : string option;
  bot_user_id : string;
  user_id : string;
  user_team_id : string;
  selection : Connector_choice.selection list;
  control : Connector_laws.control;
  multiple : bool;
}

module W = Connector_choice.Wire
let ( let* ) = Option.bind
let guard ok = if ok then Some () else None

let pick item =
  let* text = W.field "text" item in
  let* () = guard (W.string "type" text = Some "plain_text") in
  let* label = W.string "text" text in
  let* value = W.string "value" item in
  Connector_choice.pick ~label ~value
;;

let selected payload block_id action =
  let* id = W.string "action_id" action in
  let* kind = W.string "type" action in
  match kind, position_of_action_id id with
  | "button", Some position ->
    let* choice = pick action in
    let* () = guard (position = choice.position) in
    Some (Connector_laws.Buttons, false, [ choice ])
  | "static_select", None when String.equal id select_id ->
    let* option = W.field "selected_option" action in
    let* choice = pick option in
    Some (Connector_laws.Menu, false, [ choice ])
  | "button", None when String.equal id submit_id && W.string "value" action = Some submit_id ->
    let* state = W.field "state" payload in
    let* values = W.field "values" state in
    let* row = W.field block_id values in
    let* menu = W.field multi_id row in
    let* () = guard (W.string "type" menu = Some "multi_static_select") in
    let* options = W.items "selected_options" menu in
    let* () = guard (options <> [] && List.length options <= max_options) in
    let* selection = W.traverse pick options in
    Some (Connector_laws.Menu, true, selection)
  | _, (Some _ | None) -> None
;;

let decode payload =
  let* () = guard (W.string "type" payload = Some "block_actions") in
  let* actions = W.items "actions" payload in
  let* action = match actions with [ one ] -> Some one | [] | _ :: _ :: _ -> None in
  let* block_id = W.string "block_id" action in
  let offset = String.length block_prefix in
  let* () = guard (String.starts_with ~prefix:block_prefix block_id
                   && String.length block_id > offset && String.length block_id <= block_id_limit) in
  let ask_id = String.sub block_id offset (String.length block_id - offset) in
  let* control, multiple, selection = selected payload block_id action in
  let* team = W.field "team" payload in
  let* team_id = W.string "id" team in
  let* user = W.field "user" payload in
  let* user_id = W.string "id" user in
  let* user_team_id = W.string "team_id" user in
  let* container = W.field "container" payload in
  let* () = guard (W.string "type" container = Some "message") in
  let* channel_id = W.string "channel_id" container in
  let* message_ts = W.string "message_ts" container in
  let* message = W.field "message" payload in
  let* bot_user_id = W.string "user" message in
  let* () = guard (W.string "ts" message = Some message_ts) in
  let* blocks = W.items "blocks" message in
  let* section, row =
    match blocks with
    | [ section; row ] -> Some (section, row)
    | [] | [ _ ] | _ :: _ :: _ :: _ -> None
  in
  let* () = guard (W.string "type" row = Some "actions" && W.string "block_id" row = Some block_id
                   && W.string "type" section = Some "section") in
  let* text = W.field "text" section in
  let* () = guard (W.string "type" text = Some "plain_text") in
  let* body = W.string "text" text in
  let* () = guard (String_util.utf8_length body <= Slack_limits.section_text_chars) in
  let* parent = W.optional "thread_ts" container in
  let* thread = W.optional "thread_ts" message in
  let* thread_ts =
    match parent, thread with
    | Some x, Some y when not (String.equal x y) -> None
    | Some x, (Some _ | None) -> Some (Some x)
    | None, (Some _ | None) -> Some thread
  in
  Some { ask_id; body; team_id; channel_id; message_ts; thread_ts; bot_user_id;
         user_id; user_team_id; selection; control; multiple }
;;

let matches press ~multiple ~labels =
  Bool.equal press.multiple multiple
  && layout ~multiple ~labels = press.control
  && Connector_choice.matches ~multiple ~labels press.selection
;;
