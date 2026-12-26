let with_directory ~unavailable turn =
  (* macOS TMPDIR sits under the /var -> /private/var symlink. Give the
     client the real path, as verification does. *)
  match Runtime_process_folder.create ~purpose:"keeper-turn" |> Unix.realpath with
  | exception (Unix.Unix_error _ | Sys_error _) -> Error unavailable
  | private_dir ->
    Eio.Switch.run (fun sw ->
      Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_dir);
      turn private_dir)
;;
