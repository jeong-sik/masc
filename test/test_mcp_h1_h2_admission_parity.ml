open Alcotest

module Transport = Server_mcp_transport_http
module Request_context = Server_mcp_request_context
module Headers = Server_mcp_transport_http_headers
module Negotiation = Mcp_transport_protocol.Http_negotiation
module Mcp_store = Masc.Session.McpSessionStore
module Transport_headers = Server_mcp_transport_http_headers
module Auth = Auth

let request_trust_policy =
  match
    Server_request_authority.make_trust_policy
      ~bind_host:"127.0.0.1"
      ~bind_port:8935 ~https_port:None
      ~explicit_base_url:None
  with
  | Ok policy -> policy
  | Error error ->
    fail (Server_request_authority.trust_policy_error_to_string error)
;;

let contains ~needle haystack =
  String.length needle = 0 || String_util.contains_substring haystack needle

let request ?(headers = []) ?(meth = `POST) target =
  Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) meth target

let body method_ =
  Printf.sprintf {|{"jsonrpc":"2.0","id":1,"method":"%s","params":{}}|} method_
  |> Mcp_request_body.parse

let stateless_body ?(method_ = "tools/list") ?name () =
  let params_fields =
    [ ("_meta",
       `Assoc
         [
           ( Mcp_transport_protocol.protocol_version_meta_key,
             `String "2026-07-28" );
           ( "io.modelcontextprotocol/clientInfo",
             `Assoc
               [ ("name", `String "parity-test"); ("version", `String "0.1") ]
           );
           ("io.modelcontextprotocol/clientCapabilities", `Assoc []);
         ] )
    ]
    @
    match name with
    | None -> []
    | Some value -> [ ("name", `String value) ]
  in
  `Assoc
    [
      ("jsonrpc", `String "2.0");
      ("id", `Int 1);
      ("method", `String method_);
      ("params", `Assoc params_fields);
    ]
  |> fun json -> Mcp_request_body.Json json

let initialize_body =
  Mcp_request_body.parse
    {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"parity-test","version":"0.1"}}}|}

let assert_result_ok label = function
  | Ok () -> ()
  | Error msg -> failf "%s expected Ok, got Error %S" label msg

let assert_result_error label = function
  | Ok () -> failf "%s expected Error, got Ok" label
  | Error msg -> check bool (label ^ " message is not empty") true (String.length msg > 0)

let assert_accept_mode label expected actual =
  let same =
    match (expected, actual) with
    | Negotiation.Streamable, Negotiation.Streamable
    | Negotiation.Rejected, Negotiation.Rejected ->
        true
    | _ -> false
  in
  check bool label true same

let metric_value name labels =
  Masc.Otel_metric_store.get_metric_value name ~labels ()
  |> Option.value ~default:0.0

let context ?(session_id = "ctx-session") ?(session_was_provided = true) () =
  Request_context.make
    ~session_id_opt:(if session_was_provided then Some session_id else None)
    ~generated_session_id:session_id ~auth_token:None
    ~protocol_version:"2025-11-25" ~origin:"*" ~base_path:"/tmp/masc-test"

let test_request_context_make_records_session_source () =
  let supplied =
    Request_context.make ~session_id_opt:(Some "supplied-session")
      ~generated_session_id:"generated-session" ~auth_token:(Some "token")
      ~protocol_version:"2025-11-25" ~origin:"https://example.test"
      ~base_path:"/tmp/base"
  in
  check string "supplied session wins" "supplied-session" supplied.session_id;
  check bool "supplied flag" true supplied.session_was_provided;
  check (option string) "auth token" (Some "token") supplied.auth_token;
  check string "protocol version" "2025-11-25" supplied.protocol_version;
  check string "origin" "https://example.test" supplied.origin;
  check string "base path" "/tmp/base" supplied.base_path;
  let generated =
    Request_context.make ~session_id_opt:None
      ~generated_session_id:"generated-session" ~auth_token:None
      ~protocol_version:"2025-11-25" ~origin:"*" ~base_path:"/tmp/base"
  in
  check string "generated fallback" "generated-session" generated.session_id;
  check bool "generated flag" false generated.session_was_provided

let test_request_context_decides_post_body () =
  let streamable_request =
    request ~headers:[ ("accept", "application/json, text/event-stream") ] "/mcp"
  in
  let stateless_request =
    request
      ~headers:
        [
          ("accept", "application/json, text/event-stream");
          ("mcp-protocol-version", "2026-07-28");
          ("mcp-method", "tools/list");
        ]
      "/mcp"
  in
  let stateless_bad_method_request =
    request
      ~headers:
        [
          ("accept", "application/json, text/event-stream");
          ("mcp-protocol-version", "2026-07-28");
          ("mcp-method", "tools/call");
        ]
      "/mcp"
  in
  let json_only_request =
    request ~headers:[ ("accept", "application/json") ] "/mcp"
  in
  (match
     Request_context.decide_post_body ~request:streamable_request
       ~context:(context ()) ~session_is_known:true (body "tools/call")
   with
  | Ok decision ->
      assert_accept_mode "streamable decision" Negotiation.Streamable
        decision.accept_mode
  | Error _ -> fail "streamable known session should pass");
  (match
     Request_context.decide_post_body ~request:streamable_request
       ~context:(context ~session_was_provided:false ()) ~session_is_known:false
       (body "tools/call")
   with
  | Error (Request_context.Session_required msg) ->
      check bool "session required message" true (String.length msg > 0)
  | Ok _ -> fail "missing session should reject tools/call"
  | Error _ -> fail "missing session should use Session_required");
  (match
     Request_context.decide_post_body ~request:streamable_request
       ~context:(context ()) ~session_is_known:false (body "tools/call")
   with
  | Error (Request_context.Unknown_session msg) ->
      check bool "unknown session message" true (String.length msg > 0)
  | Ok _ -> fail "unknown session should reject tools/call"
  | Error _ -> fail "unknown session should use Unknown_session");
  (match
     Request_context.decide_post_body ~request:json_only_request
       ~context:(context ()) ~session_is_known:true (body "tools/call")
   with
  | Error (Request_context.Invalid_accept msg) ->
      check string "invalid accept message" Request_context.invalid_accept_message
        msg
  | Ok _ -> fail "json-only request should reject tools/call"
  | Error _ -> fail "json-only request should use Invalid_accept");
  (match
     Request_context.decide_post_body ~request:streamable_request
       ~context:(context ()) ~session_is_known:false initialize_body
   with
  | Ok _ -> ()
  | Error _ -> fail "unknown session should still permit initialize");
  (match
     Request_context.decide_post_body ~request:stateless_request
       ~context:(context ~session_was_provided:false ()) ~session_is_known:false
       (stateless_body ())
   with
  | Ok decision ->
      assert_accept_mode "stateless decision" Negotiation.Streamable
        decision.accept_mode
  | Error _ -> fail "stateless 2026 request should not require a session");
  (match
     Request_context.decide_post_body ~request:stateless_bad_method_request
       ~context:(context ~session_was_provided:false ()) ~session_is_known:false
       (stateless_body ())
   with
  | Error
      (Request_context.Header_mismatch
         (Transport_headers.Mirrored_header_mismatch msg)) ->
      check bool "header mismatch mentions Mcp-Method" true
        (contains ~needle:"Mcp-Method" msg)
  | Ok _ -> fail "mismatched stateless headers should reject"
  | Error _ ->
      fail "a readable body disagreeing with a header is a mirrored mismatch")

let test_shared_post_admission_matrix () =
  assert_result_ok "initialize may mint a fresh session"
    (Transport.validate_session_requirement ~session_was_provided:false
       initialize_body);
  assert_result_error "tools/call requires a session id"
    (Transport.validate_session_requirement ~session_was_provided:false
       (body "tools/call"));
  assert_result_ok "2026 stateless request does not require a session id"
    (Transport.validate_session_requirement ~session_was_provided:false
       (stateless_body ()));
  assert_result_ok "known session passes Q3"
    (Transport.validate_session_known ~session_was_provided:true ~is_known:true
       (body "tools/call"));
  assert_result_error "unknown session blocks tools/call"
    (Transport.validate_session_known ~session_was_provided:true ~is_known:false
       (body "tools/call"));
  assert_result_ok "unknown supplied session is ignored for 2026 stateless"
    (Transport.validate_session_known ~session_was_provided:true ~is_known:false
       (stateless_body ()));
  assert_result_ok "unknown session still permits initialize"
    (Transport.validate_session_known ~session_was_provided:true ~is_known:false
       initialize_body);
  let streamable_request =
    request ~headers:[ ("accept", "application/json, text/event-stream") ] "/mcp"
  in
  let json_only_request =
    request ~headers:[ ("accept", "application/json") ] "/mcp"
  in
  assert_accept_mode "streamable Accept remains admitted" Negotiation.Streamable
    (Headers.classify_mcp_accept streamable_request);
  assert_accept_mode "json-only Accept is rejected for requests" Negotiation.Rejected
    (Headers.classify_mcp_accept json_only_request);
  assert_accept_mode "json-only notifications are rejected"
    Negotiation.Rejected
    (Headers.classify_mcp_accept json_only_request)

let test_shared_protocol_and_delete_matrix () =
  let session_id = "h1-h2-parity-protocol-session" in
  Fun.protect
    ~finally:(fun () -> Transport.forget_mcp_session session_id)
    (fun () ->
      Transport.remember_protocol_version session_id "2025-11-25";
      let continuity ~session_id request =
        Result.map_error Transport.protocol_version_rejection_message
          (Transport.validate_protocol_version_continuity ~session_id request)
      in
      assert_result_ok "missing protocol header preserves continuity"
        (continuity ~session_id (request "/mcp"));
      assert_result_error "mismatched protocol header is rejected"
        (continuity ~session_id
           (request
              ~headers:[ ("mcp-protocol-version", "2025-03-26") ]
              "/mcp")));
  let delete_session = "h1-h2-parity-delete-session" in
  Fun.protect
    ~finally:(fun () -> Transport.forget_mcp_session delete_session)
    (fun () ->
      Transport.remember_mcp_profile delete_session Transport.Full;
      assert_result_ok "matching DELETE profile passes"
        (Transport.validate_mcp_session_delete_profile ~profile:Transport.Full
           delete_session);
      assert_result_error "mismatched DELETE profile is rejected"
        (Transport.validate_mcp_session_delete_profile
           ~profile:Transport.Managed_agent delete_session));
  check (option string) "DELETE without session has no admission id" None
    (Transport.get_session_id_any (request ~meth:`DELETE "/mcp"))

let test_session_id_parsing_uses_uri_and_cookie_contracts () =
  check (option string) "percent-decoded query value" (Some "a&b=c")
    (Transport.get_session_id_query "/mcp?session_id=a%26b%3Dc");
  check (option string) "first duplicate query value" (Some "first")
    (Transport.get_session_id_query
       "/mcp?session_id=first&session_id=second");
  let cookie_request =
    request ~headers:[ ("cookie", "mcp-session-id=exact=value; Other=x") ]
      "/mcp"
  in
  check (option string) "cookie parser preserves equals in value"
    (Some "exact=value")
    (Transport.get_cookie_value cookie_request "mcp-session-id");
  check (option string) "cookie name is case-sensitive" None
    (Transport.get_cookie_value cookie_request "Mcp-Session-Id")

let test_sse_backing_session_bridge_requires_known_transport_session () =
  let transport_session_id = "h1-h2-parity-sse-transport-session" in
  let sse_session_id = "presence:" ^ transport_session_id in
  let unknown_transport_session_id =
    "h1-h2-parity-sse-unknown-transport-session"
  in
  let unknown_sse_session_id = "presence:" ^ unknown_transport_session_id in
  let cleanup () =
    Transport.forget_mcp_session transport_session_id;
    Transport.forget_mcp_session unknown_transport_session_id;
    ignore (Mcp_store.remove sse_session_id);
    ignore (Mcp_store.remove unknown_sse_session_id)
  in
  Fun.protect ~finally:cleanup (fun () ->
      cleanup ();
      Transport.remember_protocol_version transport_session_id "2025-11-25";
      Transport.ensure_sse_backing_session_for_known_transport_session
        ~transport_session_id ~sse_session_id;
      check bool "known transport session creates SSE backing session" true
        (Option.is_some (Mcp_store.peek sse_session_id));
      Transport.ensure_sse_backing_session_for_known_transport_session
        ~transport_session_id:unknown_transport_session_id
        ~sse_session_id:unknown_sse_session_id;
      check bool "unknown transport session does not mint SSE backing session"
        true
        (Option.is_none (Mcp_store.peek unknown_sse_session_id)))

let test_records_mcp_server_session_duration_metric () =
  let session_id = "h1-h2-parity-session-duration" in
  let transport_context =
    Otel_dispatch_hook.http_transport_context ~protocol_version:"1.1"
  in
  let labels =
    [
      (Otel_genai.Mcp_attr_key.mcp_protocol_version, "2025-11-25");
      (Otel_genai.Mcp_attr_key.network_protocol_name, "http");
      (Otel_genai.Mcp_attr_key.network_protocol_version, "1.1");
      (Otel_genai.Mcp_attr_key.network_transport, "tcp");
    ]
  in
  let count_metric =
    Otel_genai.Mcp_metric_name.server_session_duration ^ "_count"
  in
  let before_count = metric_value count_metric labels in
  Fun.protect
    ~finally:(fun () -> Transport.forget_mcp_session session_id)
    (fun () ->
      Transport.remember_protocol_version
        ~otel_transport_context:transport_context
        session_id
        "2025-11-25";
      Transport.forget_mcp_session session_id);
  let after_count = metric_value count_metric labels in
  check (float 0.0001) "server session duration count increments"
    (before_count +. 1.0)
    after_count

let test_uninitialized_profile_does_not_start_session_duration_metric () =
  let session_id = "h1-h2-parity-profile-only-session" in
  let transport_context =
    Otel_dispatch_hook.http_transport_context ~protocol_version:"1.1"
  in
  let count_metric =
    Otel_genai.Mcp_metric_name.server_session_duration ^ "_count"
  in
  let before_count = metric_value count_metric [] in
  Fun.protect
    ~finally:(fun () -> Transport.forget_mcp_session session_id)
    (fun () ->
      Transport.remember_mcp_profile
        ~otel_transport_context:transport_context
        session_id
        Transport.Full;
      Transport.forget_mcp_session session_id);
  let after_count = metric_value count_metric [] in
  check (float 0.0001)
    "profile-only uninitialized session does not record duration"
    before_count
    after_count

let test_failed_initialize_does_not_start_session_duration_metric () =
  let session_id = "h1-h2-parity-failed-initialize-session" in
  let transport_context =
    Otel_dispatch_hook.http_transport_context ~protocol_version:"1.1"
  in
  let request_body =
    Mcp_request_body.parse
      {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}}|}
  in
  let response_json =
    Mcp_transport_protocol.make_error
      ~id:(`Int 1)
      (Masc.Mcp_error_code.to_wire_code Masc.Mcp_error_code.Invalid_params)
      "Missing clientInfo"
  in
  let count_metric =
    Otel_genai.Mcp_metric_name.server_session_duration ^ "_count"
  in
  let before_count = metric_value count_metric [] in
  Fun.protect
    ~finally:(fun () -> Transport.forget_mcp_session session_id)
    (fun () ->
      Transport.remember_protocol_version_if_initialize_succeeded
        ~otel_transport_context:transport_context
        session_id
        ~request_body
        ~response_json;
      check bool "failed initialize leaves session unknown" false
        (Transport.is_known_session session_id);
      Transport.forget_mcp_session session_id);
  let after_count = metric_value count_metric [] in
  check (float 0.0001)
    "failed initialize does not record session duration"
    before_count
    after_count

let principal_for ?(role = Masc_domain.Worker) ?(narrowing = Auth.Unnarrowed) agent_name =
  Auth.request_principal_of_auth_gate
    ~agent_name
    ~role
    ~pat_binding:Authz_types.Pat_binding.Not_pat
    ~narrowing
    ~binding_id:("parity-binding:" ^ agent_name)

let test_session_owner_binding_activity_refresh_and_cleanup () =
  let session_id = "h1-h2-parity-owned-session" in
  let presence_id = Transport.presence_session_id session_id in
  let owner = principal_for "agent-a" in
  let intruder = principal_for "agent-b" in
  let admin = principal_for ~role:Masc_domain.Admin "admin-c" in
  let narrowed_admin =
    let ps_id =
      match Authz_types.Permission_set_id.of_string "ps-no-admin" with
      | Ok id -> id
      | Error _ -> fail "invalid permission set id"
    in
    principal_for ~role:Masc_domain.Admin
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "no-admin"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      "narrowed-admin-d"
  in
  let response_json =
    Mcp_transport_protocol.make_response ~id:(`Int 1)
      (`Assoc [ "protocolVersion", `String "2025-11-25" ])
  in
  let cleanup () =
    Transport.forget_mcp_session session_id;
    ignore (Mcp_store.remove session_id);
    ignore (Mcp_store.remove presence_id)
  in
  Fun.protect ~finally:cleanup (fun () ->
    cleanup ();
    Transport.remember_protocol_version_if_initialize_succeeded
      ~owner:owner.Auth.agent_name
      session_id
      ~request_body:initialize_body
      ~response_json;
    check (option string) "owner bound on initialize" (Some "agent-a")
      (Transport.session_owner session_id);
    (match Mcp_store.peek session_id with
     | Some row ->
       check (option string) "backing store records owner" (Some "agent-a")
         row.Mcp_store.agent_name
     | None -> fail "initialize must sync McpSessionStore");
    (* Repeated initialize cannot overwrite the established owner. *)
    Transport.remember_protocol_version_if_initialize_succeeded
      ~owner:intruder.Auth.agent_name
      session_id
      ~request_body:initialize_body
      ~response_json;
    check (option string) "existing owner is preserved" (Some "agent-a")
      (Transport.session_owner session_id);
    check bool "owner allowed on POST" true
      (Result.is_ok (Transport.verify_post_session_owner ~principal:owner ~session_id));
    check bool "other worker forbidden on POST" true
      (Result.is_error (Transport.verify_post_session_owner ~principal:intruder ~session_id));
    check bool "admin also forbidden on POST for another owner's session" true
      (Result.is_error (Transport.verify_post_session_owner ~principal:admin ~session_id));
    check bool "owner allowed on DELETE" true
      (Result.is_ok (Transport.verify_delete_session_owner ~principal:owner ~session_id));
    check bool "other worker forbidden on DELETE" true
      (Result.is_error (Transport.verify_delete_session_owner ~principal:intruder ~session_id));
    check bool "admin allowed on DELETE" true
      (Result.is_ok (Transport.verify_delete_session_owner ~principal:admin ~session_id));
    check bool "narrowed admin lacking CanAdmin forbidden on DELETE" true
      (Result.is_error (Transport.verify_delete_session_owner ~principal:narrowed_admin ~session_id));
    let before_activity =
      match Mcp_store.peek session_id with
      | Some row -> row.Mcp_store.last_activity
      | None -> fail "missing backing store row before refresh"
    in
    let _ =
      Mcp_store.sync_transport_session
        ~id:presence_id ~agent_name:"agent-a" ~last_activity:before_activity ()
    in
    Unix.sleepf 0.01;
    Transport.remember_mcp_profile session_id Transport.Full;
    Transport.ensure_sse_backing_session_for_known_transport_session
      ~transport_session_id:session_id ~sse_session_id:session_id;
    (match Mcp_store.peek session_id with
     | Some row ->
       check bool "backing store last_activity refreshes from transport session" true
         (row.Mcp_store.last_activity > before_activity)
     | None -> fail "missing backing store row after refresh");
    Transport.forget_mcp_session session_id;
    check (option string) "owner cleared on forget" None
      (Transport.session_owner session_id);
    check bool "backing store row removed on forget" true
      (Option.is_none (Mcp_store.peek session_id));
    check bool "presence backing store row removed on forget" true
      (Option.is_none (Mcp_store.peek presence_id)))

let auth_error_cors ~headers =
  let request =
    Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `GET "/api/v1/keepers"
  in
  match
    Server_request_authority.classify_http1_request
      ~trust_policy:request_trust_policy
      request
  with
  | Server_request_authority.Single authority ->
    Server_request_authority.with_current authority (fun () ->
      Server_auth.auth_error_cors_headers request)
  | Server_request_authority.Missing
  | Server_request_authority.Multiple
  | Server_request_authority.Malformed
  | Server_request_authority.Untrusted -> fail "expected valid authority"
;;

let test_auth_error_cors_reads_admission_not_the_raw_origin () =
  let vary_only = [ ("vary", "Origin") ] in
  check (list (pair string string))
    "no Origin header: vary only, never a wildcard reflection"
    vary_only
    (auth_error_cors ~headers:[ ("host", "127.0.0.1:8935") ]);
  check (list (pair string string))
    "rejected cross origin: vary only"
    vary_only
    (auth_error_cors
       ~headers:[ ("host", "127.0.0.1:8935"); ("origin", "https://evil.example") ]);
  check (list (pair string string))
    "malformed Origin does not raise out of the error responder"
    vary_only
    (auth_error_cors ~headers:[ ("host", "127.0.0.1:8935"); ("origin", "not a url") ]);
  let same_origin =
    auth_error_cors
      ~headers:[ ("host", "127.0.0.1:8935"); ("origin", "http://127.0.0.1:8935") ]
  in
  check bool "same origin is reflected" true
    (List.mem ("access-control-allow-origin", "http://127.0.0.1:8935") same_origin)
;;

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  run "mcp_h1_h2_admission_parity"
    [
      ( "shared-admission-matrix",
        [
          test_case "request context records pre-body state" `Quick
            test_request_context_make_records_session_source;
          test_case "request context decides POST body admission" `Quick
            test_request_context_decides_post_body;
          test_case "POST shared predicate matrix" `Quick
            test_shared_post_admission_matrix;
          test_case "protocol and DELETE predicate matrix" `Quick
            test_shared_protocol_and_delete_matrix;
          test_case "session URI and cookie parsing contracts" `Quick
            test_session_id_parsing_uses_uri_and_cookie_contracts;
          test_case "SSE backing session bridge requires known transport session"
            `Quick
            test_sse_backing_session_bridge_requires_known_transport_session;
          test_case "server session duration metric" `Quick
            test_records_mcp_server_session_duration_metric;
          test_case "profile-only session does not start duration metric" `Quick
            test_uninitialized_profile_does_not_start_session_duration_metric;
          test_case "failed initialize does not start duration metric" `Quick
            test_failed_initialize_does_not_start_session_duration_metric;
          test_case "session owner binding, activity refresh, and cleanup" `Quick
            test_session_owner_binding_activity_refresh_and_cleanup;
        ] );
      ( "read-auth-admission",
        [
          test_case "auth-error CORS reads admission, not the raw Origin" `Quick
            test_auth_error_cors_reads_admission_not_the_raw_origin;
        ] );
    ]
