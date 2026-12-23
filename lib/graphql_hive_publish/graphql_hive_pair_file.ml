let load path =
  if not (Sys.file_exists path)
  then None
  else (
    match Yojson.Safe.from_string (Fs_compat.load_file path) with
    | json -> Some json
    | exception (Sys_error _ | Yojson.Json_error _) -> None)
;;

let save path json =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | () -> Fs_compat.save_file_atomic path (Yojson.Safe.to_string json)
  | exception Sys_error reason -> Error reason
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;
