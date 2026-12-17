(* Web Push stage 1 of
   docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md: the
   message encryption against RFC 8291 Appendix A, the VAPID token checked
   with the public key, and the key file made once by two callers at once. *)

let octets text =
  match Web_push_base64url.decode text with
  | Ok octets -> octets
  | Error message -> Alcotest.failf "base64url %S: %s" text message
;;

let ok_or_fail to_string = function
  | Ok value -> value
  | Error error -> Alcotest.fail (to_string error)
;;

let mirage_error error = Format.asprintf "%a" Mirage_crypto_ec.pp_error error

let plaintext_of text =
  ok_or_fail
    (fun (Web_push_encryption.Too_long { length }) -> Printf.sprintf "plaintext of %d octets" length)
    (Web_push_encryption.plaintext text)
;;

(* RFC 8291 Appendix A. *)
module Appendix_a = struct
  let plaintext = "When I grow up, I want to be a watermelon"
  let as_private = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"
  let ua_public = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
  let salt = "DGv6ra1nlYgDCS1FRnbzlw"
  let auth_secret = "BTBZMqHH6r4Tts7J_aSIgg"

  let header =
    "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
  ;;

  let ciphertext =
    "8pfeW0KbunFT06SuDKoJH9Ql87S1QUrdirN6GcG7sFz1y1sqLgVi1VhjVkHsUoEsbI_0LpXMuGvnzQ"
  ;;
end

let appendix_keys () =
  ok_or_fail Web_push_encryption.subscription_key_error_to_string
    (Web_push_encryption.subscription_keys ~p256dh:(octets Appendix_a.ua_public)
       ~auth:(octets Appendix_a.auth_secret))
;;

let test_rfc8291_appendix_a () =
  let salt =
    ok_or_fail
      (fun (Web_push_encryption.Salt_length length) -> Printf.sprintf "salt of %d octets" length)
      (Web_push_encryption.salt_of_octets (octets Appendix_a.salt))
  in
  let sender =
    ok_or_fail mirage_error (Web_push_encryption.sender_of_private_octets (octets Appendix_a.as_private))
  in
  let body =
    ok_or_fail mirage_error
      (Web_push_encryption.seal ~salt ~sender (appendix_keys ()) (plaintext_of Appendix_a.plaintext))
  in
  Alcotest.(check string) "header then the record"
    (octets Appendix_a.header ^ octets Appendix_a.ciphertext)
    body
;;

let body_limit = 4096

let test_plaintext_limit () =
  Alcotest.(check int) "RFC 8291 section 4" 3993 Web_push_encryption.max_plaintext_bytes;
  let longest = String.make Web_push_encryption.max_plaintext_bytes 'a' in
  let body =
    ok_or_fail mirage_error (Web_push_encryption.encrypt (appendix_keys ()) (plaintext_of longest))
  in
  Alcotest.(check int) "the longest text fills the body" body_limit (String.length body);
  match Web_push_encryption.plaintext (longest ^ "a") with
  | Ok (_ : Web_push_encryption.plaintext) -> Alcotest.fail "one octet over the limit was accepted"
  | Error (Web_push_encryption.Too_long { length }) ->
    Alcotest.(check int) "refused length" (Web_push_encryption.max_plaintext_bytes + 1) length
;;

let test_subscription_key_refusals () =
  let refused ~p256dh ~auth =
    match Web_push_encryption.subscription_keys ~p256dh ~auth with
    | Ok (_ : Web_push_encryption.subscription_keys) -> None
    | Error error -> Some (Web_push_encryption.subscription_key_error_to_string error)
  in
  let ua_public = octets Appendix_a.ua_public and auth = octets Appendix_a.auth_secret in
  Alcotest.(check bool) "short p256dh" true
    (Option.is_some (refused ~p256dh:(String.sub ua_public 0 33) ~auth));
  Alcotest.(check bool) "point off the curve" true
    (Option.is_some (refused ~p256dh:("\004" ^ String.make 64 '\001') ~auth));
  Alcotest.(check bool) "short auth" true
    (Option.is_some (refused ~p256dh:ua_public ~auth:(String.sub auth 0 8)))
;;

let audience_of text =
  ok_or_fail Web_push_vapid.audience_error_to_string
    (Web_push_vapid.audience_of_endpoint (Uri.of_string text))
;;

let test_audience () =
  let origin text = Web_push_vapid.audience_to_string (audience_of text) in
  Alcotest.(check string) "default port" "https://fcm.googleapis.com"
    (origin "https://fcm.googleapis.com/fcm/send/abc");
  Alcotest.(check string) "explicit 443" "https://web.push.apple.com"
    (origin "https://Web.Push.Apple.com:443/QF");
  Alcotest.(check string) "other port" "https://push.example.net:8443"
    (origin "https://push.example.net:8443/send/abc");
  match Web_push_vapid.audience_of_endpoint (Uri.of_string "http://push.example.net/send") with
  | Ok (_ : Web_push_vapid.audience) -> Alcotest.fail "an http endpoint was accepted"
  | Error (Web_push_vapid.Not_https (Some "http")) -> ()
  | Error error -> Alcotest.fail (Web_push_vapid.audience_error_to_string error)
;;

let split_once ~on text =
  match String.index_opt text on with
  | None -> Alcotest.failf "no %C in %S" on text
  | Some at -> String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1)
;;

let header_prefix = "vapid t="
let key_separator = ", k="

let test_vapid_token () =
  let key = Web_push_vapid.generate () in
  let now = 1_766_000_000.75 in
  let audience = audience_of "https://fcm.googleapis.com/fcm/send/abc" in
  let { Web_push_vapid.header; expires_at } = Web_push_vapid.authorization key ~audience ~now in
  Alcotest.(check bool) "scheme" true (String.starts_with ~prefix:header_prefix header);
  let rest = String.sub header (String.length header_prefix) (String.length header - String.length header_prefix) in
  (* A token is base64url and dots, so the first comma starts the key. *)
  let token, after_comma = split_once ~on:',' rest in
  let k_prefix = String.sub key_separator 1 (String.length key_separator - 1) in
  Alcotest.(check bool) "key parameter" true (String.starts_with ~prefix:k_prefix after_comma);
  let k =
    String.sub after_comma (String.length k_prefix) (String.length after_comma - String.length k_prefix)
  in
  Alcotest.(check string) "k is the application server key" (Web_push_vapid.application_server_key key) k;
  let public = octets k in
  Alcotest.(check int) "uncompressed point" 65 (String.length public);
  let header_part, rest = split_once ~on:'.' token in
  let claims_part, signature_part = split_once ~on:'.' rest in
  let json part = Yojson.Safe.from_string (octets part) in
  Alcotest.(check string) "JWT header" {|{"typ":"JWT","alg":"ES256"}|}
    (Yojson.Safe.to_string (json header_part));
  let claims = Yojson.Safe.Util.to_assoc (json claims_part) in
  let claim name = List.assoc name claims in
  Alcotest.(check string) "aud" "https://fcm.googleapis.com" (Yojson.Safe.Util.to_string (claim "aud"));
  Alcotest.(check string) "sub" Web_push_vapid.subject (Yojson.Safe.Util.to_string (claim "sub"));
  Alcotest.(check int) "exp" expires_at (Yojson.Safe.Util.to_int (claim "exp"));
  Alcotest.(check int) "exp is 12 hours after now" (1_766_000_000 + (12 * 60 * 60)) expires_at;
  Alcotest.(check bool) "RFC 8292 allows at most 24 hours" true
    (float_of_int expires_at -. now <= 24. *. 60. *. 60.);
  let signature = octets signature_part in
  Alcotest.(check int) "R then S" 64 (String.length signature);
  let r = String.sub signature 0 32 and s = String.sub signature 32 32 in
  let digest = Digestif.SHA256.(to_raw_string (digest_string (header_part ^ "." ^ claims_part))) in
  let verifier = ok_or_fail mirage_error (Mirage_crypto_ec.P256.Dsa.pub_of_octets public) in
  Alcotest.(check bool) "signature verifies with k" true
    (Mirage_crypto_ec.P256.Dsa.verify ~key:verifier (r, s) digest);
  let tampered = Digestif.SHA256.(to_raw_string (digest_string (header_part ^ "." ^ header_part))) in
  Alcotest.(check bool) "another input does not verify" false
    (Mirage_crypto_ec.P256.Dsa.verify ~key:verifier (r, s) tampered)
;;

let test_key_round_trip () =
  let key = Web_push_vapid.generate () in
  let again =
    ok_or_fail mirage_error (Web_push_vapid.of_private_octets (Web_push_vapid.private_octets key))
  in
  Alcotest.(check string) "same public key" (Web_push_vapid.public_octets key)
    (Web_push_vapid.public_octets again);
  Alcotest.(check string) "same key id" (Web_push_vapid.key_id key) (Web_push_vapid.key_id again);
  Alcotest.(check bool) "another key, another id" false
    (String.equal (Web_push_vapid.key_id key) (Web_push_vapid.key_id (Web_push_vapid.generate ())))
;;

let fresh_dir () = Filename.temp_dir "masc-web-push" ""
let key_path dir = Filename.concat dir Web_push_key_store.file_name
let owner_only = 0o600
let permission_bits = 0o777

let test_two_first_callers_share_one_key () =
  let dir = fresh_dir () in
  Eio_main.run
  @@ fun (_ : Eio_unix.Stdenv.base) ->
  let first, second =
    Eio.Fiber.pair
      (fun () -> Web_push_key_store.load_or_create ~dir)
      (fun () -> Web_push_key_store.load_or_create ~dir)
  in
  let first = ok_or_fail Web_push_key_store.error_to_string first in
  let second = ok_or_fail Web_push_key_store.error_to_string second in
  Alcotest.(check string) "one key" (Web_push_vapid.private_octets first)
    (Web_push_vapid.private_octets second);
  Alcotest.(check int) "owner-only file" owner_only
    ((Unix.stat (key_path dir)).Unix.st_perm land permission_bits);
  let third = ok_or_fail Web_push_key_store.error_to_string (Web_push_key_store.load_or_create ~dir) in
  Alcotest.(check string) "a later read keeps it" (Web_push_vapid.private_octets first)
    (Web_push_vapid.private_octets third)
;;

let test_malformed_file_is_kept () =
  let dir = fresh_dir () in
  let malformed = "not json\n" in
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] owner_only (key_path dir)
    (fun channel -> Out_channel.output_string channel malformed);
  Eio_main.run
  @@ fun (_ : Eio_unix.Stdenv.base) ->
  (match Web_push_key_store.load_or_create ~dir with
   | Ok (_ : Web_push_vapid.key) -> Alcotest.fail "a malformed file gave a key"
   | Error (Web_push_key_store.Malformed (_ : string)) -> ()
   | Error (Web_push_key_store.Store_failed detail) -> Alcotest.fail detail);
  Alcotest.(check string) "file untouched" malformed
    (In_channel.with_open_bin (key_path dir) In_channel.input_all)
;;

let () =
  Alcotest.run "web_push"
    [ ( "encryption"
      , [ Alcotest.test_case "RFC 8291 Appendix A" `Quick test_rfc8291_appendix_a
        ; Alcotest.test_case "plaintext limit" `Quick test_plaintext_limit
        ; Alcotest.test_case "subscription key refusals" `Quick test_subscription_key_refusals
        ] )
    ; ( "vapid"
      , [ Alcotest.test_case "audience" `Quick test_audience
        ; Alcotest.test_case "token" `Quick test_vapid_token
        ; Alcotest.test_case "key round trip" `Quick test_key_round_trip
        ] )
    ; ( "key store"
      , [ Alcotest.test_case "two first callers share one key" `Quick
            test_two_first_callers_share_one_key
        ; Alcotest.test_case "malformed file is kept" `Quick test_malformed_file_is_kept
        ] )
    ]
;;
