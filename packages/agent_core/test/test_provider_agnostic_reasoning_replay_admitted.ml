open Llm_provider
open Types
open Test_provider_agnostic_reasoning_replay_fixture

(* A block that never carried a readable stamp is dropped the same way by every
   request, so it says nothing about a later block whose digest stopped
   matching. That later block is the first real mismatch. A block whose stamp
   is unreadable might have been sent, and its removal does move later digests. *)
let test_a_stable_earlier_drop_does_not_hide_the_first_real_mismatch () =
  let config = anthropic_build_config () in
  let head_one = [ "system", `String "one" ] in
  let head_two = [ "system", `String "two" ] in
  let reasoning label =
    [ Thinking { content = label; signature = Some ("sig-" ^ label) }; Text label ]
  in
  let u1 = message User [ Text "u1" ] in
  let u2 = message User [ Text "u2" ] in
  List.iter
    (fun (label, earlier, earlier_cause, later_cause) ->
       let b =
         stamp_over ~head:head_one ~request_messages:[ u1; earlier; u2 ] (reasoning "b")
       in
       let history = [ u1; earlier; u2; b ] in
       let stable = fold ~head:head_one history in
       Alcotest.(check (list drop_testable))
         (label ^ ": the creating head drops only the earlier block")
         [ { Reasoning_history_projection.message_index = 1
           ; cause = earlier_cause
           ; stored_message_digest = None
           }
         ]
         stable.prefix_drops;
       let changed = fold ~head:head_two history in
       Alcotest.(check (list drop_testable))
         (label ^ ": a changed head names the later block")
         [ { Reasoning_history_projection.message_index = 1
           ; cause = earlier_cause
           ; stored_message_digest = None
           }
         ; { Reasoning_history_projection.message_index = 3
           ; cause = later_cause
           ; stored_message_digest = Some (stored_message_digest_exn b)
           }
         ]
         changed.prefix_drops)
    [ ( "no stamp"
      , assistant_with_prefix_entries ~config [] (reasoning "earlier")
      , Reasoning_history_projection.Prefix_digest_absent
      , Reasoning_history_projection.Prefix_request_mismatch )
    ; ( "no source"
      , message Assistant (reasoning "earlier")
      , Reasoning_history_projection.Prefix_source_not_present
      , Reasoning_history_projection.Prefix_request_mismatch )
    ; ( "unreadable stamp"
      , assistant_with_prefix_entries ~config invalid_prefix_entries (reasoning "earlier")
      , Reasoning_history_projection.Prefix_entry_invalid
      , Reasoning_history_projection.Prefix_chain_broken_upstream )
    ]
;;

(* The Keeper path admits the request body before dispatch, so the response
   that stamps the digest comes from [complete_serialized] and
   [complete_stream_serialized], not from the direct [complete] calls. This
   goes admit, dispatch, stamp, admit again over a loopback provider and reads
   the second admitted body from the wire: the thinking block rides only when
   the digest recorded on the admitted path matched. *)
let admitted_thinking_response_json =
  {|{"id":"msg-1","type":"message","role":"assistant","model":"claude-sonnet-5-5","content":[{"type":"thinking","thinking":"admitted reasoning","signature":"sig-admitted"},{"type":"text","text":"admitted text"},{"type":"tool_use","id":"call-1","name":"inspect","input":{}}],"stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":1}}|}
;;

let admitted_thinking_response_sse =
  "event: message_start\n\
   data: {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"claude-sonnet-5-5\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0}}}\n\n\
   event: content_block_start\n\
   data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n\
   event: content_block_delta\n\
   data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"admitted reasoning\"}}\n\n\
   event: content_block_delta\n\
   data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"signature_delta\",\"signature\":\"sig-admitted\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":0}\n\n\
   event: content_block_start\n\
   data: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n\
   event: content_block_delta\n\
   data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"admitted text\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":1}\n\n\
   event: content_block_start\n\
   data: {\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"tool_use\",\"id\":\"call-1\",\"name\":\"inspect\",\"input\":{}}}\n\n\
   event: content_block_delta\n\
   data: {\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{}\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":2}\n\n\
   event: message_delta\n\
   data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"},\"usage\":{\"output_tokens\":1}}\n\n\
   event: message_stop\n\
   data: {\"type\":\"message_stop\"}\n\n"
;;

let free_loopback_port () =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt socket Unix.SO_REUSEADDR true;
  Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname socket with
    | Unix.ADDR_INET (_, port) -> port
    | Unix.ADDR_UNIX _ -> Alcotest.fail "loopback socket did not expose a TCP port"
  in
  Unix.close socket;
  port
;;

let extra_tool_schema =
  `Assoc
    [ "name", `String "msx_press"
    ; "description", `String "press a key on the MSX"
    ; "input_schema", `Assoc [ "type", `String "object" ]
    ]
;;

(* The second request keeps the creating request's tools and system prompt
   unless [second_tools] or [second_system] says otherwise, and reads its
   history back through the checkpoint codec when [reload_history] is set. *)
let admitted_wire_types
      ~stream
      ?(reload_history = false)
      ?(second_tools = [ prefix_test_tool_schema ])
      ?second_system
      ()
  =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let port = free_loopback_port () in
  let completion_bodies = ref [] in
  let handler _conn _request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    completion_bodies := body :: !completion_bodies;
    if stream
    then
      Cohttp_eio.Server.respond_string
        ~status:`OK
        ~headers:(Cohttp.Header.of_list [ "content-type", "text/event-stream" ])
        ~body:admitted_thinking_response_sse
        ()
    else
      Cohttp_eio.Server.respond_string
        ~status:`OK
        ~body:admitted_thinking_response_json
        ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run
      socket
      (Cohttp_eio.Server.make ~callback:handler ())
      ~on_error:(fun _ -> ()));
  let config =
    Provider_config.make
      ~kind:Anthropic
      ~model_id:"claude-sonnet-5-5"
      ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port)
      ~api_key:"test-key"
      ~headers:
        [ "Content-Type", "application/json"; "anthropic-version", "2023-06-01" ]
      ~request_path:"/proxy/messages"
      ~max_tokens:4096
      ~system_prompt:"keeper system"
      ~model_capabilities_override:
        { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
          reasoning_replay_override = Capabilities.Force_latest_user_turn_tool_calls
        }
      ()
  in
  let tools = [ prefix_test_tool_schema ] in
  let dispatch ~config ~tools messages =
    let serialized =
      match
        Complete.admit_request_body
          ~stream
          (Complete.prepare_request ~config ~messages ~tools ())
      with
      | Ok serialized -> serialized
      | Error _ -> Alcotest.fail "admission of the request body failed"
    in
    let result =
      if stream
      then (Complete.complete_stream_serialized ~sw ~net serialized ~on_event:ignore ()).Llm_provider.Completion_outcome.result
      else (Complete.complete_serialized ~sw ~net serialized ()).Llm_provider.Completion_outcome.result
    in
    match result with
    | Ok response -> response
    | Error _ -> Alcotest.fail "the loopback provider call failed"
  in
  let carrier = message User [ Text "trigger"; Text "extra context block" ] in
  let first = dispatch ~config ~tools [ carrier ] in
  let assistant =
    match Types.assistant_message_of_response first with
    | Ok assistant -> assistant
    | Error _ -> Alcotest.fail "a sourced response must stamp"
  in
  check_bool
    "the admitted response carries a recorded digest"
    true
    (match first.Types.telemetry with
     | Some { Types.reasoning_prefix = Some _; _ } -> true
     | Some { Types.reasoning_prefix = None; _ } | None -> false);
  let second_history =
    [ carrier; assistant; message Tool [ tool_result "call-1" ] ]
  in
  let second_history =
    if reload_history
    then List.map reload_through_checkpoint second_history
    else second_history
  in
  let second_config =
    match second_system with
    | None -> config
    | Some system -> { config with Provider_config.system_prompt = Some system }
  in
  let _second = dispatch ~config:second_config ~tools:second_tools second_history in
  match !completion_bodies with
  | second_body :: _first_body :: [] -> wire_content_types second_body
  | bodies ->
    Alcotest.failf "expected two dispatched bodies, saw %d" (List.length bodies)
;;

let test_admitted_path_records_a_digest_the_next_request_honors ~stream () =
  let types = admitted_wire_types ~stream () in
  check_int "three wire messages" 3 (List.length types);
  check_bool
    "thinking recorded on the admitted path replays in the next admitted body"
    true
    (List.mem "thinking" (List.nth types 1))
;;

(* A restart reads the stored history back, tags included. The block replays
   only if the tags survived the stored form. *)
let test_admitted_path_digest_survives_a_restart ~stream () =
  let types = admitted_wire_types ~stream ~reload_history:true () in
  check_int "three wire messages" 3 (List.length types);
  check_bool
    "thinking replays after the history is reloaded from its stored form"
    true
    (List.mem "thinking" (List.nth types 1))
;;

(* The live incident: a restart, then a tool set that grew between the request
   that created the thinking and the one that replays it. *)
let test_admitted_path_drops_thinking_when_the_tool_set_grows ~stream ~reload_history () =
  let types =
    admitted_wire_types
      ~stream
      ~reload_history
      ~second_tools:[ prefix_test_tool_schema; extra_tool_schema ]
      ()
  in
  check_int "three wire messages" 3 (List.length types);
  check_bool
    "an added tool drops the stale thinking from the admitted body"
    false
    (List.mem "thinking" (List.nth types 1));
  check_bool
    "the assistant text still rides"
    true
    (List.mem "text" (List.nth types 1))
;;

let test_admitted_path_drops_thinking_when_the_system_prompt_changes () =
  let types =
    admitted_wire_types ~stream:false ~second_system:"a different system prompt" ()
  in
  check_int "three wire messages" 3 (List.length types);
  check_bool
    "a new system prompt drops the stale thinking from the admitted body"
    false
    (List.mem "thinking" (List.nth types 1));
  check_bool
    "the assistant text still rides"
    true
    (List.mem "text" (List.nth types 1))
;;

let suites =
  [ ( "admitted requests"
    , [ Alcotest.test_case
            "admitted sync path records a digest the next request honors"
            `Quick
            (test_admitted_path_records_a_digest_the_next_request_honors ~stream:false)
      ; Alcotest.test_case
            "admitted stream path records a digest the next request honors"
            `Quick
            (test_admitted_path_records_a_digest_the_next_request_honors ~stream:true)
      ; Alcotest.test_case
            "admitted sync digest survives a restart"
            `Quick
            (test_admitted_path_digest_survives_a_restart ~stream:false)
      ; Alcotest.test_case
            "admitted stream digest survives a restart"
            `Quick
            (test_admitted_path_digest_survives_a_restart ~stream:true)
      ; Alcotest.test_case
            "admitted sync path drops thinking when the tool set grows"
            `Quick
            (test_admitted_path_drops_thinking_when_the_tool_set_grows
               ~stream:false
               ~reload_history:false)
      ; Alcotest.test_case
            "admitted sync path drops thinking when the tool set grows after a restart"
            `Quick
            (test_admitted_path_drops_thinking_when_the_tool_set_grows
               ~stream:false
               ~reload_history:true)
      ; Alcotest.test_case
            "admitted stream path drops thinking when the tool set grows after a restart"
            `Quick
            (test_admitted_path_drops_thinking_when_the_tool_set_grows
               ~stream:true
               ~reload_history:true)
      ; Alcotest.test_case
            "admitted path drops thinking when the system prompt changes"
            `Quick
            test_admitted_path_drops_thinking_when_the_system_prompt_changes
      ; Alcotest.test_case
            "a stable earlier drop does not hide the first real mismatch"
            `Quick
            test_a_stable_earlier_drop_does_not_hide_the_first_real_mismatch
      ] )
  ]
