(* See the interface. *)

let dir_name = Masc_entry.(name Web_push)

let run ~path transaction =
  match transaction () with
  | exception Sys_error detail -> Error detail
  | exception Unix.Unix_error (code, operation, argument) ->
    Error (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code))
  | Fs_compat.Private_file_succeeded value -> Ok value
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    Log.Misc.warn "web push file %s: descriptor cleanup failed: %s" path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    Ok value
  | Fs_compat.Private_file_failed error -> Error (Fs_compat.durable_append_error_to_string error)
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error
      (Fs_compat.durable_append_error_to_string error ^ "; "
       ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;
