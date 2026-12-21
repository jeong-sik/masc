module W = Connector_choice.Wire

type metadata =
  { ia_id : string
  ; ia_filename : string
  ; ia_size : int option
  ; ia_content_type : string option }

type extent = Exact of int | Within_budget
type t =
  { meta : metadata
  ; signed_url : string
  ; extent : extent option
  ; caption : string option }

let metadata t = t.meta
let description t = t.caption
let ( let* ) = Option.bind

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
      if String.trim name <> "" && name <> "." && name <> ".."
         && String_util.is_valid_utf8 name
         && not (String.exists (fun c -> c < ' ' || c = '\127' || c = '/' || c = '\\') name)
      then Some name else None
    | _ -> None
  else None
;;

let download ~channel_id file =
  let* extent = file.extent in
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

let listed node =
  (* Attachment flags are distinct from unfurled media flags. A thread
     grid thumbnail and a spoiler both stay out of the visible message. *)
  let thumbnail = 1 lsl 1 and spoiler = 1 lsl 3 in
  let* () =
    match W.field "flags" node with
    | Some (`Int n) when n >= 0 && n land (thumbnail lor spoiler) = 0 -> Some ()
    | None when absent "flags" node -> Some ()
    | _ -> None
  in
  let* ia_id = W.string "id" node in
  let* ia_filename = W.string "filename" node in
  let* signed_url = W.string "url" node in
  let ia_size = present_size node in
  let ia_content_type = W.string "content_type" node in
  Some { meta = { ia_id; ia_filename; ia_size; ia_content_type }; signed_url;
         extent = Option.map (fun n -> Exact n) ia_size; caption = W.string "description" node }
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
  let extent = Option.fold ~none:Within_budget ~some:(fun n -> Exact n) ia_size in
  Some { meta = { ia_id; ia_filename; ia_size; ia_content_type }; signed_url;
         extent = Some extent; caption = None }
;;
