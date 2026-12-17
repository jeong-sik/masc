(* See the interface. The names follow RFC 8291 section 3.4. *)

module Dh = Mirage_crypto_ec.P256.Dh

let uncompressed_point_bytes = 65
let auth_bytes = 16
let salt_bytes = 16
let record_size_field_bytes = 4
let key_id_length_bytes = 1
let tag_bytes = 16
let last_record_delimiter = "\002"
let header_bytes = salt_bytes + record_size_field_bytes + key_id_length_bytes + uncompressed_point_bytes
let max_body_bytes = 4096

(* One record holds the whole message, so the record size is the body limit. *)
let record_size = max_body_bytes

let max_plaintext_bytes =
  max_body_bytes - header_bytes - String.length last_record_delimiter - tag_bytes
;;

let ikm_bytes = 32
let cek_bytes = 16
let nonce_bytes = 12
let key_info_label = "WebPush: info\000"
let cek_info = "Content-Encoding: aes128gcm\000"
let nonce_info = "Content-Encoding: nonce\000"

type subscription_keys =
  { p256dh : string
  ; auth : string
  }

type subscription_key_error =
  | P256dh_length of int
  | P256dh_not_a_point of Mirage_crypto_ec.error
  | Auth_length of int

let subscription_keys ~p256dh ~auth =
  if String.length p256dh <> uncompressed_point_bytes
  then Error (P256dh_length (String.length p256dh))
  else
    match Mirage_crypto_ec.P256.Dsa.pub_of_octets p256dh with
    | Error error -> Error (P256dh_not_a_point error)
    | Ok (_ : Mirage_crypto_ec.P256.Dsa.pub) ->
      if String.length auth <> auth_bytes
      then Error (Auth_length (String.length auth))
      else Ok { p256dh; auth }
;;

let p256dh_octets keys = keys.p256dh
let auth_octets keys = keys.auth

let subscription_key_error_to_string = function
  | P256dh_length length ->
    Printf.sprintf "p256dh has %d octets, not the %d of an uncompressed P-256 point" length
      uncompressed_point_bytes
  | P256dh_not_a_point error ->
    Format.asprintf "p256dh is not a P-256 point: %a" Mirage_crypto_ec.pp_error error
  | Auth_length length -> Printf.sprintf "auth has %d octets, not %d" length auth_bytes
;;

type plaintext = Plaintext of string
type plaintext_error = Too_long of { length : int }

let plaintext text =
  let length = String.length text in
  if length > max_plaintext_bytes then Error (Too_long { length }) else Ok (Plaintext text)
;;

type salt = Salt of string
type salt_error = Salt_length of int

let salt_of_octets octets =
  if String.length octets = salt_bytes then Ok (Salt octets)
  else Error (Salt_length (String.length octets))
;;

type sender =
  { secret : Dh.secret
  ; public : string
  }

let sender_of_private_octets octets =
  Result.map (fun (secret, public) -> { secret; public }) (Dh.secret_of_octets octets)
;;

let hmac ~key message = Digestif.SHA256.(to_raw_string (hmac_string ~key message))

(* HKDF of RFC 5869 with SHA-256. Every length RFC 8291 asks for is at most
   one hash, so the expansion is its first block. *)
let first_block_counter = "\001"
let extract ~salt ikm = hmac ~key:salt ikm

let expand ~prk ~info ~length =
  String.sub (hmac ~key:prk (info ^ first_block_counter)) 0 length
;;

let header ~salt ~sender =
  let record_size_field = Bytes.create record_size_field_bytes in
  Bytes.set_int32_be record_size_field 0 (Int32.of_int record_size);
  String.concat ""
    [ salt
    ; Bytes.to_string record_size_field
    ; String.make 1 (Char.chr (String.length sender.public))
    ; sender.public
    ]
;;

let seal ~salt:(Salt salt) ~sender keys (Plaintext text) =
  Result.map
    (fun ecdh_secret ->
      let prk_key = extract ~salt:keys.auth ecdh_secret in
      let key_info = key_info_label ^ keys.p256dh ^ sender.public in
      let ikm = expand ~prk:prk_key ~info:key_info ~length:ikm_bytes in
      let prk = extract ~salt ikm in
      let cek = expand ~prk ~info:cek_info ~length:cek_bytes in
      let nonce = expand ~prk ~info:nonce_info ~length:nonce_bytes in
      let record =
        Mirage_crypto.AES.GCM.authenticate_encrypt
          ~key:(Mirage_crypto.AES.GCM.of_secret cek)
          ~nonce (text ^ last_record_delimiter)
      in
      header ~salt ~sender ^ record)
    (Dh.key_exchange sender.secret keys.p256dh)
;;

let exchange_error_to_string error = Format.asprintf "%a" Mirage_crypto_ec.pp_error error

let encrypt keys plaintext =
  Crypto_rng.ensure_default ();
  let secret, public = Dh.gen_key () in
  seal ~salt:(Salt (Crypto_rng.generate salt_bytes)) ~sender:{ secret; public } keys plaintext
;;
