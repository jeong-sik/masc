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

let local_names path =
  match Sys.readdir path with
  | names -> Ok (Array.to_list names)
  | exception Sys_error detail ->
      (* [Sys.readdir] loses the errno. Check the entry itself. *)
      match local_presence path with
      | Absent -> Ok []
      | Present | Unavailable _ -> Error detail
