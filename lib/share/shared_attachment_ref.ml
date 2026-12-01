(* The attachments list of a shared record. See shared_attachment_ref.mli. *)

let int_or_null = function
  | Some value -> `Int value
  | None -> `Null
;;

(* The filename is cut to its basename again, as the bytes route does for the
   name in content-disposition. *)
let filename_or_null filename =
  match Option.bind filename Attachment_store.sanitize_filename with
  | Some name -> `String name
  | None -> `Null
;;

let columns (meta : Attachment_store.meta) : Yojson.Safe.t =
  `Assoc
    [ "id", `String meta.id
    ; "url", `String (Attachment_store.url_of_id meta.id)
    ; "mime_type", `String meta.mime_type
    ; "kind", `String (Attachment_store.media_kind_to_string meta.kind)
    ; "bytes", `Int meta.bytes
    ; "width", int_or_null meta.width
    ; "height", int_or_null meta.height
    ; "filename", filename_or_null meta.filename
    ]
;;

(* The id is compared again here, so a lookup that answers with another
   attachment cannot put its columns into a record. *)
let entry ~attachment_meta id =
  match attachment_meta id with
  | Some ({ Attachment_store.retention = Attachment_store.Durable; _ } as meta)
    when String.equal meta.id id -> Some (columns meta)
  | Some { Attachment_store.retention = Attachment_store.Durable; _ }
  | Some { Attachment_store.retention = Attachment_store.Ephemeral _; _ }
  | None -> None
;;

let to_yojson ~attachment_meta ids : Yojson.Safe.t =
  `List (List.filter_map (entry ~attachment_meta) ids)
;;
