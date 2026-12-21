module Wire = Connector_choice.Wire
module Markdown = Connector_markdown

type t = string list
let empty = []
let is_empty = function [] -> true | _ :: _ -> false
let components_v2 = Discord_components.components_v2
let text_display = Discord_components.display_type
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

let append ~content = function
  | [] -> content
  | parts ->
    String.concat "\n\n" (if String.trim content = "" then parts else content :: parts)
;;

(* These contexts are distinct in Discord's schema. A layout can hold a
   group of text displays, but a button, a select and a modal submission
   are never traversed as content. Keep each upload reference with its
   component's alt text until the attachment flags are known. *)
type part =
  | Paragraph of string
  | Upload of
      { id : string
      ; description : string option
      ; media : Yojson.Safe.t
      ; file : Yojson.Safe.t option }
  | Unread_component

(* Controls, modal inputs, separators and known layouts in an ineligible
   slot carry no text here. Never descend into an unfamiliar component. *)
let unsupported_part node =
  match int "type" node with
  | Some (4 | 18 | 19 | 21 | 22 | 23) -> []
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

let alt node =
  if not (visible node) then []
  else sub "media" (fun media ->
    match Wire.optional "attachment_id" media with
    | Some (Some id) ->
      [ Upload { id; description = Wire.string "description" node; media; file = None } ]
    | Some None -> paragraphs (text "description" node)
    | None -> []) node
;;

let heading key node =
  List.map (fun title -> "#### " ^ Markdown.escape_cell title) (text key node)
;;

(* Limit traversal to the same layout paths the sender can construct.
   Neither a choice label nor a link is text authored as a message. *)
let rec component slot node =
  let open Connector_laws in
  let kind = Discord_components.kind node in
  let children slot parent =
    List.concat_map (component slot) (items "components" parent)
  in
  if kind = Unsupported then unsupported_part node
  else if not (can_place slot kind && visible node) then []
  else
    match kind with
    | Text_display -> paragraphs (text "content" node)
    | Section_layout ->
      children In_section node @ sub "accessory" (component As_accessory) node
    | Thumbnail -> alt node
    | Media_gallery -> List.concat_map alt (items "items" node)
    | File_display ->
      sub "file" (fun media ->
        List.map (fun id -> Upload { id; description = None; file = Some node; media })
          (text "attachment_id" media)) node
    | Collapsible ->
      List.concat_map (fun item ->
        paragraphs (heading "label" item @ text "description" item)
        @ children In_fold item) (items "items" node)
    | Container -> children In_container node
    | Action_row | Separator | Link_button | Link_item | Overflow
    | Callback | Unsupported -> []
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
    @ List.concat_map (fun key -> sub key (text "description") node)
        [ "thumbnail"; "image"; "audio"; "video" ]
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

module Attachment = Discord_attachment
module By_id = Map.Make (String)

(* Discord can omit the rows for files referenced by components. Never
   replace a listed but hidden or invalid attachment with a component.
   Multiple displays of the same upload share one read, but conflicting
   descriptors cannot select a download. *)
let component_files ~channel_id ~listed parts =
  let index files node =
    match Wire.string "id" node with
    | None -> files
    | Some id ->
      let file = if By_id.mem id files then None else Attachment.listed node in
      By_id.add id file files
  in
  let listed = List.fold_left index By_id.empty listed in
  let add (order, sources) = function
    | Paragraph _ | Unread_component -> order, sources
    | Upload { id; description = _; media; file } ->
      let source =
        match By_id.find_opt id listed with
        | Some result -> result
        | None -> Option.bind channel_id (fun channel_id ->
            Attachment.in_component ~channel_id ?file media)
      in
      match By_id.find_opt id sources, source with
      | None, _ -> id :: order, By_id.add id source sources
      | Some (Some prior), Some current ->
        order, By_id.add id (Attachment.merge_references prior current) sources
      | Some None, _ | Some _, None -> order, By_id.add id None sources
  in
  let order, sources = List.fold_left add ([], By_id.empty) parts in
  let find id = Option.join (By_id.find_opt id sources) in
  let line = function
    | Paragraph s -> Some s
    | Unread_component -> None
    | Upload { id; description; _ } ->
      if Option.is_some (find id) || not (By_id.mem id listed) then description else None
  in
  List.filter_map line parts, List.filter_map find (List.rev order)
;;

let read message =
  let listed = items "attachments" message in
  let body, attachments, notices =
    match flags message with
    | Some n when n land components_v2 <> 0 ->
      let parts = List.concat_map (component At_root) (items "components" message) in
      let content, files = component_files ~channel_id:(Wire.string "channel_id" message) ~listed parts in
      content, files, unsupported parts
    | Some _ ->
      List.concat_map embed (items "embeds" message) @ sub "poll" poll message,
      List.filter_map Attachment.listed listed, []
    | None -> [], [], []
  in
  body @ List.filter_map Attachment.description attachments @ notices, attachments
;;
