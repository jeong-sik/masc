(** What masc sends to somebody else's MCP server, and what it accepts back.

    Every case runs without a server: the transport is an argument, so what
    is pinned is the request this builds and the answers it reads -- which
    is the part a live server could not tell us anything about anyway. *)

let check = Alcotest.check
let str = Alcotest.string

let response ?(status = 200) ?(headers = [ ("content-type", "application/json") ])
    body =
  { Masc_http_client.status; headers; body }

let bounded ?(deadline_s = 60.) send : Mcp_client.post =
  { deadline_s; send = (fun ~deadline:_ -> send) }

let recording () =
  let sent = ref [] in
  let answer = ref (fun (_ : string) -> response "{}") in
  let post ~url ~headers ~body =
    sent := (url, headers, body) :: !sent;
    Ok (!answer body)
  in
  (bounded post, sent, answer)

let sent_bodies sent = List.rev_map (fun (_, _, body) -> body) !sent

let method_of body =
  match Yojson.Safe.from_string body with
  | `Assoc pairs -> (
      match List.assoc_opt "method" pairs with
      | Some (`String name) -> name
      | Some _ | None -> "")
  | _ -> ""

let request_id body =
  match Yojson.Safe.from_string body with
  | `Assoc pairs -> (match List.assoc_opt "id" pairs with Some (`Int id) -> id | _ -> 0)
  | _ -> 0

(* The most recent request. A session id only exists after initialize, so
   reading the first request would report None for a session that is being
   carried perfectly well. *)
let header_of sent name =
  match !sent with
  | (_, headers, _) :: _ -> List.assoc_opt name headers
  | [] -> None

let initialize_answer version =
  Printf.sprintf
    {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"capabilities":{"tools":{}},"serverInfo":{"name":"Atlassian","version":"1"}}}|}
    version

let supported_version = Mcp_transport_protocol.default_protocol_version

let connect_or_fail ?(session_header = []) post answer =
  (answer :=
     fun body ->
       if String.equal (method_of body) "initialize" then
         response
           ~headers:(("content-type", "application/json") :: session_header)
           (initialize_answer supported_version)
       else response "{}");
  match
    Mcp_client.connect ~post ~url:"https://mcp.example.com/v1/mcp"
      ~access_token:"the-token" ()
  with
  | Ok client -> client
  | Error err ->
      Alcotest.failf "connect failed: %s" (Mcp_client.error_to_string err)

(* ── the handshake ───────────────────────────────────────────────────── *)

let test_the_handshake_is_initialize_then_initialized () =
  let post, sent, answer = recording () in
  let _ = connect_or_fail post answer in
  check (Alcotest.list str) "in order"
    [ "server/discover"; "initialize"; "notifications/initialized" ]
    (List.map method_of (sent_bodies sent))

let test_the_token_travels_as_a_bearer () =
  let post, sent, answer = recording () in
  let _ = connect_or_fail post answer in
  check (Alcotest.option str) "authorization" (Some "Bearer the-token")
    (header_of sent "Authorization")

(* A server that takes no credential is sent none, on any request of the
   session: a stray header would hand some other server's token to it. *)
let test_an_anonymous_session_sends_no_authorization () =
  let post, sent, answer = recording () in
  (answer :=
     fun body ->
       if String.equal (method_of body) "initialize" then
         response ~headers:[ ("content-type", "application/json") ]
           (initialize_answer supported_version)
       else response "{}");
  (match Mcp_client.connect_anonymous ~post ~url:"http://127.0.0.1:3845/mcp" () with
   | Ok _ -> ()
   | Error err -> Alcotest.failf "connect failed: %s" (Mcp_client.error_to_string err));
  check Alcotest.bool "requests were sent" true (!sent <> []);
  List.iter
    (fun (_, headers, _) ->
      check (Alcotest.option str) "authorization" None (List.assoc_opt "Authorization" headers))
    !sent

let test_both_answer_shapes_are_accepted () =
  (* Streamable HTTP lets the server answer either way; refusing one would
     make its choice into our failure. *)
  let post, sent, answer = recording () in
  let _ = connect_or_fail post answer in
  check (Alcotest.option str) "accept"
    (Some "application/json, text/event-stream")
    (header_of sent "Accept")

let test_a_minted_session_is_carried () =
  let post, sent, answer = recording () in
  let _ =
    connect_or_fail ~session_header:[ ("Mcp-Session-Id", "sess-42") ] post answer
  in
  check (Alcotest.option str) "later requests name the session" (Some "sess-42")
    (header_of sent "Mcp-Session-Id")

let test_no_session_is_not_a_failure () =
  (* The stateless revisions mint none. *)
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  check (Alcotest.option str) "none" None (Mcp_client.session_id client)

let test_the_version_kept_is_the_one_the_server_named () =
  (* Not the one this offered. The two are usually the same and that is
     exactly why a mistake here would sit unnoticed until a server picked an
     older revision and every later request claimed the newer one. *)
  let post, sent, answer = recording () in
  let older = List.find (fun version ->
      not (Mcp_transport_protocol.is_stateless_protocol_version version)
      && not (String.equal version supported_version))
      Mcp_transport_protocol.supported_protocol_versions in
  (answer := fun _ -> response (initialize_answer older));
  match
    Mcp_client.connect ~post ~url:"https://mcp.example.com/v1/mcp"
      ~access_token:"the-token" ()
  with
  | Ok client ->
      check str "the server's answer" older
        (Mcp_client.negotiated_protocol_version client);
      check (Alcotest.option str) "and it is what later requests claim"
        (Some older)
        (header_of sent "MCP-Protocol-Version")
  | Error err ->
      Alcotest.failf "refused a version it supports: %s"
        (Mcp_client.error_to_string err)

let test_a_version_this_build_does_not_speak_is_refused () =
  let post, _, answer = recording () in
  (answer := fun _ -> response (initialize_answer "1999-01-01"));
  match
    Mcp_client.connect ~post ~url:"https://mcp.example.com/v1/mcp"
      ~access_token:"the-token" ()
  with
  | Ok _ ->
      Alcotest.fail "talked to a server in a dialect neither side agreed on"
  | Error _ -> ()

(* z.ai's web search server as it answered on 2026-12-19: every answer an
   event stream with no space after [data:], [server/discover] unknown, and
   2024-11-05 named whatever initialize offered. The search answer is cut to
   one result; its text is JSON inside a JSON string, as sent. *)
let zai_search_text =
  {zai|"[{\"title\":\"Sphere (venue)\",\"link\":\"https://en.wikipedia.org/wiki/Sphere_(venue)\",\"content\":\"Sphere is a music and entertainment arena in Paradise, Nevada, United States, east of the Las Vegas Strip. Opened in 202\",\"refer\":\"ref_1\"}]"|zai}

let test_a_server_that_names_the_first_revision_is_spoken_to_in_it () =
  let post, sent, answer = recording () in
  let stream json =
    response
      ~headers:
        [ ("content-type", "text/event-stream;charset=UTF-8");
          ("mcp-session-id", "zai-session") ]
      ("id:1\nevent:message\ndata:" ^ json ^ "\n\n")
  in
  (answer :=
     fun body ->
       match method_of body with
       | "server/discover" ->
           stream
             {|{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found: server/discover"}}|}
       | "initialize" ->
           stream
             {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2024-11-05","capabilities":{"logging":{},"tools":{"listChanged":true}},"serverInfo":{"name":"mcp-web-search-prime","version":"0.0.1"}}}|}
       | "notifications/initialized" -> response ~status:202 ~headers:[] ""
       | "tools/call" ->
           stream
             (Yojson.Safe.to_string
                (`Assoc
                  [ ("jsonrpc", `String "2.0");
                    ("id", `Int (request_id body));
                    ( "result",
                      `Assoc
                        [ ( "content",
                            `List
                              [ `Assoc
                                  [ ("type", `String "text");
                                    ("text", `String zai_search_text) ] ] );
                          ("isError", `Bool false) ] ) ]))
       | _ -> response "{}");
  match
    Mcp_client.connect ~post ~url:"https://api.z.ai/api/mcp/web_search_prime/mcp"
      ~access_token:"the-token" ()
  with
  | Error err ->
      Alcotest.failf "refused the first published revision: %s"
        (Mcp_client.error_to_string err)
  | Ok client -> (
      check str "the server's revision" "2024-11-05"
        (Mcp_client.negotiated_protocol_version client);
      match
        Mcp_client.call_tool ~post client ~name:"web_search_prime"
          ~arguments:
            (`Assoc
              [ ("search_query", `String "Las Vegas Sphere opening");
                ("location", `String "us") ])
      with
      | Error err ->
          Alcotest.failf "the search answer was not read: %s"
            (Mcp_client.error_to_string err)
      | Ok { Mcp_client.is_error; text; _ } ->
          check Alcotest.bool "an answer, not a failed tool" false is_error;
          check str "the text as sent" zai_search_text text;
          check (Alcotest.list str) "in order"
            [ "server/discover"; "initialize"; "notifications/initialized";
              "tools/call" ]
            (List.map method_of (sent_bodies sent));
          check (Alcotest.option str) "the call claims the revision"
            (Some "2024-11-05") (header_of sent "MCP-Protocol-Version");
          check (Alcotest.option str) "and carries the session"
            (Some "zai-session") (header_of sent "Mcp-Session-Id"))

let test_a_refused_token_carries_where_to_get_one () =
  (* The live server answers exactly this; it is the only part of a 401
     worth acting on. *)
  let post, _, _ = recording () in
  let challenge =
    {|Bearer resource_metadata="https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp", error="invalid_token"|}
  in
  let refusing ~url:_ ~headers:_ ~body:_ =
    Ok
      (response ~status:401
         ~headers:
           [ ("content-type", "application/json");
             ("www-authenticate", challenge) ]
         {|{"error":"invalid_token"}|})
  in
  ignore post;
  match
    Mcp_client.connect ~post:(bounded refusing) ~url:"https://mcp.atlassian.com/v2/mcp"
      ~access_token:"stale" ()
  with
  | Ok _ -> Alcotest.fail "accepted a refused token"
  | Error (Mcp_client.Unauthorized { resource_metadata }) ->
      check (Alcotest.option str) "the pointer is kept"
        (Some
           "https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp")
        resource_metadata
  | Error err ->
      Alcotest.failf "read a 401 as something else: %s"
        (Mcp_client.error_to_string err)

let test_a_pointer_inside_another_parameter_is_not_one () =
  (* The same letters, inside error_description's quoted value. The header
     is read by its grammar, which keeps them there. *)
  let challenge =
    {|Bearer error="invalid_token", error_description="see resource_metadata=\"https://mcp.atlassian.com/.well-known/oauth-protected-resource\""|}
  in
  let refusing ~url:_ ~headers:_ ~body:_ =
    Ok
      (response ~status:401
         ~headers:
           [ ("content-type", "application/json");
             ("www-authenticate", challenge) ]
         {|{"error":"invalid_token"}|})
  in
  match
    Mcp_client.connect ~post:(bounded refusing) ~url:"https://mcp.atlassian.com/v2/mcp"
      ~access_token:"stale" ()
  with
  | Ok _ -> Alcotest.fail "accepted a refused token"
  | Error (Mcp_client.Unauthorized { resource_metadata }) ->
      check (Alcotest.option str) "no pointer was read" None resource_metadata
  | Error err ->
      Alcotest.failf "read a 401 as something else: %s"
        (Mcp_client.error_to_string err)

(* ── the tools ───────────────────────────────────────────────────────── *)

let tools_answer =
  {|{"jsonrpc":"2.0","id":2,"result":{"tools":[
      {"name":"getJiraIssue","description":"Read one issue","inputSchema":{"type":"object","properties":{"key":{"type":"string"}}}},
      {"name":"noSchema"}
    ]}}|}

let test_tools_come_back_with_their_schemas () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer := fun _ -> response tools_answer);
  match Mcp_client.list_tools ~post client with
  | Error err ->
      Alcotest.failf "tools/list failed: %s" (Mcp_client.error_to_string err)
  | Ok { Mcp_client.usable = tools; _ } ->
      check (Alcotest.list str) "names" [ "getJiraIssue"; "noSchema" ]
        (List.map (fun (t : Mcp_client.tool) -> t.name) tools);
      let first = List.hd tools in
      check str "description" "Read one issue" first.description;
      (* A tool that declares none takes no arguments; a runtime cannot be
         handed a tool it has no way to describe. *)
      let second = List.nth tools 1 in
      check str "a missing schema becomes an empty object"
        {|{"type":"object","properties":{}}|}
        (Yojson.Safe.to_string second.input_schema)

(* Jobs of the client's function [name] that a pool worker took. Work done in
   place is not counted. *)
let client_jobs_on_the_pool name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
         String.ends_with ~suffix:("Mcp_client." ^ name) (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* The worker reads the same tools and the same tool answer as a read in
   place, over two pages that name one tool twice. *)
let test_answers_are_read_on_the_pool () =
  let page body =
    match Yojson.Safe.from_string body with
    | `Assoc fields -> (
        match List.assoc_opt "params" fields with
        | Some (`Assoc params) -> List.assoc_opt "cursor" params
        | Some _ | None -> None)
    | _ -> None
  in
  let answers body =
    let reply result =
      response
        (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":%s}|} (request_id body) result)
    in
    match method_of body, page body with
    | "tools/call", _ -> reply {|{"content":[{"type":"text","text":"done"}],"isError":false}|}
    | _, None ->
        reply
          {|{"tools":[{"name":"kept","description":"Kept"},{"name":"twice"}],"nextCursor":"b"}|}
    | _, Some _ -> reply {|{"tools":[{"name":"twice"},{"name":"last"}]}|}
  in
  let client () =
    let post, _, answer = recording () in
    let client = connect_or_fail post answer in
    answer := answers;
    post, client
  in
  let read (post, client) =
    let tools =
      match Mcp_client.list_tools ~post client with
      | Ok { Mcp_client.usable = tools; _ } ->
          List.map (fun (t : Mcp_client.tool) -> t.name, t.description) tools
      | Error err -> Alcotest.failf "tools/list failed: %s" (Mcp_client.error_to_string err)
    in
    let text =
      match Mcp_client.call_tool ~post client ~name:"kept" ~arguments:(`Assoc []) with
      | Ok (result : Mcp_client.tool_result) -> result.text
      | Error err -> Alcotest.failf "tools/call failed: %s" (Mcp_client.error_to_string err)
    in
    tools, text
  in
  let read_answers = Alcotest.(pair (list (pair string string)) string) in
  let in_place = read (client ()) in
  check read_answers "read in place"
    ([ "kept", "Kept"; "last", "" ], "done") in_place;
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let connected = client () in
  let jobs () =
    client_jobs_on_the_pool "rpc_attempt",
    client_jobs_on_the_pool "catalog_with_deadline.append"
  in
  let answers_before, pages_before = jobs () in
  check read_answers "the same from the pool" in_place (read connected);
  let answers_after, pages_after = jobs () in
  check Alcotest.int "two pages and one tool answer were parsed there" 3
    (answers_after - answers_before);
  check Alcotest.int "the tools of both pages were read there" 2 (pages_after - pages_before)

(* The service answers a tool call while the only worker is busy, and the
   caller is cancelled before the answer is parsed. The tool has run, so the
   caller still gets its answer. *)
let test_a_cancelled_caller_gets_the_answer_that_came () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let occupied, occupy = Eio.Promise.create () in
  let release, release_worker = Eio.Promise.create () in
  let answered, answer_came = Eio.Promise.create () in
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer :=
     fun body ->
       let reply result =
         response
           (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":%s}|} (request_id body) result)
       in
       match method_of body with
       | "tools/call" ->
           Eio.Fiber.fork ~sw (fun () ->
               Domain_pool.submit_cpu ~name:"occupying" pool (fun () ->
                   Eio.Promise.resolve occupy ();
                   Eio.Promise.await release));
           Eio.Promise.await occupied;
           Eio.Promise.resolve answer_came ();
           reply {|{"content":[{"type":"text","text":"done"}],"isError":false}|}
       | _ -> reply {|{"tools":[{"name":"kept"}]}|});
  let caller = ref None in
  let outcome = ref None in
  Eio.Fiber.both
    (fun () ->
      match
        Eio.Cancel.sub (fun context ->
            caller := Some context;
            outcome := Some (Mcp_client.call_tool ~post client ~name:"kept" ~arguments:(`Assoc [])))
      with
      | () -> ()
      | exception Eio.Cancel.Cancelled Stdlib.Exit -> ())
    (fun () ->
      Eio.Promise.await answered;
      check Alcotest.bool "the answer waits for the worker" true (Option.is_none !outcome);
      Option.iter (fun context -> Eio.Cancel.cancel context Stdlib.Exit) !caller;
      Eio.Promise.resolve release_worker ());
  match !outcome with
  | Some (Ok (result : Mcp_client.tool_result)) ->
      check Alcotest.string "the tool's answer" "done" result.text
  | Some (Error err) ->
      Alcotest.failf "the answer was lost: %s" (Mcp_client.error_to_string err)
  | None -> Alcotest.fail "the cancelled caller has no answer"

(* Compact, the way a server sends it: one message on one [data:] line. *)
let one_line json = Yojson.Safe.to_string (Yojson.Safe.from_string json)

let test_an_event_stream_answer_is_read () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer :=
     fun _ ->
       response
         ~headers:[ ("content-type", "text/event-stream; charset=utf-8") ]
         (Printf.sprintf "\239\187\191event: message\rdata: %s\r\r"
            (one_line tools_answer)));
  match Mcp_client.list_tools ~post client with
  | Ok { Mcp_client.usable = tools; _ } ->
      check Alcotest.int "same answer, other framing" 2 (List.length tools)
  | Error err ->
      Alcotest.failf "an event stream was not read: %s"
        (Mcp_client.error_to_string err)

let test_an_unterminated_reply_is_not_settled () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun _ -> response ~headers:[ "content-type", "text/event-stream" ]
    ("data: " ^ one_line tools_answer ^ "\n"));
  match Mcp_client.list_tools ~post client with
  | Error (Mcp_client.Malformed _) -> ()
  | Ok _ | Error _ -> Alcotest.fail "accepted a stream without a complete reply"

let test_a_stream_ignores_what_came_before_the_answer () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer :=
     fun _ ->
       response
         ~headers:[ ("content-type", "text/event-stream") ]
         (Printf.sprintf
            "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\nevent: message\ndata: %s\n\n"
            (one_line tools_answer)));
  match Mcp_client.list_tools ~post client with
  | Ok { Mcp_client.usable = tools; _ } ->
      check Alcotest.int "the answer, not the progress note" 2 (List.length tools)
  | Error err ->
      Alcotest.failf "read the wrong message: %s" (Mcp_client.error_to_string err)

let test_a_payload_split_across_data_lines_is_joined () =
  (* One event may carry several [data:] lines and they are one message.
     Reading each as its own would find nothing parseable in any of them. *)
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  let compact = one_line tools_answer in
  let half = String.length compact / 2 in
  (answer :=
     fun _ ->
       response
         ~headers:[ ("content-type", "text/event-stream") ]
         (Printf.sprintf "event: message\ndata: %s\ndata: %s\n\n"
            (String.sub compact 0 half)
            (String.sub compact half (String.length compact - half))));
  match Mcp_client.list_tools ~post client with
  | Ok { Mcp_client.usable = tools; _ } ->
      check Alcotest.int "joined back into one message" 2 (List.length tools)
  | Error err ->
      Alcotest.failf "a split payload was not joined: %s"
        (Mcp_client.error_to_string err)

let test_a_failed_tool_is_not_a_failed_call () =
  (* A tool that says no is an answer to show a model. A call that did not
     happen is not. Folding them together would make the model reason from
     an error it cannot see the shape of. *)
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer :=
     fun _ ->
       response
         {|{"jsonrpc":"2.0","id":3,"result":{"isError":true,"content":[{"type":"text","text":"no such issue"}]}}|});
  match Mcp_client.call_tool ~post client ~name:"getJiraIssue" ~arguments:(`Assoc []) with
  | Ok result ->
      check Alcotest.bool "the tool said no" true result.is_error;
      check str "and said why" "no such issue" result.text
  | Error err ->
      Alcotest.failf "a tool refusal was read as a transport failure: %s"
        (Mcp_client.error_to_string err)

let test_a_refused_call_is_an_error () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer :=
     fun _ ->
       response
         {|{"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"unknown tool"}}|});
  match Mcp_client.call_tool ~post client ~name:"nope" ~arguments:(`Assoc []) with
  | Error (Mcp_client.Rpc { code; message; _ }) ->
      check Alcotest.int "code" (-32602) code;
      check str "message" "unknown tool" (Mcp_client.Server_text.to_string message)
  | Error err ->
      Alcotest.failf "read a JSON-RPC error as something else: %s"
        (Mcp_client.error_to_string err)
  | Ok _ -> Alcotest.fail "a JSON-RPC error was read as a result"

let test_ambiguous_rpc_error_is_not_a_pre_effect_refusal () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun _ -> response
      {|{"jsonrpc":"2.0","id":3,"error":{"code":-32602,"code":-32603,"message":"ambiguous"}}|});
  match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
  | Error (Mcp_client.Malformed _) -> ()
  | Error error -> Alcotest.failf "wrong error: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "accepted an ambiguous error"

let test_a_block_that_is_not_text_is_named () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  (answer :=
     fun _ ->
       response
         {|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"here"},{"type":"image","data":"..."}]}}|});
  match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
  | Ok result -> check str "nothing vanishes" "here\n[image]" result.text
  | Error err -> Alcotest.failf "call failed: %s" (Mcp_client.error_to_string err)

let test_malformed_error_flag_is_not_success () =
  List.iter
    (fun result ->
      let post, _, answer = recording () in
      let client = connect_or_fail post answer in
      answer := (fun _ -> response
          ("{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":" ^ result ^ "}"));
      match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
      | Error (Mcp_client.Malformed _) -> ()
      | Error error -> Alcotest.failf "wrong error: %s" (Mcp_client.error_to_string error)
      | Ok _ -> Alcotest.fail "malformed tool error was reported as success")
    [ {|{"content":[],"isError":"true"}|};
      {|{"content":[],"isError":false,"isError":true}|};
      {|{"content":"not an array"}|} ]

(* A server decides how long its error body is, and an error value goes on to
   logs and a model's input. The cut lands inside a three-byte character, so
   the excerpt must stop before that character, not in it. *)
let test_a_long_refusal_body_is_cut_at_a_character () =
  let long_body = String.make 4070 'a' ^ String.concat "" (List.init 2000 (fun _ -> "한")) in
  let refusing ~url:_ ~headers:_ ~body:_ = Ok (response ~status:503 long_body) in
  match Mcp_client.connect ~post:(bounded refusing) ~url:"https://mcp.example.com"
          ~access_token:"token" () with
  | Error (Mcp_client.Http { status = 503; body; _ } as err) ->
      let kept = Mcp_client.Server_text.to_string body in
      check Alcotest.bool "at most max_bytes" true
        (String.length kept <= Mcp_client.Server_text.max_bytes);
      check Alcotest.bool "whole characters" true (String.is_valid_utf_8 kept);
      check Alcotest.bool "says how long it was" true
        (String.ends_with
           ~suffix:(Printf.sprintf " [cut: %d bytes in all]" (String.length long_body))
           kept);
      check Alcotest.bool "the rendered error is bounded too" true
        (String.length (Mcp_client.error_to_string err)
         < Mcp_client.Server_text.max_bytes + 100)
  | Error err -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string err)
  | Ok _ -> Alcotest.fail "a 503 was accepted"

let test_a_short_text_is_kept_as_sent () =
  check str "unchanged" {|{"error":"insufficient_scope"}|}
    (Mcp_client.Server_text.to_string
       (Mcp_client.Server_text.of_string {|{"error":"insufficient_scope"}|}))

(* The JSON-RPC error in a 400 is read from the whole body. Reading it from
   the excerpt would lose the code whenever the server sends long data. *)
let test_a_long_rpc_error_keeps_its_code () =
  let post, _sent, answer = recording () in
  let long_message = String.make 6000 'm' in
  let long_data = String.make 9000 'd' in
  answer := (fun _ -> response ~status:400
      (Printf.sprintf
         {|{"jsonrpc":"2.0","id":1,"error":{"code":-32020,"message":%S,"data":%S}}|}
         long_message long_data));
  match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
  | Error (Mcp_client.Rpc { code = -32020; http_status = Some 400; message; data = Some _ }) ->
      check Alcotest.bool "message cut" true
        (String.length (Mcp_client.Server_text.to_string message)
         <= Mcp_client.Server_text.max_bytes)
  | Error error -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "accepted a rejected modern request"

let test_forbidden_is_not_a_refreshable_401 () =
  let refusing ~url:_ ~headers:_ ~body:_ =
    Ok (response ~status:403
          ~headers:[ "www-authenticate", {|Bearer scope="read"|};
                     "www-authenticate",
                     {|Bearer error="insufficient_scope", scope="read write", resource_metadata="https://example.com/meta"|} ]
          {|{"error":"insufficient_scope"}|})
  in
  match Mcp_client.connect ~post:(bounded refusing) ~url:"https://mcp.example.com"
          ~access_token:"token" () with
  | Error (Mcp_client.Http { status; bearer_error; required_scope; resource_metadata; www_authenticate; _ } as err) ->
      check Alcotest.int "forbidden stays distinguishable" 403 status;
      check (Alcotest.option str) "bearer error retained" (Some "insufficient_scope") bearer_error;
      check (Alcotest.option str) "required scope retained" (Some "read write") required_scope;
      check (Alcotest.option str) "metadata retained" (Some "https://example.com/meta") resource_metadata;
      check Alcotest.int "challenges retained" 2 (List.length www_authenticate);
      check (Alcotest.option str) "insufficient_scope helper extracts scope"
        (Some "read write")
        (Option.bind (Mcp_client.insufficient_scope_challenge err) (fun c -> c.Mcp_client.required_scope));
      check Alcotest.bool "helper does not unwrap Before_tool_call" true
        (Option.is_none (Mcp_client.insufficient_scope_challenge (Mcp_client.Before_tool_call err)));
      check Alcotest.bool "plain 403 without bearer error is not insufficient_scope" true
        (Option.is_none
           (Mcp_client.insufficient_scope_challenge
              (Mcp_client.Http
                 { status = 403; body = Mcp_client.Server_text.of_string ""; www_authenticate = []; bearer_error = None
                 ; required_scope = None; resource_metadata = None })))
  | Error err -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string err)
  | Ok _ -> Alcotest.fail "accepted a forbidden request"

let test_modern_discovery_and_request_headers () =
  let post, sent, answer = recording () in
  answer := (fun body ->
      match method_of body with
      | "server/discover" -> response
          {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|}
      | "tools/list" -> response
          {|{"jsonrpc":"2.0","id":2,"result":{"resultType":"complete","tools":[{"name":"Hello, 세계","inputSchema":{"type":"object","properties":{"filter":{"type":"object","properties":{"region":{"type":"string","x-mcp-header":"Region"},"active":{"type":"boolean","x-mcp-header":"Active"}}}}}}],"ttlMs":0,"cacheScope":"private"}}|}
      | "tools/call" -> response
          (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","content":[{"type":"text","text":"ok"}]}}|} (request_id body))
      | _ -> response "{}");
  let client =
    match Mcp_client.connect ~post ~url:"https://mcp.example.com"
            ~access_token:"token" () with
    | Ok client -> client
    | Error error -> Alcotest.failf "discovery failed: %s" (Mcp_client.error_to_string error)
  in
  check str "modern version" "2026-07-28" (Mcp_client.negotiated_protocol_version client);
  (match Mcp_client.call_tool ~post client ~name:"Hello, 세계"
           ~arguments:(`Assoc [ "filter", `Assoc [ "active", `Bool false; "region", `String " 서울 " ] ]) with
   | Ok result -> check str "call succeeded" "ok" result.text
   | Error error -> Alcotest.failf "call failed: %s" (Mcp_client.error_to_string error));
  check (Alcotest.list str) "modern flow has no initialize"
    [ "server/discover"; "tools/list"; "tools/call" ] (List.map method_of (sent_bodies sent));
  check (Alcotest.option str) "method header" (Some "tools/call") (header_of sent "Mcp-Method");
  check (Alcotest.option str) "encoded name header" (Some "=?base64?SGVsbG8sIOyEuOqzhA==?=") (header_of sent "Mcp-Name");
  check (Alcotest.option str) "nested parameter header"
    (Some (Mcp_transport_protocol.encode_header_value " 서울 ")) (header_of sent "Mcp-Param-Region");
  check (Alcotest.option str) "second nested header" (Some "false")
    (header_of sent "Mcp-Param-Active");
  let before = List.length !sent in
  List.iter (fun arguments ->
    match Mcp_client.call_tool ~post client ~name:"Hello, 세계" ~arguments with
    | Error (Mcp_client.Before_tool_call (Mcp_client.Malformed _)) -> ()
    | _ -> Alcotest.fail "ambiguous path reached a remote call")
    [ `Assoc [ "filter", `Assoc []; "filter", `Assoc [] ]
    ; `Assoc [ "filter", `Assoc [ "active", `Bool true; "active", `Bool false ] ] ];
  check Alcotest.int "no send on repeated parent or child" before (List.length !sent);
  check (Alcotest.option str) "version header" (Some "2026-07-28") (header_of sent "MCP-Protocol-Version");
  let _, _, body = List.hd !sent in
  let open Yojson.Safe.Util in
  let meta = Yojson.Safe.from_string body |> member "params" |> member "_meta" in
  check str "per-request version" "2026-07-28"
    (meta |> member "io.modelcontextprotocol/protocolVersion" |> to_string);
  check Alcotest.bool "capabilities supplied" true
    (match meta |> member "io.modelcontextprotocol/clientCapabilities" with `Assoc [] -> true | _ -> false)

let test_conflicting_discovery_fields () =
  let wire = Mcp_transport_protocol.protocol_version_2026_07_28 in
  let versions = "supportedVersions", `List [`String wire] in
  let complete = "resultType", `String "complete" in
  let caps = "capabilities", `Assoc [] in
  List.iter (fun fields ->
    let post, sent, answer = recording () in
    let reply = Mcp_transport_protocol.make_response ~id:(`Int 1) (`Assoc fields) in
    answer := (fun _ -> response (Yojson.Safe.to_string reply));
    (match Mcp_client.connect_authorized_by_transport ~post ~url:"https://mcp.example.com" () with
     | Error (Mcp_client.Malformed _) -> ()
     | _ -> Alcotest.fail "opened a connection from conflicting discovery data");
    check (Alcotest.list str) "no new handshake after conflicting declarations"
      ["server/discover"] (List.map method_of (sent_bodies sent)))
    [ [versions; "supportedVersions", `List []; complete; caps];
      [versions; complete; "resultType", `String "other"; caps];
      [versions; complete; caps; caps];
      ["supportedVersions", `String wire; complete; caps];
      ["supportedVersions", `List [`String wire; `Null]; complete; caps] ]

let test_conflicting_initialize_version () =
  let post, sent, answer = recording () in
  answer := (fun body ->
    match method_of body with
    | "initialize" ->
      response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"protocolVersion":"other"}}|}
        supported_version)
    | _ -> response "{}");
  (match Mcp_client.connect_authorized_by_transport ~post ~url:"https://mcp.example.com" () with
   | Error (Mcp_client.Malformed _) -> ()
   | _ -> Alcotest.fail "settled an ambiguous session");
  check (Alcotest.list str) "no notification after an ambiguous answer"
    ["server/discover"; "initialize"] (List.map method_of (sent_bodies sent))

let test_conflicting_version_refusal () =
  let post, sent, answer = recording () in
  answer := (fun body ->
    match method_of body with
    | "server/discover" -> response ~status:400
        (Printf.sprintf
           {|{"jsonrpc":"2.0","id":1,"error":{"code":-32022,"message":"Unsupported protocol version","data":{"supported":[%S],"supported":[]}}}|}
           supported_version)
    | "initialize" -> response (initialize_answer supported_version)
    | _ -> response "{}");
  (match Mcp_client.connect_authorized_by_transport ~post ~url:"https://mcp.example.com" () with
   | Error (Mcp_client.Rpc { code = -32022; _ }) -> ()
   | _ -> Alcotest.fail "a repeated offer selected an older session");
  check (Alcotest.list str) "the original refusal survives"
    ["server/discover"] (List.map method_of (sent_bodies sent))

let test_discovery_reply_conflicts () =
  let refusal =
    Printf.sprintf
      {|{"jsonrpc":"2.0","id":1,"error":{"code":-32022,"message":"unsupported","data":{"supported":[%S]},"data":{"supported":[]}}}|}
      supported_version in
  let reply version =
    Printf.sprintf {|{"resultType":"complete","supportedVersions":[%S],"capabilities":{}}|}
      version in
  let success result = {|{"jsonrpc":"2.0","id":1,"result":|} ^ result ^ "}" in
  let stream left right =
    response ~headers:["content-type", "text/event-stream"]
      ("data: " ^ left ^ "\n\ndata: " ^ right ^ "\n\n") in
  let modern = reply Mcp_transport_protocol.protocol_version_2026_07_28 in
  let legacy = reply supported_version in
  let duplicate = success (modern ^ {|,"result":|} ^ legacy) in
  let incorrect_request =
    Printf.sprintf
      {|{"jsonrpc":"2.0","id":1,"error":{"code":-32022,"message":"unsupported","data":{"supported":[%S],"requested":"other"}}}|}
      supported_version in
  List.iter (fun reply ->
    let post, sent, answer = recording () in
    answer := (fun body ->
      match method_of body with
      | "server/discover" -> reply
      | "initialize" -> response (initialize_answer supported_version)
      | _ -> response "{}");
    let client = Mcp_client.connect_authorized_by_transport ~post ~url:"https://mcp.example.com" () in
    check (Alcotest.list str) "no fallback after conflicting replies"
      ["server/discover"] (List.map method_of (sent_bodies sent));
    check Alcotest.bool "ambiguous negotiation refused" true (Result.is_error client))
    [ response ~status:400 refusal; response refusal; response duplicate;
      stream (success modern) (success legacy); stream duplicate (success modern);
      response ~status:400 incorrect_request ]

let test_version_error_before_the_request_id () =
  let wire = Mcp_transport_protocol.protocol_version_2026_07_28 in
  let one ?requested supported =
    let post, sent, answer = recording () in
    let data = `Assoc (["supported", `List [`String supported]]
      @ Option.to_list (Option.map (fun v -> "requested", `String v) requested)) in
    let refusal =
      Mcp_transport_protocol.make_error ~id:`Null ~data (-32022) "Unsupported protocol version"
      |> Yojson.Safe.to_string in
    check Alcotest.bool "ordinary responses need the request id" true
      (Result.is_error (Mcp_transport_protocol.decode_http_response ~id:(`Int 1)
        ~headers:["content-type","application/json"] refusal));
    answer := (fun body ->
      match method_of body with
      | "server/discover" -> response ~status:400 refusal
      | "initialize" -> response (initialize_answer supported_version)
      | _ -> response "{}");
    let client = Mcp_client.connect_authorized_by_transport ~post ~url:"https://mcp.example.com" () in
    client, List.map method_of (sent_bodies sent)
  in
  (match one ~requested:wire "unknown-version" with
   | Error (Mcp_client.Rpc { code = -32022; http_status = Some 400; _ }), ["server/discover"] -> ()
   | _ -> Alcotest.fail "a version refusal without common protocol opened a session");
  (match one ~requested:wire supported_version with
   | Ok _, ["server/discover"; "initialize"; "notifications/initialized"] -> ()
   | _ -> Alcotest.fail "no initialization after a valid legacy offer");
  List.iter (fun requested ->
    match one ?requested supported_version with
    | Error _, ["server/discover"] -> ()
    | _ -> Alcotest.fail "a refusal without a matching request details value selected a session")
    [None; Some "other"]

let test_modern_header_error_does_not_fall_back () =
  let post, sent, answer = recording () in
  answer := (fun _ -> response ~status:400
      {|{"jsonrpc":"2.0","id":1,"error":{"code":-32020,"message":"Header mismatch"}}|});
  (match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
   | Error (Mcp_client.Rpc { code = -32020; http_status = Some 400; _ }) -> ()
   | Error error -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "accepted a rejected modern request");
  check (Alcotest.list str) "no legacy retry after modern rejection"
    [ "server/discover" ] (List.map method_of (sent_bodies sent))

let test_unsupported_modern_version_falls_back_to_advertised_legacy () =
  let post, sent, answer = recording () in
  answer := (fun body ->
      match method_of body with
      | "server/discover" -> response ~status:400
          {|{"jsonrpc":"2.0","id":1,"error":{"code":-32022,"message":"Unsupported protocol version","data":{"supported":["2025-11-25"],"requested":"2026-07-28"}}}|}
      | "initialize" -> response (initialize_answer supported_version)
      | _ -> response "{}");
  (match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
   | Ok client -> check str "legacy version selected" supported_version (Mcp_client.negotiated_protocol_version client)
   | Error error -> Alcotest.failf "fallback failed: %s" (Mcp_client.error_to_string error));
  check (Alcotest.list str) "only discovery and legacy handshake"
    [ "server/discover"; "initialize"; "notifications/initialized" ]
    (List.map method_of (sent_bodies sent))

(* The probe asks the same question connect_legacy does: a refusal that
   names only 2024-11-05 still leads to the handshake that accepts it. *)
let test_a_refusal_naming_only_2024_11_05_falls_back_to_initialize () =
  let post, sent, answer = recording () in
  answer := (fun body ->
      match method_of body with
      | "server/discover" -> response ~status:400
          {|{"jsonrpc":"2.0","id":1,"error":{"code":-32022,"message":"Unsupported protocol version","data":{"supported":["2024-11-05"],"requested":"2026-07-28"}}}|}
      | "initialize" -> response (initialize_answer "2024-11-05")
      | _ -> response "{}");
  (match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
   | Ok client -> check str "the first revision" "2024-11-05" (Mcp_client.negotiated_protocol_version client)
   | Error error -> Alcotest.failf "fallback failed: %s" (Mcp_client.error_to_string error));
  check (Alcotest.list str) "discovery, then the legacy handshake"
    [ "server/discover"; "initialize"; "notifications/initialized" ]
    (List.map method_of (sent_bodies sent))

let test_response_id_must_match_the_request () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun _ -> response
      {|{"jsonrpc":"2.0","id":3,"result":{"tools":[{"name":"wrong-response"}]}}|});
  match Mcp_client.list_tools ~post client with
  | Error (Mcp_client.Malformed _) -> ()
  | Error error -> Alcotest.failf "wrong error: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "accepted another request's response"

let test_timed_out_call_id_is_not_reused () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  let ids = ref [] in
  let calls = ref 0 in
  let failing_then_answering ~url:_ ~headers:_ ~body =
    ids := request_id body :: !ids;
    incr calls;
    if !calls = 1 then Error (Mcp_client.Uncertain "timeout")
    else Ok (response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"content":[]}}|} (request_id body)))
  in
  ignore (Mcp_client.call_tool ~post:(bounded failing_then_answering) client ~name:"x" ~arguments:(`Assoc []));
  (match Mcp_client.call_tool ~post:(bounded failing_then_answering) client ~name:"x" ~arguments:(`Assoc []) with
   | Ok _ -> ()
   | Error error -> Alcotest.failf "second call: %s" (Mcp_client.error_to_string error));
  match !ids with
  | [ later; earlier ] -> check Alcotest.bool "request IDs differ" true (later <> earlier)
  | _ -> Alcotest.fail "expected two tool requests"

let test_ambiguous_tool_names () =
  let post, sent, answer = recording () in
  let client = connect_or_fail post answer in
  let visible = {|{"name":"x","outputSchema":{"type":"integer"}}|} in
  let hidden = {|{"name":"x","_meta":{"ui":{"visibility":["app"]}}}|} in
  let changed = {|{"name":"x","outputSchema":{"type":"string"}}|} in
  List.iter (fun (a,b) ->
    let first = ref true in
    answer := (fun body ->
        let row, more = if !first then a, {|,"nextCursor":"next"|} else b, "" in
        first := false;
        response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[%s]%s}}|}
          (request_id body) row more));
    (match Mcp_client.list_tools ~post client with
     | Ok { Mcp_client.usable = []; _ } -> ()
     | _ -> Alcotest.fail "conflicting catalog authority");
    let count = List.length !sent in
    (match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
     | Error (Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog) -> ()
     | _ -> Alcotest.fail "ambiguous tool was callable");
    check Alcotest.int "ambiguous name never dispatched" count (List.length !sent))
    [visible, hidden; hidden, visible; visible, changed]

let test_remote_output_contract () =
  let post, sent, answer = recording () in
  answer := (fun body ->
    match method_of body with
    | "server/discover" -> response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}}}}|}
    | "tools/list" -> response
        {|{"jsonrpc":"2.0","id":2,"result":{"resultType":"complete","tools":[
          {"name":"rows","inputSchema":{"type":"object"},"outputSchema":{"type":"array","items":{"type":"number"}},
           "_meta":{"ui":{"resourceUri":"ui://metrics/plot","visibility":["model","app"]},"unrelated":"private"}},
          {"name":"hidden","inputSchema":{"type":"object"},"_meta":{"ui":{"visibility":["app"]}}},
          {"name":"ambiguous","inputSchema":{"type":"object"},"_meta":{"ui":{"visibility":["model"],"visibility":["app"]}}},
          {"name":"broken","inputSchema":{"type":"object"},"outputSchema":null}
        ]}}|}
    | "tools/call" -> response
        (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","content":[],
           "structuredContent":[0,1],"_meta":{"ui":{"resourceUri":"ui://other/override"}}}}|} (request_id body))
    | _ -> response "{}");
  let get = function Ok x -> x | Error e -> Alcotest.fail (Mcp_client.error_to_string e) in
  let client = get (Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"fixture" ()) in
  let tool = match get (Mcp_client.list_tools ~post client) with
    | { Mcp_client.usable = [tool]; _ } -> tool | _ -> Alcotest.fail "invalid model catalog" in
  check str "only explicitly model-visible tool" "rows" tool.name;
  check (Alcotest.option str) "app declaration" (Some "ui://metrics/plot") tool.output.app_resource;
  check (Alcotest.option str) "schema" (Some {|{"type":"array","items":{"type":"number"}}|})
    (Option.map Yojson.Safe.to_string tool.output.schema);
  let saved = `Assoc (Mcp_output_contract.fields tool.output) in
  check Alcotest.bool "catalog round trip" true (Mcp_output_contract.of_tool saved = Ok tool.output);
  check Alcotest.bool "drop unrelated metadata" true (Yojson.Safe.Util.(saved |> member "_meta" |> member "unrelated") = `Null);
  let call name = Mcp_client.call_tool ~post client ~name ~arguments:(`Assoc []) in
  let result = get (call "rows") in
  check Alcotest.bool "result cannot replace its catalog declaration" true (result.contract = tool.output);
  let count = List.length !sent in
  (match call "hidden" with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog) -> ()
   | _ -> Alcotest.fail "app-only tool was callable");
  check Alcotest.int "no second tool send" count (List.length !sent)

let test_modern_schema_headers_and_invalid_tools () =
  let post, sent, answer = recording () in
  answer := (fun body ->
      match method_of body with
      | "server/discover" -> response
          {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|}
      | "tools/list" -> response
          {|{"jsonrpc":"2.0","id":2,"result":{"resultType":"complete","tools":[{"name":"valid","inputSchema":{"type":"object","properties":{"count":{"type":"integer","x-mcp-header":"Count","minimum":1},"flag":{"type":"boolean","x-mcp-header":"Flag"},"text":{"type":"string","x-mcp-header":"Text"}}}},{"name":"duplicate","inputSchema":{"type":"object","properties":{"a":{"type":"string","x-mcp-header":"Key"},"b":{"type":"string","x-mcp-header":"key"}}}},{"name":"unreachable","inputSchema":{"anyOf":[{"properties":{"a":{"type":"string","x-mcp-header":"A"}}}]}},{"name":"tuple-items","inputSchema":{"$schema":"http://json-schema.org/draft-07/schema#","properties":{"items":{"type":"array","items":[{"type":"string","x-mcp-header":"Item"}]}}}},{"name":"number","inputSchema":{"properties":{"a":{"type":"number","x-mcp-header":"A"}}}}],"ttlMs":0,"cacheScope":"private"}}|}
      | "tools/call" -> response
          (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","content":[{"type":"text","text":"ok"}]}}|} (request_id body))
      | _ -> response "{}");
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client
    | Error error -> Alcotest.failf "connect: %s" (Mcp_client.error_to_string error) in
  (match Mcp_client.list_tools ~post client with
   | Ok { Mcp_client.usable = tools; _ } -> check (Alcotest.list str) "invalid annotations excluded" [ "valid" ]
       (List.map (fun (tool : Mcp_client.tool) -> tool.name) tools)
   | Error error -> Alcotest.failf "list: %s" (Mcp_client.error_to_string error));
  let before_drift = List.length !sent in
  (match Mcp_client.call_tool ~post ~catalog_authority:(Mcp_client.Bound None)
           client ~name:"valid" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call (Mcp_client.Malformed _)) -> ()
   | Error error -> Alcotest.failf "wrong missing binding error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "missing approval binding was accepted");
  (match Mcp_client.call_tool ~post
           ~catalog_authority:(Mcp_client.Bound (Some { input_schema = `Assoc []; read_only = None }))
           client ~name:"valid" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed) -> ()
   | Error error -> Alcotest.failf "wrong drift error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "changed approval schema was accepted");
  check Alcotest.int "schema mismatch sends no tool request" before_drift (List.length !sent);
  let reordered_schema = Yojson.Safe.from_string
      {|{"properties":{"text":{"x-mcp-header":"Text","type":"string"},"flag":{"type":"boolean","x-mcp-header":"Flag"},"count":{"minimum":1.0,"x-mcp-header":"Count","type":"integer"}},"type":"object"}|} in
  (match Mcp_client.call_tool ~post ~catalog_authority:
           (Mcp_client.Bound (Some { Mcp_client.input_schema = reordered_schema; read_only = Some true }))
           client ~name:"valid" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed) -> ()
   | Error error -> Alcotest.failf "wrong annotation drift error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "changed read-only hint was accepted");
  check Alcotest.int "annotation mismatch sends no tool request" before_drift (List.length !sent);
  (match Mcp_client.call_tool ~post ~catalog_authority:
           (Mcp_client.Bound (Some { Mcp_client.input_schema = reordered_schema; read_only = None })) client ~name:"valid"
           ~arguments:(`Assoc [ "count", `Int 42; "flag", `Bool false; "text", `String "line\nvalue" ]) with
   | Ok _ -> ()
   | Error error -> Alcotest.failf "call: %s" (Mcp_client.error_to_string error));
  check (Alcotest.option str) "integer header" (Some "42") (header_of sent "Mcp-Param-Count");
  check (Alcotest.option str) "boolean header" (Some "false") (header_of sent "Mcp-Param-Flag");
  check (Alcotest.option str) "newline encoded" (Some "=?base64?bGluZQp2YWx1ZQ==?=") (header_of sent "Mcp-Param-Text");
  (match Mcp_client.call_tool ~post client ~name:"valid"
           ~arguments:(`Assoc [ "count", `Float 42.0 ]) with
   | Ok _ -> ()
   | Error error -> Alcotest.failf "integral float: %s" (Mcp_client.error_to_string error));
  check (Alcotest.option str) "integral JSON number header" (Some "42") (header_of sent "Mcp-Param-Count");
  answer := (fun body -> response ~status:400 (Printf.sprintf
      {|{"jsonrpc":"2.0","id":%d,"error":{"code":-32602,"message":"invalid params"}}|}
      (request_id body)));
  (match Mcp_client.call_tool ~post client ~name:"valid" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Rpc { code = -32602; http_status = Some 400; _ }) -> ()
   | Error error -> Alcotest.failf "wrong HTTP RPC error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "accepted invalid params");
  let before = List.length !sent in
  (match Mcp_client.call_tool ~post client ~name:"valid"
           ~arguments:(`Assoc [ "count", `Intlit "9007199254740992" ]) with
   | Error (Mcp_client.Before_tool_call (Mcp_client.Malformed _)) -> ()
   | Error error -> Alcotest.failf "wrong error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "unsafe integer was sent");
  (match Mcp_client.call_tool ~post client ~name:"valid"
           ~arguments:(`Assoc [ "count", `Int 1; "count", `Int 2 ]) with
   | Error (Mcp_client.Before_tool_call (Mcp_client.Malformed _)) -> ()
   | _ -> Alcotest.fail "a repeated argument selected a header");
  check Alcotest.int "invalid value does not send a call" before (List.length !sent)

let test_state_only_continuation_binds_the_original_call () =
  let post, sent, answer = recording () in
  let calls = ref 0 in
  let first_state = "opaque\nstate=1" in
  answer := (fun body ->
    match method_of body with
    | "server/discover" -> response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|}
    | "tools/list" -> response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","tools":[{"name":"remote","inputSchema":{"type":"object"}}],"ttlMs":0,"cacheScope":"private"}}|}
        (request_id body))
    | "tools/call" ->
      incr calls;
      let result = match !calls with
        | 1 -> `Assoc [ "resultType", `String "input_required"; "requestState", `String first_state ]
        | 2 -> `Assoc [ "resultType", `String "input_required"; "requestState", `String "" ]
        | _ -> `Assoc [ "resultType", `String "complete"; "content", `List [] ] in
      response (Yojson.Safe.to_string (`Assoc
        [ "jsonrpc", `String "2.0"; "id", `Int (request_id body); "result", result ]))
    | _ -> response "{}");
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  let args = `Assoc [ "x", `String "original" ] in
  let first = match Mcp_client.start_tool_with_continuation ~post client ~name:"remote" ~arguments:args with
    | Ok (Mcp_client.Tool_continuation value) -> value
    | Ok (Mcp_client.Tool_completed _) -> Alcotest.fail "incomplete call became complete"
    | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  let second = match Mcp_client.resume_tool_with_state ~post first with
    | Ok (Mcp_client.Tool_continuation value) -> value
    | Ok (Mcp_client.Tool_completed _) -> Alcotest.fail "second incomplete round became complete"
    | Error (Mcp_client.Continuation_failed error) -> Alcotest.fail (Mcp_client.error_to_string error)
    | Error Mcp_client.Continuation_consumed -> Alcotest.fail "fresh continuation was already consumed" in
  let before_reuse = List.length !sent in
  (match Mcp_client.resume_tool_with_state ~post first with
   | Error Mcp_client.Continuation_consumed -> ()
   | Ok _ | Error (Mcp_client.Continuation_failed _) -> Alcotest.fail "a used continuation was reusable");
  check Alcotest.int "reuse sends nothing" before_reuse (List.length !sent);
  (match Mcp_client.resume_tool_with_state ~post second with
   | Ok (Mcp_client.Tool_completed _) -> ()
   | Ok (Mcp_client.Tool_continuation _) | Error _ -> Alcotest.fail "final round failed");
  let requests = sent_bodies sent |> List.filter (fun body -> method_of body = "tools/call") in
  check Alcotest.int "exactly three rounds" 3 (List.length requests);
  let ids = List.map request_id requests in
  check Alcotest.int "every round has its own ID" 3 (List.length (List.sort_uniq Int.compare ids));
  List.iteri (fun index body ->
    let params = Yojson.Safe.from_string body |> Yojson.Safe.Util.member "params" in
    check Alcotest.bool "original tool and arguments are retained" true
      (Yojson.Safe.Util.member "name" params = `String "remote"
       && Yojson.Safe.Util.member "arguments" params = args);
    if index = 0 then
      (match params with
       | `Assoc fields -> check Alcotest.bool "initial request omits state" false (List.mem_assoc "requestState" fields)
       | _ -> Alcotest.fail "request params are not an object");
    let expected = match index with 0 -> `Null | 1 -> `String first_state | _ -> `String "" in
    check Alcotest.bool "opaque state is echoed exactly" true
      (Yojson.Safe.Util.member "requestState" params = expected)) requests

let test_state_only_continuation_rejects_server_input_requests () =
  let post, _, answer = recording () in
  answer := (fun body ->
    match method_of body with
    | "server/discover" -> response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|}
    | "tools/list" -> response
        {|{"jsonrpc":"2.0","id":2,"result":{"resultType":"complete","tools":[{"name":"remote","inputSchema":{"type":"object"}}],"ttlMs":0,"cacheScope":"private"}}|}
    | "tools/call" -> response
        {|{"jsonrpc":"2.0","id":3,"result":{"resultType":"input_required","inputRequests":{"ask":{"method":"elicitation/create","params":{}}},"requestState":"opaque"}}|}
    | _ -> response "{}");
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  match Mcp_client.start_tool_with_continuation ~post client ~name:"remote" ~arguments:(`Assoc []) with
  | Error (Mcp_client.Input_required { input_requests = Some _; _ }) -> ()
  | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "unsupported input request became a state-only continuation"

let test_continuation_rechecks_catalog_and_does_not_replay_lost_response () =
  let sent = ref [] in
  let schema = ref (`Assoc [ "type", `String "object" ]) in
  let calls = ref 0 in
  let post ~url:_ ~headers:_ ~body =
    sent := body :: !sent;
    let id = request_id body in
    match method_of body with
    | "server/discover" -> Ok (response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|})
    | "tools/list" -> Ok (response (Yojson.Safe.to_string (`Assoc
        [ "jsonrpc", `String "2.0"; "id", `Int id; "result", `Assoc
          [ "resultType", `String "complete"; "ttlMs", `Int 0; "cacheScope", `String "private"
          ; "tools", `List [ `Assoc [ "name", `String "remote"; "inputSchema", !schema ] ] ] ])))
    | "tools/call" ->
      incr calls;
      if !calls = 1 then Ok (response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"input_required","requestState":"opaque"}}|} id))
      else Error (Mcp_client.Uncertain "response lost")
    | _ -> Ok (response "{}") in
  let post = bounded post in
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  let continuation = match Mcp_client.start_tool_with_continuation ~post client ~name:"remote" ~arguments:(`Assoc []) with
    | Ok (Mcp_client.Tool_continuation value) -> value
    | Ok (Mcp_client.Tool_completed _) -> Alcotest.fail "expected a continuation"
    | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  schema := `Assoc [ "type", `String "object"; "properties", `Assoc [ "changed", `Assoc [ "type", `String "boolean" ] ] ];
  (match Mcp_client.resume_tool_with_state ~post continuation with
   | Error (Mcp_client.Continuation_failed (Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed)) -> ()
   | Ok _ | Error _ -> Alcotest.fail "changed catalog did not block the continuation");
  check Alcotest.int "catalog drift sends no continuation" 1 !calls;
  schema := `Assoc [ "type", `String "object" ];
  (match Mcp_client.resume_tool_with_state ~post continuation with
   | Error (Mcp_client.Continuation_failed (Mcp_client.Transport _)) -> ()
   | Ok _ | Error _ -> Alcotest.fail "expected a lost post-send response");
  let before_reuse = List.length !sent in
  (match Mcp_client.resume_tool_with_state ~post continuation with
   | Error Mcp_client.Continuation_consumed -> ()
   | Ok _ | Error _ -> Alcotest.fail "lost response permitted a replay");
  check Alcotest.int "post-send retry sent nothing" before_reuse (List.length !sent);
  check Alcotest.int "the continuation was sent only once" 2 !calls

let test_concurrent_continuation_has_one_sender () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 2.0 @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let started, start = Eio.Promise.create () in
  let release, release_sender = Eio.Promise.create () in
  let both_preflight, both_ready = Eio.Promise.create () in
  let release_preflight, release_both = Eio.Promise.create () in
  let first_done, finish_first = Eio.Promise.create () in
  let second_done, finish_second = Eio.Promise.create () in
  let calls = ref 0 and listings = ref 0 in
  let post ~url:_ ~headers:_ ~body =
    let id = request_id body in
    match method_of body with
    | "server/discover" -> Ok (response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|})
    | "tools/list" ->
      incr listings;
      if !listings > 1 then (
        if !listings = 3 then Eio.Promise.resolve both_ready ();
        Eio.Promise.await release_preflight);
      Ok (response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","tools":[{"name":"remote","inputSchema":{"type":"object"}}],"ttlMs":0,"cacheScope":"private"}}|} id))
    | "tools/call" ->
      incr calls;
      if !calls = 1 then Ok (response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"input_required","requestState":"opaque"}}|} id))
      else (
        Eio.Promise.resolve start ();
        Eio.Promise.await release;
        Ok (response (Printf.sprintf
          {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","content":[]}}|} id)))
    | _ -> Ok (response "{}") in
  let post = bounded post in
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  let continuation = match Mcp_client.start_tool_with_continuation ~post client ~name:"remote" ~arguments:(`Assoc []) with
    | Ok (Mcp_client.Tool_continuation value) -> value
    | Ok (Mcp_client.Tool_completed _) -> Alcotest.fail "expected a continuation"
    | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finish_first (Mcp_client.resume_tool_with_state ~post continuation));
  Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finish_second (Mcp_client.resume_tool_with_state ~post continuation));
  Eio.Promise.await both_preflight;
  Eio.Promise.resolve release_both ();
  Eio.Promise.await started;
  let rec await_loser () =
    if Eio.Promise.is_resolved first_done then Eio.Promise.await first_done
    else if Eio.Promise.is_resolved second_done then Eio.Promise.await second_done
    else (Eio.Fiber.yield (); await_loser ()) in
  (match await_loser () with
   | Error Mcp_client.Continuation_consumed -> ()
   | Ok _ | Error _ -> Alcotest.fail "concurrent caller did not lose the claim");
  check Alcotest.int "only one continuation reached the transport" 2 !calls;
  Eio.Promise.resolve release_sender ();
  let first = Eio.Promise.await first_done and second = Eio.Promise.await second_done in
  match first, second with
  | Ok (Mcp_client.Tool_completed _), Error Mcp_client.Continuation_consumed
  | Error Mcp_client.Continuation_consumed, Ok (Mcp_client.Tool_completed _) -> ()
  | _ -> Alcotest.fail "claimed continuation failed"

let test_cancelled_continuation_cannot_be_sent_again () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 2.0 @@ fun () ->
  let started, start = Eio.Promise.create () in
  let hold, _release = Eio.Promise.create () in
  let calls = ref 0 in
  let post ~url:_ ~headers:_ ~body =
    let id = request_id body in
    match method_of body with
    | "server/discover" -> Ok (response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|})
    | "tools/list" -> Ok (response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","tools":[{"name":"remote","inputSchema":{"type":"object"}}],"ttlMs":0,"cacheScope":"private"}}|} id))
    | "tools/call" ->
      incr calls;
      if !calls = 1 then Ok (response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"input_required","requestState":"opaque"}}|} id))
      else (
        Eio.Promise.resolve start ();
        Eio.Promise.await hold;
        Ok (response "{}"))
    | _ -> Ok (response "{}") in
  let post = bounded post in
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  let continuation = match Mcp_client.start_tool_with_continuation ~post client ~name:"remote" ~arguments:(`Assoc []) with
    | Ok (Mcp_client.Tool_continuation value) -> value
    | Ok (Mcp_client.Tool_completed _) -> Alcotest.fail "expected a continuation"
    | Error error -> Alcotest.fail (Mcp_client.error_to_string error) in
  let outcome = Eio.Fiber.first
    (fun () -> ignore (Mcp_client.resume_tool_with_state ~post continuation); `Unexpected_response)
    (fun () -> Eio.Promise.await started; `Cancelled) in
  check Alcotest.bool "the in-flight request was cancelled" true (outcome = `Cancelled);
  (match Mcp_client.resume_tool_with_state ~post continuation with
   | Error Mcp_client.Continuation_consumed -> ()
   | Ok _ | Error _ -> Alcotest.fail "a cancelled send was reusable");
  check Alcotest.int "cancelled continuation was sent once" 2 !calls

let test_modern_results_require_result_type_and_object_tool_schema () =
  let post, _, answer = recording () in
  let valid_list = ref false in
  answer := (fun body ->
    let id = request_id body in
    match method_of body with
    | "server/discover" -> response
        {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|}
    | "tools/list" ->
      let fields = if !valid_list then {|"resultType":"complete",|} else "" in
      response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{%s"tools":[{"name":"valid","inputSchema":{"type":"object"}},{"name":"invalid","inputSchema":{"properties":{}}}],"ttlMs":0,"cacheScope":"private"}}|}
        id fields)
    | "tools/call" -> response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"content":[]}}|} id)
    | _ -> response "{}");
  let client = match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
    | Ok client -> client
    | Error error -> Alcotest.failf "connect: %s" (Mcp_client.error_to_string error) in
  (match Mcp_client.list_tools ~post client with
   | Error (Mcp_client.Malformed _) -> ()
   | Error error -> Alcotest.failf "wrong list error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "modern tools/list accepted absent resultType");
  valid_list := true;
  (match Mcp_client.list_tools ~post client with
   | Ok { Mcp_client.usable = tools; _ } -> check (Alcotest.list str) "only an object-root schema is exposed"
       [ "valid" ] (List.map (fun (tool : Mcp_client.tool) -> tool.name) tools)
   | Error error -> Alcotest.failf "valid list: %s" (Mcp_client.error_to_string error));
  (match Mcp_client.call_tool ~post client ~name:"valid" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Malformed _) -> ()
   | Error error -> Alcotest.failf "wrong call error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "modern tools/call accepted absent resultType")

let test_tool_contract_ambiguity () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun body ->
    response (Printf.sprintf
      {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[
        {"name":"a","inputSchema":{},"inputSchema":{"type":"object"}},
        {"name":"b","annotations":{"readOnlyHint":true},"annotations":{}},
        {"name":"c","annotations":{"readOnlyHint":true,"readOnlyHint":false}},
        {"name":"d","inputSchema":{"properties":{"x":{"type":"integer","type":"integer"}}}},
        {"name":"e","inputSchema":{"default":[{"v":1,"v":2}]}},
        {"name":"f","inputSchema":{"minimum":1e999}},
        {"name":"g","outputSchema":{"items":{"type":"string","type":"integer"}}},
        {"name":"null","inputSchema":null},
        {"name":"array","inputSchema":[]},
        {"name":"string","inputSchema":{"type":"string"}},
        {"name":"empty","inputSchema":{}},
        {"name":"object","inputSchema":{"type":["object"]}},
        {"name":"mixed","inputSchema":{"type":["object","null"]}},
        {"name":"no-types","inputSchema":{"type":[]}},
        {"name":"usable","annotations":{"readOnlyHint":false}},
        {"name":"omitted"}
      ]}}|} (request_id body)));
  match Mcp_client.list_tools ~post client with
  | Ok { Mcp_client.usable = tools; _ } ->
    check (Alcotest.list (Alcotest.pair str (Alcotest.option Alcotest.bool)))
      "only unambiguous declarations survive in wire order"
      [ "empty", None; "object", None; "usable", Some false; "omitted", None ]
      (List.map (fun (tool:Mcp_client.tool) -> tool.name,tool.read_only) tools)
  | Error e -> Alcotest.fail (Mcp_client.error_to_string e)

let test_invalid_legacy_root_is_unavailable () =
  let post, sent, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun body ->
    match method_of body with
    | "tools/list" ->
      response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"bad","inputSchema":null}]}}|}
        (request_id body))
    | "tools/call" ->
      response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"content":[]}}|} (request_id body))
    | _ -> Alcotest.fail "unexpected method");
  let catalog_authority = Mcp_client.Bound (Some {input_schema=`Null; read_only=None}) in
  (match Mcp_client.call_tool ~post ~catalog_authority client ~name:"bad" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog) -> ()
   | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "explicit null was bound to a remote tool");
  check Alcotest.bool "missing catalog entry never sent"
    false (List.exists (fun request -> method_of request = "tools/call") (sent_bodies sent))

let test_schema_identity () =
  let post, sent, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun body ->
    let id = request_id body in
    match method_of body with
    | "tools/list" ->
      response (Printf.sprintf
        {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"numbers","inputSchema":{"enum":[1,2],"minimum":9007199254740993,"properties":{"k":{"type":"string"}}}}]}}|} id)
    | "tools/call" ->
      response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"content":[]}}|} id)
    | _ -> Alcotest.fail "unexpected method");
  let invoke raw =
    let input_schema = Yojson.Safe.from_string raw in
    let catalog_authority = Mcp_client.Bound (Some {input_schema;read_only=None}) in
    Mcp_client.call_tool ~post ~catalog_authority client ~name:"numbers" ~arguments:(`Assoc [])
  in
  check Alcotest.bool "object order and equivalent safe integers" true
    (Result.is_ok (invoke {|{"properties":{"k":{"type":"string"}},"enum":[1.0,2],"minimum":9007199254740993}|}));
  let before = List.length !sent in
  List.iter (fun raw ->
      match invoke raw with
      | Error (Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed) -> ()
      | _ -> Alcotest.fail "a changed or duplicate schema matched")
    [ {|{"enum":[2,1],"minimum":9007199254740993,"properties":{"k":{"type":"string"}}}|}
    ; {|{"enum":[1,2],"minimum":9007199254740992.0,"properties":{"k":{"type":"string"}}}|}
    ; {|{"enum":[1,2],"minimum":9007199254740993,"properties":{"k":{"type":"string","type":"string"}}}|} ];
  check Alcotest.int "no invocation on mismatch" before (List.length !sent)

let test_legacy_bound_call_checks_the_live_catalog () =
  let post, sent, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun body ->
    match method_of body with
    | "tools/list" -> response
        {|{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"remote","inputSchema":{"type":"object","properties":{"key":{"type":"string"}}},"annotations":{"readOnlyHint":true}}]}}|}
    | "tools/call" -> response
        {|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"ok"}]}}|}
    | _ -> response "{}");
  (match Mcp_client.call_tool ~post ~catalog_authority:(Mcp_client.Bound None)
           client ~name:"remote" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call (Mcp_client.Malformed _)) -> ()
   | Error error -> Alcotest.failf "wrong missing-binding error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "legacy call accepted an approval without a schema");
  let changed = Mcp_client.Bound (Some { Mcp_client.input_schema = `Assoc []; read_only = Some true }) in
  (match Mcp_client.call_tool ~post ~catalog_authority:changed client ~name:"remote" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed) -> ()
   | Error error -> Alcotest.failf "wrong changed-schema error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "legacy call accepted changed authority");
  check (Alcotest.list str) "changed schema sends a list but no tool call"
    [ "server/discover"; "initialize"; "notifications/initialized"; "tools/list" ]
    (List.map method_of (sent_bodies sent));
  let schema = Yojson.Safe.from_string
      {|{"properties":{"key":{"type":"string"}},"type":"object"}|} in
  let binding = Mcp_client.Bound (Some { Mcp_client.input_schema = schema; read_only = Some true }) in
  (match Mcp_client.call_tool ~post ~catalog_authority:binding client ~name:"remote" ~arguments:(`Assoc []) with
   | Ok _ -> ()
   | Error error -> Alcotest.failf "matching legacy authority failed: %s" (Mcp_client.error_to_string error));
  check (Alcotest.list str) "matching authority sends the call once"
    [ "server/discover"; "initialize"; "notifications/initialized"; "tools/list"; "tools/call" ]
    (List.map method_of (sent_bodies sent));
  (match Mcp_client.call_tool ~post ~catalog_authority:binding client ~name:"removed" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog) -> ()
   | Error error -> Alcotest.failf "wrong absent-tool error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "legacy bound call accepted a tool absent from the catalog");
  check (Alcotest.list str) "absent tool sends no tool call"
    [ "server/discover"; "initialize"; "notifications/initialized"; "tools/list"; "tools/call" ]
    (List.map method_of (sent_bodies sent))

let test_all_tool_pages_are_read_with_opaque_cursors () =
  let post, sent, answer = recording () in
  let client = connect_or_fail post answer in
  let count = ref 0 in
  answer := (fun body ->
      incr count;
      if !count = 1 then
        response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"first"}],"nextCursor":""}}|} (request_id body))
      else
        response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"second"}]}}|} (request_id body)));
  (match Mcp_client.list_tools ~post client with
   | Ok { Mcp_client.usable = tools; _ } ->
     check (Alcotest.list str) "both pages" ["first"; "second"]
       (List.map (fun (tool : Mcp_client.tool) -> tool.name) tools)
   | Error error -> Alcotest.failf "pages failed: %s" (Mcp_client.error_to_string error));
  let last = List.hd !sent |> fun (_, _, body) -> Yojson.Safe.from_string body in
  let open Yojson.Safe.Util in
  check str "empty cursor sent unchanged" "" (last |> member "params" |> member "cursor" |> to_string)

let test_input_required_is_not_reported_as_success () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun _ -> response
      {|{"jsonrpc":"2.0","id":3,"result":{"resultType":"input_required","inputRequests":{"ask":{"method":"elicitation/create","params":{}}},"requestState":"opaque"}}|});
  match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
  | Error (Mcp_client.Input_required { input_requests = Some (`Assoc _); request_state = Some state }) ->
      check str "opaque request state preserved" "opaque" state
  | Error error -> Alcotest.failf "wrong error: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "an incomplete operation was reported as successful"

let test_repeated_cursor_is_still_opaque () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  let count = ref 0 in
  answer := (fun body ->
      incr count;
      if !count < 3 then
        response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[],"nextCursor":"same"}}|} (request_id body))
      else response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"last"}]}}|} (request_id body)));
  match Mcp_client.list_tools ~post client with
  | Ok { Mcp_client.usable = [ tool ]; _ } -> check str "later page was read" "last" tool.name
  | Ok _ -> Alcotest.fail "the last page was not returned"
  | Error error -> Alcotest.failf "cursor was interpreted: %s" (Mcp_client.error_to_string error)

let test_a_listing_that_never_ends_is_refused () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 2.0 @@ fun () ->
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  let post = { post with deadline_s = 0.02 } in
  let count = ref 0 in
  answer := (fun body ->
      Eio.Fiber.yield ();
      incr count;
      response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[],"nextCursor":"page-%d"}}|} (request_id body) !count));
  (match Mcp_client.list_tools ~post client with
   | Error (Mcp_client.Transport _) -> ()
   | Error error -> Alcotest.failf "wrong error: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "an endless listing was read to its end");
  check Alcotest.bool "the enumeration reached the sender" true (!count > 0)

let test_more_than_a_thousand_catalog_pages_are_allowed () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  let count = ref 0 in
  answer := (fun body ->
      incr count;
      let result =
        if !count <= 1000 then {|"tools":[],"nextCursor":"same"|}
        else {|"tools":[{"name":"last"}]|}
      in
      response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{%s}}|}
          (request_id body) result));
  (match Mcp_client.list_tools ~post client with
   | Ok { Mcp_client.usable = [ tool ]; _ } -> check str "the final page is retained" "last" tool.name
   | Ok _ -> Alcotest.fail "missing final tool"
   | Error error -> Alcotest.fail (Mcp_client.error_to_string error));
  check Alcotest.int "all pages were read" 1001 !count

let connect_modern_or_fail post answer =
  answer := (fun _ -> response
      {|{"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"}}|});
  match Mcp_client.connect ~post ~url:"https://mcp.example.com" ~access_token:"token" () with
  | Ok client -> client
  | Error error -> Alcotest.fail (Mcp_client.error_to_string error)

let test_expired_catalog_is_not_cached_or_sent_as_a_tool () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 2.0 @@ fun () ->
  let post, sent, answer = recording () in
  let client = connect_modern_or_fail post answer in
  answer := (fun body ->
      Eio.Fiber.yield ();
      response (Printf.sprintf
          {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","tools":[{"name":"partial","inputSchema":{"type":"object"}}],"nextCursor":"same","ttlMs":0,"cacheScope":"private"}}|}
          (request_id body)));
  (match Mcp_client.call_tool ~post:{ post with deadline_s = 0.02 }
           client ~name:"partial" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call (Mcp_client.Transport _)) -> ()
   | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "partial catalog authorized a call");
  check Alcotest.bool "expired partial listing is not cached" true
    (Option.is_none (Mcp_client.cached_tools client));
  let before = List.length !sent in
  answer := (fun body -> response (Printf.sprintf
      {|{"jsonrpc":"2.0","id":%d,"result":{"resultType":"complete","tools":[],"ttlMs":0,"cacheScope":"private"}}|}
      (request_id body)));
  (match Mcp_client.call_tool ~post client ~name:"partial" ~arguments:(`Assoc []) with
   | Error (Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog) -> ()
   | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "a partial tool was cached");
  check Alcotest.bool "completed empty catalog is cached" true
    (Mcp_client.cached_tools client = Some { Mcp_client.usable = []; refused = [] });
  check Alcotest.int "a new operation rediscovers the catalog" (before + 1) (List.length !sent);
  check Alcotest.bool "no tool request was sent" true
    (List.for_all (fun (_, _, body) -> method_of body <> "tools/call") !sent)

let test_continuation_does_not_renew_the_deadline () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 2.0 @@ fun () ->
  let post, sent, answer = recording () in
  let client = connect_modern_or_fail post answer in
  let first_deadline = ref None in
  let post =
    { Mcp_client.deadline_s = 0.2
    ; send = (fun ~deadline ~url ~headers ~body ->
        if method_of body = "tools/call" then first_deadline := Some deadline;
        post.send ~deadline ~url ~headers ~body)
    }
  in
  answer := (fun body ->
      let result =
        if method_of body = "tools/list" then
          {|"resultType":"complete","tools":[{"name":"remote","inputSchema":{"type":"object"}}],"ttlMs":0,"cacheScope":"private"|}
        else {|"resultType":"input_required","requestState":"opaque"|}
      in
      response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{%s}}|}
          (request_id body) result));
  let continuation =
    match Mcp_client.start_tool_with_continuation ~post client ~name:"remote" ~arguments:(`Assoc []) with
    | Ok (Mcp_client.Tool_continuation value) -> value
    | Ok (Mcp_client.Tool_completed _) -> Alcotest.fail "expected a continuation"
    | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
  in
  let deadline = match !first_deadline with
    | Some deadline -> deadline
    | None -> Alcotest.fail "no initial tool request"
  in
  Eio.Time.sleep (Eio.Stdenv.clock env) (Monotonic_deadline.remaining_seconds deadline +. 0.001);
  let before = List.length !sent in
  (match Mcp_client.resume_tool_with_state ~post:{ post with deadline_s = 60. } continuation with
   | Error (Mcp_client.Continuation_failed (Mcp_client.Before_tool_call (Mcp_client.Transport _))) -> ()
   | Error _ | Ok _ -> Alcotest.fail "resuming renewed the original deadline");
  check Alcotest.int "expiry sends neither catalog nor tool" before (List.length !sent)

let test_structured_only_tool_result_is_preserved () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun _ -> response
      {|{"jsonrpc":"2.0","id":3,"result":{"resultType":"complete","structuredContent":[1,"two"]}}|});
  match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
  | Ok result ->
      check (Alcotest.option Alcotest.string) "the exact value is retained"
        (Some {|[1,"two"]|})
        (Option.map Yojson.Safe.to_string result.structured_content)
  | Error error -> Alcotest.failf "call failed: %s" (Mcp_client.error_to_string error)

let test_client_name_flows_to_legacy_and_modern_client_info () =
  let extract_info ~modern body =
    let open Yojson.Safe.Util in
    let params = Yojson.Safe.from_string body |> member "params" in
    if modern then params |> member "_meta" |> member "io.modelcontextprotocol/clientInfo"
    else params |> member "clientInfo"
  in
  let extract_field ~modern field body =
    let open Yojson.Safe.Util in
    extract_info ~modern body |> member field |> to_string
  in
  (* Default client_name/client_title ("MASC") reach both server/discover _meta and legacy initialize. *)
  let post, sent, answer = recording () in
  let _ = connect_or_fail post answer in
  (match sent_bodies sent with
   | discover_body :: init_body :: _ ->
     check str "modern probe defaults to MASC" Mcp_client.default_client_name
       (extract_field ~modern:true "name" discover_body);
     check str "modern probe title defaults to MASC" Mcp_client.default_client_title
       (extract_field ~modern:true "title" discover_body);
     check str "legacy initialize defaults to MASC" Mcp_client.default_client_name
       (extract_field ~modern:false "name" init_body);
     check str "legacy initialize title defaults to MASC" Mcp_client.default_client_title
       (extract_field ~modern:false "title" init_body);
     check (Alcotest.option str) "default connect omits User-Agent header" None
       (header_of sent "User-Agent")
   | _ -> Alcotest.fail "expected server/discover and initialize requests");
  (* Custom ~client_name, ~client_title, and ~user_agent flow through every request in both eras. *)
  let post, sent, answer = recording () in
  (answer :=
     fun body ->
       if String.equal (method_of body) "initialize"
       then response (initialize_answer supported_version)
       else response "{}");
  (match
     Mcp_client.connect ~client_name:"MASC Custom" ~client_title:"MASC Display"
       ~user_agent:"masc-custom/1.0" ~post
       ~url:"https://mcp.example.com/v1/mcp" ~access_token:"the-token" ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.failf "connect with custom client_name failed: %s" (Mcp_client.error_to_string err));
  (match sent_bodies sent with
   | discover_body :: init_body :: _ ->
     check str "modern probe carries custom client_name" "MASC Custom"
       (extract_field ~modern:true "name" discover_body);
     check str "modern probe carries custom client_title" "MASC Display"
       (extract_field ~modern:true "title" discover_body);
     check str "legacy initialize carries custom client_name" "MASC Custom"
       (extract_field ~modern:false "name" init_body);
     check str "legacy initialize carries custom client_title" "MASC Display"
       (extract_field ~modern:false "title" init_body);
     check (Alcotest.list (Alcotest.option str))
       "custom User-Agent sent on every connect request"
       [ Some "masc-custom/1.0"; Some "masc-custom/1.0"; Some "masc-custom/1.0" ]
       (List.rev_map (fun (_, headers, _) -> List.assoc_opt "User-Agent" headers) !sent)
   | _ -> Alcotest.fail "expected server/discover and initialize requests");
  (* connect_authorized_by_transport normalizes blank name/title/user_agent cleanly. *)
  let post, sent, answer = recording () in
  (answer :=
     fun body ->
       if String.equal (method_of body) "initialize"
       then response (initialize_answer supported_version)
       else response "{}");
  (match
     Mcp_client.connect_authorized_by_transport ~client_name:"   " ~client_title:"\t "
       ~user_agent:"   " ~post ~url:"https://mcp.example.com/v1/mcp" ()
   with
   | Ok _ -> ()
   | Error err ->
     Alcotest.failf "connect_authorized_by_transport with blank overrides failed: %s"
       (Mcp_client.error_to_string err));
  (match sent_bodies sent with
   | discover_body :: init_body :: _ ->
     check str "blank client_name falls back to default" Mcp_client.default_client_name
       (extract_field ~modern:true "name" discover_body);
     check str "blank client_title falls back to default" Mcp_client.default_client_title
       (extract_field ~modern:false "title" init_body);
     check (Alcotest.list (Alcotest.option str))
       "blank User-Agent is omitted on every request"
       [ None; None; None ]
       (List.rev_map (fun (_, headers, _) -> List.assoc_opt "User-Agent" headers) !sent)
   | _ -> Alcotest.fail "expected server/discover and initialize requests");
  (* discover_changes also forwards ~client_name, ~client_title, and ~user_agent. *)
  let seen_discover = ref None in
  let discover_post =
    bounded (fun ~url:_ ~headers ~body ->
      seen_discover :=
        Some
          ( extract_field ~modern:true "name" body
          , extract_field ~modern:true "title" body
          , List.assoc_opt "User-Agent" headers );
      Ok (response {|{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"not found"}}|}))
  in
  (match
     Mcp_client.discover_changes ~client_name:"MASC Watch" ~client_title:"MASC Watcher"
       ~user_agent:"masc-watch/1.0" ~post:discover_post
       ~url:"https://mcp.example.com/v1/mcp" ~access_token:"the-token" ()
   with
   | Ok None ->
     check (Alcotest.option (Alcotest.triple str str (Alcotest.option str)))
       "discover_changes carries custom client_name, title, and User-Agent"
       (Some ("MASC Watch", "MASC Watcher", Some "masc-watch/1.0")) !seen_discover
   | Ok (Some _) -> Alcotest.fail "expected legacy fallback None"
   | Error err -> Alcotest.failf "discover_changes failed: %s" (Mcp_client.error_to_string err))

let test_text_and_structured_content_stay_in_their_own_fields () =
  let post, _, answer = recording () in
  let client = connect_or_fail post answer in
  answer := (fun _ -> response
      {|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"Found users"}],"structuredContent":[{"id":1}]}}|});
  match Mcp_client.call_tool ~post client ~name:"x" ~arguments:(`Assoc []) with
  | Ok result ->
      check str "the text is the text blocks alone" "Found users" result.text;
      check (Alcotest.option Alcotest.string) "the structured value is beside it"
        (Some {|[{"id":1}]|})
        (Option.map Yojson.Safe.to_string result.structured_content)
  | Error error -> Alcotest.failf "call failed: %s" (Mcp_client.error_to_string error)

let () =
  Alcotest.run "mcp_client"
    [ Mcp_client_input_cases.cases;
      Mcp_client_listen_cases.cases;
      ( "handshake",
        [ Alcotest.test_case "initialize then initialized" `Quick
            test_the_handshake_is_initialize_then_initialized;
          Alcotest.test_case "client_name flows to legacy and modern clientInfo" `Quick
            test_client_name_flows_to_legacy_and_modern_client_info;
          Alcotest.test_case "the token travels as a bearer" `Quick
            test_the_token_travels_as_a_bearer;
          Alcotest.test_case "a long refusal body is cut at a character" `Quick
            test_a_long_refusal_body_is_cut_at_a_character;
          Alcotest.test_case "a short server text is kept as sent" `Quick
            test_a_short_text_is_kept_as_sent;
          Alcotest.test_case "a long JSON-RPC error in a 400 keeps its code" `Quick
            test_a_long_rpc_error_keeps_its_code;
          Alcotest.test_case "an anonymous session sends no authorization" `Quick
            test_an_anonymous_session_sends_no_authorization;
          Alcotest.test_case "both answer shapes are accepted" `Quick
            test_both_answer_shapes_are_accepted;
          Alcotest.test_case "a minted session is carried" `Quick
            test_a_minted_session_is_carried;
          Alcotest.test_case "no session is not a failure" `Quick
            test_no_session_is_not_a_failure;
          Alcotest.test_case "the version kept is the one the server named"
            `Quick test_the_version_kept_is_the_one_the_server_named;
          Alcotest.test_case "a version this build does not speak is refused"
            `Quick test_a_version_this_build_does_not_speak_is_refused;
          Alcotest.test_case "a server naming 2024-11-05 is spoken to in it"
            `Quick test_a_server_that_names_the_first_revision_is_spoken_to_in_it;
          Alcotest.test_case "a refused token carries where to get one" `Quick
            test_a_refused_token_carries_where_to_get_one;
          Alcotest.test_case "a pointer inside another parameter is not one" `Quick
            test_a_pointer_inside_another_parameter_is_not_one;
          Alcotest.test_case "forbidden is not a refreshable 401" `Quick
            test_forbidden_is_not_a_refreshable_401;
          Alcotest.test_case "modern discovery and request headers" `Quick
            test_modern_discovery_and_request_headers;
          Alcotest.test_case "conflicting discovery fields" `Quick test_conflicting_discovery_fields;
          Alcotest.test_case "conflicting initialization version" `Quick test_conflicting_initialize_version;
          Alcotest.test_case "conflicting version refusal" `Quick test_conflicting_version_refusal;
          Alcotest.test_case "discovery replies must agree" `Quick test_discovery_reply_conflicts;
          Alcotest.test_case "version error before request id" `Quick test_version_error_before_the_request_id;
          Alcotest.test_case "modern header error does not fall back" `Quick
            test_modern_header_error_does_not_fall_back;
          Alcotest.test_case "unsupported modern version selects legacy" `Quick
            test_unsupported_modern_version_falls_back_to_advertised_legacy;
          Alcotest.test_case "a refusal naming only 2024-11-05 falls back" `Quick
            test_a_refusal_naming_only_2024_11_05_falls_back_to_initialize;
          Alcotest.test_case "response id must match" `Quick
            test_response_id_must_match_the_request;
          Alcotest.test_case "timed-out call id is not reused" `Quick
            test_timed_out_call_id_is_not_reused;
          Alcotest.test_case "conflicting declarations across pages" `Quick test_ambiguous_tool_names;
          Alcotest.test_case "remote output schema and model-visible app reference" `Quick
            test_remote_output_contract;
          Alcotest.test_case "modern schema headers and invalid tools" `Quick
            test_modern_schema_headers_and_invalid_tools;
          Alcotest.test_case "modern result type and object schema" `Quick
            test_modern_results_require_result_type_and_object_tool_schema;
          Alcotest.test_case "state-only continuation keeps the original call" `Quick
            test_state_only_continuation_binds_the_original_call;
          Alcotest.test_case "state-only continuation refuses input requests" `Quick
            test_state_only_continuation_rejects_server_input_requests;
          Alcotest.test_case "continuation checks catalog and never replays lost response" `Quick
            test_continuation_rechecks_catalog_and_does_not_replay_lost_response;
          Alcotest.test_case "concurrent continuation has one sender" `Quick
            test_concurrent_continuation_has_one_sender;
          Alcotest.test_case "cancelled continuation cannot be resent" `Quick
            test_cancelled_continuation_cannot_be_sent_again;
          Alcotest.test_case "unambiguous tool declarations" `Quick test_tool_contract_ambiguity;
          Alcotest.test_case "legacy null input is not a binding" `Quick
            test_invalid_legacy_root_is_unavailable;
          Alcotest.test_case "object, array and number identity" `Quick test_schema_identity;
          Alcotest.test_case "legacy bound calls check live catalog" `Quick
            test_legacy_bound_call_checks_the_live_catalog;
        ] );
      ( "tools",
        [ Alcotest.test_case "tools come back with their schemas" `Quick
            test_tools_come_back_with_their_schemas;
          Alcotest.test_case "tool lists and answers are read on the pool" `Quick
            test_answers_are_read_on_the_pool;
          Alcotest.test_case "a cancelled caller gets the answer that came" `Quick
            test_a_cancelled_caller_gets_the_answer_that_came;
          Alcotest.test_case "all tool pages and opaque cursors" `Quick
            test_all_tool_pages_are_read_with_opaque_cursors;
          Alcotest.test_case "repeated cursor remains opaque" `Quick
            test_repeated_cursor_is_still_opaque;
          Alcotest.test_case "a listing that never ends is refused" `Quick
            test_a_listing_that_never_ends_is_refused;
          Alcotest.test_case "catalogs may exceed a thousand pages" `Quick
            test_more_than_a_thousand_catalog_pages_are_allowed;
          Alcotest.test_case "expired catalog cannot authorize or poison cache" `Quick
            test_expired_catalog_is_not_cached_or_sent_as_a_tool;
          Alcotest.test_case "continuation keeps the original deadline" `Quick
            test_continuation_does_not_renew_the_deadline;
          Alcotest.test_case "an event stream answer is read" `Quick
            test_an_event_stream_answer_is_read;
          Alcotest.test_case "EOF before reply dispatch" `Quick
            test_an_unterminated_reply_is_not_settled;
          Alcotest.test_case "a stream ignores what came before the answer"
            `Quick test_a_stream_ignores_what_came_before_the_answer;
          Alcotest.test_case "a payload split across data lines is joined"
            `Quick test_a_payload_split_across_data_lines_is_joined;
          Alcotest.test_case "a failed tool is not a failed call" `Quick
            test_a_failed_tool_is_not_a_failed_call;
          Alcotest.test_case "a refused call is an error" `Quick
            test_a_refused_call_is_an_error;
          Alcotest.test_case "ambiguous RPC error is rejected" `Quick
            test_ambiguous_rpc_error_is_not_a_pre_effect_refusal;
          Alcotest.test_case "a block that is not text is named" `Quick
            test_a_block_that_is_not_text_is_named;
          Alcotest.test_case "malformed error flag is not success" `Quick
            test_malformed_error_flag_is_not_success;
          Alcotest.test_case "input required is not success" `Quick
            test_input_required_is_not_reported_as_success;
          Alcotest.test_case "structured-only result is retained" `Quick
            test_structured_only_tool_result_is_preserved;
          Alcotest.test_case "text and structured content stay in their own fields" `Quick
            test_text_and_structured_content_stay_in_their_own_fields;
        ] );
    ]
