type t = Present | Absent | Unavailable of string

(* [Sys.file_exists] follows symlinks and collapses some errors into false.
   An existing dangling link or an inaccessible path is not a fresh store. *)
let local_presence path =
  match Unix.lstat path with
  | _ -> Present
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Absent
  | exception Unix.Unix_error (error, operation, argument) ->
      Unavailable
        (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))

let directory path =
  match Sys.readdir path with
  | names -> Ok names
  | exception Sys_error detail ->
      (* [Sys.readdir] loses the errno. Check the entry itself. *)
      match local_presence path with
      | Absent -> Ok [||]
      | Present | Unavailable _ -> Error detail

let local_names path = Result.map Array.to_list (directory path)

let iter_local_names path f = Result.map (Array.iter f) (directory path)

let local_contents path =
  match Fs_compat.load_regular_file_opt path with
  | Ok (Some _ as raw) -> Ok raw
  | Error error -> Error (Fs_compat.regular_file_read_error_to_string error)
  | Ok None ->
      match local_presence path with
      | Absent -> Ok None
      | Present -> Error "document entry present but content unavailable"
      | Unavailable detail -> Error detail
