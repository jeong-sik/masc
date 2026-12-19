(* What lib/signal_triggers sends, read by the masc server's own webhook
   check: for each protocol, Lane_webhook_wire.authenticate_http on an
   inbound binding resolved from a declaration accepts the request and
   names the delivery the bridge meant. The keys follow the server's rule
   (Lane_webhook_grant.decode_key), checked against it key by key. *)

open Alcotest
open Masc
module B = Lane_webhook_binding
module C = Lane_webhook_config
module W = Lane_webhook_wire
module S = Signal_triggers

let ok what = function Ok value -> value | Error message -> failf "%s: %s" what message
let bound = function Ok value -> value | Error error -> fail (B.error_to_string error)
let rec remove path = match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR -> Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path
  | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK | Unix.S_LNK -> Unix.unlink path
let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)

let manifest = {|id="signal-fixture"
revision="1"
title="Fixture"
image="fixture:1"
command=["server"]
contributions=["observe","act"]
[world.actions]
tool="lane_act"
[resources]
cpus=0.5
memory_bytes=134217728
pids=16
max_reply_bytes=4194304
[world.outputs.received]
all_lanes=true
|}

let source = {|id="installation"
run_id="run"
manifest_path="../packages/lane.toml"
operator_authority=true
[[webhooks]]
id="receive"
direction="inbound"
protocol="masc_v1"
identity={kind="keeper",keeper="maker"}
output_id="received"
secret_name="signing"
[binding]
sources=[]
|}

let with_declaration fn =
  let base_path = Filename.temp_dir "signal-contract-" "" in
  Fun.protect ~finally:(fun () -> remove base_path) (fun () ->
    Masc_test_deps.with_private_home ~root:base_path @@ fun () ->
    let packages = Filename.concat base_path "packages" in
    let directory = Filename.concat base_path "declarations" in
    List.iter (fun path -> Unix.mkdir path 0o700) [ packages; directory ];
    write (Filename.concat packages "lane.toml") manifest;
    let path = Filename.concat directory "fixture.toml" in
    write path source;
    let declaration =
      Lane_addon_config.load_source ~packages ~manifest_scope:(Declared_authority base_path) ~source_path:path
        ~source_text:source |> ok "declaration" in
    fn ~base_path declaration)

let server_protocol : S.Protocol.t -> C.protocol = function
  | Masc_v1 -> C.Masc_v1
  | Standard_v1 -> C.Standard_v1
  | Github_v1 -> C.Github_v1
  | Stripe_v1 -> C.Stripe_v1
  | Slack_v1 -> C.Slack_v1
  | Linear_v1 -> C.Linear_v1
  | Vercel_v1 -> C.Vercel_v1
  | Cloudevents_v1 -> C.Cloudevents_v1
  | Cloudevents_hmac_v1 -> C.Cloudevents_hmac_v1
  | Hmac_sha256_v1 -> C.Hmac_sha256_v1
  | Bearer_v1 -> C.Bearer_v1

(* The inbound connection of [declaration], set to the protocol. *)
let with_protocol ?tolerance (declaration : Lane_addon_config.declaration) protocol =
  let rewrite item = match C.to_json item with
    | `Assoc fields ->
      let fields = List.remove_assoc "protocol" fields |> List.remove_assoc "timestamp_tolerance_seconds" in
      let extra = match tolerance with Some seconds -> [ ("timestamp_tolerance_seconds", `Int seconds) ] | None -> [] in
      `Assoc ((("protocol", `String (C.protocol_to_string protocol)) :: fields) @ extra)
    | _ -> fail "connection object" in
  { declaration with webhooks = C.parse (`List (List.map rewrite declaration.webhooks)) |> ok "connections" }

let raw_key : S.Protocol.t -> string = function
  | Masc_v1 -> "masc-signing-secret-\xc3\xbcn\xc3\xafcode"
  | Standard_v1 -> "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=\n"
  | Github_v1 -> "\xea\xb9\x83\xed\x97\x88\xeb\xb8\x8c-secret\r\n"
  | Bearer_v1 | Cloudevents_v1 -> "bearer-token_0123.~!"
  | Stripe_v1 | Slack_v1 | Linear_v1 | Vercel_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 ->
    "signal-shared-secret-32-bytes-ok"

(* Protocols the server reads a timestamp from need a window; linear_v1 is
   checked with and without one. *)
let tolerances : S.Protocol.t -> int option list = function
  | Standard_v1 | Stripe_v1 | Slack_v1 -> [ Some 300 ]
  | Linear_v1 -> [ None; Some 300 ]
  | Masc_v1 | Github_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 -> [ None ]

let now = 1765432110.987654
let observed_at = 1765432109.123456
let delivery = "sig-0123456789abcdef"

let time seconds = match S.Time.of_seconds seconds with Some time -> time | None -> fail "time"

let payloads =
  let make kind fields =
    match S.Payload.make kind fields ~observed_at:(time observed_at) with
    | Ok payload -> payload
    | Error _ -> fail "payload" in
  [ make S.Kind.Udp
      [ ("text", `String "\xec\x95\x88\xeb\x85\x95 \xf0\x9f\x98\x80 \x7f \"q\" \\");
        ("nested", `Assoc [ ("b", `List [ `Int 1; `Float 2.5; `Null ]); ("a", `Bool false) ]);
        ("big", `Intlit "123456789012345678901234567890");
        ("third", `Float (1. /. 3.)) ];
    make S.Kind.Power_battery [] ]

let parse body = match Yojson.Safe.from_string body with value -> value | exception Yojson.Json_error m -> fail m

let check_accepted ~protocol ~label (request : S.Sender.request) payload (accepted : W.accepted) =
  let named = W.Named delivery in
  let body = parse request.body in
  let plain () = check bool (label ^ " has no context") true (accepted.context = W.Plain) in
  (match (protocol : S.Protocol.t) with
   | Masc_v1 ->
     check bool (label ^ " delivery") true (accepted.delivery = named);
     check bool (label ^ " payload is the inner one") true (accepted.payload = parse (S.Payload.text payload));
     plain ()
   | Standard_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 | Vercel_v1 ->
     check bool (label ^ " delivery") true (accepted.delivery = named);
     check bool (label ^ " payload is the body") true (accepted.payload = body);
     plain ()
   | Github_v1 ->
     check bool (label ^ " delivery") true (accepted.delivery = named);
     check bool (label ^ " payload is the body") true (accepted.payload = body);
     (match accepted.context with
      | W.Github_event event ->
        check string (label ^ " event") S.Sender.github_event (Lane_webhook_github_event.to_string event)
      | W.Plain | W.Cloud_event _ -> fail (label ^ " carries the GitHub event"))
   | Stripe_v1 | Slack_v1 ->
     (* Both name a delivery by an id inside their own event bodies, which
        a signal payload does not have. *)
     check bool (label ^ " names no delivery") true (accepted.delivery = W.Unnamed);
     check bool (label ^ " payload is the body") true (accepted.payload = body);
     plain ()
   | Cloudevents_v1 | Cloudevents_hmac_v1 ->
     check bool (label ^ " payload is the event") true (accepted.payload = body);
     (match accepted.context with
      | W.Cloud_event event ->
        check string (label ^ " id") delivery (Lane_webhook_cloudevent.id event);
        check string (label ^ " source") S.Sender.cloudevents_source (Lane_webhook_cloudevent.source event);
        check string (label ^ " type") ("masc.signal." ^ S.Kind.to_string (S.Payload.kind payload))
          (Lane_webhook_cloudevent.event_type event);
        check (option (float 1e-6)) (label ^ " time") (Some observed_at) (Lane_webhook_cloudevent.occurred_at event);
        check bool (label ^ " delivery") true (accepted.delivery = W.Named (Lane_webhook_cloudevent.delivery_id event))
      | W.Plain | W.Github_event _ -> fail (label ^ " carries a CloudEvent")))

let test_server_accepts () = with_declaration (fun ~base_path declaration ->
  let delivery_id = S.Sender.delivery_id delivery |> ok "delivery id" in
  List.iter (fun protocol ->
    let raw = raw_key protocol in
    let secret = S.Secret.of_string protocol raw |> ok "key" in
    List.iter (fun tolerance ->
      let declaration = with_protocol ?tolerance declaration (server_protocol protocol) in
      let inbound = B.For_testing.resolve_inbound ~declaration ~owner:(Ok (Some "maker")) ~keeper_admitted:true
          ~read_secret:(fun ~ownership_root:_ ~path:_ -> Ok (Some raw)) ~base_path ~binding_id:"receive" |> bound in
      List.iteri (fun index payload ->
        let label = Printf.sprintf "%s payload %d tolerance %s" (S.Protocol.to_string protocol) index
            (match tolerance with Some seconds -> string_of_int seconds | None -> "none") in
        let request = S.Sender.build secret ~delivery_id ~now:(time now) payload in
        match W.authenticate_http ~inbound ~now ~headers:request.headers ~body:request.body with
        | Ok (W.Delivery accepted) -> check_accepted ~protocol ~label request payload accepted
        | Ok W.Slack_ssl_check -> fail (label ^ " is not an SSL check")
        | Error W.Invalid_authentication -> fail (label ^ ": invalid authentication")
        | Error (W.Invalid_payload why) -> failf "%s: %s" label why) payloads) (tolerances protocol))
    S.Protocol.all)

let test_same_key_rule () =
  let standard bytes = "whsec_" ^ Base64.encode_string (String.init bytes Char.chr) in
  let keys =
    [ ""; "\n"; "\r\n"; "abc"; "abc\n"; "abc\r\n"; "abc\r"; "abc\n\n"; "abc\n\r"; " abc"; "a b"; "tok\x01";
      "\xc3\xa9-key"; "tok\x7f"; standard 23; standard 24; standard 32; standard 64; standard 65;
      standard 32 ^ "\n"; standard 32 ^ "\r\n"; standard 32 ^ " ";
      "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"; "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9=";
      "whsec__AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="; "WHSEC_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";
      "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYX-GBkaGxwdHh8="; "whsec_" ] in
  List.iter (fun protocol ->
    List.iter (fun key ->
      let label = Printf.sprintf "%s %S" (S.Protocol.to_string protocol) key in
      match S.Secret.of_string protocol key, Lane_webhook_grant.decode_key (server_protocol protocol) key with
      | Ok secret, Ok server -> check string label server (S.Secret.key secret)
      | Error _, Error _ -> ()
      | Ok _, Error why -> failf "%s: the server refuses (%s)" label why
      | Error why, Ok _ -> failf "%s: the server accepts, refused here (%s)" label why) keys) S.Protocol.all

let () =
  run "signal_triggers_contract"
    [ ("server", [ test_case "authenticate_http accepts every protocol" `Quick test_server_accepts;
                   test_case "keys decode by the server's rule" `Quick test_same_key_rule ]) ]
