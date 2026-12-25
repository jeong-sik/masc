open Alcotest
module Client = Mcp_client
module Listen = Mcp_client_listen
module Wire = Mcp_transport_protocol
module Server = Mcp_subscriptions
module Method = Mcp_protocol.Notifications
open Yojson.Safe.Util

let url = "https://catalog.example.test/mcp"
let uri = "context://reports/weekly"
let revision = Wire.protocol_version_2026_07_28
let capabilities =
  let list = `Assoc ["listChanged", `Bool true] in
  `Assoc ["tools",list; "prompts",list;
          "resources",`Assoc ["listChanged",`Bool true; "subscribe",`Bool true]]
let full = { Wire.tools_list_changed = true; prompts_list_changed = true;
             resources_list_changed = true; resource_subscriptions = [uri] }
let only_tools = { Wire.empty_subscription_filter with tools_list_changed = true }
let discover ?(caps=capabilities) ?(delegated=false) () =
  let send ~deadline:_ ~url:_ ~headers:_ ~body =
    let request = Yojson.Safe.from_string body in
    check string "one discovery" "server/discover" (member "method" request |> to_string);
    let result = `Assoc ["supportedVersions", `List [`String revision]; "capabilities", caps] in
    let response = Wire.make_response ~id:(member "id" request) result |> Yojson.Safe.to_string in
    Ok { Masc_http_client.status=200; headers=["content-type","application/json"]; body=response }
  in
  let post = { Client.deadline_s=30.; send } in
  (if delegated then Client.connect_authorized_by_transport ~post ~url ()
   else Client.connect ~post ~url ~access_token:"fixture" ()) |> Result.get_ok

let frame json = "data: " ^ Yojson.Safe.to_string json ^ "\r\n\r\n"
let ack id filter = Server.acknowledgement ~subscription_id:id filter
let notify ?(params=`Assoc []) id method_ =
  Wire.tag_notification_with_subscription ~subscription_id:id (Wire.jsonrpc_notification ~params method_)
let changed id = notify id Method.tools_list_changed
let resource id path =
  notify id Method.resources_updated ~params:(`Assoc ["uri",`String path])
let complete id = Server.completion ~subscription_id:id
let cancel id = Server.cancellation ~subscription_id:id ~reason:"shutdown"
let sse = ["Content-Type","text/event-stream; charset=utf-8"]

let run ?(status=200) ?(headers=sse) ?(max_frame_bytes=4096) ?(resources=[uri])
    ?(current=fun _ -> true) ?(inspect=fun _ _ _ -> ()) client produce =
  let events = ref [] in
  let stream ~url ~headers:sent ~body ~on_response ~on_chunk =
    let request = Yojson.Safe.from_string body in
    inspect url sent request;
    on_response ~status ~headers;
    produce (member "id" request) on_chunk
  in
  let on_event event = events := event :: !events; current event in
  let ending = Client.listen ~transport:{Listen.stream} ~resources ~max_frame_bytes ~on_closing:ignore ~on_event client in
  ending, List.rev !events

let good () =
  let client = discover () in
  let previous = ref None in
  let inspect sent_url headers request =
    check string "registered target" url sent_url;
    let header key expected = check (option string) key (Some expected) (List.assoc_opt key headers) in
    header "Mcp-Method" "subscriptions/listen";
    header "Authorization" "Bearer fixture";
    header "MCP-Protocol-Version" revision;
    check string "method" "subscriptions/listen" (member "method" request |> to_string);
    let id = member "id" request and params = member "params" request in
    check bool "fresh id" true (id <> `Null && !previous <> Some id);
    previous := Some id;
    let meta = member "_meta" params in
    check string "version" revision (member Wire.protocol_version_meta_key meta |> to_string);
    check bool "no question negotiation" true (member Wire.client_capabilities_meta_key meta = `Assoc []);
    check bool "exact requested types" true (Wire.validate_subscription_filter_params (Some params) = Ok full)
  in
  let ending, events = run ~inspect ~resources:[uri;uri] client (fun id chunk ->
      let wire = "\239\187\191: heartbeat\r\nretry: 5000\r\n\r\n" ^
        String.concat "" (List.map frame [
          ack id full; changed id; notify id Method.prompts_list_changed;
          notify id Method.resources_list_changed; resource id uri; cancel id; complete id]) in
      String.iter (fun c -> chunk (String.make 1 c)) wire) in
  check bool "ordered notifications and graceful response" true
    (ending = Listen.Completed && events = [Listen.Acknowledged full; Tools_changed;
      Prompts_changed; Resources_changed; Resource_updated uri]);
  let ending, events = run ~inspect client (fun id chunk ->
      chunk (frame (ack id only_tools) ^ frame (changed id))) in
  check bool "abrupt close retains negotiated evidence" true
    (ending = Listen.Disconnected && events = [Listen.Acknowledged only_tools; Tools_changed])

let invalid () =
  let client = discover () in
  let rejects make =
    let result, events = run client (fun id chunk -> chunk (String.concat "" (List.map frame (make id)))) in
    check bool "stream refused" true (result = Listen.Invalid_stream);
    check bool "no unverified event" true
      (events = [] || events = [Listen.Acknowledged only_tools] || events = [Listen.Acknowledged full]) in
  rejects (fun id -> [changed id; ack id full]);
  rejects (fun id -> [complete id]);
  rejects (fun id -> [ack (`String (string_of_int (to_int id))) full]);
  rejects (fun id -> [ack id only_tools; changed (`Float (float_of_int (to_int id)))]);
  rejects (fun id -> [ack id only_tools; Wire.jsonrpc_notification Method.tools_list_changed]);
  rejects (fun id -> [ack id only_tools; ack id only_tools]);
  rejects (fun id -> [ack id only_tools; notify id Method.resources_list_changed]);
  rejects (fun id -> [ack id full; resource id (uri ^ "/private")]);
  rejects (fun id -> [ack id {full with resource_subscriptions=[uri; "file:///unrequested"]}]);
  let result = run ~resources:[uri; "urn:second"] client (fun id chunk ->
      chunk (frame (ack id {full with resource_subscriptions=[uri; uri]}))) in
  check bool "duplicate agreement cannot stand for two resources" true (result = (Listen.Invalid_stream, []));
  rejects (fun id -> [ack id full; complete (`Int 1)]);
  rejects (fun id -> [ack id full; cancel id; changed id]);
  rejects (fun id -> [ack id full; notify id "notifications/other"]);
  rejects (fun id -> [notify id Wire.subscription_acknowledged
      ~params:(`Assoc ["notifications",`Assoc ["toolsListChanged",`Bool true;"toolsListChanged",`Bool false]])]);
  rejects (fun id -> [ack id only_tools; `Assoc (("id",id) :: to_assoc (changed id))]);
  rejects (fun id -> [ack id full; `Assoc ["jsonrpc",`String "2.0";"id",id;
      "result",`Assoc ["resultType",`String "complete"]]])

let admission () =
  let no_request _ _ _ = fail "subscription was not offered" in
  let unsupported client =
    let result, _ = run ~inspect:no_request client (fun _ _ -> ()) in
    check bool "no connection" true (result = Listen.Unsupported) in
  unsupported (discover ~delegated:true ());
  unsupported (discover ~caps:(`Assoc []) ());
  let ambiguous = `Assoc ["listChanged",`Bool true;"listChanged",`Bool false] in
  unsupported (discover ~caps:(`Assoc ["tools",ambiguous]) ());
  let client = discover () in
  let invalid _ _ = fail "body should not be read" in
  check bool "no buffered refusal" true (run ~status:403 client invalid = (Listen.Refused 403, []));
  check bool "non-SSE body" true
    (run ~headers:["Content-Type","application/json"] client invalid = (Listen.Invalid_stream, []));
  check bool "empty acknowledgement" true
    (run client (fun id send -> send (frame (ack id Wire.empty_subscription_filter))) = (Listen.Unsupported, []));
  check bool "local stop" true
    (run ~current:(fun _ -> false) client (fun id send ->
      send (frame (ack id only_tools) ^ frame (changed id))) = (Listen.Stopped, [Listen.Acknowledged only_tools]));
  check bool "cancellation without final result" true
    (run client (fun id send -> send (frame (ack id full) ^ frame (cancel id))) =
       (Listen.Cancelled, [Listen.Acknowledged full]))

let frames () =
  let client = discover () in
  let followed_by_oversize ?(split=false) ?current final =
    run ?current ~max_frame_bytes:1024 client (fun id chunk ->
      let accepted = frame (ack id only_tools) ^ frame (changed id) in
      let ending = if final then frame (complete id) else "" in
      let invalid = String.make 1025 'x' in
      if split then (chunk (accepted ^ ending); chunk invalid) else chunk (accepted ^ ending ^ invalid))
  in
  let received = [Listen.Acknowledged only_tools; Listen.Tools_changed] in
  check bool "earlier events in same chunk survive a later framing error" true
    (followed_by_oversize false = (Listen.Frame_too_large, received));
  check bool "network chunk boundaries do not change the observed prefix" true
    (followed_by_oversize ~split:true false = followed_by_oversize false);
  check bool "local stop at acknowledgement" true
    (followed_by_oversize ~current:(fun _ -> false) false = (Listen.Stopped, [Listen.Acknowledged only_tools]));
  check bool "completion closes the stream before later bytes" true
    (followed_by_oversize true = (Listen.Completed, received));
  let ended, _ = run ~max_frame_bytes:16 client (fun _ chunk -> chunk "data: "; chunk "01234567890") in
  check bool "no unbounded partial line" true (ended = Listen.Frame_too_large);
  let ended, _ = run ~max_frame_bytes:16 client (fun _ chunk -> chunk "data: x\ndata: y\n"; chunk "\n") in
  check bool "aggregate frame bound" true (ended = Listen.Frame_too_large);
  let ended, events = run client (fun id chunk ->
      for _ = 1 to 1500 do chunk ": comment\r\n\r\n" done;
      chunk (frame (ack id full));
      chunk ("data: " ^ Yojson.Safe.to_string (complete id))) in
  check bool "do not flush incomplete last frame" true
    (ended = Listen.Disconnected && events = [Listen.Acknowledged full])

let probe () =
  let discover answer =
    let send ~deadline:_ ~url:_ ~headers:_ ~body =
      check string "never initialize for a subscription" "server/discover"
        (Yojson.Safe.from_string body |> member "method" |> to_string);
      Ok { Masc_http_client.status=200; headers=["content-type","application/json"];
           body=Yojson.Safe.to_string answer }
    in
    Client.discover_changes ~post:{deadline_s=10.;send} ~url ~access_token:"fixture" () in
  check bool "legacy method error" true
    (discover (Wire.make_error ~id:(`Int 1) (-32601) "method not found") = Ok None);
  check bool "an operational failure is not proof of missing support" true
    (Result.is_error (discover (Wire.make_error ~id:(`Int 1) (-32603) "busy")));
  check bool "malformed discovery" true
    (Result.is_error (discover (Wire.make_response ~id:(`Int 1) (`Assoc []))))

let cache () =
  let client = discover () in
  let sent = ref [] in
  let listing ?(before=fun () -> ()) name =
    let send ~deadline:_ ~url:_ ~headers:_ ~body =
      let request = Yojson.Safe.from_string body in
      let schema = `Assoc ["type",`String "object"] in
      let row = `Assoc ["name", `String name; "inputSchema",schema] in
      let payload = match member "method" request |> to_string with
        | "tools/list" -> before (); `Assoc ["tools", `List [row]]
        | "tools/call" ->
          let called = member "params" request |> member "name" |> to_string in
          sent := called :: !sent;
          `Assoc ["content", `List []]
        | _ -> fail "unexpected call" in
      Ok { Masc_http_client.status=200; headers=["content-type","application/json"];
           body=Wire.make_response ~id:(member "id" request) payload |> Yojson.Safe.to_string }
    in { Client.deadline_s = 30.; send }
  in
  let names () = Client.cached_tools client
    |> Option.map (fun (l:Client.listing) -> List.map (fun (t:Client.tool) -> t.name) l.usable) in
  let replace () =
    let current = function
      | Listen.Tools_changed ->
        check (option (list string)) "cleared before callback" None (names ());
        ignore (Client.list_tools ~post:(listing "new") client |> Result.get_ok);
        false
      | Acknowledged _ | Resources_changed | Prompts_changed | Resource_updated _ -> true in
    let result, _ = run ~current client (fun id send -> send (frame (ack id only_tools) ^ frame (changed id))) in
    check bool "stopped after invalidation" true (result = Listen.Stopped)
  in
  let call name post = Client.call_tool ~post client ~name ~arguments:(`Assoc []) in
  check bool "old in-flight listing refused" true (Result.is_error (call "old" (listing ~before:replace "old")));
  check (list string) "no stale request" [] !sent;
  check (option (list string)) "newer catalog survives" (Some ["new"]) (names ());
  ignore (run client (fun id send -> send (frame (ack id full) ^ frame (resource id uri))));
  check (option (list string)) "a resource does not clear tools" (Some ["new"]) (names ());
  let result, _ = run client (fun id send -> send (frame (ack id only_tools) ^ frame (changed id))) in
  check bool "disconnected after change" true (result = Listen.Disconnected);
  check (option (list string)) "invalidated" None (names ());
  check bool "new name resolved by next call" true (Result.is_ok (call "final" (listing "final")));
  check (list string) "no automatic invocation" ["final"] !sent

let cases = "subscriptions/listen", [
  test_case "legacy and ambiguous discovery without a new session" `Quick probe;
  test_case "advertised changes, ordered frames and narrower acknowledgement" `Quick good;
  test_case "correlation, ordering, authorization and type checks" `Quick invalid;
  test_case "unsupported, inactive, refused and cancelled streams" `Quick admission;
  test_case "bounded frames and abrupt disconnect" `Quick frames;
  test_case "notification supersedes a catalog including a listing still in flight" `Quick cache;
]
