module W = Connector_choice.Wire
open Connector_laws

let components_v2 = 1 lsl 15
let max_components = 40
let max_buttons = 5
let max_actions = 8
let button_limit = 80
let text_limit = 4000
let description_limit = 1024
let file_type = 13
let row_type = 1
let button_type = 2
let select_type = 3
let input_type = 4
let display_type = 10
let label_type = 18
let overflow_type = 25
let action_type = 26

let kind node =
  let link style kind =
    if W.field "style" node = Some (`Int style) then kind else Callback
  in
  match W.field "type" node with
  | Some (`Int n) when n = row_type -> Action_row
  | Some (`Int n) when n = button_type -> link 5 Link_button
  | Some (`Int n) when n = select_type -> Callback
  | Some (`Int (5 | 6 | 7 | 8)) -> Callback
  | Some (`Int 9) -> Section_layout
  | Some (`Int n) when n = display_type -> Text_display
  | Some (`Int 11) -> Thumbnail
  | Some (`Int 12) -> Media_gallery
  | Some (`Int n) when n = file_type -> File_display
  | Some (`Int 14) -> Separator
  | Some (`Int 17) -> Container
  | Some (`Int 24) -> Collapsible
  | Some (`Int n) when n = overflow_type -> Overflow
  | Some (`Int n) when n = action_type -> link 3 Link_item
  | None | Some _ -> Unsupported
;;

let with_mentions ~user_ids content =
  match user_ids with
  | [] -> content
  | _ :: _ ->
    let prefix = List.map (Printf.sprintf "<@%s>") user_ids |> String.concat " " in
    prefix ^ "\n" ^ content
;;

let file ~url = `Assoc [ "type", `Int file_type; "file", `Assoc [ "url", `String url ] ]
let display content = `Assoc [ "type", `Int display_type; "content", `String content ]
let fields_of elements = [ "flags", `Int components_v2; "components", `List elements ]
