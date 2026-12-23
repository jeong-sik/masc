(** Result-based filesystem operations.

    Normalizes [Eio.Io], [Unix.Unix_error], [Sys_error], and [Failure]
    into [Error.Io (FileOpFailed ...)]. *)

open Result.Syntax

let io_error_of_exn ~op ~path = function
  | Eio.Io _ as exn ->
    Error (Error.Io (FileOpFailed { op; path; detail = Printexc.to_string exn }))
  | Unix.Unix_error _ as exn ->
    Error (Error.Io (FileOpFailed { op; path; detail = Printexc.to_string exn }))
  | Sys_error detail -> Error (Error.Io (FileOpFailed { op; path; detail }))
  | Failure msg -> Error (Error.Io (FileOpFailed { op; path; detail = msg }))
  | Yojson.Json_error msg ->
    Error (Error.Io (FileOpFailed { op; path; detail = "JSON error: " ^ msg }))
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> raise exn
;;

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all) with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> io_error_of_exn ~op:"read" ~path exn
;;

let ensure_dir_recursive ?(mode = 0o700) path =
  let op = "mkdir_p" in
  let file_error path detail = Error (Error.Io (FileOpFailed { op; path; detail })) in
  (* Use Unix.* here rather than Sys.* so mkdir failures retain structured errno
     values. The EEXIST -> stat check below is necessarily racy if another
     process replaces the path between the two syscalls; the result is still a
     best-effort diagnostic for local directory preparation. *)
  let ensure_existing_dir p =
    try
      match (Unix.stat p).st_kind with
      | Unix.S_DIR -> Ok ()
      | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> file_error p "path exists and is not a directory"
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> io_error_of_exn ~op ~path:p exn
  in
  let mkdir_once p =
    try
      Unix.mkdir p mode;
      Ok `Created
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | Unix.Unix_error (Unix.EEXIST, _, _) -> Ok `Already_exists
    | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok `Missing_parent
    | exn -> io_error_of_exn ~op ~path:p exn
  in
  let rec aux p =
    if String.equal p ""
    then file_error p "empty directory path"
    else (
      match mkdir_once p with
      | Error _ as err -> err
      | Ok `Created -> Ok ()
      | Ok `Already_exists -> ensure_existing_dir p
      | Ok `Missing_parent ->
        let parent = Filename.dirname p in
        if String.equal parent p
        then io_error_of_exn ~op ~path:p (Unix.Unix_error (Unix.ENOENT, op, p))
        else
          let* () = aux parent in
          (match mkdir_once p with
           | Error _ as err -> err
           | Ok `Created -> Ok ()
           | Ok `Already_exists -> ensure_existing_dir p
           | Ok `Missing_parent ->
             io_error_of_exn ~op ~path:p (Unix.Unix_error (Unix.ENOENT, op, p))))
  in
  aux path
;;

let ensure_dir path = ensure_dir_recursive path

let append_file path content =
  try
    let* () = ensure_dir_recursive (Filename.dirname path) in
    Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o600 path
      (fun oc ->
         Out_channel.output_string oc content;
         Out_channel.flush oc);
    Ok ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> io_error_of_exn ~op:"append" ~path exn
;;

let file_exists path =
  try Sys.file_exists path && not (Sys.is_directory path) with
  | Sys_error _ -> false
;;
