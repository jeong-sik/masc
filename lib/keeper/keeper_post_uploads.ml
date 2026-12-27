module Store = Attachment_store

type entry =
  { sha256 : Agent_core_sha256.t
  ; filename : string
  ; content : Store.content
  ; bytes : int }

type t = Positional | Approved of entry list

let positional = Positional
let field = "upload_metadata"

let discord_ids = function
  | Keeper_surface_post.Files (first, rest) -> first :: rest
  | Text_only | Voice_message _ -> []

let slack_ids = function
  | Keeper_surface_post.Slack_files (first, rest) -> first :: rest
  | Slack_text_only -> []

let capture ~base_path ~redact = function
  | [] -> Ok Positional
  | files ->
    let store = Store.create ~base_path in
    let rec collect index acc = function
      | [] -> Ok (Approved (List.rev acc))
      | sha256 :: rest ->
        let id = Store.id_of_sha256 sha256 in
        match Store.get_meta_by_sha256 store ~sha256 with
        | Error detail -> Error (Store.get_error_to_string detail)
        | Ok None -> Error ("missing attachment " ^ id)
        | Ok (Some meta) when meta.bytes <= 0 -> Error ("empty attachment " ^ id)
        | Ok (Some meta) ->
          let filename =
            Keeper_upload_name.resolve ~redact ~index
              ~mime_type:(Store.mime_type_of_content meta.content) meta.filename
          in
          let entry = { sha256; filename; content = meta.content; bytes = meta.bytes } in
          collect (index + 1) (entry :: acc) rest
    in
    collect 1 [] files
;;

let fields = function
  | Positional -> []
  | Approved entries ->
    let encode { sha256; filename; content; bytes } =
      `Assoc [ "id", `String (Store.id_of_sha256 sha256); "filename", `String filename
             ; "mime_type", `String (Store.mime_type_of_content content); "bytes", `Int bytes ]
    in
    [ field, `List (List.map encode entries) ]
;;

let decode ~ids fields =
  let error = Error "approved upload metadata does not match the attachments" in
  let rec collect acc ids items =
    match ids, items with
    | [], [] -> Ok (Approved (List.rev acc))
    | sha256 :: ids, `Assoc attrs :: items ->
      (match List.sort (fun (a, _) (b, _) -> String.compare a b) attrs with
       | [ "bytes", `Int bytes; "filename", `String filename; "id", `String saved_id
         ; "mime_type", `String mime_type ]
         when String.equal (Store.id_of_sha256 sha256) saved_id && bytes > 0
              && Store.sanitize_filename filename = Some filename ->
         (match Store.content_of_mime_type mime_type with
          | Some content -> collect ({ sha256; filename; content; bytes } :: acc) ids items
          | None -> error)
       | _ -> error)
    | _ -> error
  in
  match List.filter (fun (key, _) -> String.equal key field) fields with
  | [] -> Ok Positional
  | [ _, `List entries ] when ids <> [] -> collect [] ids entries
  | _ -> error
;;

let filename plan ~index (meta : Store.meta) =
  if index < 1 then Error "invalid attachment position"
  else
    match plan with
    | Positional ->
      Ok (Keeper_upload_name.positional ~index (Store.mime_type_of_content meta.content))
    | Approved entries ->
      match List.nth_opt entries (index - 1) with
      | Some entry when Agent_core_sha256.equal meta.sha256 entry.sha256
                        && meta.bytes = entry.bytes
                        && meta.content = entry.content -> Ok entry.filename
      | Some _ | None -> Error "attachment attributes changed after approval"
;;

type upload = { filename : string; mime_type : string; bytes : string }

let load plan ~index store ~sha256 =
  let open Result.Syntax in
  let id = Store.id_of_sha256 sha256 in
  let require = function
    | Error detail ->
      Error (Printf.sprintf "attachment %s: %s" id (Store.get_error_to_string detail))
    | Ok None -> Error (Printf.sprintf "attachment %s is not in the attachment store" id)
    | Ok (Some value) -> Ok value
  in
  let* meta = require (Store.get_meta_by_sha256 store ~sha256) in
  let* filename = filename plan ~index meta in
  let* bytes = require (Store.get_bytes_by_sha256 store ~sha256) in
  if String.length bytes <> meta.bytes then
    Error (Printf.sprintf "attachment %s length differs from its metadata" id)
  else if meta.bytes = 0 then Error (Printf.sprintf "attachment %s is empty" id)
  else Ok { filename; mime_type = Store.mime_type_of_content meta.content; bytes }
;;
