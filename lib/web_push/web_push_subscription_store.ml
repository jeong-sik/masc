(* See the interface. *)

module Subscription = Web_push_subscription

let file_name = "subscriptions.jsonl"
let id_bytes = 16

type error =
  | Malformed of { path : string; line : int; detail : string }
  | Store_failed of { path : string; detail : string }

let error_to_string = function
  | Malformed { path; line; detail } ->
    Printf.sprintf "web push subscriptions %s line %d does not read: %s" path line detail
  | Store_failed { path; detail } ->
    Printf.sprintf "web push subscriptions %s could not be read or written: %s" path detail
;;

type line =
  | Saved of Subscription.t
  | Deleted of string

let saved_key = "saved"
let deleted_key = "deleted"
let id_field = "id"
let endpoint_field = "endpoint"
let p256dh_field = "p256dh"
let auth_field = "auth"
let account_field = "account"
let key_id_field = "key_id"
let saved_at_field = "saved_at"

let encode_line line =
  let json =
    match line with
    | Saved (subscription : Subscription.t) ->
      `Assoc
        [ ( saved_key
          , `Assoc
              [ id_field, `String subscription.id
              ; endpoint_field, `String (Subscription.endpoint_to_string subscription.endpoint)
              ; ( p256dh_field
                , `String
                    (Web_push_base64url.encode
                       (Web_push_encryption.p256dh_octets subscription.keys)) )
              ; ( auth_field
                , `String
                    (Web_push_base64url.encode (Web_push_encryption.auth_octets subscription.keys)) )
              ; account_field, `String subscription.account
              ; key_id_field, `String subscription.key_id
              ; saved_at_field, `Float subscription.saved_at
              ] )
        ]
    | Deleted id -> `Assoc [ deleted_key, `String id ]
  in
  Yojson.Safe.to_string json ^ "\n"
;;

let ( let* ) = Result.bind

let string_member name fields =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some (_ : Yojson.Safe.t) -> Error (Printf.sprintf "%S is not a string" name)
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let seconds_member name fields =
  match List.assoc_opt name fields with
  | Some (`Float seconds) -> Ok seconds
  | Some (`Int seconds) -> Ok (float_of_int seconds)
  | Some (_ : Yojson.Safe.t) -> Error (Printf.sprintf "%S is not a number" name)
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let octets_member name fields = Result.bind (string_member name fields) Web_push_base64url.decode

let decode_saved fields =
  let* id = string_member id_field fields in
  let* endpoint =
    Result.bind (string_member endpoint_field fields) (fun text ->
      Result.map_error Web_push_vapid.audience_error_to_string (Subscription.endpoint_of_string text))
  in
  let* p256dh = octets_member p256dh_field fields in
  let* auth = octets_member auth_field fields in
  let* keys =
    Result.map_error Web_push_encryption.subscription_key_error_to_string
      (Web_push_encryption.subscription_keys ~p256dh ~auth)
  in
  let* account = string_member account_field fields in
  let* key_id = string_member key_id_field fields in
  let* saved_at = seconds_member saved_at_field fields in
  Ok { Subscription.id; endpoint; keys; account; key_id; saved_at }
;;

let decode_line text =
  match Yojson.Safe.from_string text with
  (* Yojson's message quotes the line, which may hold an endpoint or a key. *)
  | exception Yojson.Json_error (_ : string) -> Error "not JSON"
  | `Assoc [ (key, `Assoc fields) ] when String.equal key saved_key ->
    Result.map (fun subscription -> Saved subscription) (decode_saved fields)
  | `Assoc [ (key, `String id) ] when String.equal key deleted_key -> Ok (Deleted id)
  | (_ : Yojson.Safe.t) ->
    Error (Printf.sprintf "expected one field, %S or %S" saved_key deleted_key)
;;

let has_id id (subscription : Subscription.t) = String.equal subscription.id id

let same_endpoint (a : Subscription.t) (b : Subscription.t) =
  String.equal (Subscription.endpoint_to_string a.endpoint) (Subscription.endpoint_to_string b.endpoint)
;;

(* What the lines add up to, in save order. Every line ends with a newline,
   so the last piece of the split is empty: {!transact} cuts a torn last
   line before this reads. *)
let fold ~path text =
  let malformed line detail = Error (Malformed { path; line; detail }) in
  let rec add number newest_first = function
    | [] | [ "" ] -> Ok (List.rev newest_first)
    | [ (_ : string) ] -> malformed number "the last line does not end"
    | text :: rest -> (
      match decode_line text with
      | Error detail -> malformed number detail
      | Ok (Saved saved) ->
        let others =
          List.filter
            (fun kept -> not (has_id saved.id kept || same_endpoint saved kept))
            newest_first
        in
        add (number + 1) (saved :: others) rest
      | Ok (Deleted id) ->
        if List.exists (has_id id) newest_first
        then add (number + 1) (List.filter (fun kept -> not (has_id id kept)) newest_first) rest
        else malformed number ("removes " ^ id ^ ", which is not there"))
  in
  add 1 [] (String.split_on_char '\n' text)
;;

(* [decide] runs in a system thread under the file's lock: it reads, and
   names the lines to add. A last line without its newline is an append the
   server did not finish, so no caller was told it was saved: it is cut once
   every whole line reads. A whole line that does not read stops every
   transaction, and the file is left as it is. *)
let transact ~dir decide =
  let path = Filename.concat dir file_name in
  let validate_prefix complete =
    match fold ~path complete with
    | Ok (_ : Subscription.t list) -> Fs_compat.Recovery_authorized
    | Error error -> Fs_compat.Recovery_refused (Error error)
  in
  match
    Web_push_file.run ~path (fun () ->
      Fs_compat.recover_and_update_private_jsonl_durable_locked_result ~validate_prefix path
        (decide ~path))
  with
  | Ok result -> result
  | Error detail -> Error (Store_failed { path; detail })
;;

let list ~dir = transact ~dir (fun ~path existing -> None, fold ~path existing)

let save ~dir endpoint keys ~account ~key_id ~saved_at =
  let subscription =
    { Subscription.id = Web_push_base64url.encode (Crypto_rng.generate id_bytes)
    ; endpoint
    ; keys
    ; account
    ; key_id
    ; saved_at
    }
  in
  transact ~dir (fun ~path existing ->
    match fold ~path existing with
    | Error _ as malformed -> None, malformed
    | Ok (_ : Subscription.t list) -> Some (encode_line (Saved subscription)), Ok subscription)
;;

let delete ~dir ids =
  transact ~dir (fun ~path existing ->
    match fold ~path existing with
    | Error _ as malformed -> None, malformed
    | Ok subscriptions -> (
      let present =
        List.filter
          (fun id -> List.exists (has_id id) subscriptions)
          (List.sort_uniq String.compare ids)
      in
      match present with
      | [] -> None, Ok []
      | _ :: _ -> Some (String.concat "" (List.map (fun id -> encode_line (Deleted id)) present)), Ok present))
;;
