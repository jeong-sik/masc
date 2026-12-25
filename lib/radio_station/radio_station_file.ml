let others_may_write = 0o022

let read path ~most =
  let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  match
    Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
      ~ownership_root:(Filename.dirname path) path
  with
  | Error reason -> Error (Fs_compat.owned_regular_file_read_error_to_string reason)
  | Ok None -> Ok None
  | Ok (Some (file : Fs_compat.owned_regular_file_contents)) ->
    if file.snapshot.permissions land others_may_write <> 0 then Error (path ^ " can be written by others")
    else if String.length file.content > most then Error (Printf.sprintf "%s is larger than %d bytes" path most)
    else Ok (Some file.content)
