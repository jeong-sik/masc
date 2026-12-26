type reference = Media_ref_scan.reference =
  | Attachment of Agent_core_sha256.t
  | Media_alias of Agent_core_sha256.t

let sha256 = Media_ref_scan.reference_sha256

let resolve_path ~base_path reference =
  let store = Attachment_store.create ~base_path in
  match Attachment_store.get_meta_by_sha256 store ~sha256:(sha256 reference) with
  | Ok (Some meta) -> Ok (Some (Attachment_store.url_of_id meta.id))
  | Ok None -> Ok None
  | Error error -> Error (Attachment_store.get_error_to_string error)
;;

let exists ~base_path reference =
  resolve_path ~base_path reference |> Result.map Option.is_some
;;

let digests = Media_ref_scan.reference_digests

let is_known_missing ~base_path reference =
  match exists ~base_path reference with
  | Ok false -> true
  | Ok true | Error _ -> false
;;

let check_references ~base_path references =
  let missing = List.filter (is_known_missing ~base_path) references in
  digests references, digests missing
;;

let known_missing ~base_path =
  List.filter (fun sha256 -> is_known_missing ~base_path (Media_alias sha256))
;;
