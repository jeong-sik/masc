type access =
  | Visible
  | Check_file_info
  | Unknown_access of string

type t =
  { if_id : string
  ; if_creator : (string * string option) option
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

let decode item =
  let open Option.Syntax in
  let* if_id = Connector_choice.Wire.string "id" item in
  if not (valid_id if_id) then None
  else Some
       { if_id
       ; if_creator =
           Option.map (fun id -> id, Connector_choice.Wire.string "user_team" item)
             (Connector_choice.Wire.string "user" item)
       ; if_name = Option.bind (string_field "name" item) Connector_file_metadata.display_name
       ; if_mimetype = non_blank_string_field "mimetype" item
       ; if_size =
           (match Json_util.assoc_member_opt "size" item with
            | Some (`Int bytes) when bytes >= 0 -> Some bytes
            | Some _ | None -> None)
       ; if_permalink = string_field "permalink" item
       ; if_access = Option.map access_of_string (string_field "file_access" item)
       ; if_url_private = non_blank_string_field "url_private" item
       ; if_url_private_download = non_blank_string_field "url_private_download" item
       ; if_preview_url =
           List.find_map (fun key -> non_blank_string_field key item) preview_fields
       }
;;

let of_image item =
  let module Wire = Connector_choice.Wire in
  let absent key = function `Assoc fields -> not (List.mem_assoc key fields) | _ -> false in
  let open Option.Syntax in
  let* () =
    if Wire.string "type" item = Some "image" && absent "image_url" item
    then Some () else None
  in
  let* file = Wire.field "slack_file" item in
  let* id = Wire.string "id" file in
  (* A composition object names a file. Only the API's file object may
     supply its name, content type, size or authenticated download URL. *)
  if absent "url" file then decode (`Assoc ["id", `String id]) else None
;;

let download_url file =
  match file.if_url_private_download with
  | Some _ as url -> url
  | None -> file.if_url_private
;;
