(** Asking a provider's MCP server, with no credential, what it would take to
    attach. Every case runs against a recorded server: the verdict is read
    from what came back, and a test that needs the network does not run. *)

module Probe = Masc.Keeper_identity_probe

let figma_desktop () =
  match Keeper_oauth_declarations.find "figmadesktop" with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
    Alcotest.failf "the shipped declaration did not read: %s" problem
  | None -> Alcotest.fail "the shipped Figma desktop declaration is missing"

let rpc_field body key =
  match Yojson.Safe.from_string body with
  | `Assoc pairs -> List.assoc_opt key pairs
  | _ -> None

let rpc_id body = match rpc_field body "id" with Some (`Int id) -> id | _ -> 0
let rpc_method body = match rpc_field body "method" with Some (`String name) -> name | _ -> ""

let json ?(status = 200) ?(headers = []) body =
  Ok
    { Masc_http_client.status
    ; headers = ("content-type", "application/json") :: headers
    ; body
    }

let transports_answering answer =
  let sent = ref [] in
  let send ~deadline:_ ~url:_ ~headers ~body =
    sent := headers :: !sent;
    answer body
  in
  ( { Masc.Keeper_identity_tools.mcp_post = { Mcp_client.deadline_s = 60.; send }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "redeemed a token")
    ; discover = (fun ~mcp_url:_ -> Alcotest.fail "ran OAuth discovery")
    }
  , sent )

let no_authorization sent =
  Alcotest.(check bool) "no request carries Authorization" true
    (List.for_all (fun headers -> Option.is_none (List.assoc_opt "Authorization" headers)) !sent);
  Alcotest.(check bool) "the server was asked" true (!sent <> [])

let test_an_open_server_answers_without_a_credential () =
  let transports, sent =
    transports_answering (fun body ->
      match rpc_method body with
      | "initialize" ->
        json
          (Printf.sprintf
             {|{"jsonrpc":"2.0","id":%d,"result":{"protocolVersion":%S,"capabilities":{"tools":{}},"serverInfo":{"name":"Fixture","version":"1"}}}|}
             (rpc_id body) Mcp_transport_protocol.default_protocol_version)
      | "tools/list" ->
        json
          (Printf.sprintf
             {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"a","inputSchema":{"type":"object"}},{"name":"b","inputSchema":{"type":"object"}}]}}|}
             (rpc_id body))
      | _ -> json "{}")
  in
  (match Probe.run ~transports ~provider:(figma_desktop ()) with
   | Probe.Answers_without_credential { protocol_version; tools } ->
     Alcotest.(check string) "protocol" Mcp_transport_protocol.default_protocol_version
       protocol_version;
     Alcotest.(check int) "tools" 2 tools
   | verdict -> Alcotest.failf "wrong verdict: %s" (String.concat "; " (Probe.lines verdict)));
  no_authorization sent

let test_a_401_asks_for_a_sign_in_and_names_the_metadata () =
  let metadata = "https://mcp.example.com/.well-known/oauth-protected-resource" in
  let transports, sent =
    transports_answering (fun _ ->
      json ~status:401
        ~headers:[ "www-authenticate", Printf.sprintf {|Bearer resource_metadata="%s"|} metadata ]
        {|{"error":"invalid_token"}|})
  in
  (match Probe.run ~transports ~provider:(figma_desktop ()) with
   | Probe.Sign_in_needed { resource_metadata } ->
     Alcotest.(check (option string)) "metadata" (Some metadata) resource_metadata
   | verdict -> Alcotest.failf "wrong verdict: %s" (String.concat "; " (Probe.lines verdict)));
  no_authorization sent

let test_no_answer_is_unreachable () =
  let transports, _ =
    transports_answering (fun _ -> Error (Mcp_client.Unsent "connection refused" : Mcp_client.send_error))
  in
  match Probe.run ~transports ~provider:(figma_desktop ()) with
  | Probe.Unreachable _ -> ()
  | verdict -> Alcotest.failf "wrong verdict: %s" (String.concat "; " (Probe.lines verdict))

(* The verdict reads the error's constructor, not the server's words: a 500
   whose body says "unauthorized" is still not a request to sign in. *)
let test_other_answers_are_unexpected_whatever_they_say () =
  let transports, _ =
    transports_answering (fun _ -> json ~status:500 {|{"error":"unauthorized, please sign in"}|})
  in
  match Probe.run ~transports ~provider:(figma_desktop ()) with
  | Probe.Unexpected (Mcp_client.Http { status = 500; _ }) -> ()
  | verdict -> Alcotest.failf "wrong verdict: %s" (String.concat "; " (Probe.lines verdict))

let test_an_error_before_a_call_is_read_for_what_it_wraps () =
  let verdict =
    Probe.of_catalog
      (Error (Mcp_client.Before_tool_call (Mcp_client.Unauthorized { resource_metadata = None })))
  in
  Alcotest.(check string) "name" "sign_in_needed" (Probe.name verdict);
  Alcotest.(check (list string)) "lines"
    [ "verdict: sign_in_needed"; "resource_metadata: not named" ]
    (Probe.lines verdict)

let () =
  Alcotest.run "keeper_identity_probe"
    [ ( "verdict"
      , [ Alcotest.test_case "an open server answers without a credential" `Quick
            test_an_open_server_answers_without_a_credential
        ; Alcotest.test_case "a 401 asks for a sign-in and names the metadata" `Quick
            test_a_401_asks_for_a_sign_in_and_names_the_metadata
        ; Alcotest.test_case "no answer is unreachable" `Quick test_no_answer_is_unreachable
        ; Alcotest.test_case "other answers are unexpected whatever they say" `Quick
            test_other_answers_are_unexpected_whatever_they_say
        ; Alcotest.test_case "an error before a call is read for what it wraps" `Quick
            test_an_error_before_a_call_is_read_for_what_it_wraps
        ] )
    ]
