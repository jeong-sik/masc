module W = Connector_choice.Wire

type metadata =
  { ia_id : string
  ; ia_filename : string
  ; ia_size : int option
  ; ia_content_type : string option }

type extent = Exact of int | Within_budget
type source = Listed of string option | Component
type t =
  { meta : metadata
  ; signed_url : string
  ; source : source }

let display_name t = Connector_file_metadata.display_name t.meta.ia_filename

let metadata t =
  match display_name t with
  | Some _ -> t.meta
  | None -> { t.meta with ia_filename = t.meta.ia_id }
;;
let description t = match t.source with Listed caption -> caption | Component -> None
open Option.Syntax

let merge_references left right =
  let combine equal a b =
    match a, b with
    | Some x, Some y when not (equal x y) -> None
    | Some _, _ -> Some a
    | None, _ -> Some b
  in
  let a = left.meta and b = right.meta in
  if left.source <> right.source || not (String.equal a.ia_id b.ia_id)
     || not (String.equal a.ia_filename b.ia_filename)
  then None
  else
    let* ia_size = combine Int.equal a.ia_size b.ia_size in
    let* ia_content_type = combine String.equal a.ia_content_type b.ia_content_type in
    Some { left with meta = { a with ia_size; ia_content_type } }
;;

(* A media item can be an external resource. Its attachment ID, channel
   and the path on Discord's CDN must agree before it can name a file. *)
let filename ~channel_id ~attachment_id url =
  let uri = Uri.of_string url in
  if String.for_all (fun c -> Char.code c > 32 && Char.code c <> 127) url
     && Uri.scheme uri = Some "https"
     && Uri.host uri = Some "cdn.discordapp.com"
     && (Uri.port uri = None || Uri.port uri = Some 443)
     && Uri.userinfo uri = None && Uri.fragment uri = None
  then match String.split_on_char '/' (Uri.path uri) with
    | [ ""; "attachments"; channel; id; name ]
      when String.equal channel channel_id && String.equal id attachment_id ->
      let name = Uri.pct_decode name in
      if String_util.is_valid_utf8 name then Connector_file_metadata.display_name name else None
    | _ -> None
  else None
;;

let download ~channel_id file =
  let* extent =
    match file.meta.ia_size, file.source with
    | Some n, _ -> Some (Exact n)
    | None, Component -> Some Within_budget
    | None, Listed _ -> None
  in
  let* _name = filename ~channel_id ~attachment_id:file.meta.ia_id file.signed_url in
  Some (file.signed_url, extent)
;;

let absent key = function
  | `Assoc fields -> not (List.mem_assoc key fields)
  | _ -> false
;;

let present_size node =
  match W.field "size" node with Some (`Int n) when n > 0 -> Some n | _ -> None
;;

(* Attachment flags are distinct from unfurled media flags. A thread
   grid thumbnail and a spoiler both stay out of the visible message. *)
let thumbnail = 1 lsl 1
let spoiler = 1 lsl 3

let flags node =
  match W.field "flags" node with
  | Some (`Int n) when n >= 0 -> Some n
  | None when absent "flags" node -> Some 0
  | Some _ | None -> None
;;

let covered_id node =
  match flags node with
  | Some n when n land (thumbnail lor spoiler) = spoiler -> W.string "id" node
  | Some _ | None -> None
;;

let listed node =
  let* n = flags node in
  let* () = if n land (thumbnail lor spoiler) = 0 then Some () else None in
  let* ia_id = W.string "id" node in
  let* ia_filename = W.string "filename" node in
  let* signed_url = W.string "url" node in
  let ia_size = present_size node in
  let ia_content_type = W.string "content_type" node in
  Some { meta = { ia_id; ia_filename; ia_size; ia_content_type }; signed_url;
         source = Listed (W.string "description" node) }
;;

let in_component ~channel_id ?file media =
  let* ia_id = W.string "attachment_id" media in
  let* signed_url = W.string "url" media in
  let* ia_filename = filename ~channel_id ~attachment_id:ia_id signed_url in
  let* ia_content_type = W.optional "content_type" media in
  (* The wire format of an unfurled item has no size. A File block
     can supply one outside the item. A present malformed length cannot
     opt into the unreported case. *)
  let* ia_size =
    match file with
    | None -> Some None
    | Some node when absent "size" node -> Some None
    | Some node -> Option.map Option.some (present_size node)
  in
  Some { meta = { ia_id; ia_filename; ia_size; ia_content_type }; signed_url;
         source = Component }
;;
