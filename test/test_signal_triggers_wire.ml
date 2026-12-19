(* lib/signal_triggers against what the Python signal-triggers bridge wrote
   (fixtures/signal_triggers/README.md names the commit). *)

module S = Signal_triggers

let fixture name = Yojson.Safe.from_file (Filename.concat "fixtures/signal_triggers" name)
let ok what = function Ok value -> value | Error message -> Alcotest.failf "%s: %s" what message
let member name = function
  | `Assoc fields -> (match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | _ -> Alcotest.failf "%s of a non-object" name
let text = function `String value -> value | _ -> Alcotest.fail "a string"
let number = function
  | `Float value -> value
  | `Int value -> Float.of_int value
  | _ -> Alcotest.fail "a number"
let items = function `List values -> values | _ -> Alcotest.fail "a list"
let pair = function `List [ `String first; second ] -> (first, second) | _ -> Alcotest.fail "a pair"
let unwritable = function
  | S.Json.Not_finite x -> Printf.sprintf "not finite %h" x
  | S.Json.Not_utf8 -> "not UTF-8"
  | S.Json.Repeated_key key -> "repeated " ^ key
  | S.Json.Not_an_int -> "not an int"

let time seconds =
  match S.Time.of_seconds seconds with Some time -> time | None -> Alcotest.failf "no time for %h" seconds

let test_names () =
  let names = fixture "names.json" in
  Alcotest.(check (list string)) "ALL_SIGNAL_KINDS"
    (List.map text (items (member "kinds" names))) (List.map S.Kind.to_string S.Kind.all);
  Alcotest.(check (list string)) "INBOUND_BRIDGE_PROTOCOLS"
    (List.map text (items (member "protocols" names))) (List.map S.Protocol.to_string S.Protocol.all);
  Alcotest.(check string) "GITHUB_EVENT" (text (member "github_event" names)) S.Sender.github_event;
  List.iter (fun kind ->
    Alcotest.(check bool) "kind name reads back" true (S.Kind.of_string (S.Kind.to_string kind) = Some kind))
    S.Kind.all;
  List.iter (fun protocol ->
    Alcotest.(check bool) "protocol name reads back" true
      (S.Protocol.of_string (S.Protocol.to_string protocol) = Some protocol)) S.Protocol.all;
  Alcotest.(check bool) "an unknown kind" true (S.Kind.of_string "Unix_socket" = None);
  Alcotest.(check bool) "an unknown protocol" true (S.Protocol.of_string "discord_v1" = None)

let request_of vector =
  let protocol =
    match S.Protocol.of_string (text (member "protocol" vector)) with
    | Some protocol -> protocol
    | None -> Alcotest.fail "protocol" in
  let kind = match S.Kind.of_string (text (member "kind" vector)) with Some kind -> kind | None -> Alcotest.fail "kind" in
  let secret = ok "secret" (S.Secret.of_string protocol (text (member "secret" vector))) in
  let delivery_id = ok "delivery id" (S.Sender.delivery_id (text (member "delivery_id" vector))) in
  let fields = List.map pair (items (member "fields" vector)) in
  let payload =
    match S.Payload.make kind fields ~observed_at:(time (number (member "observed_at" vector))) with
    | Ok payload -> payload
    | Error problem -> Alcotest.fail (unwritable problem) in
  S.Sender.build secret ~delivery_id ~now:(time (number (member "now" vector))) payload

let test_build_request () =
  let vectors = items (fixture "build_request.json") in
  Alcotest.(check int) "11 protocols, five payloads" 55 (List.length vectors);
  List.iter (fun vector ->
    let name = text (member "name" vector) in
    let request = request_of vector in
    Alcotest.(check string) (name ^ " method") (text (member "method" vector))
      (match request.S.Sender.meth with S.Sender.Post -> "POST");
    Alcotest.(check (list (pair string string))) (name ^ " headers")
      (List.map (fun header -> let name, value = pair header in (name, text value)) (items (member "headers" vector)))
      request.headers;
    Alcotest.(check string) (name ^ " body") (text (member "body" vector)) request.body) vectors

let test_strict_json () =
  let cases = fixture "strict_json.json" in
  Alcotest.(check int) "MAX_JSON_DEPTH" (int_of_float (number (member "max_depth" cases))) S.Json.max_depth;
  List.iter (fun case ->
    let input = text (member "text" case) in
    let value = ok input (S.Json.of_string input) in
    match S.Json.to_string value with
    | Ok written -> Alcotest.(check string) input (text (member "dumps" case)) written
    | Error problem -> Alcotest.failf "%s: %s" input (unwritable problem)) (items (member "accept" cases));
  List.iter (fun case ->
    let input = text (member "text" case) in
    Alcotest.(check bool) (Printf.sprintf "refused %S (%s)" input (text (member "python" case))) true
      (Result.is_error (S.Json.of_string input))) (items (member "refuse" cases));
  List.iter (fun case ->
    let input = text (member "text" case) in
    Alcotest.(check bool) (Printf.sprintf "refused %S: %s" input (text (member "ocaml" case))) true
      (Result.is_error (S.Json.of_string input))) (items (member "differ" cases))

let test_isoformat () =
  List.iter (fun case ->
    let seconds = number (member "seconds" case) in
    let want = match member "isoformat" case with `Null -> None | value -> Some (text value) in
    Alcotest.(check (option string)) (Printf.sprintf "%h" seconds) want
      (Option.map S.Time.isoformat_utc (S.Time.of_seconds seconds))) (items (fixture "isoformat.json"));
  List.iter (fun seconds ->
    Alcotest.(check bool) "not a time" true (S.Time.of_seconds seconds = None)) [ Float.nan; Float.infinity; Float.neg_infinity ]

let test_refusals () =
  List.iter (fun id -> Alcotest.(check bool) ("delivery id " ^ id) true (Result.is_error (S.Sender.delivery_id id)))
    [ ""; "sig.1"; "sig 1"; "sig\"1"; "sig\\1"; "sig\r\n1"; "sig-\xc3\xa9" ];
  let observed_at = time 1.5 in
  let refused fields =
    match S.Payload.make S.Kind.Udp fields ~observed_at with
    | Ok _ -> "accepted"
    | Error problem -> unwritable problem in
  Alcotest.(check string) "a field may not replace trigger_kind" "repeated trigger_kind"
    (refused [ ("trigger_kind", `String "tcp") ]);
  Alcotest.(check string) "a field may not replace observed_at" "repeated observed_at"
    (refused [ ("observed_at", `Float 2.) ]);
  Alcotest.(check string) "NaN" (unwritable (S.Json.Not_finite Float.nan)) (refused [ ("x", `List [ `Float Float.nan ]) ]);
  Alcotest.(check string) "not UTF-8" "not UTF-8" (refused [ ("x", `String "\xff") ]);
  (* An `Intlit is written as its text: only what Python writes for an int. *)
  let digits count = String.make count '7' in
  List.iter (fun text ->
    Alcotest.(check string) (Printf.sprintf "Intlit %S" text) "not an int" (refused [ ("x", `List [ `Intlit text ]) ]))
    [ "1,\"extra\":2"; "abc"; ""; "-"; "+1"; "1.5"; "1e5"; "007"; "-0"; "-01"; " 1"; digits 4301; "-" ^ digits 4301 ];
  List.iter (fun text ->
    match S.Payload.make S.Kind.Udp [ ("x", `Intlit text) ] ~observed_at with
    | Ok payload ->
      Alcotest.(check string) (Printf.sprintf "Intlit of %d characters" (String.length text))
        ("{\"trigger_kind\":\"udp\",\"x\":" ^ text ^ ",\"observed_at\":1.5}") (S.Payload.text payload)
    | Error problem -> Alcotest.failf "Intlit %S: %s" text (unwritable problem))
    [ "0"; "-1"; "123456789012345678901234567890"; digits 4300; "-" ^ digits 4300 ]

let () =
  Alcotest.run "signal_triggers_wire"
    [ ("python", [ Alcotest.test_case "kind and protocol names" `Quick test_names;
                   Alcotest.test_case "build_request, 11 protocols" `Quick test_build_request;
                   Alcotest.test_case "strict_json_loads and json.dumps" `Quick test_strict_json;
                   Alcotest.test_case "fromtimestamp isoformat" `Quick test_isoformat ]);
      ("refusals", [ Alcotest.test_case "delivery ids and payloads" `Quick test_refusals ]) ]
