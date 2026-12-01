type reference =
  | Attachment of string
  | Media_alias of string

let sha256 = function
  | Attachment sha256 | Media_alias sha256 -> sha256
;;

let resolve_path ~base_path reference =
  let sha256 = sha256 reference in
  let store = Attachment_store.create ~base_path in
  match Attachment_store.get_meta_by_sha256 store ~sha256 with
  | Ok (Some meta) -> Ok (Some (Attachment_store.url_of_id meta.id))
  | Ok None ->
    (match reference with
     | Attachment _ -> Ok None
     | Media_alias _ ->
       Ok
         (Keeper_chat_media_store.file_path_of_token ~base_dir:base_path ~token:sha256
          |> Option.map (fun _ -> Masc_network_defaults.media_path sha256)))
  | Error error -> Error (Attachment_store.get_error_to_string error)
;;

let exists ~base_path reference =
  resolve_path ~base_path reference |> Result.map Option.is_some
;;

let digests references =
  List.map sha256 references |> List.sort_uniq String.compare
;;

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
