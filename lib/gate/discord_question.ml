(* Components V2 limits and wire discriminants. Rows and text displays
   count towards the total. A select's options do not count as children. *)
let components_v2 = Discord_message_body.components_v2
let max_components = 40
let max_buttons = 5
let max_options = 25
let id_limit = 100
let button_limit = 80
let option_limit = 100
let text_limit = 4000
let row_type = 1
let button_type = 2
let select_type = 3
let input_type = 4
let display_type = Discord_message_body.text_display
let label_type = 18
let overflow_type = 25
let action_type = 26
let max_actions = 8
let component_click = 3
let modal_submit = 5

let choice_id = "masc_ask_choice"
let menu_id = "masc_ask_select"
let write_id = "masc_ask_write"
let write_label = "글로 답하기"
let modal_id = "masc_ask_modal"
let input_id = "masc_answer"
let id parts = String.concat ":" parts
let fits n s = String.trim s <> "" && String_util.utf8_length s <= n
let valid_part s = fits id_limit s && not (String.contains s ':')

let component kind fields = `Assoc (("type", `Int kind) :: fields)
let row children = component row_type [ "components", `List children ]
let display text = component display_type [ "content", `String text ]
let button custom_id label =
  component button_type
    [ "custom_id", `String custom_id; "style", `Int 2; "label", `String label ]
;;

let layout ~multiple ~free_text ~labels =
  let count = List.length labels in
  let actions = count + Bool.to_int free_text in
  let rows = (actions + max_buttons - 1) / max_buttons in
  let unique = actions > 0 && actions < max_components && Connector_choice.distinct labels in
  let write_collision =
    free_text && List.exists (fun label -> String.equal (String.trim label) write_label) labels
  in
  let buttons = unique && 1 + rows + actions <= max_components
                && not write_collision && List.for_all (fits button_limit) labels in
  let menu = unique && count > 0 && count <= max_options
             && List.for_all (fits option_limit) labels in
  Connector_laws.draw (multiple && count > 0) buttons menu
;;

type t = { content : string; controls : Yojson.Safe.t list }
let body t = t.content
let components t = display t.content :: t.controls
let fields_of elements = [ "flags", `Int components_v2; "components", `List elements ]
let fields t = fields_of (components t)

(* Discord counts every Text Display in one message together. *)
let notice_fits ~body ~notice = fits (text_limit - String_util.utf8_length body) notice

let settled ~body ~notice =
  let extra = if notice_fits ~body ~notice then [ display notice ] else [] in
  fields_of (display body :: extra)
;;

let rec rows = function
  | [] -> []
  | children -> row (List.take max_buttons children) :: rows (List.drop max_buttons children)
;;

(* Overflow menus use the same one-based choice IDs. An answer
   stays one action, even when it cannot fit on a single button row.
   Keep the optional free-text opener visible alongside the menu. *)
let overflow ~offset labels choice =
  let entries = List.mapi (fun i label ->
    component action_type [ "custom_id", `String (choice (offset + i + 1)); "label", `String label ]) labels in
  component overflow_type [ "groups", `List [`Assoc [ "components", `List entries ]] ]
;;

let make ~ask_id ~opener ~body ~multiple ~free_text ~labels =
  let write = id [ write_id; ask_id; opener ] in
  let choice n = id [ choice_id; ask_id; string_of_int n ] in
  let write_button = if free_text then [ button write write_label ] else [] in
  if not (valid_part ask_id && valid_part opener && fits text_limit body)
     || (free_text && (not (fits id_limit write) || not (fits id_limit (id [ modal_id; ask_id ]))))
  then None
  else
    match layout ~multiple ~free_text ~labels with
    | Dashboard -> None
    | Buttons ->
      if not (fits id_limit (choice (List.length labels))) then None
      else
        let choices =
          let direct = max_buttons - List.length write_button - 1 in
          let count = List.length labels in
          let buttons = List.mapi (fun i label -> button (choice (i + 1)) label) in
          if count > direct + 1 && count - direct <= max_actions then
            buttons (List.take direct labels)
            @ [ overflow ~offset:direct (List.drop direct labels) choice ]
          else buttons labels
        in
        Some { content = body; controls = rows (choices @ write_button) }
    | Menu ->
      let select = id [ menu_id; ask_id ] in
      if not (fits id_limit select) then None
      else
        let options = List.mapi (fun i label ->
          `Assoc [ "label", `String label; "value", `String (string_of_int (i + 1)) ]) labels in
        let menu = component select_type
          [ "custom_id", `String select; "options", `List options
          ; "min_values", `Int 1; "max_values", `Int (if multiple then List.length labels else 1) ]
        in
        Some { content = body; controls = row [ menu ] :: rows write_button }
;;

type answer =
  | Button of Connector_choice.selection
  | Menu of Connector_choice.selection list
  | Written of string

type submission = {
  ask_id : string;
  actor_id : string;
  channel_id : string;
  guild_id : string option;
  message_id : string;
  body : string;
  answer : answer;
}

type initial =
  | Defer of submission
  | Show_modal of Yojson.Safe.t
  | Refuse

module W = Connector_choice.Wire
let ( let* ) = Option.bind
let guard condition = if condition then Some () else None
let kind key n node = W.field key node = Some (`Int n)
let only = function [ x ] -> Some x | [] | _ :: _ :: _ -> None

let modal ask_id =
  let input = component input_type
    [ "custom_id", `String input_id; "style", `Int 2; "required", `Bool true
    ; "min_length", `Int 1; "max_length", `Int text_limit ] in
  (* Text Input in an Action Row is deprecated in modals. *)
  let label = component label_type [ "label", `String "답변"; "component", input ] in
  `Assoc [ "custom_id", `String (id [ modal_id; ask_id ]); "title", `String "Keeper에게 답하기"
         ; "components", `List [ label ] ]
;;

let written data =
  let* fields = W.items "components" data in
  let* label = only fields in
  let* () = guard (kind "type" label_type label) in
  let* field = W.field "component" label in
  let* () = guard (kind "type" input_type field && W.string "custom_id" field = Some input_id) in
  let* text = W.string "value" field in
  let* () = guard (fits text_limit text) in
  Some (Written text)
;;

let menu_values data original =
  let* options = W.items "options" original in
  let* values = W.items "values" data in
  let* () = guard (values <> [] && List.length values <= max_options && List.length options <= max_options) in
  let selection = function
    | `String value ->
      let* option = only (List.filter (fun o -> W.string "value" o = Some value) options) in
      let* label = W.string "label" option in
      Connector_choice.pick ~label ~value
    | `Bool _ | `Null | `Int _ | `Float _ | `Intlit _ | `Assoc _ | `List _ -> None
  in
  W.traverse selection values |> Option.map (fun choices -> Menu choices)
;;

(* Only direct controls, or action items in a Discord overflow group
   on this message, can be a source. A link-style item sends no click. *)
let controls_in_row row =
  let* () = guard (kind "type" row_type row) in
  let* controls = W.items "components" row in
  let* () = guard (controls <> [] && List.compare_length_with controls max_buttons <= 0) in
  let entries item =
    if kind "type" overflow_type item then (
      let* groups = W.items "groups" item in
      let* children = W.traverse (W.items "components") groups in
      let actions = List.concat children in
      let* () = guard (groups <> [] && List.for_all (fun block -> block <> []) children
                       && List.compare_length_with actions max_actions <= 0
                       && List.for_all (kind "type" action_type) actions) in
      Some (item :: actions))
    else if kind "type" action_type item then None
    else Some [item]
  in
  let* nested = W.traverse entries controls in
  Some (List.concat nested)
;;

let read ~bot_user_id ~payload ~data ~custom_id parts =
  let* guild_id = W.optional "guild_id" payload in
  let* channel_id = W.string "channel_id" payload in
  let* user =
    match guild_id with
    | None -> W.field "user" payload
    | Some _ -> let* member = W.field "member" payload in W.field "user" member
  in
  let* actor_id = W.string "id" user in
  let* message = W.field "message" payload in
  let* author = W.field "author" message in
  let* () = guard (W.string "id" author = Some bot_user_id
                   && W.string "channel_id" message = Some channel_id) in
  let* message_id = W.string "id" message in
  let* items = W.items "components" message in
  let* display, rows = match items with [] -> None | text :: rows -> Some (text, rows) in
  let* () = guard (kind "type" display_type display && List.length items <= max_components) in
  let* body = W.string "content" display in
  let* () = guard (fits text_limit body && fits id_limit custom_id) in
  let* children = W.traverse controls_in_row rows in
  let controls = List.concat children in
  let* () = guard (List.length items + List.length controls <= max_components) in
  let original kind_ key =
    let* item = only (List.filter (fun c -> W.string "custom_id" c = Some key) controls) in
    let* () = guard (kind "type" kind_ item && W.field "disabled" item <> Some (`Bool true)) in
    Some item
  in
  let clicked component = kind "type" component_click payload && kind "component_type" component data in
  let defer ask_id answer =
    let* () = guard (valid_part ask_id) in
    Some (Defer { ask_id; actor_id; channel_id; guild_id; message_id; body; answer })
  in
  match parts with
  | [ prefix; ask_id; value ] when String.equal prefix choice_id
      && (clicked button_type || clicked action_type) ->
    let* item = original (if clicked button_type then button_type else action_type) custom_id in
    let* () = guard (not (clicked action_type)
                     || (W.field "url" item = None
                         && (match W.field "style" item with
                             | None | Some (`Int 1) -> true | Some _ -> false))) in
    let* label = W.string "label" item in
    let* choice = Connector_choice.pick ~value ~label in
    defer ask_id (Button choice)
  | [ prefix; ask_id ] when String.equal prefix menu_id && clicked select_type ->
    let* item = original select_type custom_id in
    let* choices = menu_values data item in
    defer ask_id choices
  | [ prefix; ask_id; user_id ] when String.equal prefix write_id && clicked button_type ->
    let* _ = original button_type custom_id in
    let* () = guard (String.equal user_id actor_id && valid_part ask_id) in
    Some (Show_modal (modal ask_id))
  | [ prefix; ask_id ] when String.equal prefix modal_id && kind "type" modal_submit payload ->
    let* _ = original button_type (id [ write_id; ask_id; actor_id ]) in
    let* answer = written data in
    defer ask_id answer
  | _ -> None
;;

let parse ~bot_user_id payload =
  let* data = W.field "data" payload in
  let* custom_id = W.string "custom_id" data in
  let parts = String.split_on_char ':' custom_id in
  match parts with
  | prefix :: _ when List.mem prefix [ choice_id; menu_id; write_id; modal_id ] ->
    Some (Option.value ~default:Refuse (read ~bot_user_id ~payload ~data ~custom_id parts))
  | _ -> None
;;

let matches submission ~multiple ~free_text ~labels =
  match submission.answer, layout ~multiple ~free_text ~labels with
  | Button selected, Connector_laws.Buttons ->
    Connector_choice.matches ~multiple ~labels [ selected ]
  | Menu selected, Menu -> Connector_choice.matches ~multiple ~labels selected
  | Written _, (Buttons | Menu) -> free_text
  | Written _, Dashboard | Button _, (Dashboard | Menu) | Menu _, (Dashboard | Buttons) -> false
;;
