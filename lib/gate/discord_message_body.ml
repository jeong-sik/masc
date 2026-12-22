module Wire = Connector_choice.Wire
module Markdown = Connector_markdown

type t = string list
let empty = []
let is_empty = function [] -> true | _ :: _ -> false
let components_v2 = 1 lsl 15
let text_display = 10
let items key node = Option.value (Wire.items key node) ~default:[]
let text key node = Option.to_list (Wire.string key node)
let sub key f node = Option.fold ~none:[] ~some:f (Wire.field key node)
let int key value =
  match Wire.field key value with
  | Some (`Int n) when n >= 0 -> Some n
  | Some _ | None -> None
;;

let absent key = function
  | `Assoc fields -> not (List.mem_assoc key fields)
  | _ -> false
;;

let flags node =
  if absent "flags" node then Some 0 else int "flags" node
;;

let visible node =
  absent "spoiler" node || Wire.field "spoiler" node = Some (`Bool false)
;;

(* IS_THUMBNAIL is for the channel grid only. IS_SPOILER stays hidden even
   when the component itself was not marked as a spoiler. *)
let message_attachment node =
  let thumbnail = 1 lsl 1 and spoiler = 1 lsl 3 in
  Option.exists (fun n -> n land (thumbnail lor spoiler) = 0) (flags node)
  && List.for_all (fun key -> Option.is_some (Wire.string key node)) [ "id"; "filename"; "url" ]
;;

let append ~content = function
  | [] -> content
  | parts ->
    String.concat "\n\n" (if String.trim content = "" then parts else content :: parts)
;;

(* These contexts are distinct in Discord's schema. A layout can hold a
   group of text displays, but a button, a select and a modal submission
   are never traversed as content. Keep each upload reference with its
   component's alt text until the attachment flags are known. *)
type part = Paragraph of string | Upload of string * string option | Unread_component

(* Controls, modal inputs, separators and known layouts in an ineligible
   slot carry no text here. Never descend into an unfamiliar component. *)
let unsupported_part node =
  match int "type" node with
  | Some (1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14
         | 17 | 18 | 19 | 21 | 22 | 23 | 24 | 25 | 26) -> []
  | Some n when n > 0 && visible node -> [ Unread_component ]
  | Some _ | None -> []
;;

let unsupported parts =
  match List.fold_left (fun count -> function
    | Unread_component -> count + 1
    | Paragraph _ | Upload _ -> count) 0 parts with
  | 0 -> []
  | n -> [ Printf.sprintf "[지원하지 않는 Discord 구성 요소 %d개를 생략했습니다]" n ]
;;

let paragraphs lines = List.map (fun line -> Paragraph line) lines

let display node =
  if int "type" node = Some text_display then paragraphs (text "content" node) else unsupported_part node
;;

let alt node =
  if not (visible node) then []
  else sub "media" (fun media ->
    match Wire.optional "attachment_id" media with
    | Some (Some id) -> [ Upload (id, Wire.string "description" node) ]
    | Some None -> paragraphs (text "description" node)
    | None -> []) node
;;

let thumbnail node =
  if int "type" node = Some 11 then alt node else unsupported_part node
;;

let content_component node =
  match int "type" node with
  | Some 9 ->
    List.concat_map display (items "components" node) @ sub "accessory" thumbnail node
  | Some 12 -> List.concat_map alt (items "items" node)
  | Some 13 when visible node ->
    sub "file" (fun file -> List.map (fun id -> Upload (id, None)) (text "attachment_id" file)) node
  | _ -> display node
;;

let heading key node =
  List.map (fun title -> "#### " ^ Markdown.escape_cell title) (text key node)
;;

let item node =
  paragraphs (heading "label" node @ text "description" node)
  @ List.concat_map content_component (items "components" node)
;;

let group node =
  match int "type" node with
  | Some 24 -> List.concat_map item (items "items" node)
  | _ -> content_component node
;;

let component node =
  match int "type" node with
  | Some 17 -> if visible node then List.concat_map group (items "components" node) else []
  | _ -> group node
;;

let embed node =
  (* A website preview is fetched by Discord, not written by the author. *)
  match Wire.string "type" node with
  | Some "rich" ->
    let rows = List.filter_map (fun field ->
      match Wire.string "name" field, Wire.string "value" field with
      | Some name, Some value -> Some [name; value]
      | _ -> None) (items "fields" node) in
    sub "author" (text "name") node @ heading "title" node @ text "description" node
    @ Option.to_list (Markdown.table ~header:["항목"; "값"] ~rows)
    @ sub "footer" (text "text") node
  | Some _ | None -> []
;;

let media node =
  match Wire.string "text" node with
  | Some label -> Some label
  | None -> Option.bind (Wire.field "emoji" node) (Wire.string "name")
;;

module Counts = Map.Make (Int)

(* The ids are opaque. The position in [answers] has no relation to
   [answer_counts]. Absence means zero only inside a valid result. *)
let tally results =
  let ( let* ) = Option.bind in
  let* finalized =
    match Wire.field "is_finalized" results with
    | Some (`Bool b) -> Some b
    | Some _ | None -> None
  in
  let* raw = Wire.items "answer_counts" results in
  let add acc entry =
    let* seen = acc in
    let* id = int "id" entry in
    let* n = int "count" entry in
    if Counts.mem id seen then None else Some (Counts.add id n seen)
  in
  let* counts = List.fold_left add (Some Counts.empty) raw in
  Some ((if finalized then "최종 득표수" else "현재 득표수"), counts)
;;

let poll node =
  let totals = Option.bind (Wire.field "results" node) tally in
  let row answer =
    let ( let* ) = Option.bind in
    let* source = Wire.field "poll_media" answer in
    let* label = media source in
    match totals, int "answer_id" answer with
    | Some (_, counts), Some id ->
      Some [ label; string_of_int (Option.value ~default:0 (Counts.find_opt id counts)) ]
    | Some _, None -> Some [label; ""]
    | None, _ -> Some [label]
  in
  let header = "선택지" :: (match totals with None -> [] | Some (label, _) -> [label]) in
  let rows = List.filter_map row (items "answers" node) in
  sub "question" (fun q -> Option.to_list (media q)) node
  @ Option.to_list (Markdown.table ~header ~rows)
;;

let read message =
  let files = List.filter message_attachment (items "attachments" message) in
  let body, attachments, notices =
    match flags message with
    | Some n when n land components_v2 <> 0 ->
      let parts = List.concat_map component (items "components" message) in
      let exposed file =
        List.exists (function
          | Paragraph _ | Unread_component -> false
          | Upload (id, _) -> Wire.string "id" file = Some id) parts
      in
      let attachments = List.filter exposed files in
      let line = function
        | Paragraph s -> Some s
        | Unread_component -> None
        | Upload (id, description) ->
          if List.exists (fun file -> Wire.string "id" file = Some id) attachments
          then description else None
      in
      List.filter_map line parts, attachments, unsupported parts
    | Some _ ->
      List.concat_map embed (items "embeds" message) @ sub "poll" poll message, files, []
    | None -> [], [], []
  in
  body @ List.concat_map (text "description") attachments @ notices, attachments
;;
