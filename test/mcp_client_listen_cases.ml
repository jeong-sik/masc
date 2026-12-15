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
  let ending = Client.listen ~transport:{Listen.stream} ~resources ~max_frame_bytes ~on_event client in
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

let cases = "subscriptions/listen", [
  test_case "advertised changes, ordered frames and narrower acknowledgement" `Quick good;
  test_case "correlation, ordering, authorization and type checks" `Quick invalid;
  test_case "unsupported, inactive, refused and cancelled streams" `Quick admission;
  test_case "bounded frames and abrupt disconnect" `Quick frames;
]
