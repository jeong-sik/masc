(* HTTP/2 requests are admitted on the terms HTTP/1 applies: the same body
   size ceiling, on POST /graphql the read gate before the body is read, and
   on the Board reads the same strict-mode public-read gate.
   Every case runs a real H2 exchange in memory, an h2 client connection
   pumped against a server connection, so what is checked is what a peer
   sees on the wire. *)

open Alcotest
let () = Masc.Server_startup_state.mark_state_ready () |> Result.get_ok

module Response = Masc.Http_server_eio.Response
module Request = Masc.Http_server_eio.Request

(* An in-memory request runs on the test's switch, on a clock nobody moves:
   no response flush stalls in these exchanges. *)
let stream_end_of ~sw h2_reqd =
  Masc.Http_h2_stream.Stream_end.create ~stream_sw:sw ~clock:(Eio_mock.Clock.make ())
    ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
    ~request:(H2.Reqd.request h2_reqd) h2_reqd

let reqd_of_h2 ~sw h2_reqd =
  Masc.Http_reqd.of_h2 ~stream_end:(stream_end_of ~sw h2_reqd)
    ~ledger:(Masc.Http_h2_response_ledger.current_exn ()) h2_reqd

(* The request's :authority and the gateway's trust policy name the same
   listener; a mismatch would make the gateway refuse every request as an
   untrusted authority. *)
let listener_host = "localhost"

let listener_port = 8935

let authority = Printf.sprintf "%s:%d" listener_host listener_port

let max_bytes = Masc.Http_server_eio.Request.max_body_bytes ()

type reply = { status : int; content_type : string option; body : string }

type response_failure =
  | Stream_failure of H2.Client_connection.error
  | Incomplete_response_body

(* Bytes one side wrote that the other side's [read] has not taken yet. h2
   reads whole frames, and a frame can be split across iovecs or writes, so
   the unconsumed tail is offered again together with the next bytes. *)
type lane = { mutable pending : string }

(* What one [transfer] round saw on its writer. [Waiting] is a writer that
   yielded with nothing to send; [Closed] is one that will never send again. *)
type lane_round = Moved | Waiting | Closed

(* Request work runs in fibers the connection reader only schedules, so an
   exchange waits for the server's next output instead of failing the first
   round that moves no bytes. A server still silent after this bound is
   stalled. It stays below [case_timeout_s], the bound [with_request_scope]
   puts on a whole case, so the stall is reported by name, not as an Eio
   timeout. *)
let exchange_stall_timeout_s = 5.0

let case_timeout_s = 10.0

let transfer lane next_write report_write read =
  let rec drain progressed =
    match next_write () with
    | `Write iovecs ->
      let chunk = Buffer.create 4096 in
      Buffer.add_string chunk lane.pending;
      let written =
        List.fold_left
          (fun total (iov : Bigstringaf.t H2.IOVec.t) ->
            Buffer.add_string chunk
              (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
            total + iov.len)
          0 iovecs
      in
      report_write (`Ok written);
      let data = Buffer.contents chunk in
      let length = String.length data in
      let consumed =
        read (Bigstringaf.of_string data ~off:0 ~len:length) ~off:0 ~len:length
      in
      lane.pending <- String.sub data consumed (length - consumed);
      drain true
    | `Yield -> if progressed then Moved else Waiting
    | `Close _ -> if progressed then Moved else Closed
  in
  drain false

type session =
  { client : H2.Client_connection.t
  ; server : H2.Server_connection.t
  ; to_server : lane
  ; to_client : lane
  ; await_output : unit -> unit
  }

let create_session ~clock ~handler ?(config = H2.Config.default) () =
  let client = H2.Client_connection.create
    ~error_handler:(fun _ -> fail "H2 connection error") () in
  let server = H2.Server_connection.create ~config
    ~error_handler:(Server_h2_gateway.make_error_handler ()
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 54321))) handler in
  let await_output () =
    let ready, wake = Eio.Promise.create () in
    H2.Server_connection.yield_writer server (fun () -> Eio.Promise.resolve wake ());
    match Eio.Time.with_timeout clock exchange_stall_timeout_s
      (fun () -> Eio.Promise.await ready; Ok ()) with
    | Ok () -> ()
    | Error `Timeout -> fail "H2 exchange stalled before the response completed"
  in
  { client; server; to_server = { pending = "" }; to_client = { pending = "" }; await_output }

let flush_upload session =
  transfer session.to_server
    (fun () -> H2.Client_connection.next_write_operation session.client)
    (H2.Client_connection.report_write_result session.client)
    (H2.Server_connection.read session.server)

let rec pump_until session finished =
  if not (finished ()) then (
    let sent = flush_upload session in
    let received = transfer session.to_client
      (fun () -> H2.Server_connection.next_write_operation session.server)
      (H2.Server_connection.report_write_result session.server)
      (H2.Client_connection.read session.client) in
    if not (finished ()) then (
      (match sent, received with
       | Moved, _ | _, Moved -> ()
       | (Waiting | Closed), Waiting -> session.await_output ()
       | (Waiting | Closed), Closed -> fail "H2 connection closed before response");
      pump_until session finished))

let open_request session ?(meth = `POST) ?(headers = [])
    ?(on_response_headers = fun _ -> ()) ?(on_stream_error = fun _ -> ()) target =
  let reply, resolve = Eio.Promise.create () in
  let finish result =
    if not (Eio.Promise.is_resolved reply) then Eio.Promise.resolve resolve result
  in
  let request = H2.Request.create ~scheme:"http" meth target
    ~headers:(H2.Headers.of_list ((":authority", authority) :: headers)) in
  let writer = H2.Client_connection.request session.client
    ~flush_headers_immediately:true request
    ~error_handler:(fun error ->
      on_stream_error error;
      finish (Error (Stream_failure error)))
    ~response_handler:(fun response reader ->
      on_response_headers response;
      let body = Buffer.create 256 in
      let rec read () = H2.Body.Reader.schedule_read reader
        ~on_eof:(fun () -> match H2.Body.Reader.completion reader with
          | Complete ->
            finish (Ok { status = H2.Status.to_code response.status;
                         content_type = H2.Headers.get response.headers "content-type";
                         body = Buffer.contents body })
          | Pending | Aborted -> finish (Error Incomplete_response_body))
        ~on_read:(fun bytes ~off ~len ->
          Buffer.add_string body (Bigstringaf.substring bytes ~off ~len); read ()) in
      read ()) in
  writer, reply

let await_reply session reply =
  pump_until session (fun () -> Eio.Promise.is_resolved reply);
  match Eio.Promise.await reply with
  | Ok response -> response
  | Error (Stream_failure _ | Incomplete_response_body) ->
    fail "H2 stream failed before a complete response"

let exchange_on session ?meth ?headers ~send target =
  let writer, reply = open_request session ?meth ?headers target in
  send writer;
  await_reply session reply

(* Existing individual admission cases and continuity cases use the same wire
   pump. A session keeps the actual client/server connection for later POSTs. *)
let exchange ~clock ~handler ?meth ?headers ~send target =
  exchange_on (create_session ~clock ~handler ()) ?meth ?headers ~send target

let reset_stream session stream_id =
  let frame = Bytes.make 13 '\000' in
  Bytes.set frame 2 '\004';
  Bytes.set frame 3 '\003';
  Bytes.set_int32_be frame 5 stream_id;
  (* RFC7540 RST_STREAM CANCEL. This is the real server parser input. *)
  Bytes.set_int32_be frame 9 8l;
  let bytes = session.to_server.pending ^ Bytes.to_string frame in
  let len = String.length bytes in
  let consumed = H2.Server_connection.read session.server
    (Bigstringaf.of_string bytes ~off:0 ~len) ~off:0 ~len in
  check int "complete reset frame consumed" len consumed;
  session.to_server.pending <- ""

(* Closes the writer only once every byte has been handed to the connection.
   h2 sends END_STREAM for a closed writer whenever its send window is empty,
   even with bytes still unsent (Respd.flush_request_body), so closing right
   after the write cut the body at the 65535-byte initial window before the
   server's SETTINGS could widen it. *)
let send_whole payload writer =
  H2.Body.Writer.write_string writer payload;
  H2.Body.Writer.flush writer (fun _ -> H2.Body.Writer.close writer)

(* Use RFC7540's initial window rather than h2's enlarged default. Two unread
   40000-byte bodies would exhaust the connection's 65535-byte credit. The
   following POST must deliver its body, not merely return a headers-only GET. *)
let continuity_config = { H2.Config.default with initial_window_size = 65535l }
let continuity_body = String.make 40000 'x'

let check_next_body session delivered =
  let reply = exchange_on session ~send:(send_whole continuity_body) "/next" in
  check int "next POST completes on the same connection" 200 reply.status;
  check (option int) "next body is delivered whole"
    (Some (String.length continuity_body)) !delivered

(* Records what the body reader handed over and answers 200, so a case tells a
   delivered body from a refused one and checks how much arrived. *)
let ceiling_handler ~sw delivered h2_reqd =
  let reqd = reqd_of_h2 ~sw h2_reqd in
  Request.read_body_async reqd (fun body ->
    delivered := Some (String.length body);
    Response.text "delivered" reqd)

(* Nothing is sent after the headers. A reader that waited for the declared
   bytes would stall the exchange. *)
let test_declared_length_over_the_ceiling_is_refused_before_any_byte ~clock sw =
  let delivered = ref None in
  let reply =
    exchange ~clock ~handler:(ceiling_handler ~sw delivered)
      ~headers:[ "content-length", string_of_int (max_bytes + 1) ]
      ~send:(fun _writer -> ())
      "/upload"
  in
  check int "refused as too large" 413 reply.status;
  check (option int) "the callback never ran" None !delivered

let test_streamed_body_over_the_ceiling_is_refused ~clock sw =
  let delivered = ref None in
  let reply =
    exchange ~clock ~handler:(ceiling_handler ~sw delivered)
      ~send:(send_whole (String.make (max_bytes + 1) 'x'))
      "/upload"
  in
  check int "refused as too large" 413 reply.status;
  check (option int) "the callback never ran" None !delivered

let test_body_at_the_ceiling_is_delivered_whole ~clock sw =
  let delivered = ref None in
  let reply =
    exchange ~clock ~handler:(ceiling_handler ~sw delivered)
      ~send:(send_whole (String.make max_bytes 'x'))
      "/upload"
  in
  check int "admitted" 200 reply.status;
  check (option int) "every byte reached the callback" (Some max_bytes)
    !delivered

(* The declared-length check and the streamed check are separate branches;
   this one pins the first at the boundary. *)
let test_declared_length_at_the_ceiling_is_delivered_whole ~clock sw =
  let delivered = ref None in
  let reply =
    exchange ~clock ~handler:(ceiling_handler ~sw delivered)
      ~headers:[ "content-length", string_of_int max_bytes ]
      ~send:(send_whole (String.make max_bytes 'x'))
      "/upload"
  in
  check int "admitted" 200 reply.status;
  check (option int) "every byte reached the callback" (Some max_bytes)
    !delivered

let test_declared_refusals_preserve_connection_credit ~clock sw =
  let delivered = ref None in
  let session = create_session ~clock ~config:continuity_config
    ~handler:(ceiling_handler ~sw delivered) () in
  for _ = 1 to 3 do
    let reply = exchange_on session
      ~headers:[ "content-length", string_of_int (max_bytes + 1) ]
      (* Keep the request open: rejection must not wait for its declared body. *)
      ~send:(fun writer -> H2.Body.Writer.write_string writer continuity_body)
      "/upload" in
    check int "declared oversize refused" 413 reply.status;
    check (option int) "oversize callback never ran" None !delivered
  done;
  check_next_body session delivered

let test_streamed_refusal_preserves_connection_credit ~clock sw =
  let delivered = ref None in
  let session = create_session ~clock ~config:continuity_config
    ~handler:(ceiling_handler ~sw delivered) () in
  let reply = exchange_on session
    ~send:(send_whole (String.make (max_bytes + 1) 'x')) "/upload" in
  check int "streamed oversize refused" 413 reply.status;
  check (option int) "oversize callback never ran" None !delivered;
  check_next_body session delivered

let test_malformed_body_preserves_next_post headers payload ~clock sw =
  let delivered = ref None in
  let session = create_session ~clock ~config:continuity_config
    ~handler:(ceiling_handler ~sw delivered) () in
  let reply = exchange_on session ~headers ~send:(send_whole payload) "/upload" in
  check int "malformed body refused" 400 reply.status;
  check (option int) "malformed body never reached the application" None !delivered;
  check_next_body session delivered

let test_malformed_headers_preserve_next_post headers ~clock sw =
  let delivered = ref None in
  let deliveries = ref 0 in
  let seen_status = ref None in
  let seen_error = ref None in
  let handler h2_reqd =
    let reqd = reqd_of_h2 ~sw h2_reqd in
    Request.read_body_async reqd (fun body ->
      incr deliveries;
      delivered := Some (String.length body);
      Response.text "delivered" reqd) in
  let session = create_session ~clock ~config:continuity_config ~handler () in
  let writer, reply = open_request session ~headers
    ~on_response_headers:(fun response -> seen_status := Some (H2.Status.to_code response.status))
    ~on_stream_error:(fun error -> seen_error := Some error)
    "/upload" in
  (* Invalid HEADERS are refused before the request handler. This upload is
     already in flight: the pinned H2 parser then resets the closed stream.
     Keep both the 400 headers and the precise reset visible; a completed HTTP
     error body is not promised for DATA arriving after malformed HEADERS. *)
  send_whole continuity_body writer;
  pump_until session (fun () ->
    Eio.Promise.is_resolved reply && Option.is_some !seen_error);
  check (option int) "malformed headers produced HTTP 400" (Some 400) !seen_status;
  (match Eio.Promise.await reply with
   | Error (Stream_failure _ | Incomplete_response_body) -> ()
   | Ok _ -> fail "expected a failed response after malformed HEADERS and in-flight DATA");
  (* Closing the stream discards its reader before the error handler runs.
     The first reply can therefore be aborted EOF; observe the typed reset
     independently rather than losing it to first-wins reply settlement. *)
  (match !seen_error with
   | Some (`Protocol_error (code, _)) ->
     check bool "in-flight DATA produced the pinned StreamClosed reset" true
       (code = H2.Error_code.StreamClosed)
   | Some (`Malformed_response _ | `Invalid_response_body_length _ | `Exn _)
   | None -> fail "expected the pinned parser's typed reset after in-flight DATA");
  check int "malformed upload never reached the application" 0 !deliveries;
  check_next_body session delivered;
  check int "only the next valid body was delivered" 1 !deliveries

let test_stream_error_prevents_body_delivery ~at_eof ~clock sw =
  let delivered = ref None in
  let deliveries = ref 0 in
  let current = ref None in
  let handler h2_reqd =
    current := Some h2_reqd;
    let reqd = reqd_of_h2 ~sw h2_reqd in
    Request.read_body_async reqd (fun body ->
      incr deliveries;
      delivered := Some (String.length body);
      Response.text "delivered" reqd) in
  let session = create_session ~clock ~config:continuity_config ~handler () in
  let writer, reply = open_request session "/upload" in
  if at_eof then send_whole continuity_body writer
  else H2.Body.Writer.write_string writer continuity_body;
  ignore (flush_upload session);
  let reqd = match !current with
    | Some reqd -> reqd
    | None -> fail "request headers did not reach the server" in
  check bool "injection occurs at the intended body boundary" at_eof
    (match H2.Body.Reader.completion (H2.Reqd.request_body reqd) with
     | Complete -> true
     | Pending | Aborted -> false);
  check (option int) "application work is deferred" None !delivered;
  H2.Reqd.report_exn reqd (Failure "injected request stream error");
  check int "stream error response" 500 (await_reply session reply).status;
  check (option int) "failed body never reached the application" None !delivered;
  check_next_body session delivered;
  check int "only the next valid body was delivered" 1 !deliveries

let test_reset_after_eof_prevents_body_delivery ~clock sw =
  let delivered = ref None in
  let deliveries = ref 0 in
  let current = ref None in
  let handler h2_reqd =
    current := Some h2_reqd;
    let reqd = reqd_of_h2 ~sw h2_reqd in
    Request.read_body_async reqd (fun body ->
      incr deliveries;
      delivered := Some (String.length body);
      Response.text "delivered" reqd) in
  let session = create_session ~clock ~config:continuity_config
    ~handler () in
  let writer, _reply = open_request session "/upload" in
  send_whole continuity_body writer;
  ignore (flush_upload session);
  check (option int) "EOF only schedules application work" None !delivered;
  let reqd = match !current with
    | Some reqd -> reqd
    | None -> fail "request headers did not reach the server" in
  check bool "EOF was parsed before the reset" true
    (match H2.Body.Reader.completion (H2.Reqd.request_body reqd) with
     | Complete -> true
     | Pending | Aborted -> false);
  reset_stream session 1l;
  check_next_body session delivered;
  check int "only the next valid body was delivered" 1 !deliveries

let trust_policy () =
  match
    Server_request_authority.make_trust_policy ~bind_host:listener_host
      ~bind_port:listener_port ~https_port:None ~explicit_base_url:None
  with
  | Ok policy -> policy
  | Error error ->
    fail (Server_request_authority.trust_policy_error_to_string error)

(* The shared transport streams a 200 reply as SSE when the request accepts
   text/event-stream, as it does on HTTP/1.1; the reply is the last message. *)
let json_of_reply (reply : reply) =
  let body = reply.body in
  let is_sse =
    match reply.content_type with
    | Some value -> String.starts_with ~prefix:"text/event-stream" value
    | None -> false
  in
  if is_sse
  then (
    match
      List.rev
        (List.filter_map
           (fun line ->
             if String.starts_with ~prefix:"data: " line
             then Some (String.sub line 6 (String.length line - 6))
             else None)
           (String.split_on_char '\n' body))
    with
    | [] -> fail "SSE reply carried no data line"
    | last :: _ -> Yojson.Safe.from_string last)
  else Yojson.Safe.from_string body

let graphql_body = {|{"query":"{ planning { __typename } }"}|}

(* A workspace whose auth config requires a token, published as the running
   server's state, and the H2 gateway's own request handler serving it. *)
let with_gateway_and_switch ?(prepare_workspace=Fun.id) f =
  let base_path = Filename.temp_file "masc-h2-body-admission" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run @@ fun sw ->
      Eio_context.with_test_env
        ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env)
        ~mono_clock:(Eio.Stdenv.mono_clock env)
        ~sw
        (fun () ->
          let workspace_path = prepare_workspace base_path in
          Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          (* The shared MCP POST path runs each request on the state's own
             switch and clock, so the fixture builds the state the server does. *)
          Masc.Board.reset_global_for_test ();
          Masc.Board_dispatch.reset_for_test ();
          let state = Masc.Mcp_server_eio.create_state_eio ~sw
              ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~net:(Eio.Stdenv.net env) ~base_path:workspace_path in
          ignore
            (Masc.Workspace.init (Masc.Mcp_server.workspace_config state)
               ~agent_name:None);
          Server_auth.For_testing.restore_server_state (Some state);
          let gateway =
            Server_h2_gateway.make_request_handler ~routes:(Server_routes_http.make_routes ~port:0 ~host:"127.0.0.1" ~sw ~clock:(Eio.Stdenv.clock env))
              ~trust_policy:(trust_policy ())
          in
          let handler h2_reqd =
            gateway ~stream_end:(stream_end_of ~sw h2_reqd)
              (`Tcp (Eio.Net.Ipaddr.V4.loopback, 54321)) h2_reqd
          in
          f ~fx ~base_path ~clock:(Eio.Stdenv.clock env) ~sw handler)))

let with_gateway ?prepare_workspace f =
  with_gateway_and_switch ?prepare_workspace
    (fun ~fx ~base_path ~clock ~sw:_ handler -> f ~fx ~base_path ~clock handler)

(* Exercise the actual H2 MCP admission path under Auth_gate RBAC: Worker PAT
   permission denials echo numeric and string request IDs, 2026 continuation
   refusals preserve invalid-params, rejected browser Origins are refused
   before dispatch, and /mcp/managed excludes admin tools. *)
let test_mcp_rbac_refusal_preserves_request_ids () =
  Mirage_crypto_rng_unix.use_default ();
  let allowed_origin = "http://localhost:5173" in
  let rejected_origin = "https://example.invalid" in
  let policy =
    Server_auth_config.resolve
      { loopback_dev_mutation_origins = allowed_origin }
    |> Result.get_ok
  in
  Server_auth.For_testing.restore_auth_config (Some policy);
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_auth_config None)
    (fun () ->
  with_gateway_and_switch @@ fun ~fx ~base_path ~clock ~sw:_ handler ->
  let worker_pat = Authz_credential_token.Pat.to_string fx.worker_pat in
  let protocol = Mcp_transport_protocol.default_protocol_version in
  let headers =
    [ "authorization", "Bearer " ^ worker_pat; "content-type", "application/json"
    ; "accept", "application/json, text/event-stream"; "mcp-protocol-version", protocol ] in
  let session = create_session ~clock ~handler () in
  let discovery = exchange_on session ~meth:`GET
      ~send:(send_whole "") "/.well-known/oauth-protected-resource" in
  check int "legacy OAuth discovery route is removed" 404 discovery.status;
  let session_id = ref None in
  let writer, reply = open_request session ~headers
      ~on_response_headers:(fun response ->
        session_id := H2.Headers.get response.headers "mcp-session-id") "/mcp" in
  let initialize = Yojson.Safe.to_string
    (`Assoc ["jsonrpc", `String "2.0"; "id", `String "init";
      "method", `String "initialize"; "params", `Assoc [
        "protocolVersion", `String protocol; "capabilities", `Assoc [];
        "clientInfo", `Assoc ["name", `String "h2-rbac"; "version", `String "0"]]]) in
  send_whole initialize writer;
  check int "initialize succeeds" 200 (await_reply session reply).status;
  let session_id = match !session_id with
    | Some value -> value | None -> fail "initialize returned no session id" in
  List.iter (fun id ->
    let request = Yojson.Safe.to_string
      (`Assoc ["jsonrpc", `String "2.0"; "id", id; "method", `String "tools/call";
        "params", `Assoc ["name", `String "masc_keeper_down"; "arguments", `Assoc []]]) in
    let writer, pending = open_request session
        ~headers:(("mcp-session-id", session_id) :: headers)
        "/mcp" in
    send_whole request writer;
    let reply = await_reply session pending in
    check int "Worker PAT admin tool refusal returns JSON-RPC error" 200 reply.status;
    let response = json_of_reply reply in
    check string "error echoes the request id" (Yojson.Safe.to_string id)
      (Yojson.Safe.to_string (Yojson.Safe.Util.member "id" response));
    check bool "tool result marks isError" true
      Yojson.Safe.Util.(response |> member "result" |> member "isError" |> to_bool);
    check string "Worker refusal retains insufficient-role classification" "insufficient_role"
      Yojson.Safe.Util.(response |> member "result" |> member "structuredContent"
                        |> member "auth_error_code" |> to_string))
    [`Int 17; `String "call-한글"];
  (* 2026 requests carry routing headers and metadata on every request. *)
  let modern_version = Mcp_transport_protocol.protocol_version_2026_07_28 in
  let modern_headers =
    [ "mcp-method", "tools/call"; "mcp-name", "masc_keeper_down" ]
    @ List.map (fun (name, value) ->
        if String.equal name "mcp-protocol-version" then name, modern_version
        else name, value) headers
  in
  let modern_call id extra =
    Yojson.Safe.to_string
      (`Assoc ["jsonrpc", `String "2.0"; "id", id; "method", `String "tools/call";
        "params", `Assoc
          ([ "name", `String "masc_keeper_down"
           ; "arguments", `Assoc [ "name", `String "audit-fixture-absent" ]
           ; "_meta", `Assoc
               [ Mcp_transport_protocol.protocol_version_meta_key, `String modern_version
               ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc [] ] ]
           @ extra)])
  in
  let post_modern body =
    let writer, pending = open_request session ~headers:modern_headers "/mcp" in
    send_whole body writer;
    await_reply session pending
  in
  let modern_id = `String "modern-admin-한글" in
  let reply = post_modern (modern_call modern_id []) in
  check int "2026 Worker admin tool refusal returns JSON-RPC error" 200 reply.status;
  let response = json_of_reply reply in
  check bool "2026 refusal echoes the request id" true
    Yojson.Safe.Util.(response |> member "id" = modern_id);
  check bool "2026 refusal marks isError" true
    Yojson.Safe.Util.(response |> member "result" |> member "isError" |> to_bool);
  check string "2026 refusal retains insufficient-role classification" "insufficient_role"
    Yojson.Safe.Util.(response |> member "result" |> member "structuredContent"
                      |> member "auth_error_code" |> to_string);
  let continuation_id = `Int 21 in
  let reply = post_modern (modern_call continuation_id [ "requestState", `String "opaque" ]) in
  check int "2026 unknown continuation is HTTP 400" 400 reply.status;
  let response = json_of_reply reply in
  check bool "2026 continuation refusal echoes the request id" true
    Yojson.Safe.Util.(response |> member "id" = continuation_id);
  check int "2026 continuation retains invalid-params code" (-32602)
    Yojson.Safe.Util.(response |> member "error" |> member "code" |> to_int);
  check string "2026 continuation keeps the existing no-resume refusal"
    "This server has no resumable request for the supplied continuation"
    Yojson.Safe.Util.(response |> member "error" |> member "message" |> to_string);
  (* Non-public admin tool: Worker PAT refusal must reach the executor's
     non_public_tool_call audit with the canonical multi-account actor. *)
  let non_public_tool = "masc_keeper_clear" in
  let audit_config = Masc.Workspace.default_config base_path in
  let matching_audit_entries () =
    Masc_test_deps.Audit_rows.read audit_config
    |> List.filter (fun (entry : Masc_test_deps.Audit_rows.row) ->
         Masc_test_deps.Audit_rows.has_action
           (Masc.Audit_log.Custom "non_public_tool_call") entry
         && Yojson.Safe.Util.member "tool_name" entry.details = `String non_public_tool)
  in
  check int "no prior non-public fixture audit" 0
    (List.length (matching_audit_entries ()));
  let non_public_request = Yojson.Safe.to_string
    (`Assoc ["jsonrpc", `String "2.0"; "id", `Int 20; "method", `String "tools/call";
      "params", `Assoc ["name", `String non_public_tool;
        "arguments", `Assoc ["name", `String "audit-fixture-absent";
                             "reason", `String "isolated RBAC permission test"]]]) in
  let writer, pending = open_request session
      ~headers:(("mcp-session-id", session_id) :: headers)
      "/mcp" in
  send_whole non_public_request writer;
  let non_public_reply = await_reply session pending in
  check int "non-public tool retains its tool-level response" 200 non_public_reply.status;
  let non_public_response = json_of_reply non_public_reply in
  check bool "non-public refusal keeps the request id" true
    Yojson.Safe.Util.(non_public_response |> member "id" = `Int 20);
  check bool "non-public tool reports a permission failure" true
    Yojson.Safe.Util.(non_public_response |> member "result" |> member "isError" |> to_bool);
  check string "non-public tool retains insufficient-role classification" "insufficient_role"
    Yojson.Safe.Util.(non_public_response |> member "result" |> member "structuredContent"
                      |> member "auth_error_code" |> to_string);
  let audit_entry = match matching_audit_entries () with
    | [ entry ] -> entry
    | entries -> failf "expected one non-public tool audit, got %d" (List.length entries) in
  check string "non-public audit identifies the canonical Worker actor"
    (Masc_test_rbac_fixture.worker_actor fx) audit_entry.agent_id;
  check bool "non-public audit records failure" true
    (match audit_entry.outcome with Masc.Audit_log.Failure _ -> true | Masc.Audit_log.Success -> false);
  check string "non-public audit marks its surface" "non_public"
    Yojson.Safe.Util.(audit_entry.details |> member "surface" |> to_string);
  let rejected_request = Yojson.Safe.to_string
    (`Assoc ["jsonrpc", `String "2.0"; "id", `Int 18; "method", `String "tools/call";
      "params", `Assoc ["name", `String "masc_keeper_down"; "arguments", `Assoc []]]) in
  let rejected_headers = ref None in
  let writer, pending = open_request session
      ~headers:(("origin", rejected_origin) :: ("mcp-session-id", session_id) :: headers)
      ~on_response_headers:(fun response -> rejected_headers := Some response.headers)
      "/mcp" in
  send_whole rejected_request writer;
  let rejected = await_reply session pending in
  check int "rejected origin is refused before dispatch" 403 rejected.status;
  let rejected_headers = match !rejected_headers with
    | Some value -> value | None -> fail "origin refusal returned no headers" in
  List.iter (fun name ->
    check (option string) ("rejected origin has no " ^ name) None
      (H2.Headers.get rejected_headers name))
    ["www-authenticate"; "access-control-allow-origin"; "access-control-expose-headers"];
  let managed_session_id = ref None in
  let writer, pending = open_request session ~headers
      ~on_response_headers:(fun response ->
        managed_session_id := H2.Headers.get response.headers "mcp-session-id")
      "/mcp/managed" in
  send_whole initialize writer;
  check int "managed initialize succeeds" 200 (await_reply session pending).status;
  let managed_session_id = match !managed_session_id with
    | Some value -> value | None -> fail "managed initialize returned no session id" in
  let request = Yojson.Safe.to_string
    (`Assoc ["jsonrpc", `String "2.0"; "id", `Int 19; "method", `String "tools/call";
      "params", `Assoc ["name", `String "masc_keeper_down";
        "arguments", `Assoc ["name", `String "audit-fixture-absent"]]]) in
  let writer, pending = open_request session
      ~headers:(("mcp-session-id", managed_session_id) :: headers)
      "/mcp/managed" in
  send_whole request writer;
  let reply = await_reply session pending in
  let response = json_of_reply reply in
  check bool "managed refusal echoes the request id" true
    Yojson.Safe.Util.(response |> member "id" = `Int 19);
  check int "managed profile keeps its method-not-found refusal"
    (Masc.Mcp_error_code.to_wire_code Masc.Mcp_error_code.Method_not_found)
    Yojson.Safe.Util.(response |> member "error" |> member "code" |> to_int))

(* The client starts the body and never ends it. With the gate ahead of the
   read the refusal arrives anyway; a gateway that read the body first would
   wait for its end, and the exchange would fail as stalled. *)
let test_unauthenticated_graphql_post_is_refused_before_its_body () =
  with_gateway @@ fun ~fx:_ ~base_path:_ ~clock handler ->
  let reply =
    exchange ~clock ~handler
      ~headers:[ "content-type", "application/json" ]
      ~send:(fun writer -> H2.Body.Writer.write_string writer graphql_body)
      "/graphql"
  in
  check int "refused without a token" 401 reply.status

let test_authenticated_graphql_post_reads_its_body () =
  with_gateway @@ fun ~fx ~base_path:_ ~clock handler ->
  let token = Authz_credential_token.Pat.to_string fx.worker_pat in
  let reply =
    exchange ~clock ~handler
      ~headers:
        [ "content-type", "application/json"
        ; "authorization", "Bearer " ^ token
        ]
      ~send:(send_whole graphql_body)
      "/graphql"
  in
  check int "answered" 200 reply.status;
  let typename =
    Yojson.Safe.Util.(
      Yojson.Safe.from_string reply.body
      |> member "data" |> member "planning" |> member "__typename")
  in
  check bool "the query in the body was executed" true
    (typename = `String "PlanningSnapshot")
  ;
  let unauth_get =
    exchange ~clock ~handler ~meth:`GET ~headers:[]
      ~send:H2.Body.Writer.close "/graphql?query=%7B__typename%7D"
  in
  check int "tokenless GET /graphql?query=... refused" 401 unauth_get.status

let catalog_path = "/api/v1/lane-addons/package-catalog"
let preview_path = "/api/v1/lane-addons/package-preview"
let package_manifest title = Printf.sprintf {|id="catalog-fixture"
revision="1"
title=%S
image="fixture/image"
command=["observer"]
contributions=["observe"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=4096
|} title
(* It runs on the host and names no image, so its preview asks no engine. *)
let host_package_manifest title = Printf.sprintf {|id="host-fixture"
revision="1"
title=%S
runtime="host_process"
command=["/bin/echo","ok"]
contributions=["observe"]
[resources]
max_reply_bytes=4096
|} title
let write_file path text = Out_channel.with_open_bin path (fun out -> output_string out text)
(* Packages live under the workspace packages folder, one folder per package;
   the catalog never lists the workspace root itself (#56655). *)
let install_package ?(contents = package_manifest) ~base_path id title =
  let packages = Config_dir_resolver.packages_dir ~base_path in
  (try Unix.mkdir (Filename.dirname packages) 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  (try Unix.mkdir packages 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let folder = Filename.concat packages id in
  Unix.mkdir folder 0o700;
  let manifest = Filename.concat folder "lane.toml" in
  write_file manifest (contents title);
  manifest

let test_auth_refusals_preserve_next_authenticated_post () =
  with_gateway @@ fun ~fx ~base_path:_ ~clock handler ->
  let token = Authz_credential_token.Pat.to_string fx.worker_pat in
  let session = create_session ~clock ~config:continuity_config ~handler () in
  for _ = 1 to 3 do
    let reply = exchange_on session
      ~headers:[ "content-type", "application/json" ]
      ~send:(send_whole continuity_body) "/graphql" in
    check int "tokenless upload refused" 401 reply.status
  done;
  let reply = exchange_on session
    ~headers:[ "content-type", "application/json"; "authorization", "Bearer " ^ token ]
    ~send:(send_whole (String.make 40000 ' ' ^ graphql_body)) "/graphql" in
  check int "authenticated POST completes on the same connection" 200 reply.status;
  let typename = Yojson.Safe.Util.(Yojson.Safe.from_string reply.body
    |> member "data" |> member "planning" |> member "__typename") in
  check bool "the next POST's query was executed" true
    (typename = `String "PlanningSnapshot")

let get_h2 ~clock ~handler ?token path =
  let headers = Option.fold ~none:[] ~some:(fun token -> ["authorization","Bearer " ^ token]) token in
  exchange ~clock ~handler ~meth:`GET ~headers ~send:H2.Body.Writer.close path
let query path key value = path ^ "?" ^ Uri.encoded_of_query [key,[value]]

let test_installation_impact () = with_gateway (fun ~fx ~base_path ~clock handler ->
  let module Carried = Masc.Lane_addon_carried in
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
  let directory = Masc.Lane_addon_config.directory ~config_root in
  Fs_compat.mkdir_p packages;
  Fs_compat.mkdir_p directory;
  let manifest = match Carried.install ~packages Carried.Webhook with
    | Ok (path, _) -> path
    | Error reason -> fail (Carried.install_error_to_string Carried.Webhook reason) in
  let install id =
    let path = Filename.concat directory (id ^ ".toml") in
    write_file path (Printf.sprintf {|id=%S
run_id="demo"
package="webhook"
operator_authority=true
enabled=false
[[webhooks]]
id="intake"
direction="inbound"
protocol="masc_v1"
identity={kind="installation"}
output_id="arrived"
secret_name="signing"
[[webhooks]]
id="deliver"
direction="outbound"
protocol="masc_v1"
identity={kind="installation"}
action_id="forward"
destination="https://receiver.example:8443/private/route?code=no"
secret_name="signing"
[binding]
sources=[]
|} id);
    path in
  let first = install "first" in
  let second = install "second" in
  let endpoint = "/api/v1/lane-addons/impact" in
  let inspect = query endpoint "installation_id" in
  let read path =
    exchange ~clock ~handler ~meth:`GET ~headers:(Masc_test_rbac_fixture.admin_headers fx)
      ~send:H2.Body.Writer.close path in
  let response reply =
    check int "read succeeded" 200 reply.status;
    Yojson.Safe.from_string reply.body in
  let names kind json =
    let open Yojson.Safe.Util in
    member "items" json |> to_list |> List.filter_map (fun row ->
      if member "kind" row = `String kind then Some (member "name" row |> to_string)
      else None) in
  check int "anonymous refusal" 401 (get_h2 ~clock ~handler (inspect "first")).status;
  List.iter (fun path -> check int "exactly one requested installation" 400 (read path).status)
    [endpoint; inspect ""; inspect "first" ^ "&installation_id=second"];
  let preview = response (read (query preview_path "manifest_path" manifest))
    |> Yojson.Safe.Util.member "impact" in
  check (list string) "a package has no installation-specific endpoint" [] (names "endpoint" preview);
  let installed = response (read (inspect "first")) in
  check string "the impact identifies the exact declaration the operator read"
    (Agent_core_sha256.hex (Fs_compat.load_file first))
    Yojson.Safe.Util.(member "source_revision" installed |> to_string);
  let complete json = Yojson.Safe.Util.(member "complete" json |> to_bool) in
  check bool "the operator can inspect this intact installation" true (complete installed);
  let inbound = Masc.Lane_webhook_config.endpoint_path ~installation_id:"first" ~binding_id:"intake" in
  check (list string) "only this installation's inbound path" ["POST " ^ inbound] (names "endpoint" installed);
  check (list string) "no destination path or query" ["https://receiver.example:8443"] (names "external" installed);
  let worker = Authz_credential_token.Pat.to_string fx.worker_pat in
  let shared = response (get_h2 ~clock ~handler ~token:worker (inspect "first")) in
  check (list string) "shared ports do not grant webhook addresses" []
    (names "endpoint" shared @ names "external" shared);
  check bool "the public output name remains readable" true (List.mem "arrived" (names "output" shared));
  let subscriptions = Filename.concat config_root "lane-subscriptions.toml" in
  write_file subscriptions {|[[subscriptions]]
keeper_name="private-reader"
run_id="demo"
installation_id="first"
output_id="arrived"
|};
  let limited = response (read (inspect "first")) in
  check bool "a subscription the caller cannot read makes the list incomplete" false (complete limited);
  check (list string) "the unreadable owner stays private" [] (names "consumer" limited);
  check bool "the subscription belongs to the other installation" true
    (complete (response (read (inspect "second"))));
  Sys.remove subscriptions;
  let consumer = install_package ~base_path "reader" "Two inputs" in
  write_file (Filename.concat directory "reader.toml") (Printf.sprintf {|id="reader"
run_id="demo"
manifest_path=%S
enabled=false
[binding]
sources=[
  {source_id="data",kind="lane_output",selection="latest_completed",installation_id="first",output_id="arrived"},
  {source_id="other",kind="lane_output",selection="latest_completed",installation_id="absent",output_id="missing"}
]
|} consumer);
  let partial = response (read (inspect "first")) in
  check bool "a consumer missing a second input makes the list incomplete" false (complete partial);
  check (list string) "the unresolved consumer's name is withheld" [] (names "consumer" partial);
  let unresolved = response (read (inspect "reader")) in
  check bool "an operator can identify the unresolved declaration" false (complete unresolved);
  let keeps_history json =
    let open Yojson.Safe.Util in
    member "items" json |> to_list |> List.exists (fun row ->
      member "kind" row = `String "storage" && member "effect" row = `String "retained"
      && member "name" row = `String "실행 기록과 로그") in
  check bool "retained records belong to installations even if an input cannot be resolved" true
    (keeps_history installed && keeps_history unresolved && not (keeps_history preview));
  check string "the requested installation owns this partial response" "reader"
    Yojson.Safe.Util.(member "installation_id" unresolved |> to_string);
  check (list string) "an unresolved declaration does not expose its inputs" [] (names "input" unresolved);
  check int "ordinary callers cannot inspect the unresolved declaration" 404
    (get_h2 ~clock ~handler ~token:worker (inspect "reader")).status;
  Sys.remove first;
  check int "removal withdraws the address" 404 (read (inspect "first")).status;
  let other = response (read (inspect "second")) in
  check string "a sibling using the same package remains" "second"
    Yojson.Safe.Util.(member "installation_id" other |> to_string);
  check bool "reading did not modify the remaining declaration" true (Sys.file_exists second))

let test_installation_owner_reads () = with_gateway (fun ~fx ~base_path ~clock handler ->
  Masc_test_deps.with_server_eio_ready @@ fun () ->
  let state = match Server_auth.For_testing.snapshot_server_state () with
    | Some state -> state | None -> fail "server state missing" in
  let config = Masc.Mcp_server.workspace_config state in
  let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
  let directory = Masc.Lane_addon_config.directory ~config_root in
  Fs_compat.mkdir_p directory;
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"alice" ~engine_name:"alice";
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.admin_user_id
    ~keeper_id:"bob" ~engine_name:"bob";
  let manifest = install_package ~base_path "reports" "Reports" in
  write_file manifest (package_manifest "Reports" ^ "[world.outputs.report]\nall_lanes=true\n");
  let storage = install_package ~base_path "private-storage" "Storage" in
  write_file storage (package_manifest "Storage" ^ "[world]\nshared_storage=true\n");
  let install ?(records = "") path id extra =
    write_file (Filename.concat directory (id ^ ".toml"))
      (Printf.sprintf "id=%S\nrun_id=\"demo\"\nenabled=false\nmanifest_path=%S\n%s\n[binding]\nsources=[]\n%s"
         id path extra records)
  in
  let inbox keeper = Printf.sprintf {|[[webhooks]]
id="intake"
direction="inbound"
protocol="masc_v1"
identity={kind="keeper",keeper=%S}
output_id="report"
secret_name="signing"
|} keeper in
  install manifest "shared" "";
  install manifest "mine" (inbox "alice");
  install manifest "theirs" (inbox "bob");
  install ~records:{|[[binding.records]]
kind="repository"
source_id="changes"
repository_id="private-project"
paths=["private/folder/"]
[[binding.records]]
kind="wiki"
source_id="manual"
[[binding.records]]
kind="artifacts"
source_id="reports"
visibilities=["shared"]
[[binding.records]]
kind="tasks"
source_id="work"
[[binding.records]]
kind="goals"
source_id="plans"
[[binding.records]]
kind="world_memory"
source_id="claims"
|} storage "operator" "operator_authority=true";
  (match Masc.Lane_addon_configuration_pass.reconcile_configuration ~config ~directory with
   | Ok () -> () | Error detail -> fail detail);
  let get headers path =
    exchange ~clock ~handler ~meth:`GET ~headers ~send:H2.Body.Writer.close path in
  let read headers path =
    let answer = get headers path in
    check int path 200 answer.status;
    Yojson.Safe.from_string answer.body in
  let inventory headers =
    let open Yojson.Safe.Util in
    read headers "/api/v1/lane-addons?include_retained=false"
    |> member "configuration" |> member "declarations" |> to_list
    |> List.map (fun d -> member "id" d |> to_string) |> List.sort String.compare in
  let inspect id = query "/api/v1/lane-addons/impact" "installation_id" id in
  let member_headers = Masc_test_rbac_fixture.worker_headers fx in
  let operator_headers = Masc_test_rbac_fixture.admin_headers fx in
  let visible = inventory member_headers in
  check (list string) "a person sees the shared installation and their Keeper's"
    ["mine"; "shared"] visible;
  List.iter (fun id ->
    let impact = read member_headers (inspect id) in
    let open Yojson.Safe.Util in
    let items = member "items" impact |> to_list in
    check string "listing and inspection have the same owner" id (member "installation_id" impact |> to_string);
    check bool "the owner can read the same output jack as Patchbay" true
      (List.exists (fun item -> member "kind" item = `String "patch_out"
          && member "name" item = `String ("addon:demo/" ^ id ^ ".out.report")) items);
    check bool "no operator address on a member's read" false
      (List.exists (fun item -> member "kind" item = `String "endpoint") items)) visible;
  List.iter (fun id ->
    check int "the other Keeper and operator are hidden from the member"
      404 (get member_headers (inspect id)).status) ["theirs"; "operator"; "unknown"];
  let all = inventory operator_headers in
  check (list string) "the operator sees all four declarations" ["mine"; "operator"; "shared"; "theirs"] all;
  List.iter (fun id ->
    let data = read operator_headers (inspect id) in
    if String.equal id "operator" then (
      let open Yojson.Safe.Util in
      let inputs = member "items" data |> to_list |> List.filter_map (fun item ->
        if member "kind" item = `String "input" then Some (member "name" item |> to_string) else None) in
      check (list string) "an operator sees the names of the granted inputs"
        ["changes"; "claims"; "manual"; "plans"; "reports"; "work"] (List.sort String.compare inputs);
      let wire = Yojson.Safe.to_string data in
      List.iter (fun name ->
        check bool "grant selectors stay out of the feature list" false
          (String_util.contains_substring wire name)) ["private-project"; "private/folder/"; "visibilities"])) all;
  let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let shown = read headers (inspect "mine") in
  let removal = Yojson.Safe.to_string (`Assoc [
    "mode", `String "remove"; "file_name", `String "mine.toml";
    "expected_source_revision", Yojson.Safe.Util.member "source_revision" shown ]) in
  let refused = exchange ~clock ~handler ~meth:`POST
      ~headers:(("content-type", "application/json") :: headers)
      ~send:(send_whole removal) "/api/v1/lane-addons/declaration" in
  check int "reading an installation gives no permission to remove it" 403 refused.status;
  check bool "the declaration was not removed" true (Sys.file_exists (Filename.concat directory "mine.toml")))

let test_package_h2_read_auth_and_payloads () = with_gateway (fun ~fx ~base_path ~clock handler ->
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let manifest = install_package ~base_path "catalog-fixture" "HTTP2 package" in
  (* A folder without a manifest and the workspace root are not catalog rows. *)
  Unix.mkdir (Filename.concat packages "notes") 0o700;
  write_file (Filename.concat base_path "lane.toml") (package_manifest "Workspace root must not appear");
  let token = Authz_credential_token.Pat.to_string fx.worker_pat in
  List.iter (fun path ->
    check int "catalog and preview require a token" 401 (get_h2 ~clock ~handler path).status;
    check int "invalid bearer is refused" 401 (get_h2 ~clock ~handler ~token:"invalid-token" path).status)
    [catalog_path;query preview_path "manifest_path" manifest];
  let catalog = get_h2 ~clock ~handler ~token catalog_path in
  check int "authenticated H2 catalog" 200 catalog.status;
  let entries = Yojson.Safe.Util.(Yojson.Safe.from_string catalog.body |> member "entries" |> to_list) in
  check int "catalog lists the installed package and nothing else" 1 (List.length entries);
  check string "catalog row carries the package id" "catalog-fixture"
    Yojson.Safe.Util.(List.hd entries |> member "id" |> to_string);
  check string "catalog row carries the revision" "1"
    Yojson.Safe.Util.(List.hd entries |> member "revision" |> to_string);
  check string "catalog title is parsed from manifest" "HTTP2 package"
    Yojson.Safe.Util.(List.hd entries |> member "title" |> to_string);
  check string "catalog root is the packages folder" (Unix.realpath packages)
    Yojson.Safe.Util.(Yojson.Safe.from_string catalog.body |> member "root" |> to_string);
  check int "H2 catalog accepts images=check" 200
    (get_h2 ~clock ~handler ~token (catalog_path ^ "?images=check")).status;
  (* The preview reads the installed package's manifest; the root copy is never a catalog row. *)
  let preview = get_h2 ~clock ~handler ~token (query preview_path "manifest_path" manifest) in
  check int "authenticated H2 preview" 200 preview.status;
  check string "preview title is parsed from manifest" "HTTP2 package"
    Yojson.Safe.Util.(Yojson.Safe.from_string preview.body |> member "package" |> member "title" |> to_string);
  List.iter (fun path -> check int "same strict query contract" 400 (get_h2 ~clock ~handler ~token path).status)
    [catalog_path ^ "?unknown=x";catalog_path ^ "?directory=.&directory=.";catalog_path ^ "?directory=.";
     catalog_path ^ "?images=yes";catalog_path ^ "?images=check&images=check";
     catalog_path ^ "?directory=" ^ base_path;preview_path;preview_path ^ "?manifest_path=lane.toml&unexpected=x"])

let git root args =
  let command = "git -C " ^ Filename.quote root ^ " " ^ String.concat " " (List.map Filename.quote args) ^ " >/dev/null 2>&1" in
  check int "Git worktree fixture setup" 0 (Sys.command command)
let prepare_linked_workspace root =
  git root ["init"];
  write_file (Filename.concat root "lane.toml") (package_manifest "Main checkout package");
  git root ["add";"lane.toml"];
  git root ["-c";"user.name=fixture";"-c";"user.email=fixture@example.invalid";"commit";"-m";"fixture"];
  let active = Filename.concat root "active-checkout" in
  git root ["worktree";"add";"-b";"active-fixture";active];
  write_file (Filename.concat active "lane.toml") (package_manifest "Active branch package");
  ignore (install_package ~base_path:root "linked" "Main checkout package");
  ignore (install_package ~base_path:active "linked" "Active branch package");
  active
let test_package_active_worktree_payloads () =
  with_gateway ~prepare_workspace:prepare_linked_workspace (fun ~fx ~base_path ~clock handler ->
    let state = match Server_auth.For_testing.snapshot_server_state () with Some state -> state | None -> fail "state missing" in
    let config = Masc.Mcp_server.workspace_config state in
    let active = Unix.realpath (Filename.concat base_path "active-checkout") in
    check string "workspace config retains linked checkout" active (Unix.realpath config.workspace_path);
    check string "workspace config shares main state root" (Unix.realpath base_path) config.base_path;
    let catalog = Server_routes_http_routes_lane_addons.package_catalog_payload state [] |> Result.get_ok in
    let packages = Unix.realpath (Config_dir_resolver.packages_dir ~base_path) in
    check string "catalog root is the shared installed packages folder" packages
      Yojson.Safe.Util.(member "root" catalog |> to_string);
    let installed = Yojson.Safe.Util.(member "entries" catalog |> to_list |> List.hd) in
    check string "catalog lists the package carried by the Lane manager" "Main checkout package"
      Yojson.Safe.Util.(member "title" installed |> to_string);
    let has_image row = Yojson.Safe.Util.(member "image" row <> `Null) in
    check bool "a plain catalog read does not ask the engine about the image" false
      (has_image installed);
    let checked = Server_routes_http_routes_lane_addons.package_catalog_payload state ["images", "check"]
      |> Result.get_ok in
    check bool "images=check answers the container package's image state" true
      (has_image Yojson.Safe.Util.(member "entries" checked |> to_list |> List.hd));
    check bool "a caller-chosen folder is refused before any read" true
      (Result.is_error (Server_routes_http_routes_lane_addons.package_catalog_payload state ["directory", base_path]));
    let preview fields = Server_routes_http_routes_lane_addons.package_preview_payload
      ~access:(Masc.Lane_addon_sources.Keeper "member") state fields in
    let installed_manifest = Yojson.Safe.Util.(member "manifest_path" installed |> to_string) in
    let installed_preview = preview ["manifest_path", installed_manifest] |> Result.get_ok in
    check string "the catalog's shared package opens in preview" "Main checkout package"
      Yojson.Safe.Util.(member "package" installed_preview |> member "title" |> to_string);
    check bool "another absolute path in the main checkout is refused" true
      (Result.is_error (preview ["manifest_path", Filename.concat base_path "lane.toml"]));
    let result = preview ["manifest_path","lane.toml"] |> Result.get_ok in
    check string "relative preview reads active branch metadata" "Active branch package"
      Yojson.Safe.Util.(member "package" result |> member "title" |> to_string);
    Unix.symlink (Filename.concat base_path "lane.toml") (Filename.concat active "outside.toml");
    List.iter (fun path -> check bool "preview cannot escape active worktree" true
      (Result.is_error (preview ["manifest_path",path])))
      [Filename.concat base_path "lane.toml";"../lane.toml";"outside.toml"];
    let token = Authz_credential_token.Pat.to_string fx.worker_pat in
    List.iter (fun path -> check int "H2 preview enforces the active worktree boundary" 400
      (get_h2 ~clock ~handler ~token (query preview_path "manifest_path" path)).status)
      [Filename.concat base_path "lane.toml";"../lane.toml";"outside.toml"];
    check int "H2 catalog cannot browse the main checkout" 400
      (get_h2 ~clock ~handler ~token (query catalog_path "directory" base_path)).status;
    let response = get_h2 ~clock ~handler ~token catalog_path in
    check int "H2 serves linked worktree catalog" 200 response.status;
    check string "H2 installed packages folder equals H1 payload" packages
      Yojson.Safe.Util.(Yojson.Safe.from_string response.body |> member "root" |> to_string);
    let response = get_h2 ~clock ~handler ~token (query preview_path "manifest_path" "lane.toml") in
    check int "H2 accepts active-worktree preview" 200 response.status;
    check string "H2 active preview title" "Active branch package"
      Yojson.Safe.Util.(Yojson.Safe.from_string response.body |> member "package" |> member "title" |> to_string))

(* A preview shows the file it opens. The folders of the Keepers stand under
   .masc, and a link there can have a plain name. *)
let test_package_preview_opens_private_files_for_the_operator_alone () =
  with_gateway (fun ~fx ~base_path ~clock handler ->
    let secret = "The ferryman counts nine lanterns" in
    let checkout = "Package of the checkout" and installed = "Installed package" in
    let private_file = Filename.concat base_path ".masc/notes.toml" in
    Fs_compat.mkdir_p (Filename.dirname private_file);
    write_file private_file (host_package_manifest secret);
    Unix.symlink private_file (Filename.concat base_path "plain.toml");
    write_file (Filename.concat base_path "checkout.toml") (host_package_manifest checkout);
    let installed_file = install_package ~contents:host_package_manifest ~base_path "installed" installed in
    let outside = Filename.temp_file "outside-package" ".toml" in
    Fun.protect ~finally:(fun () -> Sys.remove outside) @@ fun () ->
    write_file outside (host_package_manifest secret);
    let query_text = "query Preview($path: String!) { laneAddonPackagePreview(manifestPath: $path) { \
      ... on LaneAddonPackagePreviewReady { title } ... on LaneAddonPackagePreviewUnavailable { detail } } }" in
    (* Whether REST and GraphQL show [title] to who sends [headers]. *)
    let shows title headers path =
      let rest = exchange ~clock ~handler ~meth:`GET ~headers ~send:H2.Body.Writer.close
        (query preview_path "manifest_path" path) in
      let graphql = exchange ~clock ~handler ~headers:(("content-type", "application/json") :: headers)
        ~send:(send_whole (Yojson.Safe.to_string
          (`Assoc [ "query", `String query_text; "variables", `Assoc [ "path", `String path ] ])))
        "/graphql" in
      check int ("GraphQL answers for " ^ path) 200 graphql.status;
      List.map (fun (reply : reply) -> String_util.contains_substring reply.body title) [ rest; graphql ] in
    let operator = Masc_test_rbac_fixture.admin_headers ~origin:("http://" ^ authority) ~unsafe:true fx in
    let member = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    List.iter (fun path ->
      check (list bool) ("the operator previews " ^ path) [ true; true ] (shows secret operator path);
      check (list bool) ("a member does not preview " ^ path) [ false; false ] (shows secret member path))
      [ ".masc/notes.toml"; private_file; "plain.toml" ];
    check (list bool) "a member previews a manifest of the checkout" [ true; true ]
      (shows checkout member "checkout.toml");
    check (list bool) "and an installed package" [ true; true ] (shows installed member installed_file);
    check (list bool) "nobody previews a file outside the workspace" [ false; false ]
      (shows secret operator outside))

let with_request_scope test () =
  Eio_main.run (fun env ->
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock case_timeout_s (fun () ->
      Eio.Switch.run (fun sw ->
        let resources=Masc.Http_h2_response_ledger.create
          ~max_pending_bytes:(H2_response_limits.max_pending_bytes ()) in
        Masc.Http_h2_response_ledger.with_request resources ~sw (fun () -> test ~clock sw))))

let () =
  run "H2 request body admission"
    [ ("MCP RBAC refusal", [
        test_case "RBAC tool refusal echoes numeric and string request ids" `Quick
          test_mcp_rbac_refusal_preserves_request_ids])
    ; ("package catalog", [
        test_case "a declaration owns its addresses and their visibility" `Quick test_installation_impact;
        test_case "listings, connections and jacks follow the same person's Keeper" `Quick test_installation_owner_reads;
        test_case "H2 read auth and payload parity" `Quick test_package_h2_read_auth_and_payloads;
        test_case "active linked worktree controls discovery and preview" `Quick test_package_active_worktree_payloads;
        test_case "a preview opens private files for the operator alone" `Quick
          test_package_preview_opens_private_files_for_the_operator_alone])
    ; ( "body ceiling"
      , [ test_case "a declared length over the ceiling is refused before any byte"
            `Quick
            (with_request_scope test_declared_length_over_the_ceiling_is_refused_before_any_byte)
        ; test_case "a streamed body over the ceiling is refused" `Quick
            (with_request_scope test_streamed_body_over_the_ceiling_is_refused)
        ; test_case "a body at the ceiling is delivered whole" `Quick
            (with_request_scope test_body_at_the_ceiling_is_delivered_whole)
        ; test_case "a declared length at the ceiling is delivered whole"
            `Quick
            (with_request_scope test_declared_length_at_the_ceiling_is_delivered_whole)
        ] )
    ; ( "graphql read gate"
      , [ test_case "an unauthenticated POST is refused before its body" `Quick
            test_unauthenticated_graphql_post_is_refused_before_its_body
        ; test_case "an authenticated POST still reads its body" `Quick
            test_authenticated_graphql_post_reads_its_body
        ] )
    ; ( "body lifecycle and connection continuity"
      , [ test_case "repeated declared 413 uploads preserve the next POST" `Quick
            (with_request_scope test_declared_refusals_preserve_connection_credit)
        ; test_case "streamed 413 preserves the next POST" `Quick
            (with_request_scope test_streamed_refusal_preserves_connection_credit)
        ; test_case "non-decimal Content-Length is refused without delivery" `Quick
            (with_request_scope
              (test_malformed_headers_preserve_next_post [ "content-length", "0x10" ]))
        ; test_case "conflicting Content-Length is refused without delivery" `Quick
            (with_request_scope
              (test_malformed_headers_preserve_next_post
                [ "content-length", "2"; "content-length", "3" ]))
        ; test_case "short fixed body is refused without delivery" `Quick
            (with_request_scope
              (test_malformed_body_preserves_next_post [ "content-length", "10" ] "abc"))
        ; test_case "missing fixed body is refused without delivery" `Quick
            (with_request_scope
              (test_malformed_body_preserves_next_post [ "content-length", "10" ] ""))
        ; test_case "stream error after a prefix prevents delivery" `Quick
            (with_request_scope (test_stream_error_prevents_body_delivery ~at_eof:false))
        ; test_case "stream error after EOF before dispatch prevents delivery" `Quick
            (with_request_scope (test_stream_error_prevents_body_delivery ~at_eof:true))
        ; test_case "reset after EOF before dispatch prevents delivery" `Quick
            (with_request_scope test_reset_after_eof_prevents_body_delivery)
        ; test_case "repeated 401 uploads preserve authenticated GraphQL POST" `Quick
            test_auth_refusals_preserve_next_authenticated_post
        ] )
    ]
