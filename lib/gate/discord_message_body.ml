module Wire = Connector_choice.Wire
module Markdown = Connector_markdown

type t = string list
let empty = []
let is_empty = function [] -> true | _ :: _ -> false
let components_v2 = Discord_components.components_v2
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

type visibility = Exposed | Covered

(* Only a file ID can pass a spoiler. A child cannot uncover a parent.
   Missing [spoiler] means visible, malformed visibility means skip. *)
let with_visibility parent node render =
  match Wire.field "spoiler" node with
  | Some (`Bool true) -> render Covered
  | Some (`Bool false) -> render parent
  | None when absent "spoiler" node -> render parent
  | Some _ | None -> []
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
  | Unread_component
  | Covered_file of string
  | Upload of
      { id : string
      ; description : string option
      ; media : Yojson.Safe.t
      ; file : Yojson.Safe.t option }

let unsupported parts =
  match List.fold_left (fun count -> function
    | Unread_component -> count + 1
    | Paragraph _ | Upload _ | Covered_file _ -> count) 0 parts with
  | 0 -> []
  | n -> [ Printf.sprintf "[지원하지 않는 Discord 구성 요소 %d개를 생략했습니다]" n ]
;;

let paragraphs lines = List.map (fun line -> Paragraph line) lines

let alt visibility node =
  sub "media" (fun media ->
    match visibility, Wire.optional "attachment_id" media with
    | Covered, Some (Some id) -> [ Covered_file id ]
    | Exposed, Some (Some id) ->
      [ Upload { id; description = Wire.string "description" node; media; file = None } ]
    | Exposed, Some None -> paragraphs (text "description" node)
    | Covered, Some None | (Covered | Exposed), None -> []) node
;;

let heading key node =
  List.map (fun title -> "#### " ^ Markdown.escape_cell title) (text key node)
;;

(* Limit traversal to the same layout paths the sender can construct.
   Neither a choice label nor a link is text authored as a message. *)
let rec component parent slot node =
  let open Connector_laws in
  let kind = Discord_components.kind node in
  if kind = Unsupported then
    (* Modal inputs and labels never supply a message body. Neither an
       unfamiliar component nor its children can supply trusted fields. *)
    (match int "type" node with
     | Some (4 | 18 | 19 | 21 | 22 | 23) -> []
     | Some n when n > 0 ->
       with_visibility parent node (function Exposed -> [ Unread_component ] | Covered -> [])
     | Some _ | None -> [])
  else if not (can_place slot kind) then []
  else with_visibility parent node @@ fun visibility ->
    let children slot parent =
      List.concat_map (component visibility slot) (items "components" parent)
    in
    match kind with
    | Text_display ->
      (match visibility with Exposed -> paragraphs (text "content" node) | Covered -> [])
    | Section_layout ->
      children In_section node @ sub "accessory" (component visibility As_accessory) node
    | Thumbnail -> alt visibility node
    | Media_gallery ->
      List.concat_map (fun item ->
        with_visibility visibility item (fun scope -> alt scope item)) (items "items" node)
    | File_display ->
      sub "file" (fun media ->
        List.map (fun id -> match visibility with
          | Covered -> Covered_file id
          | Exposed -> Upload { id; description = None; file = Some node; media })
          (text "attachment_id" media)) node
    | Collapsible ->
      List.concat_map (fun item ->
        let label = match visibility with
          | Covered -> []
          | Exposed -> paragraphs (heading "label" item @ text "description" item)
        in
        label @ children In_fold item) (items "items" node)
    | Container -> children In_container node
    | Action_row | Separator | Link_button | Link_item | Overflow
    | Callback | Unsupported -> []
;;

let embed node =
  (* Even a rich embed can be a link preview. Its type tells us what to
     display, never who wrote it. *)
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
  let open Option.Syntax in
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
    let open Option.Syntax in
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
module Ids = Set.Make (String)

let covered_ids listed = Ids.of_list (List.filter_map Attachment.covered_id listed)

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
  let covered = covered_ids listed in
  let listed = List.fold_left index By_id.empty listed in
  let add (order, sources) = function
    | Paragraph _ | Unread_component | Covered_file _ -> order, sources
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
    | Unread_component | Covered_file _ -> None
    | Upload { id; description; _ } ->
      if Option.is_some (find id) || not (By_id.mem id listed) then description else None
  in
  let unread ids = function
    | Covered_file id when Option.is_none (find id) -> Ids.add id ids
    | Upload { id; _ } when Ids.mem id covered -> Ids.add id ids
    | Paragraph _ | Unread_component | Covered_file _ | Upload _ -> ids
  in
  List.filter_map line parts, List.filter_map find (List.rev order),
  List.fold_left unread Ids.empty parts, unsupported parts
;;

(* A covered file is never read. Its reader learns that one is there, so a
   message that is only such a file is not an empty one. *)
let covered ids =
  match Ids.cardinal ids with
  | 0 -> []
  | n -> [ Printf.sprintf "[스포일러로 가린 파일 %d개는 읽지 않았습니다]" n ]
;;

let read_parts message =
  let listed = items "attachments" message in
  let body, attachments, unread, notices =
    match flags message with
    | Some n when n land components_v2 <> 0 ->
      let parts = List.concat_map (component Exposed At_root) (items "components" message) in
      component_files ~channel_id:(Wire.string "channel_id" message) ~listed parts
    | Some _ ->
      let unread = covered_ids listed in
      let visible_file node =
        let open Option.Syntax in
        let* file = Attachment.listed node in
        if Ids.mem (Attachment.metadata file).ia_id unread then None else Some file
      in
      List.concat_map embed (items "embeds" message) @ sub "poll" poll message,
      List.filter_map visible_file listed, unread, []
    | None -> [], [], Ids.empty, []
  in
  body @ List.filter_map Attachment.description attachments, attachments, covered unread @ notices
;;

let read message =
  let display, attachments, notes = read_parts message in
  (match notes with [] -> display | _ :: _ -> display @ notes), attachments
;;

let read_quote message =
  let display, attachments, notes = read_parts message in
  (* A forwarded snapshot omits the original author. Do not descend into
     the snapshot or use its messages, mentions or attachment references. *)
  let omitted key notice =
    match items key message with [] -> [] | _ :: _ -> [ notice ]
  in
  let notes =
    notes
    @ omitted "sticker_items" "[stickers omitted]"
    @ omitted "message_snapshots" "[forwarded messages omitted]"
  in
  display, attachments, notes
;;

(* Emit only visible fields. Passing the API object through would also
   hand the model control values, covered uploads, and expiring CDN URLs,
   including inside quotes and message snapshots. *)
let scalar_fields keys node =
  List.filter_map (fun key ->
    match Wire.field key node with
    | Some ((`String _ | `Int _ | `Bool _) as value) -> Some (key, value)
    | Some _ | None -> None) keys
;;

let object_field key project item =
  match Wire.field key item with
  | Some (`Assoc _ as node) -> [key, project node]
  | Some _ | None -> []
;;

let array_field key project item =
  match Wire.items key item with
  | Some items -> [key, `List (List.map project items)]
  | None -> []
;;

let person node = `Assoc (scalar_fields ["id"; "username"; "global_name"; "bot"] node)

let reaction node =
  `Assoc (scalar_fields ["count"; "me"] node
    @ object_field "emoji" (fun emoji ->
        `Assoc (scalar_fields ["id"; "name"; "animated"] emoji)) node)
;;

let file_metadata file =
  let meta = Attachment.metadata file in
  `Assoc (["id", `String meta.ia_id; "filename", `String meta.ia_filename]
    @ Option.fold ~none:[] ~some:(fun n -> ["size", `Int n]) meta.ia_size
    @ Option.fold ~none:[] ~some:(fun mime -> ["content_type", `String mime]) meta.ia_content_type)
;;

let rec history message =
  let display, files, notices = read_quote message in
  let content = Option.value (Wire.string "content" message) ~default:"" in
  let roles =
    match Wire.items "mention_roles" message with
    | Some values ->
      ["mention_roles", `List (List.filter (function `String _ -> true | _ -> false) values)]
    | None -> []
  in
  `Assoc
    (scalar_fields ["id"; "channel_id"; "guild_id"; "timestamp"; "edited_timestamp";
                    "type"; "flags"; "webhook_id"; "pinned"; "mention_everyone"] message
     @ object_field "author" person message
     @ ["content", `String (append ~content display)
       ; "attachments", `List (List.map file_metadata files)]
     @ (match notices with [] -> [] | _ :: _ ->
          ["notices", `List (List.map (fun text -> `String text) notices)])
     @ array_field "mentions" person message @ roles
     @ array_field "reactions" reaction message
     @ object_field "thread" (fun thread -> `Assoc (scalar_fields ["id"; "name"] thread)) message
     @ object_field "message_reference" (fun reference ->
         `Assoc (scalar_fields ["channel_id"; "guild_id"; "message_id"; "type"] reference)) message
     @ object_field "referenced_message" history message)
;;
