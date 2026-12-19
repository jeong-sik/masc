(* See the interface. *)

let unix_error_text code operation argument =
  Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code)
;;

let read ~path =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (Unix.ENOENT, (_ : string), (_ : string)) -> Ok ""
  | exception Unix.Unix_error (code, operation, argument) ->
    Error (unix_error_text code operation argument)
  | descriptor ->
    let channel = Unix.in_channel_of_descr descriptor in
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () ->
        match In_channel.input_all channel with
        | text -> Ok text
        | exception Sys_error detail -> Error detail)
;;

let replace ~path decide =
  match Fs_compat.rewrite_private_file_durable_locked_result ~strict:true path decide with
  | result -> result
  | exception Sys_error detail -> Error detail
  | exception Unix.Unix_error (code, operation, argument) ->
    Error (unix_error_text code operation argument)
;;
