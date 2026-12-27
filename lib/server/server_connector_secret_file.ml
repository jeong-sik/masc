type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

let write_error_to_string = function
  | Write_before_rename detail | Write_after_rename detail -> detail
;;

let ensure_folder dir =
  try
    Fs_compat.mkdir_p (Filename.dirname dir);
    Eio_guard.run_in_systhread ~label:"connector-credentials-mkdir" (fun () ->
      (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let st = Unix.lstat dir in
      if st.Unix.st_kind <> Unix.S_DIR
      then Error ("connector credentials path is not a directory: " ^ dir)
      else (
        Unix.chmod dir 0o700;
        Ok ()))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, fn, _) ->
    Error
      (Printf.sprintf
         "cannot prepare connector credentials directory (%s): %s"
         fn
         (Unix.error_message err))
  | Sys_error detail ->
    Error ("cannot prepare connector credentials directory: " ^ detail)
;;

let write ~path content =
  match ensure_folder (Filename.dirname path) with
  | Error detail -> Error (Write_before_rename detail)
  | Ok () ->
    (match
       Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
         Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
         output_string oc content;
         flush oc)
     with
     | Ok () -> Ok ()
     | Error failure ->
       (match failure.exception_ with
        | Eio.Cancel.Cancelled _ ->
          Printexc.raise_with_backtrace failure.exception_ failure.backtrace
        | _ ->
          let detail = Fs_compat.atomic_replace_failure_to_string failure in
          (match failure.stage with
           | Fs_compat.Before_rename -> Error (Write_before_rename detail)
           | Fs_compat.After_rename -> Error (Write_after_rename detail))))
;;

let sync_folder dir =
  try
    let fd = Unix.openfile dir [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () -> try Unix.fsync fd with Unix.Unix_error _ -> ())
  with
  | Unix.Unix_error _ -> ()
;;
