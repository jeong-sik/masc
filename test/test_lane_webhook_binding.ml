open Alcotest
open Masc
module B = Lane_webhook_binding
module C = Lane_webhook_config
let ok = function Ok value -> value | Error message -> fail message
let bound = function Ok value -> value | Error error -> fail (B.error_to_string error)
let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let manifest = {|id="webhook-fixture"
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
let source ?(identity="{kind=\"keeper\",keeper=\"maker\"}") ?(destination="https://receiver.example/events")
    ?(manifest_path="../packages/lane.toml") ?deliver_when ?(fork="") () =
  let condition = Option.fold ~none:"" ~some:(fun value -> "\ndeliver_when=" ^ value) deliver_when in
  Printf.sprintf {|id="installation"
run_id="run"
manifest_path=%S
operator_authority=true
[[webhooks]]
id="receive"
direction="inbound"
protocol="masc_v1"
identity=%s
output_id="received"
secret_name="signing"%s
%s
[[webhooks]]
id="send"
direction="outbound"
protocol="masc_v1"
identity=%s
action_id="lane_act"
destination=%S
secret_name="signing"
[binding]
sources=[]
|} manifest_path identity condition fork identity destination
let with_declaration fn =
  let base_path = Filename.temp_dir "webhook-binding-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Masc_test_deps.with_private_home ~root:base_path @@ fun () ->
    let packages = Filename.concat base_path "packages" in
    let directory = Filename.concat base_path "declarations" in
    List.iter (fun path -> Unix.mkdir path 0o700) [packages;directory];
    write (Filename.concat packages "lane.toml") manifest;
    let path = Filename.concat directory "fixture.toml" in
    write path (source ());
    let load text = Lane_addon_config.load_source ~packages
        ~manifest_scope:(Declared_authority base_path) ~source_path:path ~source_text:text |> ok in
    fn ~base_path ~packages ~directory ~path ~load (load (source ())))
let input ~base_path ?(owner=Ok (Some "maker")) ?(keeper_admitted=true) ?(read_secret=(fun ~ownership_root:_ ~path:_ -> Ok (Some "fixture-secret"))) d =
  B.For_testing.resolve_inbound ~declaration:d ~owner ~keeper_admitted ~read_secret ~base_path ~binding_id:"receive"
let output ~base_path ?(read_secret=(fun ~ownership_root:_ ~path:_ -> Ok (Some "fixture-secret"))) d =
  B.For_testing.resolve_outbound ~declaration:d ~owner:(Ok (Some "maker")) ~keeper_admitted:true ~read_secret ~base_path ~binding_id:"send"
let test_authority_and_key_selection () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let accessed = ref [] in
  let reader ~ownership_root ~path = accessed := (ownership_root,path)::!accessed; Ok (Some "fixture-secret") in
  List.iter (fun result -> check bool "unauthorized resolves no key" true (Result.is_error result))
    [input ~base_path ~owner:(Ok (Some "other")) ~read_secret:reader d;
     input ~base_path ~owner:(Error "unreadable") ~read_secret:reader d;
     input ~base_path ~keeper_admitted:false ~read_secret:reader d;
     input ~base_path ~read_secret:reader {d with authority=Lane_addon_config.Unmarked}];
  check int "no secret reads before authority" 0 (List.length !accessed);
  let accepted = input ~base_path ~read_secret:reader d |> bound in
  check string "actual output" "received" (B.output_id accepted);
  let root = Filename.concat (Common.masc_dir_from_base_path ~base_path) "secrets" in
  check (list (pair string string)) "fixture resolves exactly one connection key" [root,Filename.concat root "lane-webhooks/installation/receive/signing"] !accessed;
  check bool "missing credential refuses" true
    (Result.is_error (input ~base_path ~read_secret:(fun ~ownership_root:_ ~path:_ -> Ok None) d)))
let test_exact_signed_bytes () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let inbound = input ~base_path d |> bound in
  let outbound = output ~base_path d |> bound in
  let body = "{\"delivery_id\":\"original\", \"payload\":{\"actor\":\"not-authority\"}}" in
  let signature = B.sign outbound ~body |> bound in
  check bool "raw bytes verify" true (Result.is_ok (B.authenticate inbound ~body ~signature));
  check bool "body change refuses" true (Result.is_error (B.authenticate inbound ~body:(body^" ") ~signature));
  check bool "wrong encoding refuses" true (Result.is_error (B.authenticate inbound ~body ~signature:(String.uppercase_ascii signature)));
  check string "payload never selects identity" "maker"
    (match (B.inbound_connection inbound).identity with Keeper k -> k | Installation -> fail "Keeper identity required"))
let test_connection_revision () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load d ->
  let original = output ~base_path d |> bound |> B.outbound_connection in
  let changed = load (source ~destination:"https://other.example/events" ()) in
  check string "webhook edit does not replace worker input" d.revision changed.revision;
  let current = output ~base_path changed |> bound |> B.outbound_connection in
  check bool "changed URL cannot inherit pending receipt" true (Result.is_error (B.same_authority original current));
  let rotated = output ~base_path ~read_secret:(fun ~ownership_root:_ ~path:_ -> Ok (Some "rotated-fixture-secret")) d |> bound |> B.outbound_connection in
  check bool "changed key cannot inherit pending receipt" true (Result.is_error (B.same_authority original rotated));
  let same = output ~base_path (load ((source ())^"\n# comment\n")) |> bound |> B.outbound_connection in
  check bool "comments do not change authority" true (Result.is_ok (B.same_authority original same)))
let test_editor_roundtrip_and_strict_config () = with_declaration (fun ~base_path ~packages ~directory ~path ~load d ->
  let document = Lane_addon_declaration.read ~packages ~workspace:base_path ~directory ~source_path:path
      |> Result.map_error (fun e -> e.Lane_addon_declaration.message) |> ok in
  let edited = source ~destination:"https://other.example/events" () in
  let request = Lane_addon_declaration.write_request (`Assoc ["file_name",`String "fixture.toml";
      "mode",`String "save";"source_text",`String edited;"expected_source_revision",`String (Agent_core_sha256.to_hex document.source_revision)])
      |> Result.map_error (fun e -> e.Lane_addon_declaration.message) |> ok in
  let saved = Lane_addon_declaration.write ~packages ~workspace:base_path ~directory request
      |> Result.map_error (fun e -> e.Lane_addon_declaration.message) |> ok in
  check string "normal editor keeps source" edited saved.document.source_text;
  check int "typed connections survive save" 2 (List.length (load saved.document.source_text).webhooks);
  let raw = List.hd d.webhooks |> C.to_json in
  let append fields = match raw with `Assoc pairs -> `Assoc (pairs@fields) | _ -> fail "object" in
  check bool "unknown field refuses" true (Result.is_error (C.parse (`List [append ["token",`String "not-a-config-secret"]])));
  check bool "duplicate binding refuses" true (Result.is_error (C.parse (`List [raw;raw])));
  check bool "URL credentials refuse" true (Result.is_error (Lane_addon_config.load_source ~packages
      ~manifest_scope:(Declared_authority base_path) ~source_path:path ~source_text:(source ~destination:"https://secret@receiver.example/events" ())));
  check bool "a port no server has refuses" true (Result.is_error (Lane_addon_config.load_source ~packages
      ~manifest_scope:(Declared_authority base_path) ~source_path:path ~source_text:(source ~destination:"https://receiver.example:99999/events" ())));
  let installation = load (source ~identity:"{kind=\"installation\"}" ()) in
  let seen = ref [] in
  let reader ~ownership_root:_ ~path = seen := path::!seen; Ok (Some "dedicated-fixture-key") in
  ignore (input ~base_path ~owner:(Ok None) ~keeper_admitted:false ~read_secret:reader installation |> bound);
  check (list string) "installation credential has an independent namespace"
    [Filename.concat (Common.masc_dir_from_base_path ~base_path) "secrets/lane-webhooks/installation/receive/signing"] !seen)
let test_panel_line () = with_declaration (fun ~base_path ~packages ~directory:_ ~path:_ ~load d ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let config = Workspace.default_config base_path in
  let root = Common.masc_dir_from_base_path ~base_path in
  let directory = Lane_addon_config.directory ~config_root:(Filename.concat root "config") in
  Fs_compat.mkdir_p directory;
  let path = Filename.concat directory "station.toml" in
  let manifest_path = Filename.concat packages "lane.toml" in
  let line ?(fork="") () = source ~manifest_path ~identity:"{kind=\"installation\"}" ~fork () in
  let guest name = line ~fork:(Printf.sprintf {|fork = { kind = "radio_panel", guest = %S }|} name) () in
  let key = Lane_webhook_panel_case.installation_key ~root ~installation_id:"installation"
      ~binding_id:"receive" "fixture-secret" in
  let installed = guest "Guest.Name" in
  write path installed;
  let original = load installed in
  let webhooks = ok (C.parse (`List (List.map C.to_json original.webhooks))) in
  let binding = input ~base_path ~owner:(Ok None) {original with webhooks} |> bound in
  let authority_revision = (B.inbound_connection binding).authority_revision in
  let lookup output_id = B.retained_fork ~config ~installation_id:"installation"
      ~binding_id:"receive" ~authority_revision ~output_id in
  check bool "a retained private line does not need a running worker" true
    (bound (lookup "received") = Some (C.Radio_panel {guest="Guest.Name"}));
  check bool "another output cannot claim it" true (lookup "unrelated" = Error B.Authority_changed);
  write key "rotated-fixture-secret";
  check bool "a replacement key cannot authorize the old line" true
    (lookup "received" = Error B.Authority_changed);
  write key "fixture-secret";
  write path (guest "another");
  check bool "another guest cannot reuse the grant" true
    (lookup "received" = Error B.Authority_changed);
  write path (line ());
  check bool "the same output without an invitation stays ordinary" true
    (lookup "received" = Ok None);
  let raw item = C.to_json item |> Yojson.Safe.Util.to_assoc in
  let with_role fields role = C.parse (`List [`Assoc (("fork",role) :: fields)]) in
  let role = `Assoc ["kind",`String "radio_panel";"guest",`String "Guest.Name"] in
  let named = raw (List.hd d.webhooks) in
  let ordinary = load (line ()) in
  let inbound = raw (List.hd ordinary.webhooks) in
  let outbound = raw (List.nth ordinary.webhooks 1) in
  List.iter (fun result -> check bool "invalid invitation rejected by the declaration" true (Result.is_error result))
    [with_role named role; with_role outbound role;
     with_role (("protocol",`String "github_v1") :: List.remove_assoc "protocol" inbound) role;
     with_role inbound (`Assoc ["kind",`String "unknown"; "guest",`String "Guest.Name"]);
     with_role inbound (`Assoc ["kind",`String "radio_panel"]);
     with_role inbound (`Assoc ["kind",`String "radio_panel"; "guest",`String " "])])

let test_delivery_condition () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let module Condition = Lane_webhook_condition in
  let inbound_raw, outbound_raw = match List.map C.to_json d.webhooks with
    | [inbound; outbound] -> inbound, outbound | _ -> fail "one connection each way" in
  let declare raw condition = match raw with
    | `Assoc fields -> C.parse (`List [`Assoc (("deliver_when",condition)::fields)])
    | _ -> fail "object" in
  let review = `Assoc ["/action",`String "submitted"; "/review/state",`String "changes_requested"] in
  let declared = declare inbound_raw review |> ok in
  let connection = List.hd declared in
  check bool "the declaration keeps the condition" true
    (Yojson.Safe.Util.member "deliver_when" (C.to_json connection) = review);
  check bool "no condition writes no field" false
    (List.mem_assoc "deliver_when" (Yojson.Safe.Util.to_assoc inbound_raw));
  let held = input ~base_path {d with webhooks=declared} |> bound |> B.deliver_when in
  let holds text = Condition.holds held (Yojson.Safe.from_string text) in
  check bool "a change request passes" true
    (holds {|{"action":"submitted","review":{"state":"changes_requested","body":"P1"}}|});
  check bool "an approval stops" false (holds {|{"action":"submitted","review":{"state":"approved"}}|});
  check bool "every clause must hold" false (holds {|{"action":"edited","review":{"state":"changes_requested"}}|});
  check bool "GitHub's ping has neither field" false (holds {|{"zen":"Keep it logically awesome."}|});
  check bool "a connection without one passes everything" true
    (Condition.holds (input ~base_path d |> bound |> B.deliver_when) `Null);
  let escaped = Condition.parse (`Assoc ["/a~1b/0/m~0n",`String "x"]) |> ok in
  check bool "RFC 6901 escapes and array indexes" true
    (Condition.holds escaped (Yojson.Safe.from_string {|{"a/b":[{"m~n":"x"}]}|}));
  List.iter (fun (label, raw, condition) ->
    check bool label true (Result.is_error (declare raw condition)))
    ["empty condition", inbound_raw, `Assoc [];
     "not a pointer", inbound_raw, `Assoc ["review.state",`String "x"];
     "bad escape", inbound_raw, `Assoc ["/a~2",`String "x"];
     "repeated pointer", inbound_raw, `Assoc ["/a",`String "x";"/a",`String "y"];
     "a bare integer", inbound_raw, `Assoc ["/draft",`Int 0];
     "no alternatives", inbound_raw, `Assoc ["/action",`List []];
     "mixed alternatives", inbound_raw, `Assoc ["/action",`List [`String "open";`Bool false]];
     "repeated alternative", inbound_raw, `Assoc ["/action",`List [`String "open";`String "open"]];
     "outbound", outbound_raw, review])

let test_turn_context_policy () =
  let condition slug = `Assoc ["/repository/full_name",`String slug;"/action",`String "opened"] in
  let installation = `Assoc ["kind",`String "installation"] in
  let read ?(protocol="github_v1") ?(identity=installation) ?(outgoing=false)
      ?(delivery=condition "team/project") turn =
    let fields =
      if outgoing then ["direction",`String "outbound";"action_id",`String "send";
                        "destination",`String "https://receiver.example/path"]
      else ["direction",`String "inbound";"output_id",`String "receive";"deliver_when",delivery] in
    C.parse (`List [`Assoc (["id",`String "in";"secret_name",`String "signing";
                           "identity",identity;"protocol",`String protocol;"turn_context",turn] @ fields)]) in
  let rejected label value = check bool label true (Result.is_error value) in
  rejected "unknown readers" (read (`String "another_service"));
  rejected "no selected paths" (read (`List []));
  rejected "malformed pointer" (read (`List [`String "/id~2"]));
  rejected "duplicate pointer" (read (`List [`String "/id";`String "/id"]));
  rejected "outbound" (read ~outgoing:true (`List [`String "/id"]));
  List.iter (fun public ->
      rejected "a delivery may not select the host" (read ~delivery:(condition "example.com/x?url") public);
      rejected "a GitHub delivery is required" (read ~protocol:"masc_v1" public);
      rejected "no action vocabulary" (read ~delivery:(`Assoc ["/repository/full_name",`String "team/project"]) public);
      rejected "no public PR facts from a personal key"
        (read ~identity:(`Assoc ["kind",`String "keeper";"keeper",`String "person"]) public);
      let parsed = List.hd (read public |> ok) in
      check bool "installation inventory preserves the choice of lookup"
        true (Yojson.Safe.Util.member "turn_context" (C.to_json parsed) = public))
    [`String "github_public_pull_request_receipt"; `String "github_public_pull_request"]

let test_integer_condition () =
  let module Condition = Lane_webhook_condition in
  let rule op value = `Assoc ["/status", `String "paid"; "/amount", `Assoc [op, value]] in
  let payment amount = `Assoc ["status", `String "paid"; "amount", amount] in
  let boundary (op, outcomes) =
    let expected = rule op (`Int 50_000) in
    let parsed = Condition.parse expected |> ok in
    check bool "the comparison round trips" true (Condition.to_json parsed = expected);
    check (list bool) op outcomes
      (List.map (fun n -> Condition.holds parsed (payment (`Int n))) [49_999; 50_000; 50_001]) in
  List.iter boundary
    ["gt", [false; false; true]; "gte", [false; true; true];
     "lt", [true; false; false]; "lte", [true; true; false]];
  let enough = Condition.parse (rule "gte" (`Int 50_000)) |> ok in
  List.iter (fun body ->
      check bool body false (Condition.holds enough (Yojson.Safe.from_string body)))
    [{|{"status":"paid"}|}; {|{"status":"refunded","amount":50001}|};
     {|{"status":"paid","amount":"50000"}|}; {|{"status":"paid","amount":50000.0}|};
     {|{"status":"paid","amount":49999.9999999999999}|}; {|{"status":"paid","amount":5e4}|};
     {|{"status":"paid","amount":-123456789012345678901}|}];
  check bool "the payload keeps integers larger than a machine word" true
    (Condition.holds enough (Yojson.Safe.from_string {|{"status":"paid","amount":123456789012345678901}|}));
  let negative = Condition.parse (rule "lt" (`Int (-1))) |> ok in
  check bool "negative amount" true (Condition.holds negative (payment (`Int (-2))));
  let first_unsafe = 1 lsl 53 in
  List.iter (fun threshold -> ignore (Condition.parse (rule "gte" (`Int threshold)) |> ok))
    [first_unsafe - 1; 1 - first_unsafe];
  List.iter (fun bad ->
      check bool (Yojson.Safe.to_string bad) true (Result.is_error (Condition.parse bad)))
    [rule "ge" (`Int 1); rule "gt" (`String "5"); rule "lte" (`Float 2.);
     rule "gt" (`Int first_unsafe); rule "lt" (`Int (-first_unsafe));
     `Assoc ["/amount", `Assoc []]; `Assoc ["/amount", `Int 50000];
     `Assoc ["/amount", `Assoc ["gte", `Int 1; "lte", `Int 20]];
     `Assoc ["/amount", `Assoc ["gt", `Int 1; "gt", `Int 2]]]

let test_event_key () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let inbound_raw, outbound_raw = match List.map C.to_json d.webhooks with
    | [inbound; outbound] -> inbound, outbound | _ -> fail "one connection each way" in
  let declare ?(protocol="hmac_sha256_v1") ?(raw=inbound_raw) fields = match raw with
    | `Assoc held ->
        C.parse (`List [`Assoc (("protocol",`String protocol)::fields @ List.remove_assoc "protocol" held)])
    | _ -> fail "object" in
  let pointers names = `List (List.map (fun name -> `String name) names) in
  let key names = ["event_key",pointers names] in
  let declared = declare (key ["/orderId";"/status"]) |> ok in
  check bool "the declaration keeps the fields as written" true
    (Yojson.Safe.Util.member "event_key" (C.to_json (List.hd declared)) = pointers ["/orderId";"/status"]);
  check bool "no key writes no field" false
    (List.mem_assoc "event_key" (Yojson.Safe.Util.to_assoc inbound_raw));
  let resolve webhooks = input ~base_path {d with webhooks} |> bound in
  check bool "a connection without a key has none" true (Option.is_none (B.event_key (resolve d.webhooks)));
  let name_under webhooks text =
    let key = match B.event_key (resolve webhooks) with
      | Some key -> key | None -> fail "the declared key is missing" in
    Lane_webhook_event_key.name key (Yojson.Safe.from_string text) in
  let name = name_under declared in
  let paid = match name {|{"orderId":42,"status":"paid","sentAt":1}|} with
    | Some paid -> paid | None -> fail "both fields hold a value" in
  List.iter (fun (label, same) -> check (option string) label (Some paid) same)
    ["the rest of the payload does not count", name {|{"sentAt":2,"status":"paid","orderId":42}|};
     "nor does the order of the fields in the declaration",
       name_under (declare (key ["/status";"/orderId"]) |> ok) {|{"orderId":42,"status":"paid"}|}];
  let differ label a b =
    check bool label true (Option.is_some a && Option.is_some b && a <> b) in
  differ "another value is another event" (Some paid) (name {|{"orderId":42,"status":"refunded"}|});
  differ "a number is not its text" (Some paid) (name {|{"orderId":"42","status":"paid"}|});
  differ "a value belongs to its field" (name {|{"orderId":"a","status":"b"}|}) (name {|{"orderId":"b","status":"a"}|});
  differ "a long integer keeps every digit" (name {|{"orderId":123456789012345678901,"status":"paid"}|})
    (name {|{"orderId":123456789012345678902,"status":"paid"}|});
  List.iter (fun (label, text) -> check (option string) label None (name text))
    ["a missing field makes no name", {|{"orderId":42}|};
     "nor does null", {|{"orderId":42,"status":null}|};
     "nor a blank text", {|{"orderId":42,"status":" "}|};
     "nor a number with a fraction", {|{"orderId":42.5,"status":"paid"}|};
     "nor true or false", {|{"orderId":42,"status":true}|};
     "nor an object", {|{"orderId":42,"status":{"name":"paid"}}|};
     "nor a list", {|{"orderId":[42],"status":"paid"}|};
     "nor a payload without fields", {|"paid"|}];
  let body = {|{"orderId":42,"status":"paid"}|} in
  (match Lane_webhook_wire.authenticate ~inbound:(resolve declared) ~now:0. ~body
           ~headers:["X-Signature-256","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:"fixture-secret" body));
                     "X-Delivery-Id",paid] with
   | Ok accepted -> check bool "a sender cannot give such a name as its ID" true
       (accepted.delivery = Lane_webhook_wire.Unnamed)
   | Error _ -> fail "the signed delivery was refused");
  let condition = "deliver_when",`Assoc ["/status",`String "paid"] in
  let amount = "deliver_when",`Assoc ["/amount",`Assoc ["gte",`Int 50_000]] in
  check bool "a filtered payment cannot share a key with an eligible payment" true
    (Result.is_error (declare (amount :: key ["/orderId"])));
  check bool "a key may hold more than the condition reads" true
    (Result.is_ok (declare (condition :: key ["/orderId";"/status"])));
  check bool "the outbound connection is good without a key" true (Result.is_ok (declare ~raw:outbound_raw []));
  List.iter (fun (label, refused) -> check bool label true (Result.is_error refused))
    ["an empty key", declare (key []);
     "a text instead of a list", declare ["event_key",`String "/orderId"];
     "an item that is no text", declare ["event_key",`List [`Int 1]];
     "a field that is no pointer", declare (key ["orderId"]);
     "a bad escape", declare (key ["/a~2"]);
     "a field named twice", declare (key ["/orderId";"/orderId"]);
     "a key without a field that the condition reads", declare (condition :: key ["/orderId"]);
     "an outbound connection", declare ~raw:outbound_raw (key ["/orderId"])];
  let tolerance = ["timestamp_tolerance_seconds",`Int 300] in
  List.iter (fun (protocol, fields) ->
    check bool (protocol ^ " is a connection without a key") true (Result.is_ok (declare ~protocol fields));
    check bool (protocol ^ " takes no key") true
      (Result.is_error (declare ~protocol (key ["/orderId"] @ fields))))
    ["masc_v1",[]; "github_v1",[]; "linear_v1",[]; "vercel_v1",[]; "cloudevents_v1",[]; "cloudevents_hmac_v1",[];
     "standard_v1",tolerance; "stripe_v1",tolerance; "slack_v1",tolerance];
  check bool "bearer_v1 takes one" true (Result.is_ok (declare ~protocol:"bearer_v1" (key ["/orderId"]))))

let test_credential_files () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ _ ->
  let root = Filename.concat base_path "private-keys" in Unix.mkdir root 0o700;
  let key = Filename.concat root "key" in write key "synthetic-only"; Unix.chmod key 0o600;
  check (option string) "owned key read" (Some "synthetic-only") (B.For_testing.read_secret ~ownership_root:root ~path:key |> ok);
  let alias = Filename.concat root "alias" in Unix.symlink key alias;
  check bool "symlink key refused" true (Result.is_error (B.For_testing.read_secret ~ownership_root:root ~path:alias));
  let link = Filename.concat root "hardlink" in Unix.link key link;
  check bool "multiply-linked key refused" true (Result.is_error (B.For_testing.read_secret ~ownership_root:root ~path:key)))
let standard_connections ~tolerance (d:Lane_addon_config.declaration) =
  let rewrite item = match C.to_json item with
    | `Assoc fields ->
      let fields = List.remove_assoc "protocol" fields in
      let extra = match item.C.direction with
        | Inbound _ -> ["timestamp_tolerance_seconds",`Int tolerance] | Outbound _ -> [] in
      `Assoc (("protocol",`String "standard_v1")::fields @ extra)
    | _ -> fail "connection object" in
  let raw = List.map rewrite d.webhooks in
  raw, {d with webhooks=C.parse (`List raw) |> ok}

let test_standard_keys_and_protocol () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let primitive_key = String.make 20 '\x0b' in
  let primitive_reader ~ownership_root:_ ~path:_ = Ok (Some primitive_key) in
  let primitive_outbound = output ~base_path ~read_secret:primitive_reader d |> bound in
  let primitive_inbound = input ~base_path ~read_secret:primitive_reader d |> bound in
  let hex = "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7" in
  let expected = String.init 32 (fun i -> Char.chr (int_of_string ("0x" ^ String.sub hex (i*2) 2))) in
  check string "RFC 4231 raw HMAC case uses MASC key bytes" expected (B.mac primitive_outbound ~message:"Hi There");
  check bool "raw MAC verifies" true (B.verify_mac primitive_inbound ~message:"Hi There" ~mac:expected);
  let raw, d = standard_connections ~tolerance:300 d in
  let reader_of_size size ~ownership_root:_ ~path:_ = Ok (Some ("whsec_" ^ Base64.encode_string (String.make size 'k'))) in
  let inbound = input ~base_path ~read_secret:(reader_of_size 32) d |> bound in
  let outbound = output ~base_path ~read_secret:(reader_of_size 32) d |> bound in
  check bool "standard MAC verifies" true (B.verify_mac inbound ~message:"Hi There" ~mac:(B.mac outbound ~message:"Hi There"));
  List.iter (fun size -> check bool "protocol key-size limit refuses" true
    (Result.is_error (input ~base_path ~read_secret:(reader_of_size size) d))) [23;65];
  List.iter (fun size -> check bool "protocol key-size endpoints accepted" true
    (Result.is_ok (input ~base_path ~read_secret:(reader_of_size size) d))) [24;64];
  check bool "MASC adapter cannot sign standard connection" true (Result.is_error (B.sign outbound ~body:"Hi There"));
  check bool "invalid standard key refuses" true (Result.is_error (input ~base_path d));
  let inbound_raw = List.hd raw in
  let without_tolerance = match inbound_raw with `Assoc f -> `Assoc (List.remove_assoc "timestamp_tolerance_seconds" f) | _ -> fail "object" in
  check bool "standard receive requires explicit tolerance" true (Result.is_error (C.parse (`List [without_tolerance])));
  let forbidden_tolerance = match List.nth raw 1 with `Assoc f -> `Assoc (("timestamp_tolerance_seconds",`Int 300)::f) | _ -> fail "object" in
  check bool "send cannot acquire receive tolerance" true (Result.is_error (C.parse (`List [forbidden_tolerance]))))
let wire_ok = function
  | Ok result -> result
  | Error Lane_webhook_wire.Invalid_authentication -> fail "signature was refused"
  | Error (Lane_webhook_wire.Invalid_payload why) -> fail why

(* The name a sender gave this delivery. *)
let named (event : Lane_webhook_wire.accepted) =
  match event.delivery with
  | Named id -> id
  | Unnamed -> fail "the sender named no delivery"

let test_standard_webhook_wire () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let module W = Lane_webhook_wire in
  let _, d = standard_connections ~tolerance:20 d in
  (* Test data generated independently with Python's hmac.digest and b64encode.
     The bytes between the JSON members and the Korean text are signed as sent. *)
  let read_secret ~ownership_root:_ ~path:_ =
    Ok (Some "whsec_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=") in
  let inbound = input ~base_path ~read_secret d |> bound in
  let outbound = output ~base_path ~read_secret d |> bound in
  let body = {|{"review": "ready", "note": "한글"}|} in
  let signature = "v1,8aQ4JTr2fJ13jJIQywV/BBAlqdANCTK4cXfuoaYorhc=" in
  let now = 1_700_000_000. in
  let headers = ["WEBHOOK-ID","evt_patch_42"; "webhook-timestamp","1700000000";
                 "webhook-signature", "v2a,unavailable " ^ signature] in
  let event = W.authenticate ~inbound ~now ~headers ~body |> wire_ok in
  check string "original signed occurrence" "evt_patch_42" (named event);
  let svix = ["Svix-Id", "evt_patch_42"; "Svix-Timestamp", "1700000000"; "Svix-Signature", signature] in
  let branded = W.authenticate ~inbound ~now ~headers:svix ~body |> wire_ok in
  check string "branded replay keeps signed identity" (named event) (named branded);
  check bool "branded replay keeps signed data" true (event.payload = branded.payload);
  let with_transport_id = ("Idempotency-Key", "proxy-request-77") :: headers in
  let accepted = W.authenticate ~inbound ~now ~headers:with_transport_id ~body |> wire_ok in
  check string "the signed ID survives an independent transport header" (named event) (named accepted);
  check bool "original JSON reaches the consumer" true (Yojson.Safe.from_string body = event.payload);
  let rejected label ~now ~headers ~body =
    check bool label true (Result.is_error (W.authenticate ~inbound ~now ~headers ~body)) in
  rejected "never complete a partial header family from another one" ~now ~body
    ~headers:(("Svix-Id", "evt_patch_42") :: List.remove_assoc "WEBHOOK-ID" headers);
  rejected "refuse competing header families" ~now ~body ~headers:(headers @ svix);
  rejected "refuse a repeated Svix id" ~now ~body ~headers:(("svix-id", "evt_patch_42") :: svix);
  rejected "a reserialized body is a different signed message" ~now ~headers ~body:(body ^ " ");
  rejected "future attempt outside the installation's window" ~now:(now -. 21.) ~headers ~body;
  rejected "past attempt outside the installation's window" ~now:(now +. 21.) ~headers ~body;
  rejected "ambiguous repeated identity header" ~now ~headers:(("webhook-id","other") :: headers) ~body;
  let tampered = ("webhook-id","different") :: List.remove_assoc "WEBHOOK-ID" headers in
  rejected "changing just the delivery id invalidates the signature" ~now ~headers:tampered ~body;
  let sent = W.encode ~outbound ~now ~delivery_id:"evt_43" ~payload:event.payload |> ok in
  let received = W.authenticate ~inbound ~now ~headers:sent.headers ~body:sent.body |> wire_ok in
  check string "the receiving adapter recovers the signed output identity" "evt_43" (named received);
  check bool "standard body is the event itself" true (Yojson.Safe.from_string sent.body=event.payload))

let test_masc_webhook_wire () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load:_ d ->
  let module W = Lane_webhook_wire in
  let inbound = input ~base_path d |> bound and outbound = output ~base_path d |> bound in
  let payload = `Assoc ["task", `String "T1"] in
  let sent = W.encode ~outbound ~now:10. ~delivery_id:"job-1" ~payload |> ok in
  let received = W.authenticate ~inbound ~now:10. ~headers:sent.headers ~body:sent.body |> wire_ok in
  check string "signed delivery id" "job-1" (named received);
  check bool "invalid UTF-8 is rejected before signing" true
    (Result.is_error (W.encode ~outbound ~now:10. ~delivery_id:"job-2" ~payload:(`String "\xff")));
  check bool "signed business data" true (received.payload=payload);
  let conflict = ("idempotency-key","other") :: List.remove_assoc "Idempotency-Key" sent.headers in
  let received = W.authenticate ~inbound ~now:10. ~headers:conflict ~body:sent.body |> wire_ok in
  check string "a proxy cannot replace the signed occurrence" "job-1" (named received);
  let duplicate = {|{"delivery_id":"a","delivery_id":"b","payload":{}}|} in
  let signature = B.sign outbound ~body:duplicate |> bound in
  check bool "even a signed ambiguous envelope is not admitted" true
    (Result.is_error (W.authenticate ~inbound ~now:10. ~headers:["X-MASC-Signature",signature] ~body:duplicate)))

(* A recovery snapshot contains only the connection's private grant files.
   Never replace or delete the original account log to make a name reusable. *)
let private_grant_snapshot base_path =
  let root = Filename.concat (Common.masc_dir_from_base_path ~base_path) "secrets/webhook-keepers" in
  let rec collect relative =
    let path = if relative="" then root else Filename.concat root relative in
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR -> Sys.readdir path |> Array.to_list |> List.sort String.compare
        |> List.concat_map (fun name -> collect (if relative="" then name else Filename.concat relative name))
    | Unix.S_REG -> [relative,In_channel.with_open_bin path In_channel.input_all]
    | _ -> fail "private grant snapshot contains a non-regular entry" in
  collect ""

let restore_private_grants base_path rows =
  let root = Filename.concat (Common.masc_dir_from_base_path ~base_path) "secrets/webhook-keepers" in
  List.iter (fun (relative,bytes) ->
    let path = Filename.concat root relative in
    Fs_compat.mkdir_p (Filename.dirname path);
    write path bytes;
    Unix.chmod path 0o600) rows

let test_personal_provision_and_name_reuse () = with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load d ->
  let module G = Lane_webhook_grant in
  let config = Workspace_utils.default_config base_path in
  let connection = List.hd d.webhooks in
  let caller () = Keeper_access.Person_keeper_turn (Authz_types.Engine_name.of_string "maker" |> Result.get_ok) in
  let provision caller binding key = G.provision ~mode:Lane_webhook_grant.Set_key ~config ~caller ~keeper:"maker" ~declaration:d
      ~binding_id:binding ~expected_source_revision:d.source_revision ~key in
  let previous_subject = ref None in
  Masc_test_rbac_fixture.with_fixture_eio ~base_path (fun accounts ->
    Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
      ~keeper_id:"original-webhook-owner" ~engine_name:"maker";
    let subject = Keeper_connection_subject.(keeper_subject "maker" |> Result.map_error no_principal_to_string) |> ok in
    previous_subject:=Some subject;
    check bool "empty source personal declaration has no implicit key grant" true
      (Result.is_error (G.read ~base_path ~subject ~declaration:d ~connection));
    check string "inspect reports missing before provisioning" "missing"
      (B.credential_status_to_string (B.inspect_connection ~base_path ~declaration:d connection));
    check bool "an operator cannot provision another person's private connection" true
      (Result.is_error (provision Keeper_access.Operator_keeper_turn "receive" "synthetic-rejected"));
    List.iter (fun binding -> check bool "owner provisions exact connection" true
      (Result.is_ok (provision (caller ()) binding "synthetic-owner-key"))) ["receive";"send"];
    check string "inspect reports ready after provisioning" "ready"
      (B.credential_status_to_string (B.inspect_connection ~base_path ~declaration:d connection));
    check string "owner-approved private record is readable" "synthetic-owner-key"
      (G.read ~base_path ~subject ~declaration:d ~connection |> ok);
    check bool "all empty-source personal bindings now have admission evidence" true
      (Result.is_ok (G.authorize_declaration ~base_path d));
    let changed = load (source ~destination:"https://changed.example/events" ()) in
    check string "inspect reports needs_reapproval after destination change" "needs_reapproval"
      (B.credential_status_to_string
         (B.inspect_connection ~base_path ~declaration:changed (List.nth changed.webhooks 1)));
    check bool "changing destination needs owner approval again" true
      (Result.is_error (G.authorize_declaration ~base_path changed));
    check bool "old editor revision cannot provision new declaration" true
      (Result.is_error (G.provision ~mode:Lane_webhook_grant.Set_key ~config ~caller:(caller ()) ~keeper:"maker" ~declaration:changed
        ~binding_id:"send" ~expected_source_revision:d.source_revision ~key:"synthetic-key")));
  let original_grants = private_grant_snapshot base_path in
  let log_path = Authz_log.path_of_base_path ~base_path in
  let original_log = In_channel.with_open_bin log_path In_channel.input_all in
  with_declaration (fun ~base_path:replacement_base ~packages:_ ~directory:_ ~path:_ ~load:_ replacement_d ->
    restore_private_grants replacement_base original_grants;
    let replacement_config = Workspace_utils.default_config replacement_base in
    let replacement_connection = List.hd replacement_d.webhooks in
    Masc_test_rbac_fixture.with_fixture_eio ~base_path:replacement_base (fun accounts ->
      Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
        ~keeper_id:"replacement-webhook-owner" ~engine_name:"maker";
      let subject = Keeper_connection_subject.(keeper_subject "maker" |> Result.map_error no_principal_to_string) |> ok in
      check bool "same name has another canonical principal" true (Some subject <> !previous_subject);
      check bool "replacement cannot inherit the restored previous key" true
        (Result.is_error (G.read ~base_path:replacement_base ~subject
          ~declaration:replacement_d ~connection:replacement_connection));
      let previous = Option.get !previous_subject in
      check bool "an old subject address does not bypass current authority" true
        (Result.is_error (G.read ~base_path:replacement_base ~subject:previous
          ~declaration:replacement_d ~connection:replacement_connection));
      check bool "replacement can explicitly provision its own local connection" true
        (Result.is_ok (G.provision ~mode:Lane_webhook_grant.Set_key ~config:replacement_config ~caller:(caller ()) ~keeper:"maker"
          ~declaration:replacement_d ~binding_id:"receive" ~expected_source_revision:replacement_d.source_revision
          ~key:"synthetic-replacement-key"));
      check string "new principal reads only its newly approved bytes" "synthetic-replacement-key"
        (G.read ~base_path:replacement_base ~subject ~declaration:replacement_d ~connection:replacement_connection |> ok);
      let current = private_grant_snapshot replacement_base in
      check bool "new approval did not overwrite the restored old principal's files" true
        (List.for_all (fun row -> List.mem row current) original_grants)));
  check bool "the original private grants remain unchanged" true (private_grant_snapshot base_path=original_grants);
  check bool "the original authorization log remains unchanged" true
    (In_channel.with_open_bin log_path In_channel.input_all=original_log))
(* Real HTTP method dispatch and browser authentication, without a socket or a
   worker. Connection: close lets the collector await the complete response,
   including handlers that yield while reading the request body. *)
let http_request router ~meth ~path ~headers ~body =
  let authority = match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
    | Ok authority -> authority | Error `Malformed -> fail "invalid fixture authority" in
  Server_request_authority.with_current authority (fun () ->
    let headers = List.map (fun (name,value) -> name ^ ": " ^ value ^ "\r\n") headers |> String.concat "" in
    let raw = Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nConnection: close\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
      meth path headers (String.length body) body in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let bytes = Buffer.create 256 in
    let rec collect () = match Httpun.Server_connection.next_write_operation connection with
      | `Write vectors ->
          let written = List.fold_left (fun size (v : Bigstringaf.t Httpun.IOVec.t) ->
            Buffer.add_string bytes (Bigstringaf.substring v.buffer ~off:v.off ~len:v.len);
            size + v.len) 0 vectors in
          Httpun.Server_connection.report_write_result connection (`Ok written);
          collect ()
      | `Yield ->
          let ready, resolver = Eio.Promise.create () in
          Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve resolver ());
          Eio.Promise.await ready;
          collect ()
      | `Close _ -> () in
    collect ();
    let response = Buffer.contents bytes in
    let status = match String.split_on_char ' ' response with
      | _version :: status :: _ -> int_of_string status
      | _ -> fail "credential route returned no HTTP response" in
    status,response)

(* [http_request] answers with the whole response, so a test can search the
   headers too. This is the part after them. *)
let response_body response =
  let separator = "\r\n\r\n" in
  let width = String.length separator in
  let rec find at =
    if at + width > String.length response then fail "HTTP response has no body"
    else if String.equal (String.sub response at width) separator
    then String.sub response (at + width) (String.length response - at - width)
    else find (at + 1) in
  find 0

let credential_request router ~meth ~headers ~body =
  http_request router ~meth ~path:"/api/v1/keepers/maker/webhook-credentials" ~headers ~body

let conditional_body ?(flags=[`Bool true]) body key =
  let fields = Yojson.Safe.from_string body |> Yojson.Safe.Util.to_assoc |> List.remove_assoc "key" in
  let conditions = List.map (fun flag -> "create_only",flag) flags in
  Yojson.Safe.to_string (`Assoc (("key",`String key) :: conditions @ fields))

let check_first_credential ~post ~read ~body ~key =
  let other = "synthetic-competing-owner-key" in
  let post ?(conflict="credential_exists") body =
    let status,response = post body in
    check bool "response headers and body omit both credential values" false
      (List.exists (String_util.contains_substring response) [key;other]);
    if status = 409 then (
      let json = Yojson.Safe.from_string (response_body response) in
      check string "reason for the conflict" conflict Yojson.Safe.Util.(json |> member "code" |> to_string));
    status in
  let stale = Yojson.Safe.from_string body |> Yojson.Safe.Util.to_assoc
    |> List.remove_assoc "expected_source_revision" in
  let stale = Yojson.Safe.to_string (`Assoc (("expected_source_revision", `String (String.make 64 'a')) :: stale)) in
  check int "a stale document has a separate conflict" 409
    (post ~conflict:"declaration_changed" (conditional_body stale key));
  List.iter (fun flags ->
    check int "an invalid precondition cannot enable replacement" 400
      (post (conditional_body ~flags body other)))
    [[`Bool false]; [`Null]; [`String "true"]; [`Bool true; `Bool true]];
  let create key () = post (conditional_body body key) in
  let a,b = Eio.Fiber.pair (create key) (create other) in
  check (list int) "one concurrent publication wins" [200;409] (List.sort Int.compare [a;b]);
  let winner, loser = if a = 200 then key, other else other, key in
  check bool "the winning key is the one on disk" true (String.equal (read ()) winner);
  check int "repeating creation cannot rotate the key" 409 (create loser ());
  check bool "the first credential is unchanged" true (String.equal (read ()) winner);
  check int "the authorized explicit rotation route still works" 200
    (post (conditional_body ~flags:[] body loser));
  check bool "authorized rotation changed the credential" true (String.equal (read ()) loser)

let test_personal_http_method_and_csrf () =
  with_declaration (fun ~base_path ~packages ~directory:_ ~path:_ ~load:_ _ ->
    Eio_main.run (fun env ->
      Masc_test_deps.with_server_eio_ready @@ fun () ->
      Masc_test_deps.init_eio_clock env;
      let clock = Eio.Stdenv.clock env in
      Eio.Time.with_timeout_exn clock 15. (fun () -> Eio.Switch.run (fun sw ->
        Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
          ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
          Masc_test_rbac_fixture.with_fixture ~base_path (fun accounts ->
            Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
              ~keeper_id:"http-webhook-owner" ~engine_name:"maker";
            let config_root = Filename.concat base_path ".masc/config" in
            let directory = Lane_addon_config.directory ~config_root in
            Fs_compat.mkdir_p directory;
            let source_text = source () |> String.split_on_char '\n'
              |> List.map (fun line -> if String.starts_with ~prefix:"manifest_path=" line then
                Printf.sprintf "manifest_path=%S" (Filename.concat packages "lane.toml") else line)
              |> String.concat "\n" in
            let path = Filename.concat directory "fixture.toml" in
            write path source_text;
            let declaration = Lane_addon_config.load_source ~packages
              ~manifest_scope:(Declared_authority base_path) ~source_path:path ~source_text |> ok in
            Masc_test_deps.with_workspace base_path (fun () ->
                let previous = Server_auth.For_testing.snapshot_server_state () in
                Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous) (fun () ->
                  Server_auth.For_testing.restore_server_state
                    (Some (Mcp_server.For_testing.create_state ~base_path));
                  Masc_test_deps.with_server_state_ready @@ fun () ->
                  let router = Server_routes_http_routes_keepers.add_routes ~sw ~clock (Http_server_eio.Router.create ()) in
                  let key = "synthetic-http-owner-key-do-not-echo" in
                  let body = Yojson.Safe.to_string (`Assoc ["installation_id",`String "installation";
                    "binding_id",`String "receive";"expected_source_revision",`String (Agent_core_sha256.to_hex declaration.source_revision);
                    "key",`String key]) in
                  let subject = Keeper_connection_subject.(keeper_subject "maker" |> Result.map_error no_principal_to_string) |> ok in
                  let read () = Lane_webhook_grant.read ~base_path ~subject ~declaration
                    ~connection:(List.hd declaration.webhooks) in
                  let request meth headers =
                    let status,response = credential_request router ~meth ~headers ~body in
                    check bool "HTTP response never echoes the submitted key" false
                      (String_util.contains_substring response key);
                    status in
                  let no_grant label =
                    check bool label true (Result.is_error (read ()));
                    check bool "refusal creates no private credential directory" false
                      (Sys.file_exists (Filename.concat (Common.masc_dir_from_base_path ~base_path) "secrets/webhook-keepers")) in
                  check int "GET with a credential body has no mutation route" 404
                    (request "GET" (Masc_test_rbac_fixture.worker_headers accounts));
                  no_grant "GET did not provision";
                  let without_csrf = Masc_test_rbac_fixture.worker_headers ~unsafe:true accounts
                    |> List.filter (fun (name,_) -> not (String.equal (String.lowercase_ascii name) "x-masc-csrf-token")) in
                  check int "owner POST without CSRF is refused" 403 (request "POST" without_csrf);
                  no_grant "CSRF refusal did not provision";
                  check int "admin cannot provision a person's private connection" 403
                    (request "POST" (Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts));
                  no_grant "foreign principal did not provision";
                  check_first_credential ~body ~key ~read:(fun () -> read () |> ok)
                    ~post:(fun body -> credential_request router ~meth:"POST" ~body
                      ~headers:(Masc_test_rbac_fixture.worker_headers ~unsafe:true accounts));
                  check int "owner POST with CSRF provisions" 200
                    (request "POST" (Masc_test_rbac_fixture.worker_headers ~unsafe:true accounts));
                  check string "only the authorized POST persisted the key" key (read () |> ok);
                  let admin_get_status, _ =
                    http_request router ~meth:"GET" ~path:"/api/v1/keepers/maker/webhooks"
                      ~headers:(Masc_test_rbac_fixture.admin_headers accounts) ~body:"" in
                  check int "admin cannot inspect a person's private webhook status" 403 admin_get_status;
                  let owner_get_status, owner_get_response =
                    http_request router ~meth:"GET" ~path:"/api/v1/keepers/maker/webhooks"
                      ~headers:(Masc_test_rbac_fixture.worker_headers accounts) ~body:"" in
                  check int "owner can inspect their Keeper's webhook status" 200 owner_get_status;
                  check bool "GET /webhooks never exposes key bytes" false
                    (String_util.contains_substring owner_get_response key)))))))))

(* A poke names the binding's owner from the installation's attached run, so
   the HTTP test below attaches its declarations. Declaration parsing,
   reconcile and the runtime's entries are real. The fixture replaces the
   worker and can supply a station inbox. The owner is read from the run's
   entry, which reconcile adds before any worker starts. *)
let worker_backend configure : Lane_addon_runtime.For_testing.backend =
  let engine = Lane_addon_lifecycle.Docker_engine "fixture-engine" in
  { start = (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~package:_ ~binding:_
              ~on_authority ~is_live_instance:_ ~on_created ->
      match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
      | Error detail -> Error (Lane_addon_lifecycle.Worker_failed detail)
      | Ok image ->
      let connection : Lane_addon_runtime.For_testing.connection =
        { browser = None; host = None
        ; await_exit = (fun () -> Eio.Fiber.await_cancel ())
        ; resolved_image = Some image
        ; observe = (fun ~binding:_ ~sources:_ -> Ok { Lane_addon_types.rows = []; coverage = [] })
        ; exported_tools = (fun () -> [])
        ; call_exported_tool = (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments:_ ->
            Error (Lane_addon_call_context.Transport_error "no exported tools"))
        ; explain = (fun ~principal:_ ~name:_ ~arguments:_ -> Ok None)
        ; operator_schema = (fun () -> None)
        ; observation_effect = (fun _ -> Lane_addon_call_context.May_change)
        ; call_operator = (fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable)
        ; action_schema = (fun () -> None)
        ; act = (fun ~arguments:_ -> Error "the fixture worker offers no action")
        ; stop = (fun () -> Ok (Lane_addon_lifecycle.Released { engine; container_id = Some instance_id }))
        ; resource = Lane_addon_lifecycle.Container_resource instance_id } in
      let connection = configure connection in
      match on_authority (Lane_addon_lifecycle.Container_authority { runtime = Lane_addon_types.Docker; engine }) with
      | Error detail -> Error (Lane_addon_lifecycle.Persistence_failed detail)
      | Ok () -> on_created connection; Ok connection)
  ; package_ready = (fun ~package:_ -> Ok ())
  ; acquire = (fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_
                ~read_browser_document:_ ~binding:_ -> Ok (`List []))
  ; recover_stop = (fun ~state_owner:_ ~instance_id:_ ~authority ~resource ->
      match authority, resource with
      | Lane_addon_lifecycle.Container_authority { engine; _ }, None ->
        Ok (Lane_addon_lifecycle.Released { engine; container_id = None })
      | Lane_addon_lifecycle.Container_authority { engine; _ }, Some (Lane_addon_lifecycle.Container_resource id) ->
        Ok (Lane_addon_lifecycle.Released { engine; container_id = Some id })
      | Lane_addon_lifecycle.Container_authority _, Some (Lane_addon_lifecycle.Native_resource _)
      | Lane_addon_lifecycle.Native_admission _, (None | Some _) ->
        Error (Lane_addon_lifecycle.Cleanup_unconfirmed "container fixture cannot release native resources"))
  ; condition_met = (fun ~runtime:_ _ -> true)
  ; sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok []) }
let idle_worker_backend = worker_backend Fun.id
let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001; loop ()) in loop ()
let live_installations config =
  Lane_addon_inventory.live_instances ~config |> List.filter_map (fun (instance : Lane_addon_inventory.inventory_instance) ->
    Option.map (fun (owner : Lane_addon_retained_binding.configuration_owner) -> owner.id) instance.configuration)
(* Attaches every declaration in [directory]. Reconcile adds a run's entry
   before it returns, so an installation without one was refused, and the
   issues it kept say why. *)
let attach ~config ~directory installation_id =
  Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> ok;
  if not (List.mem installation_id (live_installations config)) then
    failf "%s has no attached run; reconcile issues: %s" installation_id
      (Lane_addon_snapshot.configuration_json (Lane_addon_instance.manager config)
         ~reader:{ Lane_addon_visibility.access = Lane_addon_sources.Operator_configuration;
           keeper_caller = Keeper_access.Unresolved_turn }
       |> Yojson.Safe.Util.member "issues" |> Yojson.Safe.to_string)
(* Removes the declarations and waits until their runs are gone, so the test's switch can end. *)
let detach_all ~clock ~config ~directory =
  Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
  ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> ok);
  await clock (fun () -> live_installations config = [])

let check_poke_amounts ~router ~accounts ~revision =
  let open Yojson.Safe.Util in
  let poke (literal, offered, stored) =
    let body = Printf.sprintf
        {|{"installation_id":"installation","binding_id":"receive","expected_source_revision":%S,"payload":{"amount":%s}}|}
        revision literal in
    let status, response = http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-poke"
        ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts) ~body in
    check int "the server accepts the test signal" 202 status;
    let ack = Yojson.Safe.from_string (response_body response) in
    check bool ("offer for " ^ literal) offered (ack |> member "offered" |> to_bool);
    let event = ack |> member "event_id" |> to_string in
    let status, response = http_request router ~meth:"GET" ~path:("/api/v1/lane-webhook-receipts/" ^ event)
        ~headers:(Masc_test_rbac_fixture.admin_headers accounts) ~body:"" in
    check int "the receipt is readable" 200 status;
    let receipt = Yojson.Safe.from_string (response_body response) in
    check bool ("amount keeps its JSON type and value for " ^ literal) true
      (member "amount" (member "payload" receipt) = stored)
  in
  List.iter poke [
    "50000", true, `Int 50_000;
    "50000.0", false, `Float 50_000.;
    "5e4", false, `Float 50_000.;
    "49999.9999999999999", false, `Float 50_000.;
    "123456789012345678901", true, `Intlit "123456789012345678901";
  ]

let test_installation_http_provision_and_inventory () =
  with_declaration (fun ~base_path ~packages ~directory:_ ~path:_ ~load:_ _ ->
    Eio_main.run (fun env ->
      Masc_test_deps.with_server_eio_ready @@ fun () ->
      Masc_test_deps.init_eio_clock env;
      let clock = Eio.Stdenv.clock env in
      Eio.Time.with_timeout_exn clock 15. (fun () -> Eio.Switch.run (fun sw ->
        Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
          ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
          Masc_test_rbac_fixture.with_fixture ~base_path (fun accounts ->
            let config_root = Filename.concat base_path ".masc/config" in
            let directory = Lane_addon_config.directory ~config_root in
            Fs_compat.mkdir_p directory;
            let source_text = source ~identity:{|{kind="installation"}|}
                ~deliver_when:{|{"/amount"={gte=50000}}|} ()
              |> String.split_on_char '\n'
              |> List.map (fun line -> if String.starts_with ~prefix:"manifest_path=" line then
                Printf.sprintf "manifest_path=%S" (Filename.concat packages "lane.toml") else line)
              |> String.concat "\n" in
            let path = Filename.concat directory "fixture.toml" in
            write path source_text;
            let declaration = Lane_addon_config.load_source ~packages
              ~manifest_scope:(Declared_authority base_path) ~source_path:path ~source_text |> ok in
            Masc_test_deps.with_workspace base_path (fun () ->
                let previous = Server_auth.For_testing.snapshot_server_state () in
                Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous) (fun () ->
                  Server_auth.For_testing.restore_server_state
                    (Some (Mcp_server.For_testing.create_state ~base_path));
                  Masc_test_deps.with_server_state_ready @@ fun () ->
                  let config = Workspace.default_config base_path in
                  Lane_addon_runtime.For_testing.reset ();
                  Lane_addon_runtime.For_testing.with_backend idle_worker_backend @@ fun () ->
                  attach ~config ~directory "installation";
                  let router = Server_routes_http_routes_lane_webhooks.add_routes (Http_server_eio.Router.create ()) in
                  let key = "synthetic-install-secret-never-echo" in
                  let body = Yojson.Safe.to_string (`Assoc [
                    "installation_id", `String "installation";
                    "binding_id", `String "receive";
                    "expected_source_revision", `String (Agent_core_sha256.to_hex declaration.source_revision);
                    "key", `String key;
                  ]) in
                  let contains_key response = String_util.contains_substring response key in
                  let worker_list_status, _ =
                    http_request router ~meth:"GET" ~path:"/api/v1/lane-addons/webhooks?installation_id=installation"
                      ~headers:(Masc_test_rbac_fixture.worker_headers accounts) ~body:"" in
                  check int "worker cannot read admin webhook inventory" 403 worker_list_status;
                  let admin_list_status, admin_list_before =
                    http_request router ~meth:"GET" ~path:"/api/v1/lane-addons/webhooks?installation_id=installation"
                      ~headers:(Masc_test_rbac_fixture.admin_headers accounts) ~body:"" in
                  check int "admin reads webhook inventory" 200 admin_list_status;
                  check bool "inventory never contains key" false (contains_key admin_list_before);
                  check string "inspect reports missing before installation provision" "missing"
                    (B.credential_status_to_string (B.inspect_connection ~base_path ~declaration (List.hd declaration.webhooks)));
                  let poke_body = Yojson.Safe.to_string (`Assoc [
                    "installation_id", `String "installation";
                    "binding_id", `String "receive";
                    "payload", `Assoc ["trigger_kind", `String "call_poke"; "note", `String "wake-now";
                                       "amount", `Int 50_000];
                  ]) in
                  let unprovisioned_poke_status, _ =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-poke"
                      ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts) ~body:poke_body in
                  check int "poke before credential provision returns 503" 503 unprovisioned_poke_status;
                  let worker_post_status, _ =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-credentials"
                      ~headers:(Masc_test_rbac_fixture.worker_headers ~unsafe:true accounts) ~body in
                  check int "worker cannot provision installation credential" 403 worker_post_status;
                  let without_csrf = Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts
                    |> List.filter (fun (name, _) -> not (String.equal (String.lowercase_ascii name) "x-masc-csrf-token")) in
                  let no_csrf_status, _ =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-credentials"
                      ~headers:without_csrf ~body in
                  check int "admin POST without CSRF is refused" 403 no_csrf_status;
                  let file = Filename.concat (Common.masc_dir_from_base_path ~base_path)
                    "secrets/lane-webhooks/installation/receive/signing" in
                  let read () =
                    check int "published credential is private" 0o600 ((Unix.stat file).st_perm land 0o777);
                    In_channel.with_open_bin file In_channel.input_all in
                  check_first_credential ~body ~key ~read
                    ~post:(fun body -> http_request router ~meth:"POST"
                      ~path:"/api/v1/lane-addons/webhook-credentials"
                      ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts) ~body);
                  let ok_status, ok_response =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-credentials"
                      ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts) ~body in
                  check int "admin browser session with CSRF provisions installation key" 200 ok_status;
                  check bool "provision response never echoes key" false (contains_key ok_response);
                  check string "inspect reports ready after installation provision" "ready"
                    (B.credential_status_to_string (B.inspect_connection ~base_path ~declaration (List.hd declaration.webhooks)));
                  let outbound_poke_body = Yojson.Safe.to_string (`Assoc [
                    "installation_id", `String "installation";
                    "binding_id", `String "send";
                  ]) in
                  let outbound_poke_status, _ =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-poke"
                      ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts) ~body:outbound_poke_body in
                  check int "poking outbound binding returns 404" 404 outbound_poke_status;
                  let worker_poke_status, _ =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-poke"
                      ~headers:(Masc_test_rbac_fixture.worker_headers ~unsafe:true accounts) ~body:poke_body in
                  check int "worker cannot poke installation webhook" 403 worker_poke_status;
                  let no_csrf_poke_status, _ =
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-poke"
                      ~headers:without_csrf ~body:poke_body in
                  check int "admin poke without CSRF is refused" 403 no_csrf_poke_status;
                  let send_at revision =
                    let fields = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string poke_body) in
                    let body = Yojson.Safe.to_string (`Assoc (("expected_source_revision",revision)::fields)) in
                    http_request router ~meth:"POST" ~path:"/api/v1/lane-addons/webhook-poke"
                      ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true accounts) ~body
                  in
                  let other_document = Agent_core_sha256.(to_hex (digest_string "an earlier document")) in
                  check int "test triggers reject stale declarations" 409 (fst (send_at (`String other_document)));
                  check int "text that names no document is a bad request" 400 (fst (send_at (`String "older")));
                  check int "explicit null cannot disable revision checking" 400 (fst (send_at `Null));
                  let poke_status, poke_resp = send_at (`String (Agent_core_sha256.to_hex declaration.source_revision)) in
                  check int "admin poke admits durable signed receipt" 202 poke_status;
                  let poke_json = Yojson.Safe.from_string (response_body poke_resp) in
                  let poke_event_id = Yojson.Safe.Util.(poke_json |> member "event_id" |> to_string) in
                  check bool "poke event_id has webhook prefix" true
                    (String.starts_with ~prefix:"webhook:" poke_event_id);
                  check bool "the poke reply names no delivery ID" false
                    (List.mem_assoc "delivery_id" (Yojson.Safe.Util.to_assoc poke_json));
                  let evidence =
                    Lane_webhook_ingress.read_evidence
                      ~config:(Workspace.default_config base_path)
                      ~access:Lane_addon_sources.Operator_configuration
                      ~event_id:poke_event_id
                    |> ok |> Option.get
                  in
                  check string "poke payload readable via evidence" "wake-now"
                    Yojson.Safe.Util.(evidence |> member "payload" |> member "note" |> to_string);
                  check string "masc_v1 poke evidence protocol" "masc_v1"
                    Yojson.Safe.Util.(evidence |> member "protocol" |> to_string);
                  let receipt_fields = Yojson.Safe.Util.to_assoc evidence in
                  check bool "the poke is retained as a test signal" true
                    (List.assoc_opt "test_signal" receipt_fields = Some (`Bool true));
                  check bool "a test signal names no delivery ID" true
                    (List.assoc_opt "delivery_id" receipt_fields = Some `Null);
                  check_poke_amounts ~router ~accounts
                    ~revision:(Agent_core_sha256.to_hex declaration.source_revision);
                  (* Verify personal Keeper binding refuses unauthorized poke BEFORE touching disk credentials,
                     and non-masc_v1 (github_v1) installation poke round-trips cleanly via read_evidence. *)
                  let keeper_source = source ~identity:{|{kind="keeper",keeper="private_maker"}|} ()
                    |> String.split_on_char '\n'
                    |> List.map (fun line ->
                         if String.equal line {|id="installation"|} then {|id="keeper-inst"|}
                         else if String.starts_with ~prefix:"manifest_path=" line then
                           Printf.sprintf "manifest_path=%S" (Filename.concat packages "lane.toml")
                         else line)
                    |> String.concat "\n" in
                  write (Filename.concat directory "keeper.toml") keeper_source;
                  (match
                     Lane_webhook_ingress.poke ~expected_source_revision:None
                       ~config:(Workspace.default_config base_path)
                       ~installation_id:"keeper-inst"
                       ~binding_id:"receive"
                       ~can_trigger_keeper:(fun _ -> false)
                       ~payload:(`Assoc ["note", `String "denied"])
                   with
                   | Error Lane_webhook_ingress.Authentication_failed -> ()
                   | Error _ -> fail "unauthorized keeper poke must fail with Authentication_failed before reading key"
                   | Ok _ -> fail "unauthorized keeper poke must be rejected");
                  (* An id is free text. A person can name an installation in Korean. *)
                  let gh_id = "회의봇" in
                  let gh_source = source ~identity:{|{kind="installation"}|} ()
                    |> String.split_on_char '\n'
                    |> List.map (fun line ->
                         if String.equal line {|id="installation"|} then Printf.sprintf "id=\"%s\"" gh_id
                         else if String.starts_with ~prefix:"protocol=" line then {|protocol="github_v1"|}
                         else if String.starts_with ~prefix:"manifest_path=" line then
                           Printf.sprintf "manifest_path=%S" (Filename.concat packages "lane.toml")
                         else line)
                    |> String.concat "\n" in
                  let gh_path = Filename.concat directory "gh.toml" in
                  write gh_path gh_source;
                  let gh_decl = Lane_addon_config.load_source ~packages
                    ~manifest_scope:(Declared_authority base_path) ~source_path:gh_path ~source_text:gh_source |> ok in
                  attach ~config ~directory gh_id;
                  let () =
                    B.provision_installation ~mode:Lane_webhook_grant.Set_key ~config:(Workspace.default_config base_path)
                      ~installation_id:gh_id ~binding_id:"receive"
                      ~expected_source_revision:gh_decl.source_revision ~key:"gh-secret"
                    |> Result.map_error Lane_webhook_grant.error_to_string |> ok
                  in
                  let gh_receipt =
                    Lane_webhook_ingress.poke ~expected_source_revision:None
                      ~config:(Workspace.default_config base_path)
                      ~installation_id:gh_id
                      ~binding_id:"receive"
                      ~can_trigger_keeper:(fun _ -> true)
                      ~payload:(`Assoc ["action", `String "opened"; "number", `Int 7])
                    |> Result.map_error (fun _ -> "github_v1 poke failed") |> ok
                  in
                  let gh_evidence =
                    Lane_webhook_ingress.read_evidence
                      ~config:(Workspace.default_config base_path)
                      ~access:Lane_addon_sources.Operator_configuration
                      ~event_id:gh_receipt.Lane_webhook_ingress.event_id
                    |> ok |> Option.get
                  in
                  check string "github_v1 poke evidence protocol" "github_v1"
                    Yojson.Safe.Util.(gh_evidence |> member "protocol" |> to_string);
                  check string "github_v1 poke payload readable directly via evidence" "opened"
                    Yojson.Safe.Util.(gh_evidence |> member "payload" |> member "action" |> to_string);
                  let delivery = {|{"action":"opened","number":7}|} in
                  let delivery_status, _ =
                    http_request router ~meth:"POST"
                      ~path:(C.endpoint_path ~installation_id:gh_id ~binding_id:"receive")
                      ~headers:["X-GitHub-Event", "pull_request"; "X-GitHub-Delivery", "gh-1";
                        "X-Hub-Signature-256",
                          "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:"gh-secret" delivery))]
                      ~body:delivery in
                  check int "a sender reaches the installation at its address" 202 delivery_status;
                  detach_all ~clock ~config ~directory))))))))

(* A connection with a Keeper's identity makes the installation private to that
   Keeper. Its owner is a person, not the Keeper, and may act on it by id. *)
let test_a_person_is_shown_the_installations_of_their_own_keeper () =
  with_declaration (fun ~base_path ~packages ~directory:_ ~path:_ ~load:_ _ ->
    Eio_main.run (fun env ->
      Masc_test_deps.with_server_eio_ready @@ fun () ->
      Masc_test_deps.init_eio_clock env;
      let clock = Eio.Stdenv.clock env in
      Eio.Time.with_timeout_exn clock 15. (fun () -> Eio.Switch.run (fun sw ->
        Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
          ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
          Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:["mailer"] (fun accounts ->
            Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
              ~keeper_id:"own" ~engine_name:"maker";
            let config = Workspace.default_config base_path in
            let directory = Lane_addon_config.directory ~config_root:(Filename.concat base_path ".masc/config") in
            Fs_compat.mkdir_p directory;
            let declare id keeper =
              let source_text = source ~identity:(Printf.sprintf "{kind=\"keeper\",keeper=%S}" keeper) ()
                |> String.split_on_char '\n'
                |> List.map (fun line ->
                  if String.equal line {|id="installation"|} then Printf.sprintf "id=%S" id
                  else if String.starts_with ~prefix:"manifest_path=" line then
                    Printf.sprintf "manifest_path=%S" (Filename.concat packages "lane.toml")
                  else line)
                |> String.concat "\n" in
              let path = Filename.concat directory (id ^ ".toml") in
              write path source_text;
              let declaration = Lane_addon_config.load_source ~packages
                ~manifest_scope:(Declared_authority base_path) ~source_path:path ~source_text |> ok in
              List.iter (fun binding_id ->
                Lane_webhook_grant.provision ~mode:Lane_webhook_grant.Set_key ~config ~caller:(Keeper_access.caller_of_keeper_turn keeper)
                  ~keeper ~declaration ~binding_id ~expected_source_revision:declaration.source_revision
                  ~key:"synthetic-list-key"
                |> Result.map_error Lane_webhook_grant.error_to_string |> ok) ["receive";"send"] in
            declare "of-the-member" "maker";
            declare "of-the-operator" "mailer";
            Masc_test_deps.with_workspace base_path (fun () ->
                let previous = Server_auth.For_testing.snapshot_server_state () in
                Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous) (fun () ->
                  Server_auth.For_testing.restore_server_state
                    (Some (Mcp_server.For_testing.create_state ~base_path));
                  Masc_test_deps.with_server_state_ready @@ fun () ->
                  Lane_addon_runtime.For_testing.reset ();
                  Lane_addon_runtime.For_testing.with_backend idle_worker_backend @@ fun () ->
                  attach ~config ~directory "of-the-member";
                  attach ~config ~directory "of-the-operator";
                  let router = Server_routes_http_routes_lane_addons.add_routes ~sw ~clock
                    (Http_server_eio.Router.create ()) in
                  let get headers query =
                    http_request router ~meth:"GET" ~path:("/api/v1/lane-addons" ^ query) ~headers ~body:"" in
                  let listed headers =
                    let status, response = get headers "" in
                    check int "the list answers" 200 status;
                    let open Yojson.Safe.Util in
                    Yojson.Safe.from_string (response_body response) |> member "instances" |> to_list
                    |> List.map (fun instance ->
                      instance |> member "configuration" |> member "id" |> to_string,
                      instance |> member "instance_id" |> to_string)
                    |> List.sort compare in
                  let member_headers = Masc_test_rbac_fixture.worker_headers accounts in
                  let all = listed (Masc_test_rbac_fixture.admin_headers accounts) in
                  check (list string) "an administrator is shown both" ["of-the-member"; "of-the-operator"]
                    (List.map fst all);
                  check (list string) "the member is shown their own Keeper's" ["of-the-member"]
                    (List.map fst (listed member_headers));
                  List.iter (fun (label, path) ->
                    check (list int) label [200; 400]
                      (List.map (fun (_, id) -> fst (get member_headers (path ^ "?instance_id=" ^ id))) all))
                    ["and opens only that one by its id", ""; "and only its lanes", "/slice"];
                  detach_all ~clock ~config ~directory))))))))

let test_all_webhook_protocols_and_dynamic_ports () =
  with_declaration (fun ~base_path ~packages:_ ~directory:_ ~path:_ ~load d ->
    let with_protocol ?tolerance proto =
      let proto_str = C.protocol_to_string proto in
      let rewrite item = match C.to_json item with
        | `Assoc fields ->
            let fields = List.remove_assoc "protocol" fields |> List.remove_assoc "timestamp_tolerance_seconds" in
            let extra = match item.C.direction, tolerance with
              | Inbound _, Some tol -> ["timestamp_tolerance_seconds", `Int tol]
              | Inbound _, None | Outbound _, (Some _ | None) -> [] in
            `Assoc (("protocol", `String proto_str) :: fields @ extra)
        | _ -> fail "connection object" in
      let bindings = List.filter (fun (item : C.t) ->
        match item.direction with Inbound _ -> true | Outbound _ -> not (C.inbound_only proto)) d.webhooks in
      let webhooks = C.parse (`List (List.map rewrite bindings)) |> ok in
      { d with webhooks }
    in
    let secret = "multi-protocol-shared-secret-32b" in
    let reader ~ownership_root:_ ~path:_ = Ok (Some secret) in
    let now = 1_700_000_000. in
    let sample_payload = `Assoc [
      "patch_id", `String "ci-watch";
      "cable_id", `String "notify";
      "action_id", `String "lane_act";
      "subject_key", `String "pr-42";
      "source_event_id", `String "ev-1";
    ] in
    let check_roundtrip ?tolerance ?(carries_id = true) proto delivery_id =
      let decl = with_protocol ?tolerance proto in
      let inbound = input ~base_path ~read_secret:reader decl |> bound in
      let outbound = output ~base_path ~read_secret:reader decl |> bound in
      let encoded = Lane_webhook_wire.encode ~outbound ~now ~delivery_id ~payload:sample_payload |> ok in
      let accepted =
        Lane_webhook_wire.authenticate ~inbound ~now ~headers:encoded.headers ~body:encoded.body
        |> Result.map_error (function
          | Lane_webhook_wire.Invalid_authentication -> "invalid auth"
          | Invalid_payload detail -> detail) |> ok in
      let sent_as =
        if carries_id then Lane_webhook_wire.Named delivery_id else Lane_webhook_wire.Unnamed in
      check bool (C.protocol_to_string proto ^ " authenticates under the id it was sent with") true
        (accepted.delivery = sent_as);
      (* Each rendering checked here carries its id in a header, if at all. *)
      let id_headers = ["idempotency-key"; "x-github-delivery"; "linear-delivery"; "x-delivery-id"] in
      let bare = List.filter (fun (name, _) -> not (List.mem (String.lowercase_ascii name) id_headers))
          encoded.headers in
      let unnamed = Lane_webhook_wire.authenticate ~inbound ~now ~headers:bare ~body:encoded.body
        |> Result.map_error (function
          | Lane_webhook_wire.Invalid_authentication -> "invalid auth"
          | Invalid_payload detail -> detail) |> ok in
      check bool (C.protocol_to_string proto ^ " names no delivery without its id header") true
        (unnamed.delivery = Lane_webhook_wire.Unnamed);
      (match proto with
       | C.Bearer_v1 ->
           check bool "bearer_v1 rejects wrong token" true
             (Result.is_error (Lane_webhook_wire.authenticate ~inbound ~now
                ~headers:["Authorization", "Bearer wrong-token"] ~body:encoded.body))
       | C.Masc_v1 | C.Standard_v1 | C.Github_v1 | C.Stripe_v1 | C.Slack_v1
       | C.Discord_v1 | C.Linear_v1 | C.Vercel_v1 | C.Cloudevents_v1 | C.Cloudevents_hmac_v1 | C.Hmac_sha256_v1 ->
           check bool (C.protocol_to_string proto ^ " rejects tampered body") true
             (Result.is_error (Lane_webhook_wire.authenticate ~inbound ~now ~headers:encoded.headers ~body:(encoded.body ^ " "))))
    in
    check_roundtrip C.Github_v1 "gh-deliv-1";
    (* Stripe and Slack name a delivery by the event ID in their own event
       bodies, which an outbound rendering does not have. *)
    check_roundtrip ~tolerance:300 ~carries_id:false C.Stripe_v1 "stripe-deliv-1";
    check_roundtrip ~tolerance:300 ~carries_id:false C.Slack_v1 "slack-deliv-1";
    check_roundtrip C.Linear_v1 "lin-deliv-1";
    check_roundtrip ~tolerance:300 C.Linear_v1 "lin-with-default-tolerance";
    check_roundtrip C.Hmac_sha256_v1 "hmac-deliv-1";
    check_roundtrip C.Bearer_v1 "bearer-deliv-1";
    check bool "bearer_v1 rejects CRLF header injection key" true
      (Result.is_error (Lane_webhook_grant.decode_key C.Bearer_v1 "good\r\nX-Evil: 1"));
    (* Verify Stripe out-of-window timestamp fails *)
    let stripe_decl = with_protocol ~tolerance:60 C.Stripe_v1 in
    let stripe_in = input ~base_path ~read_secret:reader stripe_decl |> bound in
    let stripe_out = output ~base_path ~read_secret:reader stripe_decl |> bound in
    let stripe_msg = Lane_webhook_wire.encode ~outbound:stripe_out ~now ~delivery_id:"evt_old" ~payload:sample_payload |> ok in
    check bool "stripe rejects stale timestamp" true
      (Result.is_error (Lane_webhook_wire.authenticate ~inbound:stripe_in ~now:(now +. 120.) ~headers:stripe_msg.headers ~body:stripe_msg.body));
    (* Verify Slack url_verification challenge & outbound Block Kit formatting *)
    let slack_decl = with_protocol ~tolerance:300 C.Slack_v1 in
    let slack_out = output ~base_path ~read_secret:reader slack_decl |> bound in
    let slack_msg = Lane_webhook_wire.encode ~outbound:slack_out ~now ~delivery_id:"sl-1" ~payload:sample_payload |> ok in
    let slack_json = Yojson.Safe.from_string slack_msg.body in
    check bool "slack outbound formats text field" true (Yojson.Safe.Util.member "text" slack_json <> `Null);
    check (option string) "slack challenge detected" (Some "abc-challenge")
      (Lane_webhook_wire.slack_challenge ~protocol:C.Slack_v1
         (`Assoc ["type", `String "url_verification"; "challenge", `String "abc-challenge"]));
    check (option string) "non-slack ignores challenge" None
      (Lane_webhook_wire.slack_challenge ~protocol:C.Github_v1
         (`Assoc ["type", `String "url_verification"; "challenge", `String "abc-challenge"]));
    (* A Slack command names its press by its signed bytes, which carry the
       one-use trigger. A retry signed at a new time is the same press. A form
       without a trigger or action time names no delivery. *)
    let slack_in = input ~base_path ~read_secret:reader slack_decl |> bound in
    let press ~at body =
      let ts = Printf.sprintf "%.0f" at in
      let headers = ["Content-Type", "application/x-www-form-urlencoded";
                     "X-Slack-Request-Timestamp", ts;
                     "X-Slack-Signature", "v0=" ^ B.hex_mac slack_out ~message:("v0:" ^ ts ^ ":" ^ body)] in
      match Lane_webhook_wire.authenticate_http ~inbound:slack_in ~now ~headers ~body with
      | Ok (Lane_webhook_wire.Delivery accepted) -> accepted.delivery
      | Ok Lane_webhook_wire.Slack_ssl_check -> fail "a command is not an SSL check"
      | Error _ -> fail "a signed Slack command is accepted" in
    let command = "command=%2Fstatus&text=go&team_id=T1&channel_id=C1&user_id=U1" in
    let pressed = press ~at:now (command ^ "&trigger_id=t-1") in
    check bool "a Slack command with a trigger is named" true (pressed <> Lane_webhook_wire.Unnamed);
    check bool "a Slack command retried at a new time is the same press" true
      (press ~at:(now +. 1.) (command ^ "&trigger_id=t-1") = pressed);
    check bool "another trigger is another press" true
      (press ~at:now (command ^ "&trigger_id=t-2") <> pressed);
    check bool "a Slack form without a trigger or action time names no delivery" true
      (press ~at:now command = Lane_webhook_wire.Unnamed);
    (* Verify Discord outbound formatting & inbound config refusal *)
    let discord_outbound_json = `List [`Assoc [
      "id", `String "alert"; "direction", `String "outbound"; "protocol", `String "discord_v1";
      "identity", `Assoc ["kind", `String "keeper"; "keeper", `String "maker"];
      "action_id", `String "lane_act"; "destination", `String "https://discord.com/api/webhooks/1/tok";
      "secret_name", `String "signing";
    ]] in
    let discord_decl = { d with webhooks = C.parse discord_outbound_json |> ok } in
    let discord_out = B.For_testing.resolve_outbound ~declaration:discord_decl ~owner:(Ok (Some "maker"))
        ~keeper_admitted:true ~read_secret:reader ~base_path ~binding_id:"alert" |> bound in
    let discord_msg = Lane_webhook_wire.encode ~outbound:discord_out ~now ~delivery_id:"dc-1" ~payload:sample_payload |> ok in
    let discord_json = Yojson.Safe.from_string discord_msg.body in
    check bool "discord outbound formats embeds" true (Yojson.Safe.Util.member "embeds" discord_json <> `Null);
    check bool "discord inbound refused by parser" true
      (Result.is_error (C.parse (`List [`Assoc [
        "id", `String "bad"; "direction", `String "inbound"; "protocol", `String "discord_v1";
        "identity", `Assoc ["kind", `String "installation"];
        "output_id", `String "received"; "secret_name", `String "signing";
      ]])));
    (* Verify Shopify Base64 HMAC and GitLab X-Gitlab-Token inbound headers *)
    let hmac_decl = with_protocol C.Hmac_sha256_v1 in
    let hmac_in = input ~base_path ~read_secret:reader hmac_decl |> bound in
    let hmac_out = output ~base_path ~read_secret:reader hmac_decl |> bound in
    let shopify_body = {|{"id":"order-99"}|} in
    let shopify_sig = B.mac hmac_out ~message:shopify_body |> Base64.encode_string in
    check string "hmac_sha256_v1 accepts Shopify Base64 header, named by the body id" "order-99"
      (named (Lane_webhook_wire.authenticate ~inbound:hmac_in ~now
         ~headers:["X-Shopify-Hmac-Sha256", shopify_sig] ~body:shopify_body |> wire_ok));
    let sentry_body = {|{"action":"created","data":{"issue":{"id":"s-1"}}}|} in
    let digest = B.hex_mac hmac_out ~message:sentry_body in
    let receive ?(header = "Sentry-Hook-Signature") ?request body =
      let id = match request with Some request -> ["X-Request-Id", request] | None -> [] in
      Lane_webhook_wire.authenticate ~inbound:hmac_in ~now ~body
        ~headers:((header, B.hex_mac hmac_out ~message:body) :: id) |> wire_ok in
    check string "a top-level id identifies a Sentry delivery without an ID header" "delivery-7"
      (named (receive {|{"id":"delivery-7"}|}));
    let unnamed = receive sentry_body in
    check bool "a Sentry body without an id names no delivery, whatever its bytes" true
      (unnamed.delivery = Lane_webhook_wire.Unnamed);
    check bool "the X- alias authenticates the same unnamed delivery" true
      (receive ~header:"X-Sentry-Hook-Signature" sentry_body = unnamed);
    check string "a request id names a Sentry delivery as it names any other" "request-a"
      (named (receive ~request:"request-a" sentry_body));
    check string "generic sender can still provide a delivery id" "request-a"
      (named (receive ~header:"X-Signature-256" ~request:"request-a" sentry_body));
    check bool "competing Sentry headers are ambiguous" true
      (Result.is_error (Lane_webhook_wire.authenticate ~inbound:hmac_in ~now
        ~headers:["Sentry-Hook-Signature",digest; "X-Sentry-Hook-Signature",digest] ~body:sentry_body));
    let vercel_in = input ~base_path ~read_secret:reader (with_protocol C.Vercel_v1) |> bound in
    let deployment = {|{"id":"ev-1","type":"deployment.succeeded","payload":{"name":"show"}}|} in
    let signature = Digestif.SHA1.(to_hex (hmac_string ~key:secret deployment)) in
    let headers = ["X-Vercel-Signature", signature] in
    let delivered = Lane_webhook_wire.authenticate ~inbound:vercel_in ~now ~headers ~body:deployment |> wire_ok in
    check string "Vercel reads the signed body id" "ev-1" (named delivered);
    let anonymous = {|{"type":"deployment.succeeded","payload":{"name":"show"}}|} in
    let anonymous_signature = Digestif.SHA1.(to_hex (hmac_string ~key:secret anonymous)) in
    check bool "a Vercel body without an id names no delivery" true
      ((Lane_webhook_wire.authenticate ~inbound:vercel_in ~now ~body:anonymous
          ~headers:["X-Vercel-Signature", anonymous_signature] |> wire_ok).delivery = Lane_webhook_wire.Unnamed);
    check bool "Vercel keeps the provider payload" true (delivered.payload = Yojson.Safe.from_string deployment);
    check bool "Vercel cannot change the generic HMAC algorithm" true
      (Result.is_error (Lane_webhook_wire.authenticate ~inbound:hmac_in ~now ~headers ~body:deployment));
    check bool "Vercel requires the exact received bytes" true
      (Result.is_error (Lane_webhook_wire.authenticate ~inbound:vercel_in ~now ~headers ~body:(deployment ^ " ")));
    check bool "Vercel is an inbound profile" true
      (Result.is_error (C.parse (`List [`Assoc [
        "id", `String "send"; "direction", `String "outbound"; "protocol", `String "vercel_v1";
        "identity", `Assoc ["kind", `String "installation"]; "action_id", `String "notify";
        "destination", `String "https://example.org/in"; "secret_name", `String "signing";
      ]])));
    let inbound proto = input ~base_path ~read_secret:reader (with_protocol proto) |> bound in
    let cloud = inbound C.Cloudevents_hmac_v1 in
    let body = {|{"specversion":"1.0","id":"ticket-12","source":"urn:demo","type":"sale","data":false}|} in
    let signature = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:secret body)) in
    let auth = ["X-Signature-256",signature] in
    let checked extra body = Lane_webhook_wire.authenticate ~inbound:cloud ~now ~headers:(auth @ extra) ~body in
    let headers = ["Content-Type","application/cloudevents+json"] in
    let event = checked headers body |> Result.get_ok in
    check bool "CloudEvents signs the original structured bytes" true
      (match event.context with
       | Lane_webhook_wire.Cloud_event _ -> true
       | Plain | Github_event _ -> false);
    check bool "changed bytes" true (Result.is_error (checked headers (body ^ " ")));
    check bool "unsigned context cannot replace source" true
      (Result.is_error (checked (("ce-source","other")::headers) body));
    check bool "HMAC cannot authenticate binary headers" true
      (Result.is_error (checked ["ce-specversion","1.0";"ce-source","other";"ce-id","x";"ce-type","image"] body));
    let github = inbound C.Github_v1 in
    let opened = {|{"action":"opened"}|} in
    let github_signed extra =
      Lane_webhook_wire.authenticate ~inbound:github ~now ~body:opened
        ~headers:(("X-Hub-Signature-256", "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:secret opened)))
                  :: extra) in
    check (option string) "a GitHub delivery keeps the event it names" (Some "pull_request")
      (match github_signed ["X-GitHub-Event", "pull_request"] with
       | Ok { Lane_webhook_wire.context = Github_event event; _ } ->
           Some (Lane_webhook_github_event.to_string event)
       | Ok { Lane_webhook_wire.context = (Plain | Cloud_event _); _ }
       | Error (Lane_webhook_wire.Invalid_authentication | Invalid_payload _) -> None);
    List.iter (fun (what, extra) ->
      check bool what true
        (match github_signed extra with
         | Error (Lane_webhook_wire.Invalid_payload _) -> true
         | Ok _ | Error Invalid_authentication -> false))
      ["a GitHub delivery that names no event is refused", [];
       "nor one that names two", ["X-GitHub-Event", "push"; "X-GitHub-Event", "release"];
       "nor one whose event is not a header token", ["X-GitHub-Event", "pull request"]];
    let bearer_decl = with_protocol C.Bearer_v1 in
    let bearer_in = input ~base_path ~read_secret:reader bearer_decl |> bound in
    check bool "bearer_v1 accepts X-Gitlab-Token header" true
      (Result.is_ok (Lane_webhook_wire.authenticate ~inbound:bearer_in ~now
         ~headers:["X-Gitlab-Token", secret; "X-Gitlab-Event-UUID", "gl-uuid-1"] ~body:{|{"object_kind":"push"}|}));
    (* Verify dynamic multi-port validation *)
    let dynamic_hooks = C.parse (`List [
      `Assoc ["id", `String "gh"; "direction", `String "inbound"; "protocol", `String "github_v1";
              "identity", `Assoc ["kind", `String "installation"]; "output_id", `String "github_pr"; "secret_name", `String "k1"];
      `Assoc ["id", `String "sl"; "direction", `String "outbound"; "protocol", `String "slack_v1";
              "identity", `Assoc ["kind", `String "installation"]; "action_id", `String "notify_slack";
              "destination", `String "https://hooks.slack.com/services/T/B/X"; "secret_name", `String "k2"];
    ]) |> ok in
    check bool "dynamic ports accepted when allow_dynamic_ports=true" true
      (Result.is_ok (C.validate_ports ~allow_dynamic_ports:true ~run_id:"r1" ~installation_id:"webhook"
         ~outputs:d.package.outputs ~action_ids:["lane_act"] dynamic_hooks));
    check bool "dynamic ports rejected when allow_dynamic_ports=false" true
      (Result.is_error (C.validate_ports ~allow_dynamic_ports:false ~run_id:"r1" ~installation_id:"webhook"
         ~outputs:d.package.outputs ~action_ids:["lane_act"] dynamic_hooks));
    ignore (load (source ())))

let () = run "lane webhook binding" [
  "CloudEvents", Lane_webhook_cloudevent_cases.cases;
  "inbox", Lane_webhook_inbox_cases.cases;
  "authority",[
  test_case "owner before exact secret" `Quick test_authority_and_key_selection;
  test_case "signed body and identity" `Quick test_exact_signed_bytes;
  test_case "pending authority continuity" `Quick test_connection_revision;
  test_case "declaration editor and strict config" `Quick test_editor_roundtrip_and_strict_config;
  test_case "a delivery condition reads the payload" `Quick test_delivery_condition;
  test_case "guest authority belongs to the declared inbound line" `Quick test_panel_line;
  test_case "only an explicit, scoped webhook can read public pull state" `Quick test_turn_context_policy;
  test_case "integer delivery thresholds preserve both types and boundaries" `Quick test_integer_condition;
  test_case "the declared fields name an event" `Quick test_event_key;
  test_case "private credential files" `Quick test_credential_files;
  test_case "only the original Keeper owner can provision a connection" `Quick test_personal_provision_and_name_reuse;
  test_case "personal HTTP method and CSRF" `Quick test_personal_http_method_and_csrf;
  test_case "installation HTTP inventory and provision" `Quick test_installation_http_provision_and_inventory;
  test_case "a person is shown the installations of their own Keeper" `Quick
    test_a_person_is_shown_the_installations_of_their_own_keeper;
  test_case "standard protocol and HMAC vector" `Quick test_standard_keys_and_protocol];
  "wire", [
    test_case "Standard Webhooks v1 accepts an independent sender" `Quick test_standard_webhook_wire;
    test_case "MASC signs both occurrence and payload" `Quick test_masc_webhook_wire;
    test_case "webhook protocols and multi-port dynamic jacks" `Quick test_all_webhook_protocols_and_dynamic_ports];
  "panel", [
    test_case "a new station package can report closure without inheriting the invitation"
      `Quick (Lane_webhook_panel_case.replace ~worker_backend ~attach ~detach_all ~await)]]
