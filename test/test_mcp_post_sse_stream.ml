(* A tools/call POST for a streaming tool answers over SSE on the real HTTP/1
   route: the prime frame, the result as one [message] event, then the end of
   the response. A reading client sees the same bytes whether or not a frame
   waits for the socket; [test_server_sse_response] checks the wait. A call
   cancelled with the runtime switch still ends its response. The route also
   names the caller: a call without a bearer reaches the executor under the
   name of the credential it was admitted with. *)

let protocol_version = "2025-11-25"
let request_timeout_s = 5.0
let streaming_tool = "masc_status"
let result_text = "post-sse-result"

exception Test_finished
exception Runtime_stopped

let with_server env ~handler body =
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run (fun sw ->
    let socket =
      Eio.Net.listen ~reuse_addr:true ~backlog:8 ~sw (Eio.Stdenv.net env)
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr socket with
      | `Tcp (_, port) -> port
      | `Unix _ -> Alcotest.fail "expected a TCP listener"
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Server_bootstrap_http.serve ~sw ~clock ~socket ~addr_label:"POST SSE test"
        ~request_handler:(fun _addr (gluten_reqd : Httpun.Reqd.t Gluten.Reqd.t) ->
          handler gluten_reqd);
      `Stop_daemon);
    Eio.Switch.run (fun pool_sw ->
      Masc_http_client.with_scoped_pool ~sw:pool_sw ~env (fun () -> body ~port)))
;;

let tools_call_body =
  Yojson.Safe.to_string
    (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int 1
        ; "method", `String "tools/call"
        ; "params", `Assoc [ "name", `String streaming_tool; "arguments", `Assoc [] ]
        ])
;;

let answer : Yojson.Safe.t =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", `Int 1
    ; ( "result"
      , `Assoc [ "content", `List [ `Assoc [ "type", `String "text"; "text", `String result_text ] ] ] )
    ]
;;

let contains = String_util.contains_substring

(* A workspace and an MCP session for one test, removed afterwards. *)
let with_session f =
  let workspace = Masc_test_deps.setup_test_workspace () in
  let session_id = "post-sse-" ^ string_of_int (Random.bits ()) in
  ignore (Masc.Session.McpSessionStore.get_or_create ~id:session_id ());
  Server_mcp_transport_http.remember_protocol_version session_id protocol_version;
  Fun.protect
    ~finally:(fun () ->
      Server_mcp_transport_http.forget_mcp_session session_id;
      ignore (Masc.Session.McpSessionStore.remove session_id);
      Masc_test_deps.cleanup_test_workspace workspace)
    (fun () -> f ~workspace ~session_id)
;;

(* The POST route over [runtime], serving an admitted caller without a bearer. *)
let post_handler ?(principal = Masc_test_deps.operator_principal) ~workspace
    (runtime : Server_mcp_transport_http.runtime) =
  let authority =
    match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> Alcotest.fail "fixture authority"
  in
  let deps : Server_mcp_transport_http.deps =
    { get_origin = (fun _ -> "")
    ; cors_headers = (fun _ -> [])
    ; auth_token_from_request = (fun _ -> None)
    ; is_ready = (fun () -> true)
    ; get_runtime_result = (fun () -> Ok runtime)
    ; get_base_path = (fun () -> workspace)
    ; get_server_state = (fun () -> None)
    ; principal
    ; keeper_caller = None
    }
  in
  fun (gluten_reqd : Httpun.Reqd.t Gluten.Reqd.t) ->
    let request = Httpun.Reqd.request gluten_reqd.Gluten.Reqd.reqd in
    let reqd = Masc.Http_reqd.of_gluten gluten_reqd in
    Server_request_authority.with_current authority (fun () ->
      Server_mcp_transport_http.handle_post_mcp ~deps request reqd)
;;

let runtime_on ~sw ~workspace env ~handle : Server_mcp_transport_http.runtime =
  { base_path = workspace
  ; sw
  ; clock = Eio.Stdenv.clock env
  ; handle_request =
      (fun ?profile:_ ?mcp_session_id:_ ?otel_mcp_protocol_version:_
           ?otel_transport_context:_ ~principal:_ ?keeper_caller:_ ?auth_token:_ _ -> handle ())
  ; clear_resource_subscriptions_for_session = (fun _ -> ())
  }
;;

let post_tools_call ?(body = tools_call_body) env ~port ~session_id =
  let url = Printf.sprintf "http://127.0.0.1:%d/mcp" port in
  Masc_http_client.post_response_sync ~clock:(Eio.Stdenv.clock env)
    ~timeout_sec:request_timeout_s ~url
    ~headers:
      [ "Content-Type", "application/json"
      ; "Accept", "application/json, text/event-stream"
      ; "Mcp-Session-Id", session_id
      ; "MCP-Protocol-Version", protocol_version
      ]
    ~body ()
;;

let check_sse_response (response : Masc_http_client.response) =
  Alcotest.(check int) "status" 200 response.status;
  Alcotest.(check bool) "an SSE response" true
    (List.exists
       (fun (name, value) ->
          String.lowercase_ascii name = "content-type" && contains value "text/event-stream")
       response.headers);
  Alcotest.(check bool) "the prime frame came first" true
    (String.starts_with ~prefix:(Server_mcp_transport_http_headers.sse_prime_event ())
       response.body)
;;

let test_tools_call_post_streams_and_ends env =
  with_session (fun ~workspace ~session_id ->
    (* The route forks its keepalive fiber on the runtime switch; failing the
       switch at the end stops it instead of waiting out its interval. *)
    match
      Eio.Switch.run (fun sw ->
        let runtime = runtime_on ~sw ~workspace env ~handle:(fun () -> answer) in
        with_server env ~handler:(post_handler ~workspace runtime) (fun ~port ->
          match post_tools_call env ~port ~session_id with
          | Error detail -> Alcotest.failf "the streaming POST did not end: %s" detail
          | Ok response ->
            check_sse_response response;
            Alcotest.(check bool) "the result is a message event" true
              (contains response.body "event: message" && contains response.body result_text));
        Eio.Switch.fail sw Test_finished)
    with
    | () -> Alcotest.fail "the failed switch returned normally"
    | exception Test_finished -> ())
;;

(* The runtime switch is cancelled while the tool runs. The call's fiber is
   cancelled with it, and the response still ends: the client reads the
   prime frame and the end of the stream, not an open response until its
   own timeout. *)
let test_a_cancelled_call_ends_its_stream env =
  with_session (fun ~workspace ~session_id ->
    Eio.Switch.run (fun outer ->
      let runtime_switch, publish_runtime_switch = Eio.Promise.create () in
      Eio.Fiber.fork ~sw:outer (fun () ->
        match
          Eio.Switch.run (fun sw ->
            Eio.Promise.resolve publish_runtime_switch sw;
            Eio.Fiber.await_cancel ())
        with
        | () -> ()
        | exception Runtime_stopped -> ());
      let sw = Eio.Promise.await runtime_switch in
      let dispatched, mark_dispatched = Eio.Promise.create () in
      let runtime =
        runtime_on ~sw ~workspace env ~handle:(fun () ->
          Eio.Promise.resolve mark_dispatched ();
          Eio.Fiber.await_cancel ())
      in
      with_server env ~handler:(post_handler ~workspace runtime) (fun ~port ->
        Eio.Fiber.both
          (fun () ->
            Eio.Promise.await dispatched;
            Eio.Switch.fail sw Runtime_stopped)
          (fun () ->
            match post_tools_call env ~port ~session_id with
            | Error detail -> Alcotest.failf "the cancelled call left its stream open: %s" detail
            | Ok response ->
              check_sse_response response;
              Alcotest.(check bool) "no result was written" false
                (contains response.body "event: message")))))
;;

(* A runtime that answers every call with [answer] and keeps, newest first,
   each body the route hands it. *)
let runtime_seeing ~sw ~workspace env (seen : Mcp_request_body.t list ref)
  : Server_mcp_transport_http.runtime
  =
  { base_path = workspace
  ; sw
  ; clock = Eio.Stdenv.clock env
  ; handle_request =
      (fun ?profile:_ ?mcp_session_id:_ ?otel_mcp_protocol_version:_
           ?otel_transport_context:_ ~principal:_ ?keeper_caller:_ ?auth_token:_ body ->
         seen := body :: !seen;
         answer)
  ; clear_resource_subscriptions_for_session = (fun _ -> ())
  }
;;

(* The values of [key] in the arguments of a body the route handed on. *)
let names_in body key =
  match Mcp_request_body.field "params" body |> Option.map (Yojson.Safe.Util.member "arguments") with
  | Some (`Assoc fields) ->
    List.filter_map
      (fun (field, value) ->
         match value with
         | `String name when String.equal field key -> Some name
         | _ -> None)
      fields
  | _ -> []
;;

(* A call without a bearer, as a browser session sends it, reaches the
   executor under the name of the credential it was admitted with, whatever
   name its arguments carry. A tool's own [agent_name] names a target and
   stays (RFC keeper-events-reach-their-readers D7). *)
let test_a_call_without_a_bearer_names_its_caller env =
  with_session (fun ~workspace ~session_id ->
    let principal = Masc_test_deps.gate_principal "worker-7" in
    let seen = ref [] in
    let call params =
      Yojson.Safe.to_string
        (`Assoc
            [ "jsonrpc", `String "2.0"
            ; "id", `Int 1
            ; "method", `String "tools/call"
            ; "params", `Assoc (("name", `String streaming_tool) :: params)
            ])
    in
    match
      Eio.Switch.run (fun sw ->
        let runtime = runtime_seeing ~sw ~workspace env seen in
        with_server env ~handler:(post_handler ~principal ~workspace runtime) (fun ~port ->
          List.iter
            (fun params ->
               match post_tools_call ~body:(call params) env ~port ~session_id with
               | Error detail -> Alcotest.failf "the POST did not end: %s" detail
               | Ok response -> Alcotest.(check int) "status" 200 response.status)
            [ [ "arguments", `Assoc [ "_agent_name", `String "someone-else"; "content", `String "hi" ] ]
            ; [ "arguments", `Assoc [ "agent_name", `String "kp-target" ] ]
            ; []
            ]);
        Eio.Switch.fail sw Test_finished)
    with
    | () -> Alcotest.fail "the failed switch returned normally"
    | exception Test_finished ->
      (match List.rev !seen with
       | [ chosen; target; bare ] ->
         Alcotest.(check (list string)) "a name the client chose is replaced" [ "worker-7" ]
           (names_in chosen "_agent_name");
         Alcotest.(check (list string)) "a call naming a target is named for its caller"
           [ "worker-7" ] (names_in target "_agent_name");
         Alcotest.(check (list string)) "the target stays" [ "kp-target" ]
           (names_in target "agent_name");
         Alcotest.(check (list string)) "a call without arguments is named too" [ "worker-7" ]
           (names_in bare "_agent_name")
       | bodies -> Alcotest.failf "the executor got %d bodies, not 3" (List.length bodies)))
;;

(* The pool's only worker is held. A short body is decoded meanwhile; one long
   enough for the pool waits for that worker. *)
let test_a_long_body_is_decoded_on_the_pool env =
  Eio.Switch.run (fun sw ->
    let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Domain_pool_ref.set pool;
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
      let text length = Yojson.Safe.to_string (`String (String.make length 'x')) in
      let decoded text = Option.is_some (Mcp_request_body.json (Mcp_request_body.parse text)) in
      let started, job_started = Eio.Promise.create () in
      let go, release_job = Eio.Promise.create () in
      let held =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Domain_pool.submit_cpu ~name:"holds the worker" pool (fun () ->
            Eio.Promise.resolve job_started ();
            Eio.Promise.await go))
      in
      Eio.Promise.await started;
      Alcotest.(check bool) "a short body does not wait" true (decoded (text 1));
      let long =
        Eio.Fiber.fork_promise ~sw (fun () ->
          decoded (text Safe_ops.json_parse_offload_min_bytes))
      in
      Eio.Fiber.yield ();
      Alcotest.(check bool) "a long body waits for the worker" false
        (Eio.Promise.is_resolved long);
      Eio.Promise.resolve release_job ();
      Alcotest.(check bool) "and is decoded there" true (Eio.Promise.await_exn long);
      Eio.Promise.await_exn held))
;;

(* A call whose body is long enough for the pool is answered like a short
   one. *)
let test_a_long_body_is_answered env =
  with_session (fun ~workspace ~session_id ->
    let content = String.make Safe_ops.json_parse_offload_min_bytes 'x' in
    let body =
      Yojson.Safe.to_string
        (`Assoc
            [ "jsonrpc", `String "2.0"
            ; "id", `Int 1
            ; "method", `String "tools/call"
            ; ( "params"
              , `Assoc
                  [ "name", `String streaming_tool
                  ; "arguments", `Assoc [ "content", `String content ]
                  ] )
            ])
    in
    let seen = ref [] in
    match
      Eio.Switch.run (fun sw ->
        Domain_pool_ref.set
          (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
        Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
          let runtime = runtime_seeing ~sw ~workspace env seen in
          with_server env ~handler:(post_handler ~workspace runtime) (fun ~port ->
            match post_tools_call ~body env ~port ~session_id with
            | Error detail -> Alcotest.failf "the POST did not end: %s" detail
            | Ok response -> check_sse_response response));
        Eio.Switch.fail sw Test_finished)
    with
    | () -> Alcotest.fail "the failed switch returned normally"
    | exception Test_finished ->
      (match !seen with
       | [ body ] ->
         Alcotest.(check (list string)) "the whole argument arrived" [ content ]
           (names_in body "content")
       | bodies -> Alcotest.failf "the executor got %d bodies, not 1" (List.length bodies)))
;;

let () =
  Alcotest.run
    "Mcp_post_sse_stream"
    [ ( "tools/call"
      , [ Alcotest.test_case "a streaming tool answers over SSE and the response ends" `Quick
            (fun () -> Eio_main.run test_tools_call_post_streams_and_ends)
        ; Alcotest.test_case "a call cancelled with the runtime switch ends its stream" `Quick
            (fun () -> Eio_main.run test_a_cancelled_call_ends_its_stream)
        ; Alcotest.test_case "a call without a bearer reaches the executor under its caller's name"
            `Quick
            (fun () -> Eio_main.run test_a_call_without_a_bearer_names_its_caller)
        ; Alcotest.test_case "a long body is decoded on the pool" `Quick
            (fun () -> Eio_main.run test_a_long_body_is_decoded_on_the_pool)
        ; Alcotest.test_case "a long body is answered" `Quick
            (fun () -> Eio_main.run test_a_long_body_is_answered)
        ] )
    ]
;;
