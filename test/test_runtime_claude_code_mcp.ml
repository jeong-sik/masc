open Alcotest
open Test_runtime_claude_code_fixture

let assistant_with_usage_a_sibling =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-usage-a2","message":{"id":"msg-usage-a","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"first again"}],"usage":{"input_tokens":100,"output_tokens":10}}}|}
;;

(* A frame the CLI emits without a message id cannot be matched to a
   sibling, so it counts on its own. *)
let assistant_with_usage_no_id =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-usage-c1","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"third"}],"usage":{"input_tokens":1,"output_tokens":1}}}|}
;;

let mcp_list_after_notification =
  {|{"type":"control_request","request_id":"mcp-list-after-notification","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}}}|}
;;

let test_tool_call_before_turn_admission_is_rejected () =
  let call_count = ref 0 in
  with_fixture
    ~before_initialize_response:
      [ Emit_and_read mcp_initialize
      ; Emit_and_read mcp_initialized_notification
      ; Emit_and_read mcp_call
      ]
    []
    (fun path ->
      match run_fixture ~dynamic_tools:[ probe_tool call_count ] path with
      | Error (Runtime_claude_error.Protocol_error { stage = "MCP tools/call"; _ }) ->
        check int "tool effect count" 0 !call_count
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "tool call ran before durable turn admission")
;;

let test_post_effect_response_failure_requires_recovery () =
  let call_count = ref 0 in
  with_fixture
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_after_closing_input mcp_call
    ]
    (fun path ->
      match run_fixture ~dynamic_tools:[ probe_tool call_count ] path with
      | Error
          (Runtime_claude_error.Turn_transport_interrupted
            { stage = "control success response"
            ; tool_effect_attempted = true
            ; _
            }) -> check int "tool effect count" 1 !call_count
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "post-effect response failure completed the turn")
;;

let test_context_overflow_after_tool_records_effect () =
  let call_count = ref 0 in
  with_fixture
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read mcp_call
    ; Emit prompt_too_long_result
    ]
    (fun path ->
      match run_fixture ~dynamic_tools:[ probe_tool call_count ] path with
      | Error
          (Runtime_claude_error.Context_window_exceeded
            { tool_effect_attempted = true; response_emitted = false; _ }) ->
        check int "tool effect count" 1 !call_count
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "post-effect context overflow completed the turn")
;;

let test_context_overflow_after_response_records_activity () =
  with_fixture [ Emit assistant; Emit prompt_too_long_result ] (fun path ->
    match run_fixture path with
    | Error
        (Runtime_claude_error.Context_window_exceeded
          { tool_effect_attempted = false; response_emitted = true; _ }) ->
      ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "post-response context overflow completed the turn")
;;

let test_context_overflow_after_empty_assistant_remains_retry_safe () =
  let events = ref [] in
  with_fixture [ Emit empty_assistant; Emit prompt_too_long_result ] (fun path ->
    match
      run_fixture
        ~on_stream_event:(fun event -> events := event :: !events)
        path
    with
    | Error
        (Runtime_claude_error.Context_window_exceeded
          { tool_effect_attempted = false; response_emitted = false; _ }) ->
      (match List.rev !events with
       | [ Turn_started
             { turn_id = "assistant-empty-1"; model = "claude-fixture" }
         ; Turn_finished { text = "" }
         ] ->
         ()
       | _ -> fail "retry-safe overflow left the first stream unbalanced")
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "empty assistant frame made context overflow complete")
;;

(* #39445, task-1779: [_meta] carries what the Keeper declared and nothing
   else (code.claude.com/docs/en/mcp). An upfront tool asks to be always
   loaded; a tool whose result MASC bounds declares that bound as
   [maxResultSizeChars]; a tool with neither is sent with no [_meta]. *)
let test_dynamic_tool_meta_follows_declared_loading () =
  let declare ?(result_bound = Runtime_official_client_tool.Unbounded) loading name
    : Runtime_claude_turn.dynamic_tool
    =
    { name
    ; description = "Return a deterministic fixture marker"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading
    ; result_bound
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = true; content = "unused"; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  let meta tool =
    Runtime_claude_tool_calls.dynamic_tool_spec tool |> Yojson.Safe.Util.member "_meta"
  in
  let upfront = meta (declare Runtime_official_client_tool.Upfront "masc_upfront") in
  let on_demand = meta (declare Runtime_official_client_tool.On_demand "masc_on_demand") in
  check
    bool
    "an upfront tool asks to be always loaded"
    true
    (Yojson.Safe.Util.member "anthropic/alwaysLoad" upfront = `Bool true);
  check
    bool
    "an upfront tool declares no result-size bound"
    true
    (Yojson.Safe.Util.member "anthropic/maxResultSizeChars" upfront = `Null);
  check
    bool
    "an on-demand tool is sent without _meta"
    true
    (on_demand = `Null);
  let bounded =
    meta
      (declare
         ~result_bound:(Runtime_official_client_tool.Bounded_bytes 16384)
         Runtime_official_client_tool.On_demand
         "masc_bounded")
  in
  check
    bool
    "a bounded tool declares its bound as maxResultSizeChars"
    true
    (Yojson.Safe.Util.member "anthropic/maxResultSizeChars" bounded = `Int 16384);
  check
    bool
    "a bounded on-demand tool does not ask to be always loaded"
    true
    (Yojson.Safe.Util.member "anthropic/alwaysLoad" bounded = `Null);
  let bounded_upfront =
    meta
      (declare
         ~result_bound:(Runtime_official_client_tool.Bounded_bytes 16384)
         Runtime_official_client_tool.Upfront
         "masc_bounded_upfront")
  in
  check
    bool
    "a bounded upfront tool carries both keys"
    true
    (Yojson.Safe.Util.member "anthropic/alwaysLoad" bounded_upfront = `Bool true
     && Yojson.Safe.Util.member "anthropic/maxResultSizeChars" bounded_upfront
        = `Int 16384)
;;

let test_tool_result_inline_ceiling_is_lane_specific () =
  let open Runtime_execution in
  let claude =
    Claude_code { cli_path = "claude"; account_home = Masc_test_deps.claude_account (); model = None; timeout_s = 1.0 }
  in
  let codex =
    Codex_app_server
      { cli_path = "codex"; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 1.0 }
  in
  check int "Claude Code uses the declared ceiling" claude_code_inline_result_bytes
    (tool_result_inline_ceiling_bytes claude);
  check int "Codex keeps the existing ceiling" Common.max_tool_result_wire_bytes
    (tool_result_inline_ceiling_bytes codex)
;;

(* The result frame never arrives after a host stop, so the turn's spend is
   not observed. What the stop carries is the input side of the newest counted
   assistant request, deduplicated by message id: the context it occupied.
   The newest counted frame is the id-less one; the sibling that repeats
   msg-usage-a is dropped, so it can never become "newest". *)
let test_host_stop_carries_the_newest_request_input () =
  let tool : Runtime_claude_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Abort the provider loop"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = false
          ; content = "same deterministic failure"
          ; content_blocks = None
          ; on_response_sent = None
          ; abort_turn =
              Some
                (Terminal_tool_boundary
                   { tool_name = "masc_probe"; outcome = Terminal_completed })
          })
    }
  in
  with_fixture
    [ Emit assistant_with_usage_a
    ; Emit assistant_with_usage_a_sibling
    ; Emit assistant_with_usage_b
    ; Emit assistant_with_usage_no_id
    ; Emit child_tool_assistant
    ; Emit child_tool_result
    ; Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read mcp_call
    ]
    (fun path ->
      match run_fixture ~dynamic_tools:[ tool ] path with
      | Error
          (Runtime_claude_error.Stopped_by_host { latest_request_input = Some input; _ }) ->
        check int "the newest frame's input, not the turn's sum" 1
          input.input_tokens;
        check int "its cache read, not an earlier frame's" 0
          input.cache_read_input_tokens;
        check int "absent cache creation is 0" 0 input.cache_creation_input_tokens
      | Error (Runtime_claude_error.Stopped_by_host { latest_request_input = None; _ }) ->
        fail "host stop dropped the newest request input"
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "dynamic tool abort did not stop the Claude turn")
;;

let test_partial_text_streams_before_complete_block () =
  let partial event =
    "{\"type\":\"stream_event\",\"session_id\":\"__SESSION__\",\"event\":" ^ event ^ "}" in
  let events = ref [] in
  let complete =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-fixture-1","message":{"id":"msg-partial","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"MASC_CLAUDE_ OK"}]}}|} in
  with_fixture
    [Emit (partial {|{"type":"message_start","message":{"id":"msg-partial","model":"claude-fixture"}}|});
     Emit (partial {|{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}|});
     Emit (partial {|{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"MASC_"}}|});
     Emit (partial {|{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"CLAUDE_"}}|});
     Emit (partial {|{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" "}}|});
     Emit complete;
     Emit (partial {|{"type":"content_block_stop","index":0}|});
     Emit (partial {|{"type":"message_delta","delta":{"stop_reason":"end_turn"}}|});
     Emit (partial {|{"type":"message_stop"}|}); Emit {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-fixture-1","result":"MASC_CLAUDE_ OK","api_error_status":null}|}]
    (fun path ->
      match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ ->
        match List.rev !events with
        | [Turn_started {turn_id="msg-partial"; model="claude-fixture"};
           Text_delta {message_id=Some "msg-partial"; text="MASC_"; _};
           Text_delta {message_id=Some "msg-partial"; text="CLAUDE_"; _};
           Text_delta {message_id=Some "msg-partial"; text=" "; _};
           Text_delta {message_id=Some "msg-partial"; text="OK"; _};
           Content_block_stopped {block=Partial_block {message_id="msg-partial"; index=0}; channel=Text_content};
           Turn_finished {text="MASC_CLAUDE_ OK"}] -> ()
        | _ -> fail "partial text must arrive as separate deltas without repeating the complete block")
;;

let test_partial_thinking_preserves_complete_suffix () =
  let frame event =
    "{\"type\":\"stream_event\",\"session_id\":\"__SESSION__\",\"event\":" ^ event ^ "}" in
  let events = ref [] in
  with_fixture
    [Emit (frame {|{"type":"message_start","message":{"id":"msg-thinking","model":"claude-fixture"}}|});
     Emit (frame {|{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}|});
     Emit (frame {|{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Inspect "}}|});
     Emit (frame {|{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"opaque-signature"}}|});
     Emit (frame {|{"type":"content_block_stop","index":0}|});
     Emit {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"thinking-envelope","message":{"id":"msg-thinking","role":"assistant","model":"claude-fixture","content":[{"type":"thinking","thinking":"Inspect the state","signature":"opaque-signature"},{"type":"redacted_thinking","data":"opaque-data"}]}}|};
     Emit assistant; Emit result]
    (fun path ->
      match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ ->
          let thinking = List.rev !events |> List.filter_map (function
            | Runtime_claude_stream_event.Thinking_delta {message_id; text; _} -> Some (message_id, text)
            | _ -> None) in
          check (list (pair (option string) string)) "only missing thinking suffix follows the delta"
            [Some "msg-thinking", "Inspect "; Some "msg-thinking", "the state"] thinking)
;;

let test_partial_thinking_rejects_text_block () =
  let frame event =
    "{\"type\":\"stream_event\",\"session_id\":\"__SESSION__\",\"event\":" ^ event ^ "}" in
  with_fixture
    [Emit (frame {|{"type":"message_start","message":{"id":"msg-thinking","model":"claude-fixture"}}|});
     Emit (frame {|{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}|});
     Emit (frame {|{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"wrong channel"}}|});
     Emit assistant; Emit result]
    (fun path -> match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "thinking was accepted into an assistant text block")
;;

let test_four_partial_messages_preserve_all_blocks () =
  let frame event = Yojson.Safe.to_string (`Assoc ["type", `String "stream_event";
      "session_id", `String "__SESSION__"; "event", event]) in
  let start message = frame (`Assoc ["type", `String "message_start";
      "message", `Assoc ["id", `String message; "model", `String "claude-fixture"]]) in
  let block index = frame (`Assoc ["type", `String "content_block_start";
      "index", `Int index; "content_block", `Assoc ["type", `String "text"; "text", `String ""]]) in
  let piece index text = frame (`Assoc ["type", `String "content_block_delta";
      "index", `Int index; "delta", `Assoc ["type", `String "text_delta"; "text", `String text]]) in
  let stop index = frame (`Assoc ["type", `String "content_block_stop"; "index", `Int index]) in
  let complete ~uuid id texts = Yojson.Safe.to_string (`Assoc ["type", `String "assistant"; "parent_tool_use_id", `Null;
      "session_id", `String "__SESSION__"; "uuid", `String uuid;
      "message", `Assoc ["id", `String id; "model", `String "claude-fixture";
        "content", `List (List.map (fun text -> `Assoc ["type", `String "text"; "text", `String text]) texts)]]) in
  let citation = frame (`Assoc ["type", `String "content_block_delta"; "index", `Int 0;
      "delta", `Assoc ["type", `String "citations_delta"; "citation",
        `Assoc ["type", `String "char_location"; "cited_text", `String "A";
          "document_index", `Int 0; "start_char_index", `Int 0; "end_char_index", `Int 1]]]) in
  let tool_start = frame (`Assoc ["type", `String "content_block_start";
      "index", `Int 1; "content_block", `Assoc ["type", `String "tool_use";
        "id", `String "tool-boundary"; "name", `String "Read"; "input", `Assoc []]]) in
  let result = {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"four-final","result":"CD","api_error_status":null}|} in
  List.iter (fun aggregate ->
    let events = ref [] in
    let n = [start "n"; block 0; piece 0 "A"; citation] in
    let n = if aggregate then n @ [stop 0; tool_start; complete ~uuid:"n-a" "n" ["A"]]
      else n @ [complete ~uuid:"n-a" "n" ["A"]; stop 0; tool_start] in
    let n1 = [start "n+1"; block 0; stop 0; block 1; piece 1 "B";
      complete ~uuid:"n1-b" "n+1" (if aggregate then [""; "B"] else ["B"]); stop 1] in
    let n2 = [start "n+2"; block 0; piece 0 "C"; stop 0] in
    let n3 = [start "n+3"; block 0; piece 0 "C"; stop 0; block 1; piece 1 "D"] in
    let n3 = if aggregate then n3 @ [stop 1; complete ~uuid:"n3-cd" "n+3" ["C"; "D"]]
      else (* n+2 arrives late; its prefix is scoped by message identity. *)
        [complete ~uuid:"n2-c" "n+2" ["C"]] @ n3 @ [complete ~uuid:"n3-c" "n+3" ["C"];
          complete ~uuid:"n3-d" "n+3" ["D"]; stop 1] in
    let late = if aggregate then [complete ~uuid:"n2-c" "n+2" ["C"]] else [] in
    with_fixture (List.map (fun json -> Emit json) (n @ n1 @ n2 @ n3 @ late @ [result]))
      (fun path ->
        match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
        | Error error -> fail (Runtime_claude_error.error_to_string error)
        | Ok _ ->
            let n1_stops = List.rev !events |> List.filter_map (function
              | Runtime_claude_stream_event.Content_block_stopped
                  {block=Partial_block {message_id="n+1"; index}; channel=Text_content} -> Some index
              | _ -> None) in
            check (list int) "empty envelope cannot consume the next nonempty partial block"
              [0; 1] n1_stops;
            let pieces = List.rev !events |> List.filter_map (function
              | Runtime_claude_stream_event.Text_delta {message_id; text; _} -> Some (message_id, text)
              | _ -> None) in
            check (list (pair (option string) string)) "four messages retain each partial block once"
              [Some "n", "A"; Some "n+1", "B"; Some "n+2", "C";
               Some "n+3", "C"; Some "n+3", "D"] pieces)) [false; true]
;;

let test_stream_events_preserve_text_and_tool_identity () =
  let events = ref [] in
  let tool : Runtime_claude_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Return a fixture marker"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = true; content = "MASC_TOOL_RESULT"; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  with_fixture
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit assistant
    ; Emit_and_read mcp_call
    ; Emit result
    ]
    (fun path ->
      match
        run_fixture
          ~dynamic_tools:[ tool ]
          ~on_stream_event:(fun event -> events := event :: !events)
          path
      with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ ->
        match List.rev !events with
        | [ Turn_started { turn_id = "assistant-fixture-1"; model = "claude-fixture" }
          ; Text_delta { message_id = None; text = "MASC_CLAUDE_OK"; _ }
         ; Content_block_stopped {channel=Text_content; _}
          ; Dynamic_tool_started
              { call_id = "call-1"
              ; tool_name = "masc_probe"
              ; arguments
              }
          ; Dynamic_tool_finished { call_id = "call-1" }
          ; Turn_finished { text = "MASC_CLAUDE_OK" }
          ] ->
          check string
            "exact tool arguments"
            {|{"marker":"from-claude"}|}
            (Yojson.Safe.to_string arguments)
        | _ -> fail "Claude stream events did not preserve wire order and identity")
;;

let test_stream_events_preserve_native_tool_origin () =
  let events = ref [] in
  with_fixture
    [ Emit native_tool_assistant; Emit native_tool_result; Emit assistant; Emit result ]
    (fun path ->
      match
        run_fixture
          ~admission_timeout_s:window_outlasting_process_start_s
          ~on_stream_event:(fun event -> events := event :: !events)
          path
      with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
        check int "no MASC dynamic calls" 0 turn.dynamic_tool_calls;
        match List.rev !events with
        | [ Turn_started { turn_id = "assistant-native-1"; model = "claude-fixture" }
          ; Native_tool_started
              { identity = Some (Runtime_native_tools.Call_id "native-call-1")
              ; tool_name = Some "Read"
              ; origin = Runtime_native_tools.Built_in
              }
          ; Native_tool_finished
              { observation = { identity = Some (Runtime_native_tools.Call_id "native-call-1")
              ; tool_name = Some "Read"
              ; origin = Runtime_native_tools.Built_in
              }; completion = _ }
          ; Text_delta { message_id = None; text = "MASC_CLAUDE_OK"; _ }
         ; Content_block_stopped {channel=Text_content; _}
          ; Turn_finished { text = "MASC_CLAUDE_OK" }
          ] -> ()
        | _ -> fail "Claude native tool activity was not kept distinct from MASC tools")
;;

(* This test used to assert the opposite: that an MCP notification draws no
   control_response, on the reasoning that a JSON-RPC notification carries no id
   and so needs no reply. That conflates two layers. The reply rule that binds
   here belongs to the control channel, not to the MCP payload: the client wraps
   every MCP message in a control_request carrying a [request_id] and blocks
   until that id comes back.

   The old fixture could not see the difference because it moved on without
   waiting — a fake client that never blocks cannot observe that the real one
   does. Measured against Claude Code 2.1.226 with every other variable held:
   with the notification unanswered the turn stops after
   notifications/initialized and never reaches a result (90s, 4 events); with it
   answered the same turn runs tools/list -> init -> result in 5.2s. On the live
   fleet that stall was every claude_code keeper turn — 458 attempts, 0
   completions over 8 days (#28060).

   Emit_and_expect_request_id makes the fixture wait and exit 96 unless the
   response carries the id, so this now fails if the ack is dropped again. *)
let test_mcp_notification_is_acknowledged_on_the_control_channel () =
  with_fixture
    [ Emit_and_read mcp_initialize
    ; Emit_and_expect_request_id (mcp_initialized_notification, "mcp-notify-1")
    ; Emit_and_expect_request_id
        (mcp_list_after_notification, "mcp-list-after-notification")
    ; Emit assistant
    ; Emit result
    ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn -> check string "text" "MASC_CLAUDE_OK" turn.text)
;;

let test_a_client_reconnect_handshakes_again_on_the_same_session () =
  let session = Runtime_official_client_mcp.create_session () in
  let send ~id ~method_name ~params =
    Runtime_official_client_mcp.handle_message
      ~session
      ~server_name:"masc"
      ~tool_specs:(fun () -> [])
      ~call_tool:(fun ~name:_ ~call_id:_ ~arguments:_ -> None)
      (`Assoc
         ([ "jsonrpc", `String "2.0"; "method", `String method_name; "params", params ]
          @ match id with
            | Some id -> [ "id", `Int id ]
            | None -> []))
  in
  let initialize id =
    send
      ~id:(Some id)
      ~method_name:"initialize"
      ~params:
        (`Assoc
           [ "protocolVersion", `String "2025-11-25"
           ; "capabilities", `Assoc []
           ; ( "clientInfo"
             , `Assoc [ "name", `String "claude-code"; "version", `String "fixture" ] )
           ])
  in
  let admitted label = function
    | Ok _ -> ()
    | Error { Runtime_official_client_mcp.detail; _ } -> failf "%s refused: %s" label detail
  in
  let phase () =
    match (Runtime_official_client_mcp.snapshot_session session).phase with
    | Runtime_official_client_mcp.Awaiting_initialize -> "awaiting_initialize"
    | Runtime_official_client_mcp.Awaiting_initialized -> "awaiting_initialized"
    | Runtime_official_client_mcp.Ready -> "ready"
  in
  admitted "first initialize" (initialize 1);
  admitted
    "first initialized"
    (send ~id:None ~method_name:"notifications/initialized" ~params:(`Assoc []));
  check string "ready after first handshake" "ready" (phase ());
  admitted "reconnect initialize" (initialize 2);
  check string "reconnect restarts the handshake" "awaiting_initialized" (phase ());
  (match send ~id:(Some 3) ~method_name:"tools/list" ~params:(`Assoc []) with
   | Error { stage; _ } -> check string "stage" "MCP tools/list" stage
   | Ok _ -> fail "tools/list ran before the reconnect handshake finished");
  admitted
    "second initialized"
    (send ~id:None ~method_name:"notifications/initialized" ~params:(`Assoc []));
  admitted "tools/list after reconnect" (send ~id:(Some 4) ~method_name:"tools/list" ~params:(`Assoc []))
;;

let test_shared_mcp_bridge_owns_exact_dispatch () =
  let tool_specs () =
    [ `Assoc
        [ "name", `String "masc_probe"
        ; "description", `String "fixture"
        ; "inputSchema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let call_tool ~name ~call_id:_ ~arguments:_ =
    if String.equal name "missing"
    then None
    else failf "unexpected tool dispatch reached the callback: %s" name
  in
  let session = Runtime_official_client_mcp.create_session () in
  let dispatch json =
    Runtime_official_client_mcp.handle_message
      ~session
      ~server_name:"masc"
      ~tool_specs
      ~call_tool
      json
    |> Result.get_ok
  in
  let callback_count = ref 0 in
  let guarded_call_tool ~name:_ ~call_id:_ ~arguments:_ =
    incr callback_count;
    Some { Runtime_official_client_mcp.success = true; content = "unexpected"; content_blocks = None }
  in
  let fresh_session = Runtime_official_client_mcp.create_session () in
  let rejects_phase label message =
    match
      Runtime_official_client_mcp.handle_message
        ~session:fresh_session
        ~server_name:"masc"
        ~tool_specs
        ~call_tool:guarded_call_tool
        message
    with
    | Error { stage; _ } when String.starts_with ~prefix:"MCP " stage -> ()
    | Error _ -> failf "%s had the wrong lifecycle error stage" label
    | Ok _ -> failf "%s bypassed the MCP lifecycle" label
  in
  rejects_phase
    "list before initialize"
    (`Assoc
       [ "jsonrpc", `String "2.0"
       ; "id", `Int 90
       ; "method", `String "tools/list"
       ; "params", `Assoc []
       ]);
  rejects_phase
    "call before initialize"
    (`Assoc
       [ "jsonrpc", `String "2.0"
       ; "id", `Int 91
       ; "method", `String "tools/call"
       ; ( "params"
         , `Assoc
             [ "name", `String "masc_probe"
             ; "arguments", `Assoc []
             ] )
       ]);
  check int "pre-initialize callback count" 0 !callback_count;
  let initialized =
    Runtime_official_client_mcp.handle_message
      ~session:fresh_session
      ~server_name:"masc"
      ~tool_specs
      ~call_tool:guarded_call_tool
      (`Assoc
         [ "jsonrpc", `String "2.0"
         ; "id", `Int 92
         ; "method", `String "initialize"
         ; ( "params"
           , `Assoc
               [ "protocolVersion", `String "2025-11-25"
               ; "capabilities", `Assoc []
               ; ( "clientInfo"
                 , `Assoc
                     [ "name", `String "official-client-test"
                     ; "version", `String "1"
                     ] )
               ] )
         ])
    |> Result.get_ok
  in
  check bool "initialize has response" true (Option.is_some initialized.response);
  rejects_phase
    "call before initialized notification"
    (`Assoc
       [ "jsonrpc", `String "2.0"
       ; "id", `Int 93
       ; "method", `String "tools/call"
       ; ( "params"
         , `Assoc
             [ "name", `String "masc_probe"
             ; "arguments", `Assoc []
             ] )
       ]);
  check int "pre-ready callback count" 0 !callback_count;
  let initialize =
    dispatch
      (`Assoc
         [ "jsonrpc", `String "2.0"
         ; "id", `Int 0
         ; "method", `String "initialize"
         ; ( "params"
           , `Assoc
               [ "protocolVersion", `String "2025-11-25"
               ; "capabilities", `Assoc []
               ; ( "clientInfo"
                 , `Assoc
                     [ "name", `String "official-client-test"
                     ; "version", `String "1"
                     ] )
               ] )
         ])
  in
  check bool "initialize has response" true (Option.is_some initialize.response);
  let notification =
    dispatch
      (`Assoc
         [ "jsonrpc", `String "2.0"
         ; "method", `String "notifications/initialized"
         ; "params", `Assoc []
         ])
  in
  check (option string) "notification has no response" None
    (Option.map Yojson.Safe.to_string notification.response);
  let list =
    dispatch
      (`Assoc
         [ "jsonrpc", `String "2.0"
         ; "id", `Int 1
         ; "method", `String "tools/list"
         ; "params", `Assoc []
         ])
  in
  check bool "list has response" true (Option.is_some list.response);
  check bool "list did not call a tool" false list.tool_called;
  let receive id =
    match
      Runtime_official_client_mcp.receive_message ~session ~server_name:"masc" ~tool_specs
        (`Assoc
           [ "jsonrpc", `String "2.0"
           ; "id", `Int id
           ; "method", `String "tools/call"
           ; "params", `Assoc [ "name", `String "masc_probe"; "arguments", `Assoc [] ]
           ])
    with
    | Ok (Runtime_official_client_mcp.Tool_call call) ->
      let outcome =
        Runtime_tool_withdrawal.during call.withdrawal (fun () ->
          Some { Runtime_official_client_mcp.success = true; content = "ready"; content_blocks = None })
      in
      check bool "the response is ready to write" true
        (Option.is_some (call.answer outcome).response);
      call
    | Ok (Runtime_official_client_mcp.Answered _) -> fail "the bridge answered before the tool ran"
    | Error error -> fail error.detail
  in
  let cancel id =
    let reply =
      dispatch
        (`Assoc
           [ "jsonrpc", `String "2.0"
           ; "method", `String "notifications/cancelled"
           ; "params", `Assoc [ "requestId", `Int id ]
           ])
    in
    check bool "cancellation is a notification" true (Option.is_none reply.response)
  in
  let first_id = 101 and later_id = 102 in
  let writing = receive first_id in
  let finished = receive later_id in
  finished.release ();
  cancel later_id;
  check bool "a late cancellation cannot withdraw a finished response" false
    (Runtime_tool_withdrawal.is_withdrawn finished.withdrawal);
  cancel first_id;
  check bool "finishing a later response leaves the first one cancellable" true
    (Runtime_tool_withdrawal.is_withdrawn writing.withdrawal);
  writing.release ();
  let unknown =
    dispatch
      (`Assoc
         [ "jsonrpc", `String "2.0"
         ; "id", `String "call-unknown"
         ; "method", `String "tools/call"
         ; ( "params"
           , `Assoc
               [ "name", `String "missing"
               ; "arguments", `Assoc []
               ] )
         ])
  in
  check bool "unknown tool did not execute" false unknown.tool_called;
  let open Yojson.Safe.Util in
  check int
    "unknown tool JSON-RPC code"
    (-32602)
    (unknown.response |> Option.get |> member "error" |> member "code" |> to_int);
  (match
     Runtime_official_client_mcp.handle_message
       ~session
       ~server_name:"masc"
       ~tool_specs
       ~call_tool
       (`Assoc
          [ "jsonrpc", `String "2.0"
          ; "id", `Bool true
          ; "method", `String "tools/list"
          ])
   with
   | Error { stage = "MCP message"; _ } -> ()
   | Error _ -> fail "invalid request id had the wrong error stage"
   | Ok _ -> fail "boolean JSON-RPC request id was admitted");
  let rejects label message =
    match
      Runtime_official_client_mcp.handle_message
        ~session
        ~server_name:"masc"
        ~tool_specs
        ~call_tool
        message
    with
    | Error { stage = "MCP message"; _ } -> ()
    | Error _ -> failf "%s had the wrong error stage" label
    | Ok _ -> failf "%s was admitted" label
  in
  let rejects_raw label raw_message =
    rejects label (Yojson.Safe.from_string raw_message)
  in
  rejects
    "explicit null notification id"
    (`Assoc
       [ "jsonrpc", `String "2.0"
       ; "id", `Null
       ; "method", `String "notifications/initialized"
       ; "params", `Assoc []
       ]);
  rejects
    "scalar params"
    (`Assoc
       [ "jsonrpc", `String "2.0"
       ; "id", `Int 2
       ; "method", `String "tools/list"
       ; "params", `Null
       ]);
  rejects_raw
    "duplicate method"
    {|{"jsonrpc":"2.0","id":3,"method":"tools/list","method":"tools/call","params":{}}|};
  rejects_raw
    "nested duplicate argument"
    {|{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"missing","arguments":{"score":1,"score":2}}}|};
  rejects
    "unknown top-level field"
    (`Assoc
       [ "jsonrpc", `String "2.0"
       ; "id", `Int 5
       ; "method", `String "tools/list"
       ; "params", `Assoc []
       ; "fallback", `Bool true
       ]);
  rejects_raw
    "non-finite nested value"
    {|{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"missing","arguments":{"score":NaN}}}|}
;;

let test_shared_mcp_protocol_is_negotiated () =
  let tool_specs () = [] in
  let call_tool ~name:_ ~call_id:_ ~arguments:_ = None in
  let initialize protocol_version =
    `Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", `Int 1
      ; "method", `String "initialize"
      ; ( "params"
        , `Assoc
            [ "protocolVersion", `String protocol_version
            ; "capabilities", `Assoc []
            ; ( "clientInfo"
              , `Assoc
                  [ "name", `String "official-client-test"
                  ; "version", `String "1"
                  ] )
            ] )
      ]
  in
  let open Yojson.Safe.Util in
  let handle message =
    Runtime_official_client_mcp.handle_message
      ~session:(Runtime_official_client_mcp.create_session ())
      ~server_name:"masc"
      ~tool_specs
      ~call_tool
      message
  in
  match
    handle (initialize "2025-11-25")
  with
  | Error error -> fail (error.stage ^ ": " ^ error.detail)
  | Ok dispatch ->
    check string
      "measured Antigravity protocol"
      "2025-11-25"
      (dispatch.response
       |> Option.get
       |> member "result"
       |> member "protocolVersion"
       |> to_string);
    check string
      "MCP server version uses the canonical build owner"
      Build_version.current
      (dispatch.response
       |> Option.get
       |> member "result"
       |> member "serverInfo"
       |> member "version"
       |> to_string);
    List.iter
      (fun requested ->
        match handle (initialize requested) with
        | Error error -> fail (error.stage ^ ": " ^ error.detail)
        | Ok dispatch ->
          check string
            (requested ^ " is answered with a session revision this server has")
            "2025-11-25"
            (dispatch.response
             |> Option.get
             |> member "result"
             |> member "protocolVersion"
             |> to_string))
      [ "2099-01-01"; "2024-11-05"; "2026-07-28" ];
    (match
       handle
         (`Assoc
            [ "jsonrpc", `String "2.0"
            ; "id", `Int 2
            ; "method", `String "initialize"
            ; ( "params"
              , `Assoc
                  [ "capabilities", `Assoc []
                  ; ( "clientInfo"
                    , `Assoc
                        [ "name", `String "official-client-test"
                        ; "version", `String "1"
                        ] )
                  ] )
            ])
     with
     | Error { stage = "MCP initialize"; _ } -> ()
     | Error _ -> fail "missing protocol version had the wrong stage"
     | Ok _ -> fail "missing protocol version inherited a hidden default")
;;

let test_unsupported_control_request_fails_closed () =
  let request =
    {|{"type":"control_request","request_id":"permission-1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{}}}|}
  in
  with_fixture [ Emit request ] (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Unsupported_control_request "can_use_tool") -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "unsupported permission request was admitted")
;;

let test_dynamic_tool_tokenizer_chars_are_validated () =
  let tool : Runtime_claude_turn.dynamic_tool =
    { name = "bad,tool"
    ; description = "invalid fixture"
    ; input_schema = `Assoc []
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = true; content = "unused"; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  let config = Runtime_claude_command.default_config ~cwd:"/tmp" in
  match
    Runtime_claude_code.validate_turn
      ~dynamic_tools:[ tool ]
      config
      ~prompt:"fixture"
      ~images:[]
  with
  | Error (Runtime_claude_error.Invalid_config _) -> ()
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok () -> fail "allowedTools delimiter was admitted in a tool name"
;;

(* [allowedTools] and the calls that come back name a tool, so two tools of
   one name could not be told apart. *)
let test_two_dynamic_tools_of_one_name_are_refused () =
  let tool name : Runtime_claude_turn.dynamic_tool =
    { name
    ; description = "fixture"
    ; input_schema = `Assoc []
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = true; content = "unused"; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  let validate names =
    Runtime_claude_code.validate_turn_inputs ~dynamic_tools:(List.map tool names) ~images:[]
  in
  (match validate [ "read"; "write"; "search" ] with
   | Ok () -> ()
   | Error error -> fail (Runtime_claude_error.error_to_string error));
  match validate [ "read"; "write"; "read" ] with
  | Error (Runtime_claude_error.Invalid_config _) -> ()
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok () -> fail "two tools of one name were admitted"
;;

let suites =
  [ ( "mcp"
    , [ test_case
            "stream preserves text and tool identity"
            `Quick
            test_stream_events_preserve_text_and_tool_identity
      ; test_case "four messages retain partial blocks and citation metadata" `Quick
            test_four_partial_messages_preserve_all_blocks
      ; test_case "partial text precedes complete block without duplication" `Quick
            test_partial_text_streams_before_complete_block
      ; test_case "partial thinking retains only the complete suffix" `Quick
            test_partial_thinking_preserves_complete_suffix
      ; test_case "thinking cannot enter a public text block" `Quick
            test_partial_thinking_rejects_text_block
      ; test_case
            "stream preserves native tool origin"
            `Quick
            test_stream_events_preserve_native_tool_origin
      ; test_case
            "pre-admission tool call is rejected"
            `Quick
            test_tool_call_before_turn_admission_is_rejected
      ; test_case
            "post-effect response failure requires recovery"
            `Quick
            test_post_effect_response_failure_requires_recovery
      ; test_case
            "context overflow after tool records effect"
            `Quick
            test_context_overflow_after_tool_records_effect
      ; test_case
            "context overflow after response records activity"
            `Quick
            test_context_overflow_after_response_records_activity
      ; test_case
            "empty assistant keeps context overflow retry safe"
            `Quick
            test_context_overflow_after_empty_assistant_remains_retry_safe
      ; test_case
            "dynamic tool meta follows declared loading"
            `Quick
            test_dynamic_tool_meta_follows_declared_loading
      ; test_case
            "tool result ceiling belongs to the execution lane"
            `Quick
            test_tool_result_inline_ceiling_is_lane_specific
      ; test_case "host stop carries the newest request input" `Quick
            test_host_stop_carries_the_newest_request_input
      ; test_case
            "client reconnect handshakes again on the same session"
            `Quick
            test_a_client_reconnect_handshakes_again_on_the_same_session
      ; test_case
            "shared bridge owns exact dispatch"
            `Quick
            test_shared_mcp_bridge_owns_exact_dispatch
      ; test_case
            "shared protocol is negotiated"
            `Quick
            test_shared_mcp_protocol_is_negotiated
      ; test_case
            "notification is acknowledged on the control channel"
            `Quick
            test_mcp_notification_is_acknowledged_on_the_control_channel
      ; test_case
            "unsupported control request fails closed"
            `Quick
            test_unsupported_control_request_fails_closed
      ; test_case
            "allowedTools tokenizer chars validated"
            `Quick
            test_dynamic_tool_tokenizer_chars_are_validated
      ; test_case "two tools of one name are refused" `Quick
            test_two_dynamic_tools_of_one_name_are_refused
      ] )
  ]
