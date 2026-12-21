module Store = Attachment_store

type entry =
  { id : string
  ; filename : string
  ; mime_type : string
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

let positional_name ~index mime_type =
  let extension = Store.mime_of_string mime_type
    |> Option.fold ~none:".bin" ~some:Store.extension_of_mime in
  Printf.sprintf "file-%d%s" index extension
;;

let capture ~base_path ~redact = function
  | [] -> Ok Positional
  | ids ->
    let store = Store.create ~base_path in
    let rec collect index acc = function
      | [] -> Ok (Approved (List.rev acc))
      | id :: rest ->
        match Store.get_meta store ~id with
        | Error detail -> Error (Store.get_error_to_string detail)
        | Ok None -> Error ("missing attachment " ^ id)
        | Ok (Some meta) when meta.bytes <= 0 -> Error ("empty attachment " ^ id)
        | Ok (Some meta) when not (Store.is_canonical_mime meta.mime_type) ->
          Error ("invalid stored MIME type for attachment " ^ id)
        | Ok (Some meta) ->
          let filename =
            match Option.bind meta.filename (fun name -> Store.sanitize_filename (redact name)) with
            | Some name -> name
            | None -> positional_name ~index meta.mime_type
          in
          let entry = { id; filename; mime_type = meta.mime_type; bytes = meta.bytes } in
          collect (index + 1) (entry :: acc) rest
    in
    collect 1 [] ids
;;

let fields = function
  | Positional -> []
  | Approved entries ->
    let encode { id; filename; mime_type; bytes } =
      `Assoc [ "id", `String id; "filename", `String filename
             ; "mime_type", `String mime_type; "bytes", `Int bytes ]
    in
    [ field, `List (List.map encode entries) ]
;;

let decode ~ids fields =
  let error = Error "approved upload metadata does not match the attachments" in
  let rec collect acc ids items =
    match ids, items with
    | [], [] -> Ok (Approved (List.rev acc))
    | id :: ids, `Assoc attrs :: items ->
      (match List.sort (fun (a, _) (b, _) -> String.compare a b) attrs with
       | [ "bytes", `Int bytes; "filename", `String filename; "id", `String saved_id
         ; "mime_type", `String mime_type ]
         when String.equal id saved_id && bytes > 0
              && Store.sanitize_filename filename = Some filename
              && Store.is_canonical_mime mime_type ->
         collect ({ id; filename; mime_type; bytes } :: acc) ids items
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
    | Positional -> Ok (positional_name ~index meta.mime_type)
    | Approved entries ->
      match List.nth_opt entries (index - 1) with
      | Some entry when String.equal meta.id entry.id && meta.bytes = entry.bytes
                        && String.equal meta.mime_type entry.mime_type -> Ok entry.filename
      | Some _ | None -> Error "attachment attributes changed after approval"
;;

type upload = { filename : string; mime_type : string; bytes : string }

let load plan ~index store ~id =
  let open Result.Syntax in
  let require = function
    | Error detail ->
      Error (Printf.sprintf "attachment %s: %s" id (Store.get_error_to_string detail))
    | Ok None -> Error (Printf.sprintf "attachment %s is not in the attachment store" id)
    | Ok (Some value) -> Ok value
  in
  let* meta = require (Store.get_meta store ~id) in
  let* filename = filename plan ~index meta in
  let* bytes = require (Store.get_bytes store ~id) in
  if String.length bytes <> meta.bytes then
    Error (Printf.sprintf "attachment %s length differs from its metadata" id)
  else if meta.bytes = 0 then Error (Printf.sprintf "attachment %s is empty" id)
  else Ok { filename; mime_type = meta.mime_type; bytes }
;;
