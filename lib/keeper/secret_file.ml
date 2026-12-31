(* The rule of RFC a-secret-goes-only-where-its-reader-is for every place that
   holds a secret: outside the config root, and outside .masc/secrets, whose
   files are projected into Docker Keepers. *)
let place_error ~base_path path =
  let resolved = Exec_policy_paths.resolve_path path in
  [ Config_dir_resolver.config_root_path_for_base_path ~base_path
  ; Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.secrets_dirname
  ]
  |> List.find_opt (fun dir ->
    Exec_policy_paths.is_within_dir ~dir:(Exec_policy_paths.resolve_path dir) resolved)
  |> Option.map (Printf.sprintf "lies under %s, where no secret may be kept; move the file")
;;

let read ~base_path ~toml_key path =
  let refused reason = Error (Printf.sprintf "%s %s" toml_key reason) in
  match
    if Filename.is_relative path
    then Some "must be an absolute path"
    else place_error ~base_path path
  with
  | Some reason -> refused reason
  | None ->
    (match
       Fs_compat.load_owned_regular_file_with_snapshot
         ~owner_uid:(Unix.getuid ())
         ~ownership_root:(Filename.dirname path)
         path
     with
     | Error error ->
       refused ("cannot be read: " ^ Fs_compat.owned_regular_file_read_error_to_string error)
     | Ok None -> refused "names no file"
     | Ok (Some { Fs_compat.content; snapshot }) ->
       if snapshot.Fs_compat.permissions land 0o077 <> 0
       then refused "may be read by other users; chmod 600 it"
       else (
         match String.trim content with
         | "" -> refused "names an empty file"
         | secret -> Ok secret))
;;
