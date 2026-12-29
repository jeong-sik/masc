type access =
  | Visible
  | Check_file_info
  | Unknown_access of string
  | Malformed_access

type creator =
  | User of { user_id : string; team_id : string option }
  | Bot of string

type t =
  { if_id : string
  ; if_creator : creator option
  ; if_name : string option
  ; if_mimetype : string option
  ; if_size : int option
  ; if_permalink : string option
  ; if_access : access option
  ; if_url_private : string option
  ; if_url_private_download : string option
  ; if_preview_url : string option
  }

let access_of_string = function
  | "visible" -> Visible
  | "check_file_info" -> Check_file_info
  | other -> Unknown_access other
;;

let access item =
  (* A broken optional value cannot erase the handle we need for
     files.info. Distinguish an omitted value from an ambiguous one. *)
  match item with
  | `Assoc fields when not (List.mem_assoc "file_access" fields) -> None
  | _ ->
    Some (match Connector_choice.Wire.string "file_access" item with
      | Some field -> access_of_string field
      | None -> Malformed_access)
;;

let access_permits_read file =
  match file.if_access with
  | None | Some Visible -> true
  | Some (Check_file_info | Unknown_access _ | Malformed_access) -> false
;;

let display_json ?fallback file : Yojson.Safe.t =
  let value get =
    match get file with
    | Some _ as current -> current
    | None -> Option.bind fallback get
  in
  let text key get =
    match value get with None -> [] | Some field -> [key, `String field]
  in
  `Assoc
    ([ "id", `String file.if_id ]
     @ text "name" (fun f -> f.if_name)
     @ text "mimetype" (fun f -> f.if_mimetype)
     @ match value (fun f -> f.if_size) with
       | Some bytes -> [ "size", `Int bytes ]
       | None -> [])
;;

let string_field key item =
  match Json_util.assoc_member_opt key item with
  | Some (`String value) -> Some value
  | Some _ | None -> None
;;

let non_blank_string_field key item =
  match string_field key item with
  | Some value when String.trim value <> "" -> Some value
  | Some _ | None -> None
;;

(* Slack's thumbnail fields, largest first: [thumb_N] is at most N pixels on
   its longest side. *)
let preview_fields = [ "thumb_1024"; "thumb_960"; "thumb_720"; "thumb_480"; "thumb_360" ]

let valid_id id =
  String.length id > 0
  && String.for_all (function '-' | '_' -> true | c -> Char.Ascii.is_alphanum c) id
;;

let creator item =
  let open Option.Syntax in
  let field key = Connector_choice.Wire.optional key item in
  let* bot = field "bot_id" in
  let* bot_user = field "bot_user_id" in
  match bot, bot_user with
  | Some id, (None | Some _) | None, Some id -> Some (Bot id)
  | None, None ->
    let* user_id = Connector_choice.Wire.string "user" item in
    let* team_id = field "user_team" in
    Some (User { user_id; team_id })
;;

let decode item =
  let open Option.Syntax in
  let* if_id = Connector_choice.Wire.string "id" item in
  if not (valid_id if_id) then None
  else Some
       { if_id
       ; if_creator = creator item
       ; if_name = Option.bind (string_field "name" item) Connector_file_metadata.display_name
       ; if_mimetype = non_blank_string_field "mimetype" item
       ; if_size =
           (match Json_util.assoc_member_opt "size" item with
            | Some (`Int bytes) when bytes >= 0 -> Some bytes
            | Some _ | None -> None)
       ; if_permalink = string_field "permalink" item
       ; if_access = access item
       ; if_url_private = non_blank_string_field "url_private" item
       ; if_url_private_download = non_blank_string_field "url_private_download" item
       ; if_preview_url =
           List.find_map (fun key -> non_blank_string_field key item) preview_fields
       }
;;

type image_source = Public of string | Hosted_id of string | Hosted_url

let image_source item =
  let module Wire = Connector_choice.Wire in
  let absent key = function `Assoc fields -> not (List.mem_assoc key fields) | _ -> false in
  if Wire.string "type" item <> Some "image" then None
  else if absent "slack_file" item then Option.map (fun url -> Public url) (Wire.string "image_url" item)
  else if not (absent "image_url" item) then None
  else
    let open Option.Syntax in
    let* file = Wire.field "slack_file" item in
    match Wire.string "id" file, Wire.string "url" file with
    | Some id, None when valid_id id && absent "url" file -> Some (Hosted_id id)
    | None, Some _ when absent "id" file -> Some Hosted_url
    | (Some _ | None), (Some _ | None) -> None
;;

let of_image item =
  (* A composition object names a file. Only the API's file object may
     supply its name, content type, size or authenticated download URL. *)
  match image_source item with
  | Some (Hosted_id id) -> decode (`Assoc ["id", `String id])
  | Some (Public _ | Hosted_url) | None -> None
;;

let download_url file =
  match file.if_url_private_download with
  | Some _ as url -> url
  | None -> file.if_url_private
;;
