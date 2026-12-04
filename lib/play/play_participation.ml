type t = Connected | Departed

(* The file key is the seat name, never a token: a renewed invite keeps its
   player name, so its departure record still applies. *)
let path_for_name ~base_path name =
  Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "play")
    ("participation-" ^ Common.safe_filename name ^ ".state")

let read_for_seat ~transaction:(_ : Auth.credential_transaction) ~base_path ~name =
  Eio_guard.run_in_systhread ~label:"play-participation-read" (fun () ->
    let file = path_for_name ~base_path name in
    try
      let stat = Unix.lstat file in
      if stat.Unix.st_kind <> Unix.S_REG then Error "play participation is not a regular file"
      else match In_channel.with_open_bin file In_channel.input_all with
        | "connected\n" -> Ok Connected
        | "departed\n" -> Ok Departed
        | _ -> Error "play participation is malformed"
    with
    | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Connected
    | (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn))

let write_for_seat ~transaction:(_ : Auth.credential_transaction) ~base_path ~name state =
  let result = Eio_guard.run_in_systhread ~label:"play-participation-write" (fun () ->
    let file = path_for_name ~base_path name in
    try
      Fs_compat.mkdir_p (Filename.dirname file);
      Fs_compat.save_file_atomic_strict file
        (match state with Connected -> "connected\n" | Departed -> "departed\n")
    with (Unix.Unix_error _ | Sys_error _ | Eio.Io _) as exn -> Error (Printexc.to_string exn)) in
  Result.map (fun () -> Workspace_dataset_event.announce Workspace_dataset_event.Play_seats) result
