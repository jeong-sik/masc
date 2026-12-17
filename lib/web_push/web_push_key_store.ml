(* See the interface. *)

let file_name = "vapid_key.json"
let private_key_field = "private_key"

type error =
  | Malformed of string
  | Store_failed of string

let error_to_string = function
  | Malformed detail -> "web push key file is malformed: " ^ detail
  | Store_failed detail -> "web push key file could not be read or written: " ^ detail
;;

let encode key =
  Yojson.Safe.to_string
    (`Assoc
        [ private_key_field, `String (Web_push_base64url.encode (Web_push_vapid.private_octets key)) ])
  ^ "\n"
;;

let decode text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error (Malformed detail)
  | `Assoc [ (field, `String encoded) ] when String.equal field private_key_field -> (
    match Web_push_base64url.decode encoded with
    | Error detail -> Error (Malformed detail)
    | Ok octets -> (
      match Web_push_vapid.of_private_octets octets with
      | Ok key -> Ok key
      | Error error ->
        Error (Malformed (Format.asprintf "%a" Mirage_crypto_ec.pp_error error))))
  | (_ : Yojson.Safe.t) ->
    Error (Malformed (Printf.sprintf "expected one field %S holding base64url" private_key_field))
;;

let load_or_create ~dir =
  (* Made before the lock is taken, and used only when the file is empty. *)
  let fresh = Web_push_vapid.generate () in
  let decide = function
    | "" -> Fs_compat.Append_confirmed (encode fresh, Ok fresh)
    | existing -> (
      match decode existing with
      | Ok key -> Fs_compat.Confirm_existing (Ok key)
      | Error _ as malformed -> Fs_compat.Refuse_update malformed)
  in
  match
    Fs_compat.reconcile_private_file_durable_locked_result (Filename.concat dir file_name) decide
  with
  (* A cleanup failure leaves the decided file in place; only a descriptor
     settled late. *)
  | Fs_compat.Private_file_succeeded result
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = result; cleanup_failure = _ } ->
    result
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure = _ } ->
    Error (Store_failed (Fs_compat.durable_append_error_to_string error))
;;
