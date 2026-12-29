let of_meta ~name (meta : Attachment_store.meta) : Keeper_chat_types.attachment =
  let name =
    match name with
    | Some provided -> Option.value (Attachment_store.sanitize_filename provided) ~default:meta.id
    | None -> Option.value meta.filename ~default:meta.id
  in
  { id = meta.id
  ; att_type = Attachment_store.media_kind_of_content meta.content
  ; name
  ; size = meta.bytes
  ; mime_type = Attachment_store.mime_type_of_content meta.content
  ; data = Attachment_store.url_of_id meta.id
  ; width = meta.width
  ; height = meta.height }

let visible_fields ~include_handle (att : Keeper_chat_types.attachment) =
  let handle =
    if include_handle && Result.is_ok (Attachment_store.parse_id att.id)
    then ["attachment_id", `String att.id] else []
  in
  let name =
    match Connector_file_metadata.display_name att.name with
    | Some name when name <> att.id -> ["name", `String name]
    | Some _ | None -> []
  in
  handle @ name @ [ "kind", `String (Attachment_store.media_kind_to_string att.att_type)
                  ; "mimetype", `String att.mime_type; "size", `Int att.size ]
;;

let stored_sha256 (att : Keeper_chat_types.attachment) =
  match Attachment_store.sha256_of_reference att.id with
  | Some _ as sha256 -> sha256
  | None -> Attachment_store.sha256_of_reference att.data

let read_diagnostic = function
  | Attachment_store.Corrupt_metadata { id; _ } -> "corrupt metadata for " ^ id
  | Integrity_mismatch { id; _ } -> "integrity mismatch for " ^ id
  | Read_failed detail -> Keeper_request_failure.sanitize_person_text detail
;;

let verified_meta ~store ~keeper ~sha256 (saved : Keeper_chat_types.attachment) =
  let open Result.Syntax in
  let read_error summary error =
    Log.Keeper.warn ~keeper_name:keeper "attachment replay: %s (%s)" summary
      (read_diagnostic error);
    summary
  in
  let* readable =
    Attachment_store.can_keeper_read store ~keeper ~sha256
    |> Result.map_error (read_error "The accepted attachment cannot be read")
  in
  if not readable then Error "The accepted attachment is no longer available"
  else
    let* meta =
      Attachment_store.get_meta_by_sha256 store ~sha256
      |> Result.map_error (read_error "The accepted attachment metadata cannot be read")
    in
    match meta with
    | Some meta
      when Attachment_store.media_kind_of_content meta.content = saved.att_type
           && String.equal (Attachment_store.mime_type_of_content meta.content) saved.mime_type
           && meta.bytes = saved.size ->
      Ok meta
    | Some _ -> Error "The accepted attachment no longer matches its stored metadata"
    | None -> Error "The accepted attachment is missing"
;;

let restore ~store ~keeper ~sha256 (saved : Keeper_chat_types.attachment) =
  verified_meta ~store ~keeper ~sha256 saved
  |> Result.map (of_meta ~name:(Some saved.name))
;;
