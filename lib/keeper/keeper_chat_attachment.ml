let of_meta ~name (meta : Attachment_store.meta) : Keeper_chat_types.attachment =
  let name =
    match name with
    | Some provided -> Option.value (Attachment_store.sanitize_filename provided) ~default:meta.id
    | None -> Option.value meta.filename ~default:meta.id
  in
  { id = meta.id
  ; att_type = meta.kind
  ; name
  ; size = meta.bytes
  ; mime_type = meta.mime_type
  ; data = Attachment_store.url_of_id meta.id
  ; width = meta.width
  ; height = meta.height }

let read_diagnostic = function
  | Attachment_store.Invalid_id _ -> "invalid attachment ID"
  | Corrupt_metadata { id; _ } -> "corrupt metadata for " ^ id
  | Integrity_mismatch { id; _ } -> "integrity mismatch for " ^ id
  | Read_failed detail -> Keeper_request_failure.sanitize_person_text detail
;;

let restore ~store ~keeper (saved : Keeper_chat_types.attachment) =
  let open Result.Syntax in
  let read_error summary error =
    Log.Keeper.warn ~keeper_name:keeper "attachment replay: %s (%s)" summary
      (read_diagnostic error);
    summary
  in
  let* readable =
    Attachment_store.can_keeper_read store ~keeper ~id_or_sha256:saved.id
    |> Result.map_error (read_error "The accepted attachment cannot be read")
  in
  if not readable then Error "The accepted attachment is no longer available"
  else
    let* meta =
      Attachment_store.get_meta store ~id:saved.id
      |> Result.map_error (read_error "The accepted attachment metadata cannot be read")
    in
    match meta with
    | Some meta when meta.kind = saved.att_type && String.equal meta.mime_type saved.mime_type
                     && meta.bytes = saved.size && String.equal meta.id saved.id ->
      Ok (of_meta ~name:(Some saved.name) meta)
    | Some _ -> Error "The accepted attachment no longer matches its stored metadata"
    | None -> Error "The accepted attachment is missing"
