open Alcotest
module Wire = Server_connector_change_wire
module Protocol = Mcp_transport_protocol
module Listen = Mcp_client_listen

let fields : (string * Yojson.Safe.t) list =
  [ "keeper", `String "canary"; "provider", `String "work"; "account", `String "second"
  ; "discovered_at", `Float 12.25; "revision", `String "selection" ]

let resources values = "resources", `List (List.map (fun uri -> `String uri) values)
let parse fields = match Wire.parse fields with Ok selection -> selection | Error error -> fail error

let selection () =
  let chosen = parse fields in
  check string "named account" "second" (Keeper_oauth_account.to_string chosen.account);
  check (list string) "no implicit resources" [] chosen.resources;
  let refused input = check bool "reject ambiguous selection" true (Result.is_error (Wire.parse input)) in
  refused (List.remove_assoc "account" fields);
  refused (("account", `String "default") :: fields);
  refused (("endpoint", `String "https://example.test") :: fields);
  refused (("discovered_at", `Float Float.nan) :: List.remove_assoc "discovered_at" fields);
  List.iter (fun values -> refused (resources values :: fields))
    [ ["relative/path"]; ["docs://user@tenant/1"]; ["https://example.test/a b"];
      ["docs://team/1"; "docs://team/1"]; ["docs://example/" ^ String.make Protocol.max_subscription_uri_bytes 'a'];
      List.init (Protocol.max_subscriptions_per_session + 1) (fun i -> "urn:id:" ^ string_of_int i) ]

let projection () =
  let first = "docs://north/plan" and second = "urn:team:private" in
  let request = parse (resources [first; second] :: fields) in
  let project = Wire.project request ~now:(fun () -> 615.125) in
  let expect event kind fields =
    match project event with
    | Some (name, value) ->
      check string "event" kind name;
      check bool "scoped dashboard metadata only" true (Yojson.Safe.equal (`Assoc fields) value)
    | None -> fail "missing projection"
  in
  let filter : Protocol.subscription_filter =
    { tools_list_changed = true; prompts_list_changed = false; resources_list_changed = false
    ; resource_subscriptions = [second] } in
  expect (Listen.Acknowledged filter) "ready"
    [ "keeper", `String "canary"; "provider", `String "work"; "account", `String "second"
    ; "revision", `String "selection"; "tools", `Bool true; "prompts", `Bool false
    ; "resources", `Bool false; "slots", `List [`Int 1] ];
  check bool "a foreign URI has no slot" true (Option.is_none (project (Resource_updated "urn:other")));
  expect (Resource_updated second) "change"
    ["seq", `Int 1; "at", `Float 615.125; "kind", `String "resource"; "slot", `Int 1];
  expect Tools_changed "change" ["seq", `Int 2; "at", `Float 615.125; "kind", `String "tools"];
  check string "no completion on disconnect" "disconnected" (Wire.ending (Remote Disconnected));
  check string "login failure is actionable" "login_required" (Wire.ending (Remote (Refused 401)));
  check string "discovery permission denial" "refused" (Wire.ending (Setup_failed Watch_refused));
  check string "subscription permission denial" "refused" (Wire.ending (Remote (Refused 403)))

let cases = "connector changes", [
    test_case "explicit account and URI selection" `Quick selection;
    test_case "only acknowledged resource positions and change metadata cross the wire" `Quick projection
  ]
