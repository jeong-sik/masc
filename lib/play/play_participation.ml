type t = Connected | Departed

type lock = Held

let play_dir ~base_path = Filename.concat (Common.masc_dir_from_base_path ~base_path) Masc_entry.(name Play)

(* One path spelling, so aliases of the base directory share the same
   in-process gate; POSIX record locks alone do not exclude own threads. *)
let lock_path ~base_path =
  Eio_guard.run_in_systhread ~label:"play-seat-lock-path" (fun () ->
    try
      let dir = play_dir ~base_path in
      Fs_compat.mkdir_p dir;
      Ok (Filename.concat (Unix.realpath dir) ".seats.lock")
    with (Unix.Unix_error _ | Sys_error _ | Eio.Io _) as exn -> Error (Printexc.to_string exn))

let with_lock ~base_path f =
  match lock_path ~base_path with
  | Error _ as error -> error
  | Ok lock_path ->
    (match File_lock_eio.with_durable_lock_observed ~lock_path (fun () -> f Held) with
     | File_lock_eio.Lock_not_acquired error ->
       Error (File_lock_eio.durable_lock_error_to_string error)
     | File_lock_eio.Body_completed { value; release_error } ->
       (match release_error with
        | None -> ()
        | Some error ->
          Log.Server.error "Play seat lock completed but its release failed: %s"
            (File_lock_eio.durable_lock_error_to_string error));
       Ok value)

(* The file key is the seat name, never a token: a renewed invite keeps its
   player name, so its departure record still applies. *)
let path_for_name ~base_path name =
  Filename.concat (play_dir ~base_path) ("participation-" ^ Common.safe_filename name ^ ".state")

let read_for_seat ~lock:(_ : lock) ~base_path ~name =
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

let write_for_seat ~lock:(_ : lock) ~base_path ~name state =
  let result = Eio_guard.run_in_systhread ~label:"play-participation-write" (fun () ->
    let file = path_for_name ~base_path name in
    try
      Fs_compat.mkdir_p (Filename.dirname file);
      Fs_compat.save_file_atomic_strict file
        (match state with Connected -> "connected\n" | Departed -> "departed\n")
    with (Unix.Unix_error _ | Sys_error _ | Eio.Io _) as exn -> Error (Printexc.to_string exn)) in
  Result.map (fun () -> Workspace_dataset_event.announce Workspace_dataset_event.Play_seats) result
