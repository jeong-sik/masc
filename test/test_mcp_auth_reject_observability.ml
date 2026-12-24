(** MCP auth reject boundary observability.

    2026-08-18 live finding: after a token rotation every external MCP
    credential was stale and every client request died at the auth
    boundary with a client-only 401 — no log line, no metric, empty
    session store. These tests pin the reject-boundary contract:

      1. [record_mcp_auth_reject] advances
         [masc_mcp_auth_rejects_total{endpoint,reason}] with the typed
         [auth_error_code] as [reason].
      2. A failure without [auth_error_code] lands on the bounded
         fallback label ["unclassified"], never on message text.
      3. [mcp_auth_reject_details] carries endpoint / reason /
         claimed_agent / token_presented / session_id and never the
         bearer itself; absent session folds to [`Null], not [""]. *)

module Respond = Server_mcp_transport_http_respond
module Types = Server_mcp_transport_http_types
module Metrics = Masc.Otel_metric_store

let reject_total ~endpoint ~reason =
  Metrics.metric_value_or_zero
    Metrics.metric_mcp_auth_rejects
    ~labels:[ ("endpoint", endpoint); ("reason", reason) ]
    ()

let failure ?auth_error_code message : Types.auth_failure =
  { message; auth_error_code }

let test_reject_counts_with_typed_reason () =
  let endpoint = "POST /mcp (test-typed)" in
  let before = reject_total ~endpoint ~reason:"invalid_token" in
  Respond.record_mcp_auth_reject ~endpoint ~claimed_agent:(Some "probe-agent")
    ~token_presented:true ~session_id:(Some "mcp_test_session")
    (failure ~auth_error_code:"invalid_token" "Invalid token: Token mismatch");
  Alcotest.(check (float 0.0001))
    "reject counted under typed reason" (before +. 1.0)
    (reject_total ~endpoint ~reason:"invalid_token")

let test_reject_without_code_uses_bounded_fallback () =
  let endpoint = "GET /mcp (test-fallback)" in
  let before = reject_total ~endpoint ~reason:"unclassified" in
  Respond.record_mcp_auth_reject ~endpoint ~claimed_agent:None
    ~token_presented:false ~session_id:None
    (failure "Authentication required. Use 'Authorization: Bearer <token>'.");
  Alcotest.(check (float 0.0001))
    "no auth_error_code -> unclassified label" (before +. 1.0)
    (reject_total ~endpoint ~reason:"unclassified");
  Alcotest.(check (float 0.0001))
    "message text never becomes a label" 0.0
    (reject_total ~endpoint
       ~reason:"Authentication required. Use 'Authorization: Bearer <token>'.")

let member name = function
  | `Assoc fields -> List.assoc name fields
  | _ -> Alcotest.fail "details payload is not an object"

let test_details_payload_shape () =
  let details =
    Respond.mcp_auth_reject_details ~endpoint:"DELETE /mcp"
      ~claimed_agent:(Some "codex-mcp-client") ~token_presented:true
      ~session_id:(Some "mcp_abc")
      (failure ~auth_error_code:"invalid_token" "Invalid token: Token mismatch")
  in
  Alcotest.(check string)
    "endpoint" "DELETE /mcp"
    (match member "endpoint" details with
     | `String s -> s
     | _ -> Alcotest.fail "endpoint not a string");
  Alcotest.(check string)
    "reason mirrors auth_error_code" "invalid_token"
    (match member "reason" details with
     | `String s -> s
     | _ -> Alcotest.fail "reason not a string");
  Alcotest.(check string)
    "claimed_agent" "codex-mcp-client"
    (match member "claimed_agent" details with
     | `String s -> s
     | _ -> Alcotest.fail "claimed_agent not a string");
  Alcotest.(check bool)
    "token_presented" true
    (match member "token_presented" details with
     | `Bool b -> b
     | _ -> Alcotest.fail "token_presented not a bool")

let test_details_absent_session_is_null () =
  let details =
    Respond.mcp_auth_reject_details ~endpoint:"h2 DELETE /mcp"
      ~claimed_agent:None ~token_presented:false ~session_id:None
      (failure "missing token")
  in
  (match member "session_id" details with
   | `Null -> ()
   | other ->
       Alcotest.failf "absent session must be `Null, got %s"
         (Yojson.Safe.to_string other));
  match member "reason" details with
  | `Null -> ()
  | other ->
      Alcotest.failf "absent auth_error_code must be `Null, got %s"
        (Yojson.Safe.to_string other)

let test_only_tool_calls_carry_the_admitted_actor () =
  let open Alcotest in
  let principal = Masc_test_deps.gate_principal "http-caller" in
  List.iter
    (fun text ->
      let body = Mcp_request_body.parse text in
      let result =
        Server_mcp_transport_http.body_with_canonical_http_actor ~principal body
      in
      check bool "unmodified body is reused" true (result == body))
    [ {|{ "jsonrpc": "2.0", "method": "ping", "id": 1 }|};
      {|{"jsonrpc":"2.0","method":"tools/list","id":2}|};
      {|{"jsonrpc":"2.0","method":"initialize","id":3}|};
      {|{"jsonrpc":"2.0","method":"notifications/initialized"}|};
      {|{"jsonrpc":"2.0","method":42,"id":4}|};
      "invalid json" ];
  (* Positive control: a tools/call notification carries the admitted actor
     too; lack of an id must not skip injection. *)
  let caller_of text =
    Mcp_request_body.parse text
    |> Server_mcp_transport_http.body_with_canonical_http_actor ~principal
    |> Mcp_request_body.json |> Option.get
    |> Yojson.Safe.Util.member "params"
    |> Yojson.Safe.Util.member "arguments"
  in
  check (option string) "tool call carries the admitted actor" (Some "http-caller")
    Yojson.Safe.Util.(
      caller_of
        {|{"jsonrpc":"2.0","method":"tools/call","params":{"name":"masc_status","arguments":{}}}|}
      |> member "_agent_name" |> to_string_option);
  (* RFC keeper-events-reach-their-readers D7: a browser session, which sends
     no bearer token, names the caller as a PAT does. A name the client put
     in the arguments is replaced; a tool's own agent_name is a target and
     stays. *)
  let chosen =
    caller_of
      {|{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"masc_status","arguments":{"_agent_name":"someone-else","agent_name":"target-agent"}}}|}
  in
  check (option string) "a name the client chose is replaced" (Some "http-caller")
    Yojson.Safe.Util.(chosen |> member "_agent_name" |> to_string_option);
  check (option string) "the tool's target agent_name stays" (Some "target-agent")
    Yojson.Safe.Util.(chosen |> member "agent_name" |> to_string_option)

let () =
  Alcotest.run "mcp_auth_reject_observability"
    [
      ( "reject-boundary",
        [
          Alcotest.test_case "counter advances with typed reason" `Quick
            test_reject_counts_with_typed_reason;
          Alcotest.test_case "missing code -> unclassified label" `Quick
            test_reject_without_code_uses_bounded_fallback;
          Alcotest.test_case "details payload shape" `Quick
            test_details_payload_shape;
          Alcotest.test_case "absent session/code fold to null" `Quick
            test_details_absent_session_is_null;
          Alcotest.test_case "only tool calls carry the admitted actor" `Quick
            test_only_tool_calls_carry_the_admitted_actor;
        ] );
    ]
