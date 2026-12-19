type access =
  | Visible
  | Check_file_info
  | Unknown_access of string

type t =
  { if_id : string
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

let decode item =
  Option.map
    (fun if_id ->
       { if_id
       ; if_name =
           (match string_field "name" item with
            | Some "" | None -> None
            | Some name -> Some name)
       ; if_mimetype = string_field "mimetype" item
       ; if_size =
           (match Json_util.assoc_member_opt "size" item with
            | Some (`Int bytes) -> Some bytes
            | Some _ | None -> None)
       ; if_permalink = string_field "permalink" item
       ; if_access = Option.map access_of_string (string_field "file_access" item)
       ; if_url_private = non_blank_string_field "url_private" item
       ; if_url_private_download = non_blank_string_field "url_private_download" item
       ; if_preview_url =
           List.find_map (fun key -> non_blank_string_field key item) preview_fields
       })
    (string_field "id" item)
;;

let download_url file =
  match file.if_url_private_download with
  | Some _ as url -> url
  | None -> file.if_url_private
;;
