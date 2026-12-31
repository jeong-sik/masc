(* The rule of RFC a-secret-goes-only-where-its-reader-is for every place that
   holds a secret: outside the config root, and outside .masc/secrets, whose
   files are projected into Docker Keepers. *)
let place_error ~base_path path =
  let resolved = Exec_policy_paths.resolve_path path in
  [ "the config root", Config_dir_resolver.config_root_path_for_base_path ~base_path
  ; ( ".masc/secrets"
    , Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.secrets_dirname )
  ]
  |> List.find_opt (fun (_name, dir) ->
    Exec_policy_paths.is_within_dir ~dir:(Exec_policy_paths.resolve_path dir) resolved)
  |> Option.map (fun (name, _dir) ->
    Printf.sprintf "lies under %s, where no secret may be kept; move the file" name)
;;

(* The dashboard shows this to members, so it says what to put right and leaves
   out where the file is: the key names that. *)
let what_to_put_right { Fs_compat.failure; close_failure = _ } =
  match failure with
  | Fs_compat.Path_is_not_regular_file _ ->
    "names something other than a regular file; a symbolic link is refused"
  | Fs_compat.Ownership_boundary_rejected _ ->
    "lies in something other than a plain folder; a symbolic link is refused"
  | Fs_compat.Owned_path_owner_mismatch _ ->
    "or its folder belongs to another user than the one masc runs as"
  | Fs_compat.Owned_path_writable_by_others _ ->
    "or its folder may be written by other users; chmod go-w it"
  | Fs_compat.Filesystem_identity_changed _ -> "changed while it was read"
  | Fs_compat.Owned_file_operation_failed { cause = Unix.Unix_error (code, _, _); _ } ->
    "cannot be read: " ^ Unix.error_message code
  | Fs_compat.Owned_file_operation_failed { cause; _ } ->
    "cannot be read: " ^ Printexc.to_string cause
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
     | Error error -> refused (what_to_put_right error)
     | Ok None -> refused "names no file"
     | Ok (Some { Fs_compat.content; snapshot }) ->
       if snapshot.Fs_compat.permissions land 0o077 <> 0
       then refused "may be read by other users; chmod 600 it"
       else (
         match String.trim content with
         | "" -> refused "names an empty file"
         | secret -> Ok secret))
;;
