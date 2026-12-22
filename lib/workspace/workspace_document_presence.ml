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
