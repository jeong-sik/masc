(* See the interface. *)

let file_name = "keeper_input_marker.key"
let key_bytes = 32
let shown_hex_digits = 12
let sign = "§"

type key = Key of string

type error =
  | Malformed of { path : string; detail : string }
  | Store_failed of { path : string; detail : string }

let error_to_string = function
  | Malformed { path; detail } ->
    Printf.sprintf "keeper input marker key file %s is malformed: %s" path detail
  | Store_failed { path; detail } ->
    Printf.sprintf "keeper input marker key file %s could not be read or written: %s" path detail
;;

let is_hex_digit = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

let decode text =
  let body =
    if String.ends_with ~suffix:"\n" text then String.sub text 0 (String.length text - 1) else text
  in
  if String.length body = 2 * key_bytes && String.for_all is_hex_digit body
  then Ok (Key body)
  else Error (Printf.sprintf "expected %d lowercase hex digits and one newline" (2 * key_bytes))
;;

let run ~path transaction =
  match transaction () with
  | exception Sys_error detail -> Error detail
  | exception Unix.Unix_error (code, operation, argument) ->
    Error (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code))
  | Fs_compat.Private_file_succeeded value -> Ok value
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    Log.Keeper.warn "keeper input marker key file %s: descriptor cleanup failed: %s" path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    Ok value
  | Fs_compat.Private_file_failed error -> Error (Fs_compat.durable_append_error_to_string error)
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error
      (Fs_compat.durable_append_error_to_string error ^ "; "
       ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

let load_or_create ~dir =
  let path = Filename.concat dir file_name in
  (* Drawn before the lock is taken, and written only when the file is empty. *)
  let fresh = Random_id.hex ~bytes:key_bytes in
  let decide = function
    | "" -> Fs_compat.Append_confirmed (fresh ^ "\n", Ok (Key fresh))
    | existing -> (
      match decode existing with
      | Ok key -> Fs_compat.Confirm_existing (Ok key)
      | Error detail -> Fs_compat.Refuse_update (Error (Malformed { path; detail })))
  in
  match run ~path (fun () -> Fs_compat.reconcile_private_file_durable_locked_result path decide) with
  | Ok result -> result
  | Error detail -> Error (Store_failed { path; detail })
;;

type t = Marker of string

let of_operation (Key key) operation_id =
  let digest =
    Digestif.SHA256.(
      to_hex (hmac_string ~key (Keeper_chat_operation.Operation_id.to_string operation_id)))
  in
  Marker (sign ^ String.sub digest 0 shown_hex_digits)
;;

let to_string (Marker text) = text
let equal (Marker left) (Marker right) = String.equal left right

let opened (Marker text) line = text ^ " " ^ line

let mark_lines marker text =
  Keeper_line_break.lines text
  |> List.map (fun line -> if String.equal line "" then line else opened marker line)
  |> String.concat "\n"
;;

let mark_line marker line = opened marker (Keeper_line_break.replace ~replacement:" " line)
