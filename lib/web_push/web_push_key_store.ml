(* See the interface. *)

let file_name = "vapid_key.json"
let private_key_field = "private_key"

type error =
  | Malformed of { path : string; detail : string }
  | Store_failed of { path : string; detail : string }

let error_to_string = function
  | Malformed { path; detail } -> Printf.sprintf "web push key file %s is malformed: %s" path detail
  | Store_failed { path; detail } ->
    Printf.sprintf "web push key file %s could not be read or written: %s" path detail
;;

let encode key =
  Yojson.Safe.to_string
    (`Assoc
        [ private_key_field, `String (Web_push_base64url.encode (Web_push_vapid.private_octets key)) ])
  ^ "\n"
;;

let decode text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error detail
  | `Assoc [ (field, `String encoded) ] when String.equal field private_key_field ->
    Result.bind (Web_push_base64url.decode encoded) (fun octets ->
      Result.map_error
        (Format.asprintf "%a" Mirage_crypto_ec.pp_error)
        (Web_push_vapid.of_private_octets octets))
  | (_ : Yojson.Safe.t) ->
    Error (Printf.sprintf "expected one field %S holding base64url" private_key_field)
;;

let load_or_create ~dir =
  let path = Filename.concat dir file_name in
  (* Made before the lock is taken, and used only when the file is empty. *)
  let fresh = Web_push_vapid.generate () in
  let decide = function
    | "" -> Fs_compat.Append_confirmed (encode fresh, Ok fresh)
    | existing -> (
      match decode existing with
      | Ok key -> Fs_compat.Confirm_existing (Ok key)
      | Error detail -> Fs_compat.Refuse_update (Error (Malformed { path; detail })))
  in
  match
    Web_push_file.run ~path (fun () ->
      Fs_compat.reconcile_private_file_durable_locked_result path decide)
  with
  | Ok result -> result
  | Error detail -> Error (Store_failed { path; detail })
;;
