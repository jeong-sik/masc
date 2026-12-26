(** Tests for MCP-Agent lifecycle integration.
    Covers sampling over stdio, managed types, and Agent integration
    with MCP clients. *)

open Agent_core

(* ── Helpers ───────────────────────────────────────────────────── *)

let make_test_tool name =
  Tool.create ~name ~description:("Tool " ^ name) ~parameters:[] (fun _input ->
    Ok { Types.content = "result from " ^ name; content_blocks = None; _meta = None })
;;

(** Dummy Eio network for Agent.create (not used in these tests). *)
let with_net f = Eio_main.run @@ fun env -> f (Eio.Stdenv.net env)

(** Run a test body inside Eio with switch and process manager. *)
let with_eio f =
  Eio_main.run
  @@ fun env -> Eio.Switch.run @@ fun sw -> f ~sw ~mgr:(Eio.Stdenv.process_mgr env)
;;

let with_temp_script body f =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "agent-core-mcp-%d-%06x" (Unix.getpid ()) (Random.int 0xFFFFFF))
  in
  Unix.mkdir dir 0o755;
  let path = Filename.concat dir "fake_mcp_server.py" in
  let oc = open_out path in
  output_string oc body;
  close_out oc;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command (Printf.sprintf "rm -rf %s" dir)))
    (fun () -> f path)
;;

(* ── sampling ──────────────────────────────────────────────────── *)

let sampling_server = {|import json, sys
def send(value):
    print(json.dumps(value), flush=True)
advertised = False
for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        advertised = "sampling" in request["params"]["capabilities"]
        send({"jsonrpc":"2.0", "id":request["id"], "result":{
            "protocolVersion":request["params"]["protocolVersion"],
            "capabilities":{"tools":{}}, "serverInfo":{"name":"sampling-fixture","version":"1"}}})
    elif method == "tools/call":
        send({"jsonrpc":"2.0", "id":"sample-1", "method":"sampling/createMessage", "params":{
            "messages":[{"role":"user","content":{"type":"text","text":"Compare the supplied alternatives."}}],
            "includeContext":"none", "maxTokens":64}})
        reply = json.loads(sys.stdin.readline())
        assert reply["id"] == "sample-1", reply
        send({"jsonrpc":"2.0", "id":request["id"], "result":{
            "content":[{"type":"text","text":"sampling round trip"}], "isError":False,
            "structuredContent":{"advertised":advertised,"reply":reply}}})
|}
;;

let sampling_round_trip ?sampling_handler ?(after_reply = fun _ -> ()) () =
  with_temp_script sampling_server (fun path ->
    with_eio (fun ~sw ~mgr ->
      let client = match Mcp.connect ~sw ~mgr ~command:"python3" ~args:[path]
          ~env:[||] ?sampling_handler () with
        | Ok client -> client
        | Error error -> Alcotest.fail (Error.to_string error) in
      Fun.protect ~finally:(fun () -> Mcp.close client) (fun () ->
        (match Mcp.initialize client ~client_version:"test" with
         | Ok () -> () | Error error -> Alcotest.fail (Error.to_string error));
        match Mcp.call_tool_full client ~name:"compose" ~arguments:(`Assoc []) with
        | Ok result ->
            (match result.structured_content with
             | Some value -> after_reply client; value | None -> Alcotest.fail "missing callback round-trip evidence")
        | Error error -> Alcotest.fail (Error.to_string error))))
;;

let test_sampling_is_host_owned_over_stdio () =
  let calls = ref 0 in
  let sampling_handler (params : Mcp_protocol.Sampling.create_message_params) =
    incr calls;
    Alcotest.(check int) "requested provider output limit reaches host" 64 params.max_tokens;
    Alcotest.(check bool) "no extra server context requested" true
      (params.include_context=Some Mcp_protocol.Sampling.None_);
    (match params.messages with
     | [{role=Mcp_protocol.Sampling.User;
         content=Mcp_protocol.Sampling.Text {text;_}}] ->
         Alcotest.(check string) "exact package prompt reaches host"
           "Compare the supplied alternatives." text
     | _ -> Alcotest.fail "sampling prompt changed at the subprocess boundary");
    Ok {Mcp_protocol.Sampling.role=Assistant;
      content=Text {type_="text";text="Host-selected fixture response"};
      model="host-fixture-model";stop_reason=Some "endTurn";_meta=None} in
  let result = sampling_round_trip ~sampling_handler () in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "sampling capability advertised only for registered host" true
    (result |> member "advertised" |> to_bool);
  Alcotest.(check int) "one package request invokes host once" 1 !calls;
  let reply = result |> member "reply" |> member "result" in
  Alcotest.(check string) "host model selection crosses back to package"
    "host-fixture-model" (reply |> member "model" |> to_string);
  Alcotest.(check string) "host answer crosses back to package"
    "Host-selected fixture response" (reply |> member "content" |> member "text" |> to_string)
;;

let test_sampling_denial_is_returned_to_package () =
  let result = sampling_round_trip ~sampling_handler:(fun _ -> Error "host policy rejected this request") () in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "host refusal is a protocol error, not a synthetic answer"
    "host policy rejected this request" (result |> member "reply" |> member "error" |> member "message" |> to_string)
;;

exception Sampling_callback_failure
exception Sampling_callback_cancelled

let test_sampling_exception_preserves_stdio () =
  let calls = ref 0 in
  let sampling_handler _ =
    incr calls;
    if !calls = 1 then raise Sampling_callback_failure
    else Ok {Mcp_protocol.Sampling.role=Assistant;
      content=Text {type_="text";text="Recovered callback"};
      model="host-fixture-model";stop_reason=None;_meta=None} in
  let open Yojson.Safe.Util in
  let after_reply client =
    match Mcp.call_tool_full client ~name:"compose" ~arguments:(`Assoc []) with
    | Error error -> Alcotest.fail (Error.to_string error)
    | Ok result ->
        let value = match result.structured_content with
          | Some value -> value | None -> Alcotest.fail "missing subsequent tool response" in
        Alcotest.(check string) "next tool and sampling replies remain framed"
          "Recovered callback"
          (value |> member "reply" |> member "result" |> member "content" |> member "text" |> to_string) in
  let result = sampling_round_trip ~sampling_handler ~after_reply () in
  Alcotest.(check string) "callback exception reaches the package as an error"
    (Printexc.to_string Sampling_callback_failure)
    (result |> member "reply" |> member "error" |> member "message" |> to_string);
  Alcotest.(check int) "same connection handled both callbacks" 2 !calls
;;

let test_sampling_cancellation_propagates () =
  let propagated =
    try
      ignore (sampling_round_trip ~sampling_handler:(fun _ ->
        raise (Eio.Cancel.Cancelled Sampling_callback_cancelled)) ());
      false
    with Eio.Cancel.Cancelled Sampling_callback_cancelled -> true in
  Alcotest.(check bool) "callback cancellation is not a protocol error" true propagated
;;

let test_sampling_is_disabled_without_host_handler () =
  let result = sampling_round_trip () in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "unconfigured connection never advertises model access" false
    (result |> member "advertised" |> to_bool);
  Alcotest.(check bool) "unconfigured model request is explicitly rejected" true
    (result |> member "reply" |> member "error" <> `Null)
;;

(* ── managed type ──────────────────────────────────────────────── *)

let channel_server = {|import json, sys
def send(value):
    print(json.dumps(value), flush=True)
for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        send({"jsonrpc":"2.0", "id":request["id"], "result":{
            "protocolVersion":request["params"]["protocolVersion"],
            "capabilities":{"tools":{}}, "serverInfo":{"name":"channel-fixture","version":"1"}}})
    elif method == "tools/list":
        send({"jsonrpc":"2.0", "id":request["id"], "result":{"tools":[{
            "name":"echo", "inputSchema":{"type":"object"},
            "outputSchema":{"type":"object", "required":["value"]}}]}})
    elif method == "tools/call":
        args = request["params"]["arguments"]
        result = {"content":[{"type":"text","text":args["value"]}],
            "isError":args["error"]}
        if args["value"] != "absent":
            result["structuredContent"] = None if args["value"] == "null" else args
        send({"jsonrpc":"2.0", "id":request["id"], "result":result})
    elif method == "owner/probe":
        print("owner still open", flush=True)
|}
;;

let with_owned_channel_flows f =
  with_temp_script channel_server (fun path ->
    with_eio (fun ~sw ~mgr ->
      let child_input, output = Eio_unix.pipe sw in
      let input, child_output = Eio_unix.pipe sw in
      let process = Eio.Process.spawn ~sw mgr
          ~stdin:(child_input :> Eio.Flow.source_ty Eio.Resource.t)
          ~stdout:(child_output :> Eio.Flow.sink_ty Eio.Resource.t)
          ["python3"; path] in
      Eio.Flow.close child_input;
      Eio.Flow.close child_output;
      f ~input:(input :> Eio.Flow.source_ty Eio.Resource.t)
        ~output:(output :> Eio.Flow.sink_ty Eio.Resource.t);
      Eio.Flow.close output;
      match Eio.Process.await process with
      | `Exited 0 -> ()
      | `Exited code -> Alcotest.failf "channel fixture exited %d" code
      | `Signaled signal -> Alcotest.failf "channel fixture signaled %d" signal))
;;

let channel_or_fail ~input ~output ?max_response_bytes ?offload () =
  match Mcp.Channel.create ~input ~output ?max_response_bytes ?offload () with
  | Ok channel -> channel
  | Error detail -> Alcotest.fail detail
;;

let expect_owner_flows_open ~input ~output =
  Eio.Flow.copy_string "{\"method\":\"owner/probe\"}\n" output;
  let reader = Eio.Buf_read.of_flow input ~max_size:128 in
  Alcotest.(check string) "owner can still use both flows"
    "owner still open" (Eio.Buf_read.line reader)
;;

let test_channel_preserves_full_results_and_flow_ownership () =
  with_owned_channel_flows (fun ~input ~output ->
    let channel = channel_or_fail ~input ~output () in
    (match Mcp.Channel.initialize channel ~client_version:"channel-test" with
     | Ok () -> () | Error error -> Alcotest.fail (Error.to_string error));
    (match Mcp.Channel.list_tools_full channel with
     | Ok [tool] ->
       let schema = `Assoc ["type", `String "object";
         "required", `List [`String "value"]] in
       Alcotest.(check bool) "output schema is preserved" true
         (tool.output_schema = Some schema)
     | Ok _ -> Alcotest.fail "expected exactly one declared tool"
     | Error error -> Alcotest.fail (Error.to_string error));
    List.iter (fun (value, is_error) ->
      let arguments = `Assoc ["value", `String value; "error", `Bool is_error] in
      match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
      | Error error -> Alcotest.fail (Error.to_string error)
      | Ok result ->
        Alcotest.(check string) "exact response text"
          value (Mcp.text_of_tool_result result);
        Alcotest.(check bool) "server error flag is preserved" true
          (result.is_error = Some is_error);
        Alcotest.(check bool) "structured content is preserved" true
          (result.structured_content = Some arguments))
      ["first response", false; String.make 300_000 'x', false; "second\000response", true];
    Mcp.Channel.close channel;
    (match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments:(`Assoc []) with
     | Error _ -> () | Ok _ -> Alcotest.fail "closed channel accepted a call");
    expect_owner_flows_open ~input ~output)
;;

let test_channel_distinguishes_null_and_absent_structured_content () =
  with_owned_channel_flows (fun ~input ~output ->
    let channel = channel_or_fail ~input ~output () in
    (match Mcp.Channel.initialize channel ~client_version:"channel-test" with
     | Ok () -> () | Error error -> Alcotest.fail (Error.to_string error));
    let call value =
      let arguments = `Assoc ["value", `String value; "error", `Bool false] in
      match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
      | Error error -> Alcotest.fail (Error.to_string error)
      | Ok result -> result
    in
    Alcotest.(check bool) "explicit null survives stdio decoding" true
      ((call "null").structured_content = Some `Null);
    Alcotest.(check bool) "absent structured content stays absent" true
      ((call "absent").structured_content = None);
    Mcp.Channel.close channel)
;;

(* The host gives the channel a runner that leaves the calling domain. Every
   message is parsed and printed there, and the reply is the same. *)
let test_channel_parses_and_prints_on_the_given_runner () =
  with_owned_channel_flows (fun ~input ~output ->
    let caller = Domain.self () in
    let elsewhere = Atomic.make 0 in
    let offload = { Mcp.offload = (fun work ->
      Domain.join (Domain.spawn (fun () ->
        if Domain.self () <> caller then Atomic.incr elsewhere;
        work ()))) } in
    let channel = channel_or_fail ~input ~output ~offload () in
    (match Mcp.Channel.initialize channel ~client_version:"channel-test" with
     | Ok () -> () | Error error -> Alcotest.fail (Error.to_string error));
    let before = Atomic.get elsewhere in
    let arguments = `Assoc ["value", `String "over there"; "error", `Bool false] in
    (match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
     | Error error -> Alcotest.fail (Error.to_string error)
     | Ok result ->
       Alcotest.(check bool) "structured content is preserved" true
         (result.structured_content = Some arguments));
    Alcotest.(check int) "one print and one parse left the caller's domain"
      2 (Atomic.get elsewhere - before);
    Mcp.Channel.close channel)
;;

let test_channel_closed_while_printing_writes_nothing () =
  with_owned_channel_flows (fun ~input ~output ->
    let after_work = ref (fun () -> ()) in
    let offload = { Mcp.offload = (fun work ->
      let value = work () in
      !after_work ();
      value) } in
    let channel = channel_or_fail ~input ~output ~offload () in
    (match Mcp.Channel.initialize channel ~client_version:"channel-test" with
     | Ok () -> () | Error error -> Alcotest.fail (Error.to_string error));
    after_work := (fun () -> Mcp.Channel.close channel);
    let arguments = `Assoc ["value", `String "late"; "error", `Bool false] in
    (match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
     | Error _ -> () | Ok _ -> Alcotest.fail "closed channel sent a call");
    (* The server answers every request it reads, so its next line is the
       owner's own probe only when the call was never written. *)
    expect_owner_flows_open ~input ~output)
;;

let test_channel_rejects_limit_without_consuming_flows () =
  with_owned_channel_flows (fun ~input ~output ->
    List.iter (fun max_response_bytes ->
      match Mcp.Channel.create ~input ~output ~max_response_bytes () with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "nonpositive response limit was accepted") [0; -1];
    expect_owner_flows_open ~input ~output)
;;

let test_channel_enforces_response_limit () =
  with_owned_channel_flows (fun ~input ~output ->
    let channel = channel_or_fail ~input ~output ~max_response_bytes:1024 () in
    (match Mcp.Channel.initialize channel ~client_version:"channel-test" with
     | Ok () -> () | Error error -> Alcotest.fail (Error.to_string error));
    let arguments = `Assoc ["value", `String (String.make 600 'x');
      "error", `Bool false] in
    (match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
     | Error _ -> () | Ok _ -> Alcotest.fail "oversized response was accepted");
    Mcp.Channel.close channel)
;;

let test_managed_tools_access () =
  let t1 = make_test_tool "alpha" in
  let t2 = make_test_tool "beta" in
  let tools = [ t1; t2 ] in
  Alcotest.(check int) "tool count" 2 (List.length tools);
  Alcotest.(check string) "first tool" "alpha" (List.hd tools).schema.name;
  Alcotest.(check string) "second tool" "beta" (List.nth tools 1).schema.name
;;

(* ── Agent integration ─────────────────────────────────────────── *)

let test_agent_create_with_default_options () =
  with_net
  @@ fun net ->
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~config:(Types.default_config ~model:"test-model") ~net () in
  Alcotest.(check int) "no tools" 0 (Tool_set.size (Agent.tools agent))
;;

let test_agent_create_preserves_regular_tools () =
  with_net
  @@ fun net ->
  let t1 = make_test_tool "tool1" in
  let t2 = make_test_tool "tool2" in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Types.default_config ~model:"test-model")
      ~net
      ~tools:[ t1; t2 ]
      ()
  in
  Alcotest.(check int) "2 tools" 2 (Tool_set.size (Agent.tools agent));
  Alcotest.(check string)
    "first"
    "tool1"
    (List.hd (Tool_set.to_list (Agent.tools agent))).schema.name
;;

let test_agent_checkpoint_with_mcp_options () =
  with_net
  @@ fun net ->
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~config:{ (Types.default_config ~model:"test-model") with name = "mcp-test-agent" }
      ()
  in
  let cp = Agent.checkpoint agent in
  Alcotest.(check string) "agent name" "mcp-test-agent" cp.agent_name;
  Alcotest.(check int) "no tools in checkpoint" 0 (List.length cp.tools)
;;

(* ── Test runner ───────────────────────────────────────────────── *)

let () =
  let open Alcotest in
  run
    "MCP Integration"
    [ ( "sampling_boundary"
      , [ test_case "host model access round trip over stdio" `Quick test_sampling_is_host_owned_over_stdio
        ; test_case "host denial reaches the package" `Quick test_sampling_denial_is_returned_to_package
        ; test_case "callback exception preserves stdio framing" `Quick test_sampling_exception_preserves_stdio
        ; test_case "callback cancellation propagates" `Quick test_sampling_cancellation_propagates
        ; test_case "no handler means no advertised sampling" `Quick test_sampling_is_disabled_without_host_handler ] )
    ; ( "borrowed_channel"
      , [ test_case "full results and caller-owned flows" `Quick
            test_channel_preserves_full_results_and_flow_ownership
        ; test_case "null and absent structured content stay distinct" `Quick
            test_channel_distinguishes_null_and_absent_structured_content
        ; test_case "messages are parsed and printed on the given runner" `Quick
            test_channel_parses_and_prints_on_the_given_runner
        ; test_case "a channel closed while printing writes nothing" `Quick
            test_channel_closed_while_printing_writes_nothing
        ; test_case "invalid limit leaves flows untouched" `Quick
            test_channel_rejects_limit_without_consuming_flows
        ; test_case "response limit applies to borrowed flows" `Quick
            test_channel_enforces_response_limit ] )
    ; "managed_type", [ test_case "tools list access" `Quick test_managed_tools_access ]
    ; ( "agent_integration"
      , [ test_case
            "create with default options"
            `Quick
            test_agent_create_with_default_options
        ; test_case
            "create preserves regular tools"
            `Quick
            test_agent_create_preserves_regular_tools
        ; test_case
            "checkpoint with mcp options"
            `Quick
            test_agent_checkpoint_with_mcp_options
        ] )
    ]
;;
