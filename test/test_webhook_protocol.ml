(* The protocol names a declaration writes and the key each protocol reads
   from the text its owner saved (Webhook_protocol.decode_key), which the
   server checks deliveries with and lib/signal_triggers signs with. *)

open Alcotest
module P = Webhook_protocol

let names =
  [ "masc_v1"; "standard_v1"; "github_v1"; "stripe_v1"; "slack_v1"; "discord_v1"; "linear_v1";
    "hmac_sha256_v1"; "vercel_v1"; "bearer_v1"; "cloudevents_v1"; "cloudevents_hmac_v1" ]

let test_names () =
  check (list string) "every protocol by name" names (List.map P.to_string P.all);
  List.iter (fun protocol ->
    check bool (P.to_string protocol ^ " reads back") true (P.of_string (P.to_string protocol) = Ok protocol)) P.all;
  List.iter (fun name ->
    check bool (name ^ " is unknown") true (P.of_string name = Error "unknown webhook protocol"))
    [ ""; "Masc_v1"; "masc"; "masc_v1 "; "discord" ]

(* What a key is for each rule: the bytes it signs with, or why it is refused. *)
type expect = Key of string | Refused of string | Not_visible

type rule = As_given | Standard | Hmac | Token

let rule : P.t -> rule = function
  | Masc_v1 -> As_given
  | Standard_v1 -> Standard
  | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Vercel_v1 | Cloudevents_hmac_v1 -> Hmac
  | Bearer_v1 | Cloudevents_v1 -> Token

(* The two token protocols name themselves in the refusal. *)
let not_visible : P.t -> string = function
  | Bearer_v1 -> "bearer_v1 token must contain visible ASCII characters without whitespace or control characters"
  | Cloudevents_v1 ->
    "cloudevents_v1 token must contain visible ASCII characters without whitespace or control characters"
  | Masc_v1 | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Vercel_v1
  | Cloudevents_hmac_v1 -> fail "only a token protocol refuses a key that is not visible ASCII"

let empty = Refused "empty webhook key"
let serialization = Refused "invalid Standard Webhooks key serialization"
let symmetric = Refused "invalid Standard Webhooks symmetric key"
let bytes count = String.init count Char.chr
let whsec count = "whsec_" ^ Base64.encode_string (bytes count)
let key32 = whsec 32

(* key, then what masc_v1, standard_v1, the other HMAC protocols and the
   token protocols make of it *)
let keys =
  [ "", empty, serialization, empty, empty;
    "\n", Key "\n", serialization, empty, empty;
    "\r\n", Key "\r\n", serialization, empty, empty;
    "abc", Key "abc", serialization, Key "abc", Key "abc";
    "abc\n", Key "abc\n", serialization, Key "abc", Key "abc";
    "abc\r\n", Key "abc\r\n", serialization, Key "abc", Key "abc";
    "abc\r", Key "abc\r", serialization, Key "abc", Key "abc";
    "abc\n\n", Key "abc\n\n", serialization, Key "abc\n", Not_visible;
    "abc\n\r", Key "abc\n\r", serialization, Key "abc\n", Not_visible;
    " abc", Key " abc", serialization, Key " abc", Not_visible;
    "a b", Key "a b", serialization, Key "a b", Not_visible;
    "tok\x01", Key "tok\x01", serialization, Key "tok\x01", Not_visible;
    "\xc3\xa9-key", Key "\xc3\xa9-key", serialization, Key "\xc3\xa9-key", Not_visible;
    "tok\x7f", Key "tok\x7f", serialization, Key "tok\x7f", Not_visible;
    whsec 23, Key (whsec 23), symmetric, Key (whsec 23), Key (whsec 23);
    whsec 24, Key (whsec 24), Key (bytes 24), Key (whsec 24), Key (whsec 24);
    key32, Key key32, Key (bytes 32), Key key32, Key key32;
    whsec 64, Key (whsec 64), Key (bytes 64), Key (whsec 64), Key (whsec 64);
    whsec 65, Key (whsec 65), symmetric, Key (whsec 65), Key (whsec 65);
    key32 ^ "\n", Key (key32 ^ "\n"), Key (bytes 32), Key key32, Key key32;
    key32 ^ "\r\n", Key (key32 ^ "\r\n"), Key (bytes 32), Key key32, Key key32;
    key32 ^ " ", Key (key32 ^ " "), symmetric, Key (key32 ^ " "), Not_visible;
    "whsec_", Key "whsec_", symmetric, Key "whsec_", Key "whsec_" ]
  @ List.map (fun (key, standard) -> key, Key key, standard, Key key, Key key)
      [ (* no padding *)
        "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", symmetric;
        (* padding bits not zero *)
        "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9=", symmetric;
        (* URL-safe alphabet *)
        "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYX-GBkaGxwdHh8=", symmetric;
        "whsec__AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=", serialization;
        "WHSEC_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=", serialization ]

let test_keys () =
  List.iter (fun protocol ->
    List.iter (fun (key, as_given, standard, hmac, token) ->
      let label = Printf.sprintf "%s %S" (P.to_string protocol) key in
      let expected = match rule protocol with
        | As_given -> as_given
        | Standard -> standard
        | Hmac -> hmac
        | Token -> token in
      let expected = match expected with
        | Key bytes -> Ok bytes
        | Refused why -> Error why
        | Not_visible -> Error (not_visible protocol) in
      check (result string string) label expected (P.decode_key protocol key)) keys) P.all

(* Links and queued events hold these names, so a new build gives the same ones. *)
let test_event_names () =
  List.iter (fun (installation_id, binding_id, expected) ->
    check string installation_id expected (P.named_event_id ~installation_id ~binding_id ~delivery_id:"d1"))
    [ "radio", "script_review", "webhook:57a02dd98410f7482314191d8346f15c4a927a3332b6443f272a0fffac85ca1a";
      "거실 카메라", "changes", "webhook:40788653aa2bc89c992758acca9df65732fb6544d7fc5cd713a51414de5ac64b" ]

let () =
  run "webhook_protocol"
    [ ("protocol", [ test_case "names" `Quick test_names; test_case "keys" `Quick test_keys;
        test_case "event names" `Quick test_event_names ]) ]
