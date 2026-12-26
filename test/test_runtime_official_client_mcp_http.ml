open Alcotest

type response =
  { status : int
  ; headers : (string * string) list
  ; body : string
  }

let config_fields bridge =
  let open Yojson.Safe.Util in
  let config =
    Runtime_official_client_mcp_http.mcp_config_json
      ~server_name:(Runtime_official_client_mcp_http.server_name bridge)
      (Runtime_official_client_mcp_http.endpoint bridge)
  in
  let server = config |> member "mcpServers" |> member "masc" in
  let endpoint = server |> member "url" |> to_string in
  let authorization =
    server |> member "headers" |> member "Authorization" |> to_string
  in
  endpoint, authorization
;;

let rec read_headers reader content_length acc =
  let line = Eio.Buf_read.line reader in
  if String.equal line "\r" || String.equal line ""
  then content_length, List.rev acc
  else
    match String.index_opt line ':' with
    | None -> read_headers reader content_length acc
    | Some index ->
      let name =
        String.sub line 0 index |> String.trim |> String.lowercase_ascii
      in
      let value =
        String.sub line (index + 1) (String.length line - index - 1)
        |> String.trim
      in
      let content_length =
        if String.equal name "content-length"
        then int_of_string value
        else content_length
      in
      read_headers reader content_length ((name, value) :: acc)
;;

let connect ~sw ~net endpoint =
  let port = Uri.of_string endpoint |> Uri.port |> Option.get in
  Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
;;

let write_request
      ?(method_ = "POST")
      ?(accept = Some "application/json, text/event-stream")
      ?origin
      ?protocol_version
      ?session_id
      ?(extra_headers = [])
      ?(connection = "close")
      ~endpoint
      ~authorization
      flow
      body
  =
  let uri = Uri.of_string endpoint in
  let port = Uri.port uri |> Option.get in
  let path = Uri.path uri in
  let optional_header name = function
    | None -> []
    | Some value -> [ Printf.sprintf "%s: %s" name value ]
  in
  let headers =
    [ Printf.sprintf "Host: 127.0.0.1:%d" port
    ; "Authorization: " ^ authorization
    ; "Content-Type: application/json"
    ]
    @ optional_header "Accept" accept
    @ optional_header "Origin" origin
    @ optional_header "MCP-Protocol-Version" protocol_version
    @ optional_header "Mcp-Session-Id" session_id
    @ List.map (fun (name, value) -> Printf.sprintf "%s: %s" name value) extra_headers
    @ [ Printf.sprintf "Content-Length: %d" (String.length body)
      ; "Connection: " ^ connection
      ]
  in
  Eio.Flow.copy_string
    (Printf.sprintf
       "%s %s HTTP/1.1\r\n%s\r\n\r\n%s"
       method_
       path
       (String.concat "\r\n" headers)
       body)
    flow
;;

let response_reader flow = Eio.Buf_read.of_flow ~max_size:(2 * 1024 * 1024) flow

let read_response reader =
  let status_line = Eio.Buf_read.line reader in
  let status =
    match String.split_on_char ' ' status_line with
    | _version :: code :: _ -> int_of_string code
    | _ -> failf "invalid HTTP status line: %S" status_line
  in
  let content_length, headers = read_headers reader 0 [] in
  { status; headers; body = Eio.Buf_read.take content_length reader }
;;

let request
      ?method_
      ?accept
      ?origin
      ?protocol_version
      ?session_id
      ?extra_headers
      ~sw
      ~net
      ~endpoint
      ~authorization
      body
  =
  let flow = connect ~sw ~net endpoint in
  write_request
    ?method_ ?accept ?origin ?protocol_version ?session_id ?extra_headers
    ~endpoint ~authorization flow body;
  read_response (response_reader flow)
;;

let json_request id method_ params =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", `Int id
    ; "method", `String method_
    ; "params", params
    ]
  |> Yojson.Safe.to_string
;;

let member name json = Yojson.Safe.Util.member name json

let initialize_session ~sw ~net ~endpoint ~authorization =
  let protocol_version = "2025-11-25" in
  let initialize =
    json_request
      1
      "initialize"
      (`Assoc
         [ "protocolVersion", `String protocol_version
         ; ( "clientInfo"
           , `Assoc [ "name", `String "test-client"; "version", `String "1" ] )
         ; "capabilities", `Assoc []
         ])
  in
  let initialized =
    request ~sw ~net ~endpoint ~authorization initialize
  in
  check int "initialize" 200 initialized.status;
  let notified =
    request
      ~protocol_version
      ~sw
      ~net
      ~endpoint
      ~authorization
      {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
  in
  check int "initialized notification" 202 notified.status;
  protocol_version
;;

let test_turn_scoped_capability_and_protocol () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let image_data = Base64.encode_string "exact MCP image fixture bytes" in
  let calls = ref [] in
  let responses_sent = ref [] in
  let tool_specs () =
    [ `Assoc
        [ "name", `String "masc_probe"
        ; "description", `String "Return a marker"
        ; "inputSchema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let call_tool ~name ~call_id ~arguments =
    calls := (name, call_id, arguments) :: !calls;
    Some
      { Runtime_official_client_mcp_http.outcome =
          { Runtime_official_client_mcp.success = true
          ; content = "MASC_TOOL_OK"
          ; content_blocks = Some
              [ Llm_provider.Types.Text "MASC_TOOL_OK"
              ; Llm_provider.Types.Image { media_type="image/png"; source = Llm_provider.Types.Base64 image_data } ]
          }
      ; stop = None; delivery_observer =
          (fun () () -> responses_sent := call_id :: !responses_sent)
      }
  in
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool
      ()
  in
  let endpoint, authorization = config_fields bridge in
  check bool "a bridge no client reached awaits initialize" true
    (Runtime_official_client_mcp_http.client_phase bridge
     = Runtime_official_client_mcp.Awaiting_initialize);
  let protocol_version = "2025-11-25" in
  let initialize =
    json_request
      2
      "initialize"
      (`Assoc
         [ "protocolVersion", `String protocol_version
         ; ( "clientInfo"
           , `Assoc
               [ "name", `String "antigravity-client"
               ; "version", `String "v1.0.0"
               ] )
         ; "capabilities", `Assoc []
         ])
  in
  let unauthorized =
    request
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization:"Bearer wrong"
      initialize
  in
  check int "wrong capability" 401 unauthorized.status;
  let cross_origin =
    request
      ~origin:"https://attacker.example"
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      initialize
  in
  check int "explicit browser origin" 403 cross_origin.status;
  let missing_accept =
    request
      ~accept:None
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      initialize
  in
  check int "streamable Accept is required" 406 missing_accept.status;
  let discover =
    request
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 1 "server/discover" (`Assoc []))
  in
  check int "discovery extension is an exact JSON-RPC miss" 200 discover.status;
  check int
    "discovery error"
    (-32601)
    (Yojson.Safe.from_string discover.body
     |> member "error"
     |> member "code"
     |> Yojson.Safe.Util.to_int);
  let initialized =
    request ~sw ~net:env#net ~endpoint ~authorization initialize
  in
  check int "initialize" 200 initialized.status;
  check string
    "negotiated measured protocol"
    protocol_version
    (Yojson.Safe.from_string initialized.body
     |> member "result"
     |> member "protocolVersion"
     |> Yojson.Safe.Util.to_string);
  let call_params =
    `Assoc
      [ "name", `String "masc_probe"
      ; "arguments", `Assoc [ "marker", `String "measured" ]
      ]
  in
  let missing_protocol_header =
    request
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 3 "tools/call" call_params)
  in
  check int "subsequent protocol header is required" 400 missing_protocol_header.status;
  let mismatched_protocol_header =
    request
      ~protocol_version:"2025-06-18"
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 3 "tools/call" call_params)
  in
  check int "mismatched protocol header" 400 mismatched_protocol_header.status;
  let premature =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 3 "tools/call" call_params)
  in
  check int "tool call before initialized notification" 400 premature.status;
  check int "premature call not executed" 0 (List.length !calls);
  let notification =
    {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
  in
  let notified =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      notification
  in
  check int "initialized notification" 202 notified.status;
  let listed =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 4 "tools/list" (`Assoc []))
  in
  check int "tools/list" 200 listed.status;
  check string
    "turn tool"
    "masc_probe"
    (Yojson.Safe.from_string listed.body
     |> member "result"
     |> member "tools"
     |> Yojson.Safe.Util.to_list
     |> List.hd
     |> member "name"
     |> Yojson.Safe.Util.to_string);
  let called =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 5 "tools/call" call_params)
  in
  check int "tools/call" 200 called.status;
  (* The delivery observer runs in the bridge's fiber after the response
     bytes flush, so the client can observe the completed response before
     that fiber is scheduled again. Yield until the hook lands instead of
     asserting a scheduling order the contract never promised (#28485:
     expected ["5"], CI received []). Bounded so a hook that never fires
     still fails here rather than hanging the suite. *)
  let rec await_response_acknowledgement remaining =
    if !responses_sent <> [] || remaining = 0
    then ()
    else (
      Eio.Fiber.yield ();
      await_response_acknowledgement (remaining - 1))
  in
  await_response_acknowledgement 1_000;
  (* The hook fired, and it fired for the call that ran. Spelling the id as
     ["5"] recorded that call_id used to be the JSON-RPC request id, which is
     unique only within one session -- two sessions reused it and every
     consumer joining on it mixed the two executions up (#25034). The
     assertion now says what it means: one acknowledgement, for this call. *)
  let executed_call_id =
    match !calls with
    | (_, call_id, _) :: _ -> call_id
    | [] -> fail "the tool call did not reach the handler"
  in
  check (list string) "response acknowledgement" [ executed_call_id ] !responses_sent;
  check bool
    "the tool-call identity is not the session-scoped request id"
    false
    (String.equal executed_call_id "5");
  check string
    "tool result"
    "MASC_TOOL_OK"
    (Yojson.Safe.from_string called.body
     |> member "result"
     |> member "content"
     |> Yojson.Safe.Util.to_list
     |> List.hd
     |> member "text"
     |> Yojson.Safe.Util.to_string);
  let content = Yojson.Safe.from_string called.body |> member "result" |> member "content"
    |> Yojson.Safe.Util.to_list in
  check int "MCP returns text and image" 2 (List.length content);
  let image = List.nth content 1 in
  check string "MCP image kind" "image" (member "type" image |> Yojson.Safe.Util.to_string);
  check string "MCP image media type" "image/png" (member "mimeType" image |> Yojson.Safe.Util.to_string);
  check string "MCP image bytes survive HTTP bridge" image_data (member "data" image |> Yojson.Safe.Util.to_string);
  let duplicate_key =
    {|{"jsonrpc":"2.0","id":6,"method":"tools/call","method":"tools/call","params":{"name":"masc_probe"}}|}
  in
  let duplicate =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      duplicate_key
  in
  check int "duplicate JSON key" 400 duplicate.status;
  let deletion =
    request
      ~method_:"DELETE"
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      ""
  in
  check int "unsupported session deletion" 405 deletion.status;
  check int "only admitted call executed" 1 (List.length !calls);
  let snapshot = Runtime_official_client_mcp_http.For_testing.snapshot bridge in
  check bool
    "ready"
    true
    (snapshot.phase = Runtime_official_client_mcp.Ready);
  check bool "the production reading agrees" true
    (Runtime_official_client_mcp_http.client_phase bridge = Runtime_official_client_mcp.Ready);
  check int "authenticated requests" 11 snapshot.authenticated_requests;
  check int "rejected requests" 8 snapshot.rejected_requests;
  check int "measured tool calls" 1 snapshot.tool_calls;
  check
    (option string)
    "protocol evidence"
    (Some "2025-11-25")
    snapshot.negotiated_protocol_version
;;

let test_physical_response_observer_with_reused_string_id () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let cases = [|
    "first original", None, true;
    "invalid\255", Some [Llm_provider.Types.Text "invalid\255"], false;
    "image fallback", Some [Llm_provider.Types.Image
      {media_type="image/tiff"; source = Llm_provider.Types.Base64 "AAAA"}], false;
    "second original", None, true |] in
  let completions = Array.init (Array.length cases) (fun _ -> Eio.Promise.create ()) in
  let next = ref 0 in
  let delivered = ref [] and call_ids = ref [] in
  let call_tool ~name:_ ~call_id ~arguments:_ =
    let index = !next in
    incr next;
    call_ids := call_id :: !call_ids;
    let content, content_blocks, _ = cases.(index) in
    let result : Runtime_official_client_tool.dynamic_tool_result =
      {success=true; content; content_blocks; abort_turn=None;
       on_response_sent=Some (fun () -> delivered := index :: !delivered)} in
    Some { Runtime_official_client_mcp_http.outcome =
      {success=result.success; content=result.content; content_blocks=result.content_blocks};
      stop=None;delivery_observer=(fun () ->
        let observer = Runtime_official_client_tool.response_observer Mcp result in
        fun () ->
          Runtime_official_client_tool.notify_response_sent observer;
          Eio.Promise.resolve (snd completions.(index)) ()) } in
  let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
    ~secure_random:env#secure_random ~server_name:"masc"
    ~tool_specs:(fun () -> []) ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool () in
  let endpoint, authorization = config_fields bridge in
  let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  Array.iteri (fun index (_, _, expected_delivery) ->
    let body = Yojson.Safe.to_string (`Assoc [
      "jsonrpc", `String "2.0"; "id", `String "same";
      "method", `String "tools/call";
      "params", `Assoc ["name", `String "probe"; "arguments", `Assoc []]]) in
    let response = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization body in
    check int "physical HTTP response completed" 200 response.status;
    Eio.Promise.await (fst completions.(index));
    check bool "only the original projectable result is observed" expected_delivery
      (List.mem index !delivered)) cases;
  check (list int) "separate physical responses retain their own closures" [0;3]
    (List.rev !delivered);
  check (list string) "all client request IDs were deliberately reused"
    ["same";"same";"same";"same"] (List.rev !call_ids)
;;

let test_callback_failures_do_not_poison_protocol_state () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let effects = ref 0 in
  let inventory_fails = ref false in
  let tool_specs () =
    if !inventory_fails
    then failwith "inventory exploded"
    else [ `Assoc [ "name", `String "masc_effect" ] ]
  in
  let call_tool ~name:_ ~call_id:_ ~arguments:_ =
    incr effects;
    failwith "effect applied before callback failure"
  in
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool
      ()
  in
  let endpoint, authorization = config_fields bridge in
  let protocol_version =
    initialize_session ~sw ~net:env#net ~endpoint ~authorization
  in
  let call =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request
         2
         "tools/call"
         (`Assoc [ "name", `String "masc_effect"; "arguments", `Assoc [] ]))
  in
  check int "unknown tool outcome is a server failure" 500 call.status;
  check int
    "typed internal JSON-RPC error"
    (-32603)
    (Yojson.Safe.from_string call.body
     |> member "error"
     |> member "code"
     |> Yojson.Safe.Util.to_int);
  check int "effect ran exactly once" 1 !effects;
  inventory_fails := true;
  let unavailable =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 3 "tools/list" (`Assoc []))
  in
  check int "inventory failure is a server failure" 500 unavailable.status;
  inventory_fails := false;
  let recovered =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 4 "tools/list" (`Assoc []))
  in
  check int "callback failure did not poison protocol mutex" 200 recovered.status;
  let snapshot = Runtime_official_client_mcp_http.For_testing.snapshot bridge in
  check bool "session remains ready" true (snapshot.phase = Ready);
  check int "failed effect is not counted as completed" 0 snapshot.tool_calls;
  check int "callback failures are observable rejections" 2 snapshot.rejected_requests
;;

(* Pool jobs whose name ends with [suffix], over every lane. Work run in place
   is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]
;;

let test_tool_list_is_printed_on_the_pool () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
  @@ fun () ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  let specs =
    List.init 3 (fun index ->
      `Assoc [ "name", `String (Printf.sprintf "masc_probe_%d" index) ])
  in
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs:(fun () -> specs)
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
      ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> None)
      ()
  in
  let endpoint, authorization = config_fields bridge in
  let protocol_version =
    initialize_session ~sw ~net:env#net ~endpoint ~authorization
  in
  let before = pool_jobs_named "respond_json" in
  let listed =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 2 "tools/list" (`Assoc []))
  in
  check int "tools/list" 200 listed.status;
  check bool "every schema is in the answer" true
    (Yojson.Safe.equal
       (`List specs)
       (Yojson.Safe.from_string listed.body |> member "result" |> member "tools"));
  check int "the answer was printed in one pool job" 1
    (pool_jobs_named "respond_json" - before)
;;

(* An unrecognized notification used to answer HTTP 400, which agy read as a
   dead connection: it sends [notifications/roots/list_changed] right after
   [notifications/initialized] and dropped the session 32ms into every turn,
   removing all advertised tools before the model spoke (masc#28431). The
   session must survive it and keep serving tools. *)
let test_unknown_notification_is_ignored_and_session_survives () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let tool_specs () = [ `Assoc [ "name", `String "masc_probe" ] ] in
  (* This test never reaches tools/call; the callback exists to satisfy [start]. *)
  let call_tool ~name:_ ~call_id:_ ~arguments:_ = None in
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool
      ()
  in
  let endpoint, authorization = config_fields bridge in
  let protocol_version =
    initialize_session ~sw ~net:env#net ~endpoint ~authorization
  in
  let roots_changed =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      {|{"jsonrpc":"2.0","method":"notifications/roots/list_changed"}|}
  in
  check int "unknown notification is accepted" 202 roots_changed.status;
  check string "notification draws no body" "" (String.trim roots_changed.body);
  let listed =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 4 "tools/list" (`Assoc []))
  in
  check int "session survives the notification" 200 listed.status;
  let snapshot = Runtime_official_client_mcp_http.For_testing.snapshot bridge in
  check bool "phase is still ready" true (snapshot.phase = Ready);
  (* An unrecognized *request* carries an id and still owes a JSON-RPC error. *)
  let unknown_request =
    request
      ~protocol_version
      ~sw
      ~net:env#net
      ~endpoint
      ~authorization
      (json_request 5 "resources/list" (`Assoc []))
  in
  check int "unknown request still answers" 200 unknown_request.status;
  check int
    "unknown request answers method-not-found"
    (-32601)
    (Yojson.Safe.from_string unknown_request.body
     |> member "error"
     |> member "code"
     |> Yojson.Safe.Util.to_int)
;;

let test_unsupported_media_is_a_delivery_error () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
    ~secure_random:env#secure_random ~server_name:"masc"
    ~tool_specs:(fun () -> [`Assoc ["name", `String "artifact"]])
    ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> Some
      { Runtime_official_client_mcp_http.outcome =
          { Runtime_official_client_mcp.success = true
          ; content = "persisted artifact receipt"
          ; content_blocks = Some [Llm_provider.Types.Document
              {media_type="application/pdf"; source = Llm_provider.Types.Base64 "Zml4dHVyZQ=="}]
          }
      ; stop = None; delivery_observer = (fun () -> ignore) }) () in
  let endpoint, authorization = config_fields bridge in
  let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let response = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
    (json_request 2 "tools/call" (`Assoc ["name",`String "artifact";"arguments",`Assoc []])) in
  check int "delivery error remains an MCP tool result" 200 response.status;
  let result = Yojson.Safe.from_string response.body |> member "result" in
  check bool "unsupported media never reports text-only success" true
    (member "isError" result = `Bool true);
  let content = member "content" result |> Yojson.Safe.Util.to_list in
  check (list string) "delivery failure retains prior artifact receipt"
    ["official-client tool result cannot deliver document content";"persisted artifact receipt"]
    (List.map (fun item -> member "text" item |> Yojson.Safe.Util.to_string) content)
;;

exception Stop_turn

let test_turn_cancel_reaches_active_tool_and_releases_dispatch () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun outer ->
  let ready, publish = Eio.Promise.create () in
  let entered, mark_entered = Eio.Promise.create () in
  let cancelled, mark_cancelled = Eio.Promise.create () in
  let release, unblock = Eio.Promise.create () in
  let settled, mark_settled = Eio.Promise.create () in
  Eio.Fiber.fork ~sw:outer (fun () ->
    (try Eio.Switch.run (fun turn ->
      let bridge = Runtime_official_client_mcp_http.start ~sw:turn ~net:env#net
        ~secure_random:env#secure_random ~server_name:"masc"
        ~tool_specs:(fun () -> [`Assoc ["name", `String "wait"]])
        ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ ->
          Eio.Promise.resolve mark_entered ();
          (try Eio.Promise.await release
           with Eio.Cancel.Cancelled _ as exn ->
             Eio.Promise.resolve mark_cancelled ();
             raise exn);
          Some { Runtime_official_client_mcp_http.outcome =
              { Runtime_official_client_mcp.success = true; content = "released"; content_blocks = None }
            ; stop = None; delivery_observer = (fun () -> ignore) }) () in
      Eio.Promise.resolve publish (bridge, turn);
      Eio.Fiber.await_cancel ())
     with Stop_turn -> ());
    Eio.Promise.resolve mark_settled ());
  let bridge, turn = Eio.Promise.await ready in
  let endpoint, authorization = config_fields bridge in
  let protocol_version = initialize_session ~sw:outer ~net:env#net ~endpoint ~authorization in
  let request_finished, finish_request = Eio.Promise.create () in
  Eio.Fiber.fork ~sw:outer (fun () ->
    (try ignore (request ~protocol_version ~sw:outer ~net:env#net ~endpoint ~authorization
      (json_request 7 "tools/call" (`Assoc ["name", `String "wait"; "arguments", `Assoc []])))
     with End_of_file | Eio.Io _ -> ());
    Eio.Promise.resolve finish_request ());
  Eio.Promise.await entered;
  Eio.Switch.fail turn Stop_turn;
  (* The test's fallback releases the callback even on the broken protected
     path, so a regression fails finitely instead of hanging switch teardown. *)
  let reached_tool = Eio.Fiber.first
    (fun () -> Eio.Promise.await cancelled; true)
    (fun () -> Eio.Time.sleep env#clock 2.0; false) in
  Eio.Promise.resolve unblock ();
  Eio.Promise.await settled;
  Eio.Promise.await request_finished;
  check bool "turn cancellation reaches the yielding tool callback" true reached_tool;
  let snapshot = Runtime_official_client_mcp_http.For_testing.snapshot bridge in
  check int "cancelled tool has no completed-call observation" 0 snapshot.tool_calls;
  check bool "cancellation does not poison session observation" true
    (snapshot.phase = Runtime_official_client_mcp.Ready)
;;

(* Claude Code is the client behind this transport, and its initial-image path
   ([Runtime_official_client_tool.validate_image_inputs]) refuses anything outside the shared
   set before it spawns. MCP's own ImageContent leaves the set open, so without
   the same gate here a tool result reached the provider in a format the turn
   path had already rejected -- and only after the tool had run. *)
let test_image_media_type_outside_the_shared_set_is_refused ?(media_type="image/svg+xml") ?(data="PHN2Zz48L3N2Zz4=") ?(receipt="diagram receipt") ?(expected=["image/svg+xml";"image/png"]) () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
    ~secure_random:env#secure_random ~server_name:"masc"
    ~tool_specs:(fun () -> [`Assoc ["name", `String "diagram"]])
    ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> Some
      { Runtime_official_client_mcp_http.outcome =
          { Runtime_official_client_mcp.success = true
          ; content = receipt
          ; content_blocks = Some [Llm_provider.Types.Image
              {media_type; source = Llm_provider.Types.Base64 data}]
          }
      ; stop = None; delivery_observer = (fun () -> ignore) }) () in
  let endpoint, authorization = config_fields bridge in
  let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let response = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
    (json_request 2 "tools/call" (`Assoc ["name",`String "diagram";"arguments",`Assoc []])) in
  check string "delivery-error response remains valid UTF-8 JSON"
    (Llm_provider.Utf8_sanitize.sanitize response.body) response.body;
  let result = Yojson.Safe.from_string response.body |> member "result" in
  check bool "a media type the client refuses never reports success" true
    (member "isError" result = `Bool true);
  let content = member "content" result |> Yojson.Safe.Util.to_list
    |> List.map (fun item -> member "text" item |> Yojson.Safe.Util.to_string) in
  check bool "the refusal names the media type and keeps the receipt" true
    (match content with
     | [detail; delivered_receipt] ->
       List.for_all (String_util.contains_substring detail) expected
       && delivered_receipt = Llm_provider.Utf8_sanitize.sanitize receipt
     | _ -> false)
;;

(* [Api_common.content_block_to_json] sanitizes every Text it serializes. This
   transport writes its own JSON, so without the same call a tool could put
   invalid UTF-8 on the wire and the client would reject the message after the
   tool had already run. *)
let test_structured_text_is_sanitized_before_it_reaches_the_client () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let raw = "before \xC3\x28 after" in
  let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
    ~secure_random:env#secure_random ~server_name:"masc"
    ~tool_specs:(fun () -> [`Assoc ["name", `String "note"]])
    ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> Some
      { Runtime_official_client_mcp_http.outcome =
          { Runtime_official_client_mcp.success = true
          ; content = "note receipt"
          ; content_blocks = Some [Llm_provider.Types.Text raw]
          }
      ; stop = None; delivery_observer = (fun () -> ignore) }) () in
  let endpoint, authorization = config_fields bridge in
  let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let response = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
    (json_request 2 "tools/call" (`Assoc ["name",`String "note";"arguments",`Assoc []])) in
  let result = Yojson.Safe.from_string response.body |> member "result" in
  check bool "a structured text result still succeeds" true
    (member "isError" result <> `Bool true);
  let content = member "content" result |> Yojson.Safe.Util.to_list
    |> List.map (fun item -> member "text" item |> Yojson.Safe.Util.to_string) in
  check (list string) "the client receives what the canonical serializer would write"
    [Llm_provider.Utf8_sanitize.sanitize raw] content
;;

(* mcp_config_json omits the per-tool eager map so agy keeps every
   masc tool in its lazy list and loads schemas on demand from the allowed
   schema folder instead of silently dropping large eager schemas past ~62 KB. *)
let test_config_omits_eager_tools_for_on_demand_loading () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs:(fun () -> [])
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
    ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> None)
      ()
  in
  let open Yojson.Safe.Util in
  let server =
    Runtime_official_client_mcp_http.mcp_config_json
      ~server_name:(Runtime_official_client_mcp_http.server_name bridge)
      (Runtime_official_client_mcp_http.endpoint bridge)
    |> member "mcpServers"
    |> member "masc"
  in
  check bool "tools map is omitted for lazy loading" true (server |> member "tools" = `Null)
;;

let test_independent_tool_can_complete_while_another_is_blocked () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let started, signal_started = Eio.Promise.create () in
    let release, finish = Eio.Promise.create () in
    let first_done, signal_first_done = Eio.Promise.create () in
    let response name = Some {Runtime_official_client_mcp_http.outcome=
      {Runtime_official_client_mcp.success=true;content=name;content_blocks=None};
      stop=None;delivery_observer=(fun () -> ignore)} in
    let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
      ~secure_random:env#secure_random ~server_name:"masc"
      ~tool_specs:(fun () -> List.map (fun name -> `Assoc ["name",`String name]) ["slow";"independent"])
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Concurrent)
      ~call_tool:(fun ~name ~call_id:_ ~arguments:_ ->
        if name="slow" then (Eio.Promise.resolve signal_started ();Eio.Promise.await release);
        response name) () in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let call id name = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
      (json_request id "tools/call" (`Assoc ["name",`String name;"arguments",`Assoc []])) in
    let release () = if Eio.Promise.peek release=None then Eio.Promise.resolve finish () in
    Fun.protect ~finally:release (fun () ->
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve signal_first_done (call 10 "slow"));
      Eio.Promise.await started;
      let fast = call 11 "independent" in
      check int "independent physical HTTP call completes before slow release" 200 fast.status;
      check bool "the original handler is still active" true (Eio.Promise.peek first_done=None);
      let snapshot = Runtime_official_client_mcp_http.For_testing.snapshot bridge in
      check int "snapshot lookup is not blocked by the active handler" 1 snapshot.tool_calls;
      check int "only the real blocked reservation remains retained" 1 snapshot.retained_tool_reservations;
      release ();
      check int "the original call completes after its real release" 200
        (Eio.Promise.await first_done).status;
      check int "completed scheduling history is retired" 0
        (Runtime_official_client_mcp_http.For_testing.snapshot bridge).retained_tool_reservations))
;;

let test_serial_boundary_waits_for_predecessors_and_fences_followers ~fail_serial () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let first_started, signal_first_started = Eio.Promise.create () in
    let serial_reserved, signal_serial_reserved = Eio.Promise.create () in
    let follower_reserved, signal_follower_reserved = Eio.Promise.create () in
    let serial_started, signal_serial_started = Eio.Promise.create () in
    let release_first, finish_first = Eio.Promise.create () in
    let release_serial, finish_serial = Eio.Promise.create () in
    let events = ref [] in
    let record event = events := !events @ [event] in
    let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
      ~secure_random:env#secure_random ~server_name:"masc"
      ~tool_specs:(fun () -> List.map (fun name -> `Assoc ["name",`String name]) ["first";"serial";"follower"])
      ~tool_execution_mode:(fun ~name ~arguments:_ ->
        match name with
        | "serial" -> Eio.Promise.resolve signal_serial_reserved ();Some Agent_core.Tool_contract.Serial
        | "follower" -> Eio.Promise.resolve signal_follower_reserved ();Some Concurrent
        | "first" -> Some Concurrent
        | _ -> None)
      ~call_tool:(fun ~name ~call_id:_ ~arguments:_ ->
        record (name ^ " entered");
        (match name with
         | "first" -> Eio.Promise.resolve signal_first_started ();Eio.Promise.await release_first
         | "serial" -> Eio.Promise.resolve signal_serial_started ();Eio.Promise.await release_serial
         | "follower" -> ()
         | _ -> fail "unknown test producer");
        record (name ^ " settled");
        if name="serial" && fail_serial then failwith "controlled serial handler failure";
        Some {Runtime_official_client_mcp_http.outcome=
          {Runtime_official_client_mcp.success=true;content=name;content_blocks=None};
          stop=None;delivery_observer=(fun () -> ignore)}) () in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let start id name =
      let done_, finish = Eio.Promise.create () in
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finish
        (request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
          (json_request id "tools/call" (`Assoc ["name",`String name;"arguments",`Assoc []]))));
      done_ in
    let release promise resolver = if Eio.Promise.peek promise=None then Eio.Promise.resolve resolver () in
    Fun.protect ~finally:(fun () -> release release_first finish_first;release release_serial finish_serial)
      (fun () ->
        let first = start 20 "first" in
        Eio.Promise.await first_started;
        let serial = start 21 "serial" in
        Eio.Promise.await serial_reserved;
        let follower = start 22 "follower" in
        Eio.Promise.await follower_reserved;
        check (list string) "neither queued handler crosses the active predecessor" ["first entered"] !events;
        release release_first finish_first;
        Eio.Promise.await serial_started;
        check (list string) "the concurrent follower still waits for the admitted Serial call"
          ["first entered";"first settled";"serial entered"] !events;
        release release_serial finish_serial;
        check int "first concurrent call settles" 200 (Eio.Promise.await first).status;
        check int "serial settles with its actual outcome" (if fail_serial then 500 else 200)
          (Eio.Promise.await serial).status;
        check int "follower progresses after success or actual handler failure" 200
          (Eio.Promise.await follower).status;
        check int "success and exception cleanup retire the entire settled frontier" 0
          (Runtime_official_client_mcp_http.For_testing.snapshot bridge).retained_tool_reservations;
        check (list string) "original physical order survives the serial effect boundary"
          ["first entered";"first settled";"serial entered";"serial settled";"follower entered";"follower settled"] !events))
;;

(* A client that stopped waiting may ask for the same thing again, so a call that
   it withdrew must not start after all. One that runs already goes on, but what
   it still waits for before its effect ends. *)
let test_a_withdrawn_call_does_not_start () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let entered, mark_entered = Eio.Promise.create () in
    let queued, mark_queued = Eio.Promise.create () in
    let released, release = Eio.Promise.create () in
    let taken, mark_taken = Eio.Promise.create () in
    let started = ref [] and delivered = ref [] in
    let run name =
      started := name :: !started;
      if not (String.equal name "first")
      then name
      else (
        Eio.Promise.resolve mark_entered ();
        let waited = Runtime_tool_withdrawal.wait Eio.Fiber.await_cancel in
        Eio.Promise.await released;
        match waited with
        | None -> "stopped waiting and went on"
        | Some () -> "its wait ended by itself")
    in
    let call_tool ~name ~call_id:_ ~arguments:_ =
      let content =
        Option.value
          (Runtime_tool_withdrawal.start (fun () -> run name))
          ~default:"did not start"
      in
      Some
        { Runtime_official_client_mcp_http.outcome =
            { Runtime_official_client_mcp.success = true; content; content_blocks = None }
        ; stop = None
        ; delivery_observer =
            (fun () () ->
              delivered := name :: !delivered;
              if String.equal name "third" then Eio.Promise.resolve mark_taken ())
        }
    in
    let bridge =
      Runtime_official_client_mcp_http.start ~sw ~net:env#net
        ~secure_random:env#secure_random ~server_name:"masc"
        ~tool_specs:(fun () ->
          List.map (fun name -> `Assoc [ "name", `String name ]) [ "first"; "second"; "third" ])
        ~tool_execution_mode:(fun ~name ~arguments:_ ->
          if String.equal name "second" then Eio.Promise.resolve mark_queued ();
          Some Agent_core.Tool_contract.Serial)
        ~call_tool ()
    in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let send = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization in
    let call id name =
      Eio.Fiber.fork_promise ~sw (fun () ->
        send
          (json_request id "tools/call"
             (`Assoc [ "name", `String name; "arguments", `Assoc [] ])))
    in
    let withdraw id =
      let answer =
        send
          (Printf.sprintf
             {|{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":%d}}|}
             id)
      in
      check int "a notification has no answer" 202 answer.status
    in
    let content answer =
      let result = Yojson.Safe.from_string (Eio.Promise.await_exn answer).body |> member "result" in
      match Yojson.Safe.Util.to_list (member "content" result) with
      | [ block ] -> Yojson.Safe.Util.to_string (member "text" block)
      | blocks -> failf "expected one block, got %d" (List.length blocks)
    in
    let first = call 7 "first" in
    Eio.Promise.await entered;
    let second = call 8 "second" in
    Eio.Promise.await queued;
    withdraw 8;
    (* The first still runs, so nothing but the withdrawal ends this one. *)
    check string "a call that waits for its turn" "did not start" (content second);
    withdraw 7;
    Eio.Promise.resolve release ();
    check string "a call that runs" "stopped waiting and went on" (content first);
    withdraw 7;
    check string "the next call" "third" (content (call 9 "third"));
    Eio.Promise.await taken;
    check (list string) "what started" [ "first"; "third" ] (List.rev !started);
    check (list string) "whose result is marked delivered" [ "third" ] !delivered)
;;

(* Closing with SO_LINGER 0 sends RST instead of FIN. *)
let reset_on_close flow =
  match Eio_unix.Resource.fd_opt flow with
  | Some fd ->
    Eio_unix.Fd.use_exn "reset_on_close" fd (fun unix_fd ->
      Unix.setsockopt_optint unix_fd Unix.SO_LINGER (Some 0))
  | None -> fail "the client's flow has no file descriptor"
;;

(* A client may leave without a word, and the bridge cannot tell that from one that
   ended its input and still reads. Neither takes a call back, so each call runs and is
   answered. An answer written to a client that left raises nothing, so the result of a
   call whose client ended its input is not marked as delivered. A client can also
   leave, or take the call back, when the call is over and its answer is still being
   printed. *)
let test_a_closed_connection_takes_no_call_back () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
  @@ fun () ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let runs, mark_running = Eio.Promise.create () in
    let may_end, end_first = Eio.Promise.create () in
    let ran = Eio.Semaphore.make 0 and released = Eio.Semaphore.make 0 in
    let taken, mark_taken = Eio.Promise.create () in
    let started = ref [] and delivered = ref [] in
    let run = function
      | "first" ->
        Eio.Promise.resolve mark_running ();
        Eio.Promise.await may_end
      | "fourth" | "fifth" ->
        (* The one worker is taken, so the answer of this call waits to be printed. *)
        Eio.Fiber.fork ~sw (fun () ->
          Domain_pool_ref.submit_cpu_or_inline ~name:"held" (fun () ->
            Eio.Semaphore.acquire released))
      | _ -> ()
    in
    let call_tool ~name ~call_id:_ ~arguments:_ =
      ignore
        (Runtime_tool_withdrawal.start (fun () ->
           started := name :: !started;
           run name)
         : unit option);
      Some
        { Runtime_official_client_mcp_http.outcome =
            { Runtime_official_client_mcp.success = true; content = name; content_blocks = None }
        ; stop = None
        ; delivery_observer =
            (fun () ->
              (match name with
               | "fourth" | "fifth" | "sixth" -> Eio.Semaphore.release ran
               | _ -> ());
              fun () ->
                delivered := name :: !delivered;
                if String.equal name "sixth" then Eio.Promise.resolve mark_taken ())
        }
    in
    let bridge =
      Runtime_official_client_mcp_http.start ~sw ~net:env#net
        ~secure_random:env#secure_random ~server_name:"masc"
        ~tool_specs:(fun () ->
          List.map
            (fun name -> `Assoc [ "name", `String name ])
            [ "first"; "second"; "broken"; "half"; "third"; "fourth"; "fifth"; "sixth" ])
        ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
        ~call_tool ()
    in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let send = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization in
    let asks_for id name =
      json_request id "tools/call" (`Assoc [ "name", `String name; "arguments", `Assoc [] ])
    in
    let write flow id name =
      write_request ~protocol_version ~endpoint ~authorization flow (asks_for id name)
    in
    (* Calls on a connection of its own, and returns what closes that connection. *)
    let call_and_leave ?(prepare = ignore) id name =
      let left, leave = Eio.Promise.create () in
      let closed =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Eio.Switch.run (fun connection ->
            let flow = connect ~sw:connection ~net:env#net endpoint in
            prepare flow;
            write flow id name;
            Eio.Promise.await left))
      in
      fun () ->
        Eio.Promise.resolve leave ();
        Eio.Promise.await_exn closed
    in
    let calls_left () =
      (Runtime_official_client_mcp_http.For_testing.snapshot bridge).retained_tool_reservations
    in
    let rec until_calls_left count =
      if calls_left () <> count
      then (
        Eio.Time.sleep env#clock 0.001;
        until_calls_left count)
    in
    (* An exchange of its own takes longer than the bridge needs to see an end. *)
    let let_the_bridge_look () =
      check int "a notification" 202
        (send {|{"jsonrpc":"2.0","method":"notifications/roots/list_changed"}|}).status
    in
    let leave_first = call_and_leave 7 "first" in
    Eio.Promise.await runs;
    let leave_second = call_and_leave 8 "second" in
    until_calls_left 2;
    let leave_broken = call_and_leave ~prepare:reset_on_close 9 "broken" in
    until_calls_left 3;
    let half = connect ~sw ~net:env#net endpoint in
    write half 10 "half";
    Eio.Flow.shutdown half `Send;
    until_calls_left 4;
    leave_first ();
    leave_second ();
    leave_broken ();
    let_the_bridge_look ();
    check int "the calls that are not over" 4 (calls_left ());
    Eio.Promise.resolve end_first ();
    let answer = read_response (response_reader half) in
    check (list string) "a client that ended only its input reads its result" [ "half" ]
      (Yojson.Safe.from_string answer.body
       |> member "result"
       |> member "content"
       |> Yojson.Safe.Util.to_list
       |> List.map (fun block -> member "text" block |> Yojson.Safe.Util.to_string));
    check int "a call whose client stays" 200 (send (asks_for 11 "third")).status;
    let leave_fourth = call_and_leave 12 "fourth" in
    Eio.Semaphore.acquire ran;
    leave_fourth ();
    let_the_bridge_look ();
    Eio.Semaphore.release released;
    let fifth = Eio.Fiber.fork_promise ~sw (fun () -> send (asks_for 13 "fifth")) in
    Eio.Semaphore.acquire ran;
    (* The worker still holds the fifth reply. Admitting another call in
       the same session must leave that reply open to cancellation. *)
    let sixth = Eio.Fiber.fork_promise ~sw (fun () -> send (asks_for 14 "sixth")) in
    Eio.Semaphore.acquire ran;
    check int "the client cancels only the fifth call after the sixth ran" 202
      (send
         {|{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":13}}|})
        .status;
    Eio.Semaphore.release released;
    check int "its answer is written all the same" 200 (Eio.Promise.await_exn fifth).status;
    check int "the last call" 200 (Eio.Promise.await_exn sixth).status;
    Eio.Promise.await taken;
    check (list string) "what started"
      [ "first"; "second"; "broken"; "half"; "third"; "fourth"; "fifth"; "sixth" ]
      (List.rev !started);
    check (list string) "whose result is marked delivered" [ "third"; "sixth" ]
      (List.rev !delivered))
;;

(* A client may keep its connection for the next call, and may send that one before
   it has the answer to the last. While a call runs the bridge reads on to see
   whether the client left, so what it reads then can be that next call. *)
let test_a_connection_carries_the_next_call () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let runs, mark_running = Eio.Promise.create () in
    let released, release = Eio.Promise.create () in
    let taken, mark_taken = Eio.Promise.create () in
    let delivered = ref [] in
    let call_tool ~name ~call_id:_ ~arguments:_ =
      if String.equal name "second"
      then (
        Eio.Promise.resolve mark_running ();
        Eio.Promise.await released);
      Some
        { Runtime_official_client_mcp_http.outcome =
            { Runtime_official_client_mcp.success = true; content = name; content_blocks = None }
        ; stop = None
        ; delivery_observer =
            (fun () () ->
              delivered := name :: !delivered;
              if String.equal name "third" then Eio.Promise.resolve mark_taken ())
        }
    in
    let bridge =
      Runtime_official_client_mcp_http.start ~sw ~net:env#net
        ~secure_random:env#secure_random ~server_name:"masc"
        ~tool_specs:(fun () ->
          List.map (fun name -> `Assoc [ "name", `String name ]) [ "first"; "second"; "third" ])
        ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
        ~call_tool ()
    in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let flow = connect ~sw ~net:env#net endpoint in
    let reader = response_reader flow in
    let call id name =
      write_request ~connection:"keep-alive" ~protocol_version ~endpoint ~authorization flow
        (json_request id "tools/call" (`Assoc [ "name", `String name; "arguments", `Assoc [] ]))
    in
    let check_answer id =
      let answer = read_response reader in
      check int "the call is answered" 200 answer.status;
      check int "in its turn" id
        (Yojson.Safe.from_string answer.body |> member "id" |> Yojson.Safe.Util.to_int)
    in
    call 7 "first";
    check_answer 7;
    call 8 "second";
    Eio.Promise.await runs;
    call 9 "third";
    (* An exchange of its own takes longer than the bridge needs to read that call. *)
    check int "a notification" 202
      (request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
         {|{"jsonrpc":"2.0","method":"notifications/roots/list_changed"}|})
        .status;
    Eio.Promise.resolve release ();
    check_answer 8;
    check_answer 9;
    Eio.Promise.await taken;
    check (list string) "whose result is marked delivered" [ "first"; "second"; "third" ]
      (List.rev !delivered))
;;

(* A Keeper that a call started lives on after the call. Its own calls have no
   client that could withdraw them, before the call was over or after. *)
let test_a_fiber_that_outlives_its_call_waits_as_any_other () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let call = Runtime_tool_withdrawal.create () in
  let over, finish = Eio.Promise.create () in
  let lives_on =
    Runtime_tool_withdrawal.during call (fun () ->
      Runtime_tool_withdrawal.withdraw call;
      Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Promise.await over;
        Runtime_tool_withdrawal.wait (fun () -> "its own answer")))
  in
  Eio.Promise.resolve finish ();
  check (option string) "its wait has its own answer" (Some "its own answer")
    (Eio.Promise.await_exn lives_on);
  let answered = Runtime_tool_withdrawal.create () in
  let answer, give = Eio.Promise.create () in
  let waits =
    Runtime_tool_withdrawal.during answered (fun () ->
      Eio.Fiber.fork_promise ~sw (fun () ->
        Runtime_tool_withdrawal.wait (fun () -> Eio.Promise.await answer)))
  in
  Runtime_tool_withdrawal.withdraw answered;
  Eio.Promise.resolve give "its own answer";
  check (option string) "a late withdrawal does not end it" (Some "its own answer")
    (Eio.Promise.await_exn waits)
;;

let test_absent_producer_contract_cannot_execute_a_tool () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let executed = ref false in
  let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
    ~secure_random:env#secure_random ~server_name:"masc"
    ~tool_specs:(fun () -> []) ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> None)
    ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> executed:=true;None) () in
  let endpoint, authorization = config_fields bridge in
  let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let refused = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
    (json_request 30 "tools/call" (`Assoc ["name",`String "unregistered";"arguments",`Assoc []])) in
  check int "an unknown frozen producer contract returns a JSON-RPC error over HTTP" 200 refused.status;
  let json = Yojson.Safe.from_string refused.body in
  check int "the parsed JSON-RPC error reports an unknown tool" (-32602)
    Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_int);
  check bool "the effect-capable handler is never entered" false !executed
;;

let test_host_stop_drains_admitted_peers_and_refuses_late_execution ~peer_fails () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let peer_started, signal_peer_started = Eio.Promise.create () in
    let release_peer, finish_peer = Eio.Promise.create () in
    let peer_done, signal_peer_done = Eio.Promise.create () in
    let stopped, signal_stopped = Eio.Promise.create () in
    let peer_calls = ref 0 and stop_calls = ref 0 and late_calls = ref 0 in
    let deferred : Runtime_official_client_tool.host_stop =
      Terminal_tool_boundary {tool_name="stop";outcome=Durable_stimulus_deferred} in
    let failed : Runtime_official_client_tool.host_stop =
      Terminal_tool_boundary {tool_name="peer";outcome=Terminal_failed
        {failure_class=Tool_result.Runtime_failure;effect_disposition=Tool_result.Effect_outcome_unknown;
         detail=Keeper_terminal_effect_detail.Tool_failed {internal_tool_name="peer";message="original peer failure"}}} in
    let bridge = Runtime_official_client_mcp_http.start ~sw ~net:env#net
      ~secure_random:env#secure_random ~server_name:"masc"
      ~tool_specs:(fun () -> List.map (fun name -> `Assoc ["name",`String name]) ["peer";"stop";"late"])
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Concurrent)
      ~call_tool:(fun ~name ~call_id:_ ~arguments:_ ->
        let stop = match name with
          | "peer" -> incr peer_calls;Eio.Promise.resolve signal_peer_started ();
            Eio.Promise.await release_peer;if peer_fails then Some failed else None
          | "stop" -> incr stop_calls;Some deferred
          | "late" -> incr late_calls;None
          | _ -> fail "unknown producer" in
        Some {Runtime_official_client_mcp_http.outcome=
          {Runtime_official_client_mcp.success=(not (name="peer" && peer_fails));
           content="original " ^ name;content_blocks=None};stop;
          delivery_observer=(fun () -> ignore)}) () in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let call id name = request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
      (json_request id "tools/call" (`Assoc ["name",`String name;"arguments",`Assoc []])) in
    let release () = if Eio.Promise.peek release_peer=None then Eio.Promise.resolve finish_peer () in
    Fun.protect ~finally:release (fun () ->
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve signal_peer_done (call 40 "peer"));
      Eio.Promise.await peer_started;
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve signal_stopped
        (Runtime_official_client_mcp_http.await_host_stop bridge));
      check int "the stopping physical response is returned" 200 (call 41 "stop").status;
      check bool "host stop cannot cancel its still-running admitted peer" true
        (Eio.Promise.peek stopped=None);
      let late = call 42 "late" in
      check int "closed admission returns an explicit result" 200 late.status;
      let json = Yojson.Safe.from_string late.body in
      check bool "the late call reports no successful execution" true
        ((json |> member "result" |> member "isError") = `Bool true);
      check int "a late request never enters its effect-capable handler" 0 !late_calls;
      check bool "the late refusal does not release the earlier peer" true
        (Eio.Promise.peek stopped=None);
      release ();
      check int "the admitted peer returns its actual result before scope stop" 200
        (Eio.Promise.await peer_done).status;
      let actual = Eio.Promise.await stopped in
      check bool "a later authoritative peer failure outranks the earlier scheduling stop" true
        (actual = if peer_fails then failed else deferred);
      check int "original peer executes once" 1 !peer_calls;
      check int "original stop tool executes once" 1 !stop_calls;
      check int "stop drain retains no completed reservation history" 0
        (Runtime_official_client_mcp_http.For_testing.snapshot bridge).retained_tool_reservations))
;;

(* Preparing the observer may wait. A call that arrives meanwhile finds the turn
   closed, and the client has no answer until the observer is ready. *)
let test_delivery_observer_is_prepared_between_the_stop_and_the_answer () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let stop : Runtime_official_client_tool.host_stop =
      Terminal_tool_boundary { tool_name = "stop"; outcome = Terminal_completed }
    in
    let late_calls = ref 0 and late_answer = ref None and steps = ref [] in
    let call_late = ref (fun () -> fail "the bridge has no client yet") in
    let sent, signal_sent = Eio.Promise.create () in
    let observe_stop () =
      late_answer := Some (!call_late ());
      steps := "prepared" :: !steps;
      fun () ->
        steps := "observed" :: !steps;
        Eio.Promise.resolve signal_sent ()
    in
    let call_tool ~name ~call_id:_ ~arguments:_ =
      let stop, delivery_observer =
        if String.equal name "stop"
        then Some stop, observe_stop
        else (
          incr late_calls;
          None, fun () -> ignore)
      in
      Some
        { Runtime_official_client_mcp_http.outcome =
            { Runtime_official_client_mcp.success = true; content = name; content_blocks = None }
        ; stop
        ; delivery_observer
        }
    in
    let bridge =
      Runtime_official_client_mcp_http.start
        ~sw
        ~net:env#net
        ~secure_random:env#secure_random
        ~server_name:"masc"
        ~tool_specs:(fun () ->
          List.map (fun name -> `Assoc [ "name", `String name ]) [ "stop"; "late" ])
        ~tool_execution_mode:(fun ~name:_ ~arguments:_ ->
          Some Agent_core.Tool_contract.Concurrent)
        ~call_tool
        ()
    in
    let endpoint, authorization = config_fields bridge in
    let protocol_version = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
    let call id name =
      request ~protocol_version ~sw ~net:env#net ~endpoint ~authorization
        (json_request id "tools/call"
           (`Assoc [ "name", `String name; "arguments", `Assoc [] ]))
    in
    call_late := (fun () -> call 42 "late");
    check int "the stopping call is answered" 200 (call 41 "stop").status;
    check bool "the observer was ready before the answer" true (List.mem "prepared" !steps);
    Eio.Promise.await sent;
    check (list string) "the observer runs once, after the answer" [ "prepared"; "observed" ]
      (List.rev !steps);
    check int "the later call never ran" 0 !late_calls;
    match !late_answer with
    | None -> fail "the later call was not made"
    | Some (late : response) ->
      check bool "the later call is refused" true
        (Yojson.Safe.from_string late.body |> member "result" |> member "isError" = `Bool true))
;;

(* A turn image and a tool-result image are judged by the same media-type set
   and the same Base64 rule, and the error names the first bad image. *)
let test_turn_images_are_judged_by_the_shared_rules () =
  let image media_type base64_data : Runtime_official_client_tool.image_input =
    { media_type; base64_data }
  in
  let valid media_type = image media_type "aGVsbG8=" in
  let validate = Runtime_official_client_tool.validate_image_inputs in
  let refusal images =
    match validate images with
    | Ok () -> fail "the images were accepted"
    | Error detail -> detail
  in
  check (result unit string) "no images" (Ok ()) (validate []);
  check (result unit string) "every media type of the shared set" (Ok ())
    (validate (List.map valid Runtime_official_client_tool.official_client_image_media_types));
  check string "a media type outside the set names its image and the set"
    ("images[1].media_type \"image/tiff\" is not one of "
     ^ String.concat ", " Runtime_official_client_tool.official_client_image_media_types)
    (refusal [ valid "image/png"; valid "image/tiff" ]);
  check string "empty data" "images[0].base64_data must not be empty"
    (refusal [ image "image/png" "" ]);
  check string "newline in data" "images[0].base64_data must not contain newlines"
    (refusal [ image "image/png" "aGVs\nbG8=" ]);
  check string "not Base64" "images[0].base64_data must contain valid Base64 data"
    (refusal [ image "image/png" "not base64!" ]);
  check string "the first bad image is the one named"
    "images[0].base64_data must not be empty"
    (refusal [ image "image/png" ""; valid "image/tiff" ])
;;

(* A result's image is decoded to check it, and a turn's images are too. The
   pool gives the answers the caller got in place, and a turn without an image
   asks it nothing. *)
let test_image_checks_answer_the_same_on_the_pool () =
  let image media_type data =
    Some [ Llm_provider.Types.Image { media_type; source = Llm_provider.Types.Base64 data } ]
  in
  let results =
    [ "text only", None
    ; "an image", image "image/png" "aGVsbG8="
    ; "not Base64", image "image/png" "%%%"
    ; "a media type outside the set", image "image/tiff" "aGVsbG8="
    ]
  in
  let answers () =
    List.concat_map
      (fun (content, content_blocks) ->
         List.map
           (fun transport ->
              let items =
                Runtime_official_client_tool.project_content transport ~content
                  ~content_blocks
                |> Result.map (fun items -> Yojson.Safe.to_string (`List items))
              in
              let observed =
                Runtime_official_client_tool.response_observer transport
                  { success = true
                  ; content
                  ; content_blocks
                  ; abort_turn = None
                  ; on_response_sent = Some ignore
                  }
              in
              items, Option.is_some observed)
           [ Runtime_official_client_tool.Codex; Mcp ])
      results
  in
  let turn_images images = Runtime_official_client_tool.validate_image_inputs images in
  let one_image : Runtime_official_client_tool.image_input =
    { media_type = "image/png"; base64_data = "aGVsbG8=" }
  in
  let in_place = answers () in
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
  @@ fun () ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  let jobs () =
    List.map pool_jobs_named
      [ "project_content"; "response_observer"; "validate_image_inputs" ]
  in
  let before = jobs () in
  check (list (pair (result string string) bool)) "the same answers" in_place (answers ());
  check (result unit string) "a turn without an image" (Ok ()) (turn_images []);
  check (result unit string) "a turn with an image" (Ok ()) (turn_images [ one_image ]);
  check (list int) "one job for each check of a result and for a turn's images"
    [ List.length in_place; List.length in_place; 1 ]
    (List.map2 ( - ) (jobs ()) before)
;;

let test_reinitialize_without_protocol_header_from_ready () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let calls = ref 0 in
  let tool_specs () =
    [ `Assoc
        [ "name", `String "masc_probe"
        ; "description", `String "Probe"
        ; "inputSchema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let call_tool ~name ~call_id:_ ~arguments:_ =
    if String.equal name "masc_probe"
    then (
      incr calls;
      Some
        { Runtime_official_client_mcp_http.outcome =
            { Runtime_official_client_mcp.success = true
            ; content = "REINIT_OK"
            ; content_blocks = None
            }
        ; stop = None
        ; delivery_observer = (fun () -> ignore)
        })
    else None
  in
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Concurrent)
      ~call_tool
      ()
  in
  let endpoint, authorization = config_fields bridge in
  (* First stateless client session: initialize -> initialized -> tools/list *)
  let pv1 = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let listed =
    request ~protocol_version:pv1 ~sw ~net:env#net ~endpoint ~authorization
      (json_request 2 "tools/list" (`Assoc []))
  in
  check int "first tools/list" 200 listed.status;
  (* Second stateless client session (like vibe-acp tools/call): initialize
     WITHOUT MCP-Protocol-Version header while bridge phase is Ready. *)
  let pv2 = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let called =
    request ~protocol_version:pv2 ~sw ~net:env#net ~endpoint ~authorization
      (json_request 3 "tools/call"
         (`Assoc [ "name", `String "masc_probe"; "arguments", `Assoc [] ]))
  in
  check int "tools/call after re-initialize" 200 called.status;
  check int "tool executed once" 1 !calls
;;

(* A client newer or older than this server keeps its tools: the answer to
   [initialize] names a session revision, and the client goes on with it. *)
let test_a_client_of_another_revision_gets_its_tools () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs:(fun () -> [ `Assoc [ "name", `String "masc_probe" ] ])
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> None)
      ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> None)
      ()
  in
  let endpoint, authorization = config_fields bridge in
  let post = request ~sw ~net:env#net ~endpoint ~authorization in
  List.iter
    (fun offered ->
      let initialized =
        post
          (json_request
             1
             "initialize"
             (`Assoc
                [ "protocolVersion", `String offered
                ; "clientInfo", `Assoc [ "name", `String "vendor"; "version", `String "9" ]
                ; "capabilities", `Assoc []
                ]))
      in
      check int (offered ^ ": initialize") 200 initialized.status;
      let agreed =
        Yojson.Safe.from_string initialized.body
        |> member "result"
        |> member "protocolVersion"
        |> Yojson.Safe.Util.to_string
      in
      let session_id = List.assoc "mcp-session-id" initialized.headers in
      check int (offered ^ ": initialized") 202
        (post ~protocol_version:agreed ~session_id
           {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|})
          .status;
      let list_tools protocol_version =
        post ~protocol_version ~session_id (json_request 2 "tools/list" (`Assoc []))
      in
      check int (offered ^ ": tools/list") 200 (list_tools agreed).status;
      check int (offered ^ ": the revision that was not agreed") 400
        (list_tools offered).status)
    [ "2024-11-05"; "2099-01-01"; "2026-07-28" ]
;;

let test_concurrent_per_call_sessions_isolate_handshakes_and_delete () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let protocol_version = "2025-11-25" in
    let calls = ref 0 in
    let tool_specs () =
      [ `Assoc
          [ "name", `String "masc_probe"
          ; "description", `String "Probe"
          ; "inputSchema", `Assoc [ "type", `String "object" ]
          ]
      ]
    in
    let call_tool ~name ~call_id:_ ~arguments:_ =
      if String.equal name "masc_probe"
      then (
        incr calls;
        Some
          { Runtime_official_client_mcp_http.outcome =
              { Runtime_official_client_mcp.success = true
              ; content = "SESSION_OK"
              ; content_blocks = None
              }
          ; stop = None
          ; delivery_observer = (fun () -> ignore)
          })
      else None
    in
    let bridge =
      Runtime_official_client_mcp_http.start
        ~sw
        ~net:env#net
        ~secure_random:env#secure_random
        ~server_name:"masc"
        ~tool_specs
        ~tool_execution_mode:(fun ~name:_ ~arguments:_ ->
          Some Agent_core.Tool_contract.Concurrent)
        ~call_tool
        ()
    in
    let endpoint, authorization = config_fields bridge in
    let expect_session_id label (resp : response) =
      match List.assoc_opt "mcp-session-id" resp.headers with
      | Some sid when sid <> "" -> sid
      | Some _ | None -> failf "%s: missing Mcp-Session-Id header" label
    in
    let init ?session_id id =
      let body =
        json_request
          id
          "initialize"
          (`Assoc
             [ "protocolVersion", `String protocol_version
             ; "clientInfo", `Assoc [ "name", `String "vibe-test"; "version", `String "1" ]
             ; "capabilities", `Assoc []
             ])
      in
      let resp = request ?session_id ~sw ~net:env#net ~endpoint ~authorization body in
      check int "initialize status" 200 resp.status;
      expect_session_id "initialize" resp
    in
    let notify ?session_id () =
      request
        ~protocol_version
        ?session_id
        ~sw
        ~net:env#net
        ~endpoint
        ~authorization
        {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
    in
    let call ?session_id ?extra_headers id =
      request
        ~protocol_version
        ?session_id
        ?extra_headers
        ~sw
        ~net:env#net
        ~endpoint
        ~authorization
        (json_request id "tools/call"
           (`Assoc [ "name", `String "masc_probe"; "arguments", `Assoc [] ]))
    in
    let delete sid =
      request
        ~method_:"DELETE"
        ~protocol_version
        ~session_id:sid
        ~sw
        ~net:env#net
        ~endpoint
        ~authorization
        ""
    in
    (* Case 1: Interleaved initialize must not demote a Ready peer session or
       leak Ready into the uninitialized peer session. *)
    let sid_a = init 1 in
    check int "session A initialized" 202 (notify ~session_id:sid_a ()).status;
    let sid_b = init 2 in
    check bool "distinct session IDs A/B" false (String.equal sid_a sid_b);
    check int "session A remains callable after session B initialize" 200
      (call ~session_id:sid_a 3).status;
    check int "session B premature tools/call rejected" 400
      (call ~session_id:sid_b 4).status;
    (* Case 2: Overlapping initialize calls complete their own handshakes and
       execute tools/call concurrently without phase clobbering. *)
    let sid_c = init 10 in
    let sid_d = init 11 in
    check bool "distinct session IDs C/D" false (String.equal sid_c sid_d);
    check int "session C initialized" 202 (notify ~session_id:sid_c ()).status;
    check int "session D initialized" 202 (notify ~session_id:sid_d ()).status;
    let done_c, resolve_c = Eio.Promise.create () in
    let done_d, resolve_d = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.resolve resolve_c (call ~session_id:sid_c 12));
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.resolve resolve_d (call ~session_id:sid_d 13));
    check int "concurrent tools/call on session C" 200 (Eio.Promise.await done_c).status;
    check int "concurrent tools/call on session D" 200 (Eio.Promise.await done_d).status;
    (* Case 3: DELETE retires only the named session; unknown/invalid IDs fail
       explicitly with 404/400. *)
    check int "DELETE live session A" 204 (delete sid_a).status;
    check int "POST to deleted session A returns 404" 404
      (call ~session_id:sid_a 20).status;
    check int "DELETE deleted session A returns 404" 404 (delete sid_a).status;
    check int "session C survives session A deletion" 200
      (call ~session_id:sid_c 21).status;
    check int "unknown Mcp-Session-Id returns 404" 404
      (call ~session_id:"nonexistent-session" 22).status;
    check int "duplicate Mcp-Session-Id returns 400" 400
      (call ~extra_headers:[ "Mcp-Session-Id", sid_c; "Mcp-Session-Id", sid_d ] 23).status;
    check int "invalid Mcp-Session-Id with space returns 400" 400
      (call ~session_id:"bad session" 24).status;
    (* Case 4: Named initialize leaves the Ready headerless fallback session
       intact, and DELETE of the fallback session resets it. *)
    let sid_default = init 30 in
    check int "headerless default session initialized" 202 (notify ()).status;
    let sid_named = init ~session_id:sid_default 31 in
    check bool "named initialize mints a distinct session ID" false
      (String.equal sid_default sid_named);
    check int "headerless default session survives named initialize" 200
      (call 32).status;
    check int "DELETE fallback session" 204 (delete sid_default).status;
    check int "headerless call after fallback DELETE fails" 400
      (call 33).status;
    check int "only valid tools/call requests executed" 5 !calls)
;;

let test_begin_turn_reopens_admission_and_resets_host_stop () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let stop_token_1 : Runtime_official_client_tool.host_stop =
    Terminal_tool_boundary { tool_name = "masc_probe"; outcome = Durable_stimulus_deferred }
  in
  let turn = ref 1 in
  let calls = ref 0 in
  let tool_specs () =
    [ `Assoc
        [ "name", `String "masc_probe"
        ; "description", `String "Probe"
        ; "inputSchema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let call_tool ~name:_ ~call_id:_ ~arguments:_ =
    incr calls;
    let stop = if !turn = 1 then Some stop_token_1 else None in
    Some
      { Runtime_official_client_mcp_http.outcome =
          { Runtime_official_client_mcp.success = true
          ; content = Printf.sprintf "TURN_%d_OK" !turn
          ; content_blocks = None
          }
      ; stop
      ; delivery_observer = (fun () -> ignore)
      }
  in
  let bridge =
    Runtime_official_client_mcp_http.start
      ~sw
      ~net:env#net
      ~secure_random:env#secure_random
      ~server_name:"masc"
      ~tool_specs
      ~tool_execution_mode:(fun ~name:_ ~arguments:_ -> Some Agent_core.Tool_contract.Serial)
      ~call_tool
      ()
  in
  let endpoint, authorization = config_fields bridge in
  let pv = initialize_session ~sw ~net:env#net ~endpoint ~authorization in
  let call id =
    request ~protocol_version:pv ~sw ~net:env#net ~endpoint ~authorization
      (json_request id "tools/call"
         (`Assoc [ "name", `String "masc_probe"; "arguments", `Assoc [] ]))
  in
  (* Turn 1 triggers host stop and closes admission for late turn-1 calls. *)
  let stop_resolved, resolve_stop = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve resolve_stop (Runtime_official_client_mcp_http.await_host_stop bridge));
  check int "turn 1 stopping call succeeds" 200 (call 10).status;
  let late_t1 = call 11 in
  check bool "turn 1 late call rejected as isError=true" true
    ((Yojson.Safe.from_string late_t1.body |> member "result" |> member "isError") = `Bool true);
  check int "turn 1 late call did not invoke handler" 1 !calls;
  check bool "turn 1 await_host_stop resolved with stop token" true
    (Eio.Promise.await stop_resolved = stop_token_1);
  (* begin_turn resets admission and host_stop for Turn 2 on the persistent bridge. *)
  turn := 2;
  Runtime_official_client_mcp_http.begin_turn bridge;
  let stop_2_resolved, resolve_stop_2 = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Promise.resolve resolve_stop_2 (Runtime_official_client_mcp_http.await_host_stop bridge);
    `Stop_daemon);
  let t2 = call 12 in
  check int "turn 2 call succeeds after begin_turn" 200 t2.status;
  check int "turn 2 handler executed" 2 !calls;
  check bool "turn 2 await_host_stop stays pending (not poisoned by turn 1)" true
    (Eio.Promise.peek stop_2_resolved = None)
;;

let () =
  run
    "runtime_official_client_mcp_http"
    [ ( "turn-scoped transport"
      , [ test_case
            "capability, protocol, phase, and tool callback"
            `Quick
            test_turn_scoped_capability_and_protocol
        ; test_case
            "re-initialize without protocol header succeeds from Ready"
            `Quick
            test_reinitialize_without_protocol_header_from_ready
        ; test_case
            "a client of another revision gets its tools"
            `Quick
            test_a_client_of_another_revision_gets_its_tools
        ; test_case
            "concurrent per-call sessions isolate handshakes and DELETE"
            `Quick
            test_concurrent_per_call_sessions_isolate_handshakes_and_delete
        ; test_case
            "begin_turn reopens admission and resets host_stop for persistent ACP bridge"
            `Quick
            test_begin_turn_reopens_admission_and_resets_host_stop
        ; test_case "unsupported media is an explicit delivery error" `Quick
            test_unsupported_media_is_a_delivery_error
        ; test_case "image media type outside the shared set is refused" `Quick
            (fun () -> test_image_media_type_outside_the_shared_set_is_refused ())
        ; test_case "turn images are judged by the shared rules" `Quick
            test_turn_images_are_judged_by_the_shared_rules
        ; test_case "image checks answer the same on the pool" `Quick
            test_image_checks_answer_the_same_on_the_pool
        ; test_case "malformed Base64 tool image preserves explicit failure and receipt" `Quick
            (fun () -> test_image_media_type_outside_the_shared_set_is_refused
              ~media_type:"image/png" ~data:"%%%" ~expected:["valid Base64"] ())
        ; test_case "image delivery failure sanitizes the retained receipt on the wire" `Quick
            (fun () -> test_image_media_type_outside_the_shared_set_is_refused
              ~media_type:"image/png" ~data:"%%%" ~receipt:"before \xC3\x28 after"
              ~expected:["valid Base64"] ())
        ; test_case "structured text is sanitized before it reaches the client"
            `Quick test_structured_text_is_sanitized_before_it_reaches_the_client
        ; test_case "the config omits eager tool declarations for on-demand loading" `Quick
            test_config_omits_eager_tools_for_on_demand_loading
        ] )
    ; ( "response delivery"
      , [ test_case "reused string ID keeps physical delivery and substitution separate"
            `Quick test_physical_response_observer_with_reused_string_id ] )
    ; ( "tool scheduling"
      , [ test_case "independent HTTP tool completes while a peer is blocked" `Quick
            test_independent_tool_can_complete_while_another_is_blocked
        ; test_case "Serial success waits for predecessors and fences followers" `Quick
            (test_serial_boundary_waits_for_predecessors_and_fences_followers ~fail_serial:false)
        ; test_case "Serial failure waits for predecessors and releases followers" `Quick
            (test_serial_boundary_waits_for_predecessors_and_fences_followers ~fail_serial:true)
        ; test_case "a withdrawn call does not start" `Quick
            test_a_withdrawn_call_does_not_start
        ; test_case "a closed connection takes no call back" `Quick
            test_a_closed_connection_takes_no_call_back
        ; test_case "a connection carries the next call" `Quick
            test_a_connection_carries_the_next_call
        ; test_case "a fiber that outlives its call waits as any other" `Quick
            test_a_fiber_that_outlives_its_call_waits_as_any_other
        ; test_case "absent producer contract cannot execute a tool" `Quick
            test_absent_producer_contract_cannot_execute_a_tool
        ; test_case "host stop drains admitted peer and refuses late execution" `Quick
            (test_host_stop_drains_admitted_peers_and_refuses_late_execution ~peer_fails:false)
        ; test_case "delivery observer is prepared between the stop and the answer" `Quick
            test_delivery_observer_is_prepared_between_the_stop_and_the_answer
        ; test_case "later peer failure outranks host stop after admitted drain" `Quick
            (test_host_stop_drains_admitted_peers_and_refuses_late_execution ~peer_fails:true)
        ] )
    ; ( "effect boundary"
      , [ test_case "turn cancellation reaches active callback without poisoning dispatch" `Quick
            test_turn_cancel_reaches_active_tool_and_releases_dispatch
        ; test_case
            "callback failures remain typed and do not poison lifecycle"
            `Quick
            test_callback_failures_do_not_poison_protocol_state
        ] )
    ; ( "notifications"
      , [ test_case
            "unknown notification is ignored and the session survives"
            `Quick
            test_unknown_notification_is_ignored_and_session_survives
        ; test_case "a tool list is printed on the pool" `Quick
            test_tool_list_is_printed_on_the_pool
        ] )
    ]
;;
