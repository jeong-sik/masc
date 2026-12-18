(* Web Push stage 1 of
   docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md: the
   message encryption against RFC 8291 Appendix A, the VAPID token checked
   with the public key, and the key file made once by callers at once. *)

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
  let ua_public = octets Appendix_a.ua_public and auth = octets Appendix_a.auth_secret in
  let short_point = String.sub ua_public 0 33 and short_auth = String.sub auth 0 8 in
  (match Web_push_encryption.subscription_keys ~p256dh:short_point ~auth with
   | Error (Web_push_encryption.P256dh_length length) -> Alcotest.(check int) "short p256dh" 33 length
   | Ok (_ : Web_push_encryption.subscription_keys) -> Alcotest.fail "a short p256dh was accepted"
   | Error error -> Alcotest.fail (Web_push_encryption.subscription_key_error_to_string error));
  (match
     Web_push_encryption.subscription_keys ~p256dh:("\004" ^ String.make 64 '\001') ~auth
   with
   | Error (Web_push_encryption.P256dh_not_a_point (_ : Mirage_crypto_ec.error)) -> ()
   | Ok (_ : Web_push_encryption.subscription_keys) -> Alcotest.fail "a point off the curve was accepted"
   | Error error -> Alcotest.fail (Web_push_encryption.subscription_key_error_to_string error));
  match Web_push_encryption.subscription_keys ~p256dh:ua_public ~auth:short_auth with
  | Error (Web_push_encryption.Auth_length length) -> Alcotest.(check int) "short auth" 8 length
  | Ok (_ : Web_push_encryption.subscription_keys) -> Alcotest.fail "a short auth was accepted"
  | Error error -> Alcotest.fail (Web_push_encryption.subscription_key_error_to_string error)
;;

let audience_of text =
  ok_or_fail Web_push_vapid.audience_error_to_string
    (Web_push_vapid.audience_of_endpoint (Uri.of_string text))
;;

let audience_refusal text =
  match Web_push_vapid.audience_of_endpoint (Uri.of_string text) with
  | Ok audience ->
    Alcotest.failf "%s was accepted as %s" text (Web_push_vapid.audience_to_string audience)
  | Error error -> error
;;

let test_audience () =
  let origin text = Web_push_vapid.audience_to_string (audience_of text) in
  Alcotest.(check string) "default port" "https://fcm.googleapis.com"
    (origin "https://fcm.googleapis.com/fcm/send/abc");
  Alcotest.(check string) "explicit 443" "https://web.push.apple.com"
    (origin "https://Web.Push.Apple.com:443/QF");
  Alcotest.(check string) "other port" "https://push.example.net:8443"
    (origin "https://push.example.net:8443/send/abc");
  Alcotest.(check string) "IPv6 literal keeps its brackets" "https://[2001:db8::1]:8443"
    (origin "https://[2001:db8::1]:8443/send/abc");
  (match audience_refusal "http://push.example.net/send" with
   | Web_push_vapid.Not_https (Some "http") -> ()
   | error -> Alcotest.fail (Web_push_vapid.audience_error_to_string error));
  match audience_refusal "https://push.example.net:99999/send" with
  | Web_push_vapid.Port_out_of_range port -> Alcotest.(check int) "port" 99999 port
  | error -> Alcotest.fail (Web_push_vapid.audience_error_to_string error)
;;

let split_once ~on text =
  match String.index_opt text on with
  | None -> Alcotest.failf "no %C in %S" on text
  | Some at -> String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1)
;;

let drop_prefix ~prefix text =
  if not (String.starts_with ~prefix text) then Alcotest.failf "%S does not start with %S" text prefix;
  String.sub text (String.length prefix) (String.length text - String.length prefix)
;;

let sha256 text = Digestif.SHA256.(to_raw_string (digest_string text))

type token =
  { header_part : string
  ; claims_part : string
  ; signature : string
  ; k : string
  }

(* [vapid t=<header>.<claims>.<signature>, k=<key>]. The token is base64url
   and dots, so the first comma ends it. *)
let read_authorization header =
  let token, after_comma = split_once ~on:',' (drop_prefix ~prefix:"vapid t=" header) in
  let k = drop_prefix ~prefix:" k=" after_comma in
  let header_part, rest = split_once ~on:'.' token in
  let claims_part, signature_part = split_once ~on:'.' rest in
  { header_part; claims_part; signature = octets signature_part; k }
;;

let verifies_with_k token ~signed =
  let public = ok_or_fail mirage_error (Mirage_crypto_ec.P256.Dsa.pub_of_octets (octets token.k)) in
  Alcotest.(check int) "R then S" 64 (String.length token.signature);
  let r = String.sub token.signature 0 32 and s = String.sub token.signature 32 32 in
  Mirage_crypto_ec.P256.Dsa.verify ~key:public (r, s) (sha256 signed)
;;

let fcm_endpoint = "https://fcm.googleapis.com/fcm/send/abc"

(* Runs first: a key read from the file signs before anything in this process
   set up the random generator that ECDSA blinding draws from. *)
let test_loaded_key_signs_before_the_generator_is_set () =
  (match Mirage_crypto_rng.default_generator () with
   | exception Mirage_crypto_rng.No_default_generator -> ()
   | (_ : Mirage_crypto_rng.g) ->
     Alcotest.fail "the generator was already set up, so this test shows nothing; run it first");
  let key = ok_or_fail mirage_error (Web_push_vapid.of_private_octets (octets Appendix_a.as_private)) in
  let { Web_push_vapid.header; expires_at = (_ : int) } =
    Web_push_vapid.authorization key ~audience:(audience_of fcm_endpoint) ~now:0.
  in
  let token = read_authorization header in
  Alcotest.(check bool) "signature verifies with k" true
    (verifies_with_k token ~signed:(token.header_part ^ "." ^ token.claims_part))
;;

let test_vapid_token () =
  let key = Web_push_vapid.generate () in
  let now = 1_766_000_000.75 in
  let { Web_push_vapid.header; expires_at } =
    Web_push_vapid.authorization key ~audience:(audience_of fcm_endpoint) ~now
  in
  let token = read_authorization header in
  Alcotest.(check string) "k is the application server key" (Web_push_vapid.application_server_key key)
    token.k;
  Alcotest.(check int) "uncompressed point" 65 (String.length (octets token.k));
  let json part = Yojson.Safe.from_string (octets part) in
  Alcotest.(check string) "JWT header" {|{"typ":"JWT","alg":"ES256"}|}
    (Yojson.Safe.to_string (json token.header_part));
  let claims = Yojson.Safe.Util.to_assoc (json token.claims_part) in
  let claim name = List.assoc name claims in
  Alcotest.(check string) "aud" "https://fcm.googleapis.com" (Yojson.Safe.Util.to_string (claim "aud"));
  Alcotest.(check string) "sub" Web_push_vapid.subject (Yojson.Safe.Util.to_string (claim "sub"));
  Alcotest.(check int) "exp" expires_at (Yojson.Safe.Util.to_int (claim "exp"));
  Alcotest.(check int) "exp is 12 hours after now" (1_766_000_000 + (12 * 60 * 60)) expires_at;
  Alcotest.(check bool) "RFC 8292 allows at most 24 hours" true
    (float_of_int expires_at -. now <= 24. *. 60. *. 60.);
  Alcotest.(check bool) "signature verifies with k" true
    (verifies_with_k token ~signed:(token.header_part ^ "." ^ token.claims_part));
  Alcotest.(check bool) "another input does not verify" false
    (verifies_with_k token ~signed:(token.header_part ^ "." ^ token.header_part))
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

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path
;;

let with_temp_dir run =
  let dir = Filename.temp_dir "masc-web-push" "" in
  Fun.protect
    ~finally:(fun () ->
      (* Fun.protect would hide the test's own failure behind this one. *)
      try remove_tree dir with
      | Sys_error detail -> prerr_endline ("test_web_push: temp dir left behind: " ^ detail))
    (fun () -> run dir)
;;

let key_path dir = Filename.concat dir Web_push_key_store.file_name
let owner_only = 0o600
let permission_bits = 0o777
let first_callers = 8

let write_file path text =
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] owner_only path (fun channel ->
    Out_channel.output_string channel text)
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all
let key_or_fail = ok_or_fail Web_push_key_store.error_to_string

let test_first_callers_share_one_key () =
  with_temp_dir
  @@ fun dir ->
  let keys =
    Eio_main.run
    @@ fun (_ : Eio_unix.Stdenv.base) ->
    Eio.Fiber.List.map
      (fun () -> key_or_fail (Web_push_key_store.load_or_create ~dir))
      (List.init first_callers (fun (_ : int) -> ()))
  in
  let first = Web_push_vapid.private_octets (List.hd keys) in
  List.iter
    (fun key -> Alcotest.(check string) "one key" first (Web_push_vapid.private_octets key))
    keys;
  Alcotest.(check int) "owner-only file" owner_only
    ((Unix.stat (key_path dir)).Unix.st_perm land permission_bits);
  let later = key_or_fail (Web_push_key_store.load_or_create ~dir) in
  Alcotest.(check string) "a later read keeps it" first (Web_push_vapid.private_octets later)
;;

let test_empty_file_gets_a_key () =
  with_temp_dir
  @@ fun dir ->
  write_file (key_path dir) "";
  let key = key_or_fail (Web_push_key_store.load_or_create ~dir) in
  let again = key_or_fail (Web_push_key_store.load_or_create ~dir) in
  Alcotest.(check string) "the written key is read back" (Web_push_vapid.private_octets key)
    (Web_push_vapid.private_octets again)
;;

let test_malformed_files_are_kept () =
  with_temp_dir
  @@ fun dir ->
  List.iter
    (fun malformed ->
      write_file (key_path dir) malformed;
      (match Web_push_key_store.load_or_create ~dir with
       | Error (Web_push_key_store.Malformed { path; detail = (_ : string) }) ->
         Alcotest.(check string) "names the file" (key_path dir) path
       | Ok (_ : Web_push_vapid.key) -> Alcotest.failf "%S gave a key" malformed
       | Error (Web_push_key_store.Store_failed _ as error) ->
         Alcotest.fail (Web_push_key_store.error_to_string error));
      Alcotest.(check string) "file untouched" malformed (read_file (key_path dir)))
    [ "not json\n"
    ; {|{"private_key":"AAAA","extra":1}|}
    ; {|{"private_key":"%%%"}|}
    ; {|{"private_key":"AAAA"}|}
    ]
;;

let test_unwritable_directory_is_a_store_failure () =
  with_temp_dir
  @@ fun dir ->
  let not_a_directory = Filename.concat dir "a-file" in
  write_file not_a_directory "";
  match Web_push_key_store.load_or_create ~dir:not_a_directory with
  | Error (Web_push_key_store.Store_failed { path; detail = (_ : string) }) ->
    Alcotest.(check string) "names the file" (key_path not_a_directory) path
  | Error error -> Alcotest.fail (Web_push_key_store.error_to_string error)
  | Ok (_ : Web_push_vapid.key) -> Alcotest.fail "a key was stored under a regular file"
;;

module Store = Web_push_subscription_store

let endpoint_of text =
  ok_or_fail Web_push_vapid.audience_error_to_string (Web_push_subscription.endpoint_of_string text)
;;

let store_or_fail result = ok_or_fail Store.error_to_string result
let apple_endpoint = "https://web.push.apple.com/QF"
let subscriptions_path dir = Filename.concat dir Store.file_name

let save ~dir endpoint =
  store_or_fail
    (Store.save ~dir (endpoint_of endpoint) (appendix_keys ()) ~account:"user-1" ~key_id:"key-1"
       ~saved_at:1_766_000_000.5)
;;

let ids subscriptions = List.map (fun (subscription : Web_push_subscription.t) -> subscription.id) subscriptions
let listed ~dir = store_or_fail (Store.list ~dir)

let test_subscriptions_save_replace_delete () =
  with_temp_dir
  @@ fun dir ->
  Alcotest.(check (list string)) "nothing saved" [] (ids (listed ~dir));
  let first = save ~dir fcm_endpoint in
  let other = save ~dir apple_endpoint in
  let again = save ~dir fcm_endpoint in
  Alcotest.(check bool) "a save makes a new id" false (String.equal first.id again.id);
  Alcotest.(check (list string)) "the same endpoint replaces" [ other.id; again.id ] (ids (listed ~dir));
  Alcotest.(check (list string)) "removes what is there" [ other.id ]
    (store_or_fail (Store.delete ~dir [ other.id; "missing" ]));
  let before = read_file (subscriptions_path dir) in
  Alcotest.(check (list string)) "nothing to remove" [] (store_or_fail (Store.delete ~dir [ "missing" ]));
  Alcotest.(check string) "writes nothing" before (read_file (subscriptions_path dir));
  match listed ~dir with
  | [ kept ] ->
    Alcotest.(check string) "id" again.id kept.id;
    Alcotest.(check string) "endpoint" fcm_endpoint (Web_push_subscription.endpoint_to_string kept.endpoint);
    Alcotest.(check string) "p256dh" (octets Appendix_a.ua_public)
      (Web_push_encryption.p256dh_octets kept.keys);
    Alcotest.(check string) "auth" (octets Appendix_a.auth_secret) (Web_push_encryption.auth_octets kept.keys);
    Alcotest.(check string) "account" "user-1" kept.account;
    Alcotest.(check string) "key id" "key-1" kept.key_id;
    Alcotest.(check (float 0.)) "saved at" 1_766_000_000.5 kept.saved_at;
    Alcotest.(check int) "owner-only file" owner_only
      ((Unix.stat (subscriptions_path dir)).Unix.st_perm land permission_bits)
  | kept -> Alcotest.failf "%d subscriptions left, not 1" (List.length kept)
;;

let concurrent_saves = 8

let test_concurrent_saves_all_land () =
  with_temp_dir
  @@ fun dir ->
  let saved =
    Eio_main.run
    @@ fun (_ : Eio_unix.Stdenv.base) ->
    Eio.Fiber.List.map
      (fun index -> save ~dir (Printf.sprintf "https://fcm.googleapis.com/fcm/send/%d" index))
      (List.init concurrent_saves Fun.id)
  in
  Alcotest.(check (list string)) "every save is listed"
    (List.sort String.compare (ids saved))
    (List.sort String.compare (ids (listed ~dir)))
;;

let test_malformed_subscriptions_are_kept () =
  with_temp_dir
  @@ fun dir ->
  let malformed = "{}\n" in
  write_file (subscriptions_path dir) malformed;
  (match Store.list ~dir with
   | Error (Store.Malformed { line; path = (_ : string); detail = (_ : string) }) ->
     Alcotest.(check int) "line" 1 line
   | Error (Store.Store_failed _ as error) -> Alcotest.fail (Store.error_to_string error)
   | Ok (_ : Web_push_subscription.t list) -> Alcotest.fail "a malformed log was read");
  (match Store.save ~dir (endpoint_of fcm_endpoint) (appendix_keys ()) ~account:"user-1" ~key_id:"key-1" ~saved_at:0. with
   | Error (Store.Malformed _) -> ()
   | Error (Store.Store_failed _ as error) -> Alcotest.fail (Store.error_to_string error)
   | Ok (_ : Web_push_subscription.t) -> Alcotest.fail "a save went onto a malformed log");
  Alcotest.(check string) "file untouched" malformed (read_file (subscriptions_path dir))
;;

(* A server stopped while writing leaves the last line without its newline. *)
let test_a_torn_last_line_is_cut () =
  with_temp_dir
  @@ fun dir ->
  let kept = save ~dir fcm_endpoint in
  let whole = read_file (subscriptions_path dir) in
  Out_channel.with_open_gen [ Open_wronly; Open_append ] owner_only (subscriptions_path dir) (fun channel ->
    Out_channel.output_string channel "{\"saved\":{\"id\":\"torn");
  Alcotest.(check (list string)) "the whole lines are read" [ kept.id ] (ids (listed ~dir));
  Alcotest.(check string) "the torn line is cut" whole (read_file (subscriptions_path dir))
;;

(* JSON parse errors quote the text they stop at. *)
let test_a_line_that_is_not_json_is_not_quoted () =
  with_temp_dir
  @@ fun dir ->
  let secret = "https://fcm.googleapis.com/fcm/send/secret-token" in
  write_file (subscriptions_path dir) ("{\"saved\": " ^ secret ^ "\n");
  match Store.list ~dir with
  | Error (Store.Malformed { detail; line; path = (_ : string) }) ->
    Alcotest.(check int) "line" 1 line;
    Alcotest.(check string) "detail" "not JSON" detail
  | Error (Store.Store_failed _ as error) -> Alcotest.fail (Store.error_to_string error)
  | Ok (_ : Web_push_subscription.t list) -> Alcotest.fail "a line that is not JSON was read"
;;

let test_endpoint () =
  (match Web_push_subscription.endpoint_of_string "http://push.example.net/send" with
   | Error (Web_push_vapid.Not_https (Some "http")) -> ()
   | Error error -> Alcotest.fail (Web_push_vapid.audience_error_to_string error)
   | Ok (_ : Web_push_subscription.endpoint) -> Alcotest.fail "an http endpoint was accepted");
  (* The dashboard computes the same digest of its own endpoint
     (crypto.subtle SHA-256, lowercase hex); `shasum -a 256` gives this one. *)
  Alcotest.(check string) "digest"
    "4e9bdab8bbe7189c00aebb0922fc49fe40e00594c400f3e1b5dcf97a35c79f85"
    (Web_push_subscription.endpoint_digest (endpoint_of fcm_endpoint))
;;

let () =
  Alcotest.run "web_push"
    [ ( "vapid"
      , [ Alcotest.test_case "loaded key signs before the generator is set" `Quick
            test_loaded_key_signs_before_the_generator_is_set
        ; Alcotest.test_case "audience" `Quick test_audience
        ; Alcotest.test_case "token" `Quick test_vapid_token
        ; Alcotest.test_case "key round trip" `Quick test_key_round_trip
        ] )
    ; ( "encryption"
      , [ Alcotest.test_case "RFC 8291 Appendix A" `Quick test_rfc8291_appendix_a
        ; Alcotest.test_case "plaintext limit" `Quick test_plaintext_limit
        ; Alcotest.test_case "subscription key refusals" `Quick test_subscription_key_refusals
        ] )
    ; ( "key store"
      , [ Alcotest.test_case "first callers share one key" `Quick test_first_callers_share_one_key
        ; Alcotest.test_case "empty file gets a key" `Quick test_empty_file_gets_a_key
        ; Alcotest.test_case "malformed files are kept" `Quick test_malformed_files_are_kept
        ; Alcotest.test_case "unwritable directory is a store failure" `Quick
            test_unwritable_directory_is_a_store_failure
        ] )
    ; ( "subscriptions"
      , [ Alcotest.test_case "endpoint" `Quick test_endpoint
        ; Alcotest.test_case "save, replace and delete" `Quick test_subscriptions_save_replace_delete
        ; Alcotest.test_case "concurrent saves all land" `Quick test_concurrent_saves_all_land
        ; Alcotest.test_case "malformed log is kept" `Quick test_malformed_subscriptions_are_kept
        ; Alcotest.test_case "a torn last line is cut" `Quick test_a_torn_last_line_is_cut
        ; Alcotest.test_case "a line that is not JSON is not quoted" `Quick
            test_a_line_that_is_not_json_is_not_quoted
        ] )
    ]
;;
