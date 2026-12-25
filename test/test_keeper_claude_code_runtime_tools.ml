open Alcotest
open Masc
open Test_keeper_claude_code_runtime_fixture

let mcp_tool_call ~request_id ~tool_name ~arguments =
  let message =
    `Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", `String request_id
      ; "method", `String "tools/call"
      ; "params",
        `Assoc
          [ "name", `String tool_name
          ; "arguments", arguments
          ]
      ]
  in
  `Assoc
    [ "type", `String "control_request"
    ; "request_id", `String ("mcp-call-" ^ request_id)
    ; "request",
      `Assoc
        [ "subtype", `String "mcp_message"
        ; "server_name", `String "masc"
        ; "message", message
        ]
    ]
  |> Yojson.Safe.to_string
;;

(* The fixture Keeper has handed out 40 turn numbers but committed no usage
   ([total_turns = 0]), the state a crash between allocation and commit
   leaves. Its cycles must run as turns 41 and 42 (#52839). *)
let run_unified_autonomous_read_cycles ~base_path ~cli_path =
  with_unified_autonomous_cycle ~last_turn_id:40 ~base_path ~cli_path
    (fun ~config ~keeper_name ~meta ~trace_id ~checkpoint_path
         ~shared_context ~run ->
                    let completed meta = match run meta with
                      | Error failure -> fail (Agent_core.Error.to_string failure.error)
                      | Ok (Keeper_unified_turn.Turn_completed {meta; _}) -> meta
                      | Ok (Turn_checkpointed _ | Turn_rolled_over _ | Turn_input_required _
                           | Turn_cancelled _ | Turn_skipped _ | Turn_rested _) ->
                        fail "provider terminal did not complete the autonomous cycle" in
                    let next_meta = completed meta in
                    check bool "first official cycle writes no AGENT_CORE checkpoint" false
                      (Sys.file_exists checkpoint_path);
                    (match Agent_core.Context.of_json ~eio:true
                        (Agent_core.Context.to_json !shared_context) with
                     | Ok restored -> shared_context := restored
                     | Error error -> fail (Agent_core.Context.decode_error_to_string error));
                    ignore (completed next_meta);
                    check bool "second official cycle also writes no AGENT_CORE checkpoint" false
                      (Sys.file_exists checkpoint_path);
                    let rows = match Keeper_tool_call_log.read_recent ~keeper_name ~n:100 () with
                      | Error (Keeper_tool_call_log.Index_unavailable detail) -> fail detail
                      | Ok rows -> List.filter (fun row -> Yojson.Safe.Util.(
                          member "tool" row = `String "keeper_tasks_list"
                          && member "trace_id" row = `String trace_id)) rows in
                    check (list int) "real ledger keeps all repeated reads in their allocated cycles"
                      [41;41;42] (List.map (fun row -> Yojson.Safe.Util.(member "keeper_turn_id" row |> to_int)) rows);
                    check (list string) "all reads execute successfully without a repeat-count stop"
                      ["ok";"ok";"ok"] (List.map (fun row -> Yojson.Safe.Util.(member "wire_outcome" row |> to_string)) rows);
                    List.iter (fun field -> match List.map (Yojson.Safe.Util.member field) rows with
                      | [first;second;third] -> check bool ("same actual " ^ field ^ " is retained across cycles")
                          true (first=second && second=third)
                      | _ -> fail "expected three actual retained reads") ["input";"output"];
                    let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
                    List.iter (fun absolute_turn ->
                      match Server_keeper_turn_records.read_exact ~store ~keeper:keeper_name
                          ~turn_ref:(Ids.Turn_ref.make ~trace_id ~absolute_turn) with
                      | Ok (Some record, _) ->
                        check string "the turn record carries the allocated turn"
                          (Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id ~absolute_turn))
                          (Ids.Turn_ref.to_string record.Turn_record.turn_ref)
                      | Ok (None, _) -> failf "no turn record under allocated turn %d" absolute_turn
                      | Error error -> fail (Server_keeper_turn_records.exact_error_to_string error))
                      [41; 42];
                    (match Server_keeper_turn_records.read_exact ~store ~keeper:keeper_name
                        ~turn_ref:(Ids.Turn_ref.make ~trace_id ~absolute_turn:1) with
                     | Ok (None, _) -> ()
                     | Ok (Some _, _) -> fail "a turn record reused a number below the allocator"
                     | Error error -> fail (Server_keeper_turn_records.exact_error_to_string error)))
;;

let test_keeper_projects_typed_tool_history_and_lifecycle () =
  let base_path = temp_workspace () in
  let prompt_marker = Filename.concat base_path "typed-history-prompt.json" in
  let bus = Agent_core.Event_bus.create () in
  let captured_events = ref [] in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let tool_use : Agent_core.Types.message =
         { origin = Llm_provider.Types.Conversation;  role = Assistant
         ; content =
             [ ToolUse
                 { id = "prior-tool-call"
                 ; name = "prior_tool"
                 ; input = `Assoc [ "path", `String "README.md" ]
                 }
             ]
         ; name = None
         ; tool_call_id = None
         ; metadata = []
         }
       in
       let tool_result =
         Agent_core.Types.tool_result_msg
           ~tool_use_id:"prior-tool-call"
           ~content:"prior result"
           ()
       in
       with_fixture
         ~prompt_marker
         [ Emit (assistant ~turn_id:"turn-history-1" "MASC_CLAUDE_HISTORY")
         ; Emit (result ~turn_id:"turn-history-1" "MASC_CLAUDE_HISTORY")
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~initial_messages:[ tool_use; tool_result ]
                ~event_bus:bus
                ~event_capture:captured_events
                ~base_path
                ~cli_path
                ~goal:"CURRENT_GOAL"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok turn ->
              check string
                "history response"
                "MASC_CLAUDE_HISTORY"
                (keeper_response_text turn));
       let input = open_in_bin prompt_marker in
       let raw =
         Fun.protect ~finally:(fun () -> close_in input) (fun () -> input_line input)
       in
       let history =
         content_of_wire_message raw
         |> Yojson.Safe.from_string
         |> Yojson.Safe.Util.member "history"
         |> Yojson.Safe.Util.to_list
       in
       (match history with
        | [ assistant_history; tool_history ] ->
          let envelope_message value =
            let open Yojson.Safe.Util in
            check string
              "history envelope schema"
              Keeper_official_client_context_codec.schema
              (value |> member "schema" |> to_string);
            value |> member "message"
          in
          let assistant_history = envelope_message assistant_history in
          let tool_history = envelope_message tool_history in
          check string
            "assistant history role"
            "assistant"
            Yojson.Safe.Util.(assistant_history |> member "role" |> to_string);
          let tool_use_block =
            Yojson.Safe.Util.(assistant_history |> member "content_blocks" |> to_list)
            |> List.hd
          in
          check string
            "typed tool use"
            "tool_use"
            Yojson.Safe.Util.(tool_use_block |> member "type" |> to_string);
          check string
            "tool result history role"
            "tool"
            Yojson.Safe.Util.(tool_history |> member "role" |> to_string)
        | _ -> fail "typed history projection did not preserve the tool cycle");
       let lifecycle_kinds =
         !captured_events
         |> List.map (fun event ->
           Agent_core.Event_bus.payload_kind event.Agent_core.Event_bus.payload)
       in
       check
         (list string)
         "official-client lifecycle"
         [ "agent_started"; "agent_completed" ]
         lifecycle_kinds)
;;

let test_keeper_projects_masc_tool () =
  let base_path = temp_workspace () in
  let raw_trace_path = Filename.concat base_path "claude-raw-trace.jsonl" in
  let raw_trace =
    Agent_core.Raw_trace.create ~path:raw_trace_path ()
    |> Result.map_error (fun error -> fail (Agent_core.Error.to_string error))
    |> Result.get_ok
  in
  let observed = ref `Null in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic fixture marker"
      ~parameters:[ marker_param ]
      (fun input ->
        observed := input;
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit_and_read mcp_call
         ; Emit (assistant ~turn_id:"turn-tool-1" "MASC_CLAUDE_TOOL")
         ; Emit (result ~turn_id:"turn-tool-1" "MASC_CLAUDE_TOOL")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~base_path
               ~cli_path
               ~goal:"USE_TOOL"
               ~raw_trace
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn ->
             check string
               "tool response"
               "MASC_CLAUDE_TOOL"
               (keeper_response_text turn);
             check string
               "tool arguments"
               {|{"marker":"from-claude"}|}
               (Yojson.Safe.to_string !observed);
             (match turn.trace_ref with
              | Some trace_ref ->
                check string "RAW trace path" raw_trace_path trace_ref.path
              | None -> fail "Claude Code turn did not expose its RAW trace reference");
             let input = open_in_bin raw_trace_path in
             let raw =
               Fun.protect
                 ~finally:(fun () -> close_in input)
                 (fun () -> really_input_string input (in_channel_length input))
             in
             check bool
               "RAW trace contains tool input"
               true
               (String_util.contains_substring raw "from-claude");
             check bool
               "RAW trace contains tool output"
               true
               (String_util.contains_substring raw "MASC_TOOL_RESULT")))
;;

let test_checkpointless_reads_cross_unified_owner_cycles () =
  let base_path = temp_workspace () in
  let query =
    `Assoc
      [ "status", `String "todo"
      ; "limit", `Int 10
      ; "projection", `String "compact"
      ]
  in
  let call request_id =
    mcp_tool_call
      ~request_id
      ~tool_name:"keeper_tasks_list"
      ~arguments:query
  in
  let first_lines =
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read (call "tasks-1")
    ; Emit_and_read (call "tasks-2")
    ; Emit (assistant ~turn_id:"unified-turn-1" "POLL_TURN_ONE_COMPLETE")
    ; Emit (result ~turn_id:"unified-turn-1" "POLL_TURN_ONE_COMPLETE")
    ]
  in
  let second_lines =
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read (call "tasks-3")
    ; Emit (assistant ~turn_id:"unified-turn-2" "POLL_TURN_TWO_COMPLETE")
    ; Emit (result ~turn_id:"unified-turn-2" "POLL_TURN_TWO_COMPLETE")
    ]
  in
  Masc_test_deps.with_process_env
    "MASC_KEEPER_AUTONOMOUS_ENABLED"
    (Some "true")
    (fun () ->
       Fun.protect
         ~finally:(fun () -> cleanup_tree base_path)
         (fun () ->
            with_fixture_sequence first_lines second_lines (fun cli_path ->
              run_unified_autonomous_read_cycles ~base_path ~cli_path)))
;;

(* WP1 completion trigger (native tool provenance): each official-client
   runtime fixture must emit a native tool event that is distinguishable from
   a MASC/MCP dynamic-tool event by a typed record_type, not by a string
   heuristic over tool names, with matching counts and zero unknown-origin
   events. antigravity (test_keeper_antigravity_runtime.ml) and codex
   (test_runtime_codex_app_server.ml) already cover this; before this test,
   claude_code had zero coverage even though runtime_claude_code.ml emits
   [Native_tool_started]/[Native_tool_finished] (see await_terminal) alongside
   [Dynamic_tool_started]/[Dynamic_tool_finished] for MCP/MASC tool calls on a
   separate control-request channel. This fixture drives one of each in a
   single turn and asserts the RAW trace record_type counts. *)
let test_keeper_distinguishes_native_and_masc_tool_provenance () =
  let base_path = temp_workspace () in
  let raw_trace_path = Filename.concat base_path "claude-native-raw-trace.jsonl" in
  let raw_trace =
    Agent_core.Raw_trace.create ~path:raw_trace_path ()
    |> Result.map_error (fun error -> fail (Agent_core.Error.to_string error))
    |> Result.get_ok
  in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic fixture marker"
      ~parameters:[ marker_param ]
      (fun _ -> Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit
             (native_tool_call_block
                ~turn_id:"turn-mcp-1"
                ~call_id:"provider-mcp-call-1"
                ~tool_name:"mcp__masc__masc_probe")
         ; Emit_and_read mcp_call
         ; Emit
             (native_tool_result
                ~call_id:"provider-mcp-call-1"
                ~content:"MASC_TOOL_RESULT")
         ; Emit
             (native_tool_call_block
                ~turn_id:"turn-native-1"
                ~call_id:"native-call-1"
                ~tool_name:"Bash")
         ; Emit (native_tool_result ~call_id:"native-call-1" ~content:"native tool output")
         ; Emit (assistant ~turn_id:"turn-native-1" "MASC_CLAUDE_NATIVE")
         ; Emit (result ~turn_id:"turn-native-1" "MASC_CLAUDE_NATIVE")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~base_path
               ~cli_path
               ~goal:"USE_NATIVE_AND_MASC_TOOLS"
               ~raw_trace
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn ->
             check string
               "native+masc tool response"
               "MASC_CLAUDE_NATIVE"
               (keeper_response_text turn);
             let records =
               match Agent_core.Raw_trace.read_all ~path:raw_trace_path () with
               | Ok records -> records
               | Error error -> fail (Agent_core.Error.to_string error)
             in
             let records_of_type record_type =
               List.filter
                 (fun (record : Agent_core.Raw_trace.record) ->
                    record.record_type = record_type)
                 records
             in
             check int
               "native tool start count"
               2
               (List.length (records_of_type Native_tool_started));
             check int
               "native tool finish count"
               2
               (List.length (records_of_type Native_tool_finished));
             check int
               "MASC tool execution start count"
               1
               (List.length (records_of_type Tool_execution_started));
             check int
               "MASC tool execution finish count"
               1
               (List.length (records_of_type Tool_execution_finished));
             let native_starts = records_of_type Native_tool_started in
             check bool "MCP wrapper is typed in RAW" true
               (List.exists
                  (fun (record : Agent_core.Raw_trace.record) ->
                     record.native_tool_identity
                     = Some (Agent_core.Raw_trace.Call_id "provider-mcp-call-1")
                     && record.native_tool_origin = Some Agent_core.Raw_trace.Mcp_wrapper)
                  native_starts);
             check bool "built-in action is typed in RAW" true
               (List.exists
                  (fun (record : Agent_core.Raw_trace.record) ->
                     record.native_tool_identity
                     = Some (Agent_core.Raw_trace.Call_id "native-call-1")
                     && record.native_tool_origin = Some Agent_core.Raw_trace.Built_in)
                  native_starts)))
;;

(* #39360: Claude Code also reports a MASC tool call as an [mcp__masc__*]
   tool_use. The MASC tool path already opened that call's tool_use block,
   so the client's record opens no native block and no native chat row.
   A built-in Read still opens both. *)
let test_keeper_masc_call_opens_no_native_block () =
  let base_path = temp_workspace () in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic fixture marker"
      ~parameters:[ marker_param ]
      (fun _ -> Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  let events = ref [] in
  let chat = Native_tool_outcome_fixture.create () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit
             (native_tool_call_block
                ~turn_id:"turn-mcp-1"
                ~call_id:"provider-mcp-call-1"
                ~tool_name:"mcp__masc__masc_probe")
         ; Emit_and_read mcp_call
         ; Emit
             (native_tool_result
                ~call_id:"provider-mcp-call-1"
                ~content:"MASC_TOOL_RESULT")
         ; Emit
             (native_tool_call_block
                ~turn_id:"turn-native-1"
                ~call_id:"native-call-1"
                ~tool_name:"Read")
         ; Emit (native_tool_result ~call_id:"native-call-1" ~content:"native tool output")
         ; Emit (assistant ~turn_id:"turn-native-1" "MASC_CLAUDE_NATIVE")
         ; Emit (result ~turn_id:"turn-native-1" "MASC_CLAUDE_NATIVE")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~base_path
               ~cli_path
               ~goal:"USE_NATIVE_AND_MASC_TOOLS"
               ~on_event:(fun event ->
                 events := event :: !events;
                 Native_tool_outcome_fixture.on_event chat event)
               ~on_client_event:(fun ~attempt:_ -> Native_tool_outcome_fixture.on_client_event chat)
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ ->
             let events = List.rev !events in
             let starts kind =
               List.filter_map
                 (function
                   | Agent_core.Types.ContentBlockStart { content_type; tool_id; tool_name; _ }
                     when String.equal content_type kind -> Some (tool_id, tool_name)
                   | _ -> None)
                 events
             in
             check (list (pair (option string) (option string)))
               "only the built-in opens a native block"
               [ Some "native-call-1", Some "Read" ]
               (starts Runtime_native_tools.stream_content_type);
             check (list (pair (option string) (option string)))
               "the MASC call keeps its one tool_use block"
               [ Some "call-1", Some "masc_probe" ]
               (starts "tool_use");
             let rec stops_only_opened opened = function
               | [] -> true
               | Agent_core.Types.ContentBlockStart { index; _ } :: rest
               | Agent_core.Types.ContentBlockDelta { index; _ } :: rest ->
                 stops_only_opened (index :: opened) rest
               | Agent_core.Types.ContentBlockStop { index } :: rest ->
                 List.mem index opened && stops_only_opened opened rest
               | _ :: rest -> stops_only_opened opened rest
             in
             check bool "no stop for a block that never opened" true
               (stops_only_opened [] events);
             check (list (option string))
               "one native chat row, for Read"
               [ Some "Read" ]
               (List.filter_map
                  (function
                    | Keeper_chat_events.Native_tool_start tool -> Some tool.tool_call_name
                    | _ -> None)
                  (Native_tool_outcome_fixture.events chat));
             Native_tool_outcome_fixture.check chat
               ~expected:
                 [ { Runtime_native_tools.outcome = Result_received { is_error = None }
                   ; exit_code = None
                   }
                 ]))
;;

let test_keeper_streams_text_and_tool_events () =
  let base_path = temp_workspace () in
  let events = ref [] in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic fixture marker"
      ~parameters:[ marker_param ]
      (fun _ ->
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit (assistant ~turn_id:"turn-stream-1" "MASC_")
         ; Emit_and_read mcp_call
         ; Emit (result ~turn_id:"turn-stream-1" "MASC_CLAUDE_STREAM")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~on_event:(fun event -> events := event :: !events)
               ~base_path
               ~cli_path
               ~goal:"USE_TOOL"
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ ->
             match List.rev !events with
             | [ Agent_core.Types.MessageStart
                   { id = "assistant-turn-stream-1"
                   ; model = "claude-fixture"
                   ; usage = None
                   }
               ; ContentBlockDelta { index = 0; delta = TextDelta "MASC_" }
               ; ContentBlockStop {index=0}
               ; ContentBlockStart
                   { index = 1
                   ; content_type = "tool_use"
                   ; tool_id = Some "call-1"
                   ; tool_name = Some "masc_probe"
                   }
               ; ContentBlockDelta
                   { index = 1
                   ; delta = InputJsonSnapshot arguments
                   }
               ; ContentBlockStop { index = 1 }
               ; ContentBlockDelta
                   { index = 2; delta = TextDelta "CLAUDE_STREAM" }
               ; ContentBlockStop {index=2}
               ; MessageDelta { stop_reason = Some EndTurn; usage = None }
               ; MessageStop
               ] ->
               check string
                 "exact keeper tool arguments"
                 {|{"marker":"from-claude"}|}
                 arguments
             | _ -> fail "Keeper did not project the exact Claude stream") )
;;

let streamed_text events =
  List.filter_map
    (function
      | Agent_core.Types.ContentBlockDelta { delta = Agent_core.Types.TextDelta text; _ } ->
        Some text
      | _ -> None)
    events
  |> String.concat ""
;;

(* Two responses around a built-in tool call. The native tool block is not a
   row on any chat surface, so without a break the viewer read
   "확인할게요.완료". The result repeats the last response, which already
   streamed, so the end of the turn adds nothing. *)
let test_keeper_preserves_claude_thinking_before_tools () =
  let base_path = temp_workspace () in
  let events = ref [] in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [Emit (response_frame ~uuid:"thinking-envelope" ~message_id:"thinking-message"
          (`Assoc ["type", `String "thinking"; "thinking", `String "Inspect the state";
            "signature", `String "opaque-signature"]));
       Emit (response_native_tool ~turn_id:"thinking-turn" ~message_id:"thinking-message"
          ~call_id:"thinking-tool" ~tool_name:"Read");
       (* The same envelope again while the call is open: still one start. *)
       Emit (response_native_tool ~turn_id:"thinking-turn" ~message_id:"thinking-message"
          ~call_id:"thinking-tool" ~tool_name:"Read");
       Emit (native_tool_result ~call_id:"thinking-tool" ~content:"observed");
       Emit (response_text ~turn_id:"thinking-turn" ~message_id:"answer-message" "Answer");
       Emit (result_text ~turn_id:"thinking-turn" "Answer")]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"THINK_THEN_ANSWER"
            ~on_event:(fun event -> events := event :: !events) () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok turn ->
            (match List.rev !events with
             | [Agent_core.Types.MessageStart _;
                ContentBlockDelta {index=1; delta=ThinkingDelta "Inspect the state"};
                ContentBlockStop {index=1};
                ContentBlockStart {index=2; content_type="native_tool_use";
                  tool_id=Some "thinking-tool"; tool_name=Some "Read"};
                ContentBlockStop {index=2};
                ContentBlockDelta {index=0; delta=TextDelta "Answer"};
                ContentBlockStop {index=0};
                MessageDelta _; MessageStop] -> ()
             | _ -> fail "thinking, native tool, and answer lost their order or separate indices");
            check string "thinking does not enter final response" "Answer" (keeper_response_text turn)))
;;

let test_partial_content_boundaries_keep_message_and_channel_identity () =
  let frame event = Yojson.Safe.to_string (`Assoc ["type", `String "stream_event";
    "session_id", `String "__SESSION__"; "parent_tool_use_id", `Null; "event", event]) in
  let message id = frame (`Assoc ["type", `String "message_start";
    "message", `Assoc ["id", `String id; "model", `String "claude-fixture"]]) in
  let block index kind = frame (`Assoc ["type", `String "content_block_start";
    "index", `Int index; "content_block", `Assoc ["type", `String kind; kind, `String ""]]) in
  let piece index kind text = frame (`Assoc ["type", `String "content_block_delta";
    "index", `Int index; "delta", `Assoc ["type", `String (kind ^ "_delta"); kind, `String text]]) in
  let stop index = frame (`Assoc ["type", `String "content_block_stop"; "index", `Int index]) in
  let complete ~uuid id kind text = response_frame ~uuid ~message_id:id
      (`Assoc ["type", `String kind; kind, `String text]) in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let events = ref [] in
    with_fixture [
      Emit (message "old"); Emit (block 0 "text"); Emit (piece 0 "text" "Before");
      Emit (complete ~uuid:"old-envelope" "old" "text" "Before"); Emit (stop 0); Emit (stop 0);
      Emit (response_native_tool ~turn_id:"native" ~message_id:"native" ~call_id:"background" ~tool_name:"Read");
      Emit (message "thinking"); Emit (block 0 "thinking"); Emit (piece 0 "thinking" "Inspect ");
      Emit (stop 0);
      Emit (message "answer"); Emit (block 0 "text"); Emit (piece 0 "text" "An");
      Emit (native_tool_result ~call_id:"background" ~content:"done");
      (* The old thinking envelope completes after the answer is open. *)
      Emit (complete ~uuid:"thinking-envelope" "thinking" "thinking" "Inspect state");
      Emit (piece 0 "text" "swer"); Emit (stop 0);
      Emit (complete ~uuid:"answer-envelope" "answer" "text" "Answer");
      Emit (complete ~uuid:"answer-envelope" "answer" "text" "Answer"); Emit (stop 0);
      Emit (complete ~uuid:"same-first" "same" "text" "echo");
      Emit (complete ~uuid:"same-second" "same" "text" "echo");
      Emit (complete ~uuid:"same-second" "same" "text" "echo");
      Emit (result_text ~turn_id:"finished" "echoecho")]
      (fun cli_path -> match run_keeper_turn ~base_path ~cli_path ~goal:"BOUNDARIES"
          ~on_event:(fun event -> events := event :: !events) () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok _ ->
            let observed = List.rev !events |> List.filter_map (function
              | Agent_core.Types.ContentBlockDelta {index; delta=TextDelta text} -> Some (`Text (index,text))
              | ContentBlockDelta {index; delta=ThinkingDelta text} -> Some (`Thinking (index,text))
              | ContentBlockStart {index; content_type="native_tool_use"; _} -> Some (`Tool index)
              | ContentBlockStop {index} -> Some (`Stop index)
              | _ -> None) in
            check bool "only the exact completed content closes, once" true
              (observed = [`Text (0,"Before"); `Stop 0; `Tool 1;
                `Thinking (2,"Inspect "); `Text (3,"\n\nAn"); `Stop 1;
                `Thinking (2,"state"); `Stop 2; `Text (3,"swer"); `Stop 3;
                `Text (4,"\n\necho"); `Stop 4; `Text (5,"echo"); `Stop 5])))
;;

let test_native_completion_reaches_tui () =
  List.iter (fun is_error ->
    let base_path = temp_workspace () in
    let fixture = Native_tool_outcome_fixture.create () in
    let native_result = `Assoc ["type", `String "user"; "parent_tool_use_id", `Null;
      "session_id", `String "__SESSION__"; "uuid", `String "native-result";
      "message", `Assoc ["role", `String "user"; "content", `List [
        `Assoc (["type", `String "tool_result"; "tool_use_id", `String "native-call";
          "content", `String "provider observation"]
          @ Option.to_list (Option.map (fun b -> "is_error", `Bool b) is_error))]]]
      |> Yojson.Safe.to_string in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      with_fixture
        [Emit (response_native_tool ~turn_id:"native-turn" ~message_id:"native-message"
          ~call_id:"native-call" ~tool_name:"Read");
         Emit native_result;
         Emit (response_text ~turn_id:"native-turn" ~message_id:"answer-message" "Answer");
         Emit (result_text ~turn_id:"native-turn" "Answer")]
        (fun cli_path ->
          match run_keeper_turn ~base_path ~cli_path ~goal:"OBSERVE_NATIVE"
            ~on_event:(Native_tool_outcome_fixture.on_event fixture)
            ~on_client_event:(fun ~attempt:_ -> Native_tool_outcome_fixture.on_client_event fixture) () with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok _ -> Native_tool_outcome_fixture.check fixture
              ~expected:[{Runtime_native_tools.outcome=Result_received {is_error}; exit_code=None}])))
    [None; Some false; Some true]
;;

let test_root_heartbeat_reaches_scoped_journal_and_tui ?(retry = false) () =
  let module F = Native_tool_outcome_fixture in
  let module Stream = Keeper_autonomous_stream in
  let module J = Keeper_chat_event_log in
  let module E = Keeper_chat_events in
  List.iter (fun thinking ->
    let base_path = temp_workspace () in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      let keeper_name = "heartbeat-fixture" in
      let secret = "heartbeat-private-cobalt-forest-value" in
      let prefix = "heartbeat-private-" in
      let suffix = "cobalt-forest-value\n" in
      let token_file = Keeper_secret_redaction.ssh_remote_token_file ~base_path ~keeper_name in
      Fs_compat.mkdir_p (Filename.dirname token_file);
      Out_channel.with_open_bin token_file (fun out -> output_string out secret);
      let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
      let expected = Keeper_secret_redaction.redact_text redaction (secret ^ "\n") in
      check bool "exact configured secret is masked" false (expected=secret ^ "\n");
      let direct = F.create ~redaction () in
      let turn_ref = Ids.Turn_ref.make ~trace_id:"claude-heartbeat" ~absolute_turn:1 in
      let autonomous = ref None in
      let stream () = match !autonomous with
        | Some stream -> stream
        | None ->
            let sw = match Eio_context.get_switch_opt () with
              | Some sw -> sw | None -> fail "the turn runs without a switch" in
            let stream = Stream.create ~sw ~base_path ~keeper_name ~turn_ref in
            autonomous := Some stream; stream in
      let journal_path = J.turn_journal_path ~base_dir:base_path ~keeper_name ~turn_ref in
      let read_journal () = match J.read_journal_path_result journal_path with
        | Ok lines -> lines | Error _ -> fail "heartbeat journal unreadable" in
      let fragments events = List.filter_map (function
        | E.Text_delta {text=value; _} | E.Agent_core_thinking_delta {delta=value;_} -> Some value
        | _ -> None) events in
      let failures = ref [] and reports = ref 0 in
      let verify f = try f () with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> failures := exn :: !failures in
      let on_event event =
        F.on_event direct event; Stream.on_event (stream ()) event;
        match event with
        | Agent_core.Types.MessageStop -> Stream.finish (stream ())
            (Stream.Completed {reply="Answer";turn_outcome=Keeper_turn_outcome.Visible_reply})
        | _ -> () in
      let on_client_event ~attempt event =
        F.on_client_event direct event;
        Stream.on_tool_stream_observation (stream ())
          (Keeper_hooks_agent_core.Client_reported {attempt;event});
        match event with
        | Keeper_client_event.Native_tool_progress _ ->
            incr reports;
            verify (fun () ->
              List.iter (fun events -> check (list string)
                "actual heartbeat never flushes a retained model secret prefix" [] (fragments events))
                [F.events direct; List.map (fun (line:J.journaled_event) -> line.event) (read_journal ())])
        | Provider_retry _ | Child_content _ | Native_task _ | Native_tool_completion _ | Tool_result _ -> () in
      let frame event = Yojson.Safe.to_string (`Assoc ["type",`String "stream_event";
        "session_id",`String "__SESSION__";"parent_tool_use_id",`Null;"event",event]) in
      let kind = if thinking then "thinking" else "text" in
      let piece value = frame (`Assoc ["type",`String "content_block_delta";"index",`Int 0;
        "delta",`Assoc ["type",`String (kind ^ "_delta");kind,`String value]]) in
      let tool_name = if retry then "Agent" else "Read" in
      let heartbeat uuid seconds = Yojson.Safe.to_string (`Assoc ["type",`String "tool_progress";
        "session_id",`String "__SESSION__";"uuid",`String uuid;"heartbeat",`Bool true;
        "parent_tool_use_id",`String "native-heartbeat";"tool_use_id",`String "opaque-observation";
        "tool_name",`String tool_name;"elapsed_time_seconds",`Int seconds]) in
      let retry_frames = if not retry then [] else
        List.map (fun clear -> Emit (Yojson.Safe.to_string (`Assoc (
          ["type",`String "tool_progress";"session_id",`String "__SESSION__";
           "uuid",`String (if clear then "retry-clear" else "retry-note");
           "parent_tool_use_id",`String "native-heartbeat";"tool_use_id",`String "opaque-agent-progress";
           "tool_name",`String "Agent";"elapsed_time_seconds",`Int 0;"subagent_type",`String "Explore"]
          @ if clear then [] else ["subagent_retry",`Assoc ["agent_id",`String "child-agent";
            "attempt",`Int 1;"max_retries",`Int 3;"retry_delay_ms",`Int 1500;
            "error_status",`Int 529;"error_category",`String "overloaded"]])))) [false;true] in
      let first = heartbeat "heartbeat-first" 30 in
      with_fixture ([
        Emit (response_native_tool ~turn_id:"native" ~message_id:"native" ~call_id:"native-heartbeat" ~tool_name);
        Emit (frame (`Assoc ["type",`String "message_start";"message",`Assoc ["id",`String "body";"model",`String "claude-fixture"]]));
        Emit (frame (`Assoc ["type",`String "content_block_start";"index",`Int 0;"content_block",`Assoc ["type",`String kind;kind,`String ""]]));
        Emit (piece prefix); Emit first; Emit first; Emit (heartbeat "heartbeat-second" 3)]
        @ retry_frames @ [
        Emit (piece suffix);
        Emit (frame (`Assoc ["type",`String "content_block_stop";"index",`Int 0]));
        Emit (response_frame ~uuid:"body-complete" ~message_id:"body" (`Assoc ["type",`String kind;kind,`String (secret ^ "\n")]));
        Emit (native_tool_result ~call_id:"native-heartbeat" ~content:"observed");
        Emit (heartbeat "heartbeat-late" 100);
        Emit (response_text ~turn_id:"answer" ~message_id:"answer" "Answer");
        Emit (result_text ~turn_id:"final" "Answer")])
        (fun cli_path ->
         let run () = run_keeper_turn ~base_path ~cli_path ~goal:"HEARTBEAT"
           ?required_native_posture:(if retry then Some Runtime_native_tools.Native_full else None)
           ~on_event ~on_client_event () in
         let result =
           if not retry then run ()
           else
             let modes = Keeper_tool_approval_mode.shared () in
             (* [run_keeper_turn] dispatches this exact keeper. Native_full
                requires explicit approval even for a controlled fake CLI. *)
             let keeper_name = "claude-fixture" in
             let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
             Fun.protect
               ~finally:(fun () ->
                 ignore
                   (Keeper_tool_approval_mode.set modes ~base_path ~actor:"test"
                      ~keeper_name previous))
               (fun () ->
                 ignore
                   (Keeper_tool_approval_mode.set modes ~base_path ~actor:"test"
                      ~keeper_name Keeper_tool_approval_mode.Yolo);
                 run ()) in
         match result with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ ->
           List.iter raise (List.rev !failures);
           check int "actual receiver preserves each owned observation once" (if retry then 4 else 2) !reports;
           let lines = read_journal () in
           let direct_lines, _frames = F.snapshots direct in
           List.iter (fun (journal_lines : J.journaled_event list) ->
             let evs = List.map (fun (line : J.journaled_event) -> line.event) journal_lines in
             let end_count = List.fold_left (fun n -> function E.Native_tool_end _ -> n + 1 | _ -> n) 0 evs in
             check int "heartbeat retained one exact native end" 1 end_count;
             check bool "heartbeat cannot mint a receipt" false
               (List.exists (function E.Tool_result_ready _ -> true | _ -> false) evs);
             let last_elapsed = List.fold_left (fun acc -> function
               | E.Native_tool_progress (_, Runtime_native_tools.Heartbeat_reported { elapsed_seconds }) ->
                 Some elapsed_seconds
               | _ -> acc) None evs in
             check (option int) "decreasing provider elapsed is retained" (Some 3) last_elapsed;
             if retry then (
               let last_retry = List.fold_left (fun acc -> function
                 | E.Native_tool_progress (_, Runtime_native_tools.Retry_observed obs) -> Some obs
                 | _ -> acc) None evs in
               check bool "actual Agent clear reaches live and durable native observation" true
                 (last_retry = Some (Runtime_native_tools.Retry_cleared
                    { agent_id = "child-agent"; subagent_type = "Explore" }))))
             [ direct_lines; lines ];
           List.iter (fun events ->
             let body = String.concat "" (fragments events) in
             check bool "safe model content is retained" true (Astring.String.is_infix ~affix:expected body);
             check bool "journal never reconstructs the configured secret" false
               (Astring.String.is_infix ~affix:secret body))
             [F.events direct; List.map (fun (line:J.journaled_event) -> line.event) lines]))) [false;true]
;;

let test_keeper_streams_two_claude_responses_apart () =
  let base_path = temp_workspace () in
  let events = ref [] in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit (response_text ~turn_id:"turn-apart-1" ~message_id:"msg-1" "확인할게요.")
         ; Emit
             (response_native_tool
                ~turn_id:"turn-apart-1"
                ~message_id:"msg-1"
                ~call_id:"native-call-1"
                ~tool_name:"Bash")
         ; Emit (native_tool_result ~call_id:"native-call-1" ~content:"native tool output")
         ; Emit (response_text ~turn_id:"turn-apart-1" ~message_id:"msg-2" "완료")
         ; Emit (result_text ~turn_id:"turn-apart-1" "완료")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~on_event:(fun event -> events := event :: !events)
               ~base_path
               ~cli_path
               ~goal:"TWO_RESPONSES"
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn ->
             let events = List.rev !events in
             (match events with
              | [ Agent_core.Types.MessageStart { id = _; _ }
                ; ContentBlockDelta { index = 0; delta = TextDelta "확인할게요." }
                ; ContentBlockStop {index=0}
                ; ContentBlockStart
                    { index = 1
                    ; content_type = "native_tool_use"
                    ; tool_id = Some "native-call-1"
                    ; tool_name = Some "Bash"
                    }
                ; ContentBlockStop { index = 1 }
                ; ContentBlockDelta { index = 2; delta = TextDelta "\n\n완료" }
                ; ContentBlockStop {index=2}
                ; MessageDelta { stop_reason = Some EndTurn; usage = None }
                ; MessageStop
                ] -> ()
              | _ -> fail "Keeper did not stream the two Claude responses apart");
             check string "each response once, apart" "확인할게요.\n\n완료"
               (streamed_text events);
             check string "Keeper response" "완료" (keeper_response_text turn)))
;;

(* A MASC tool call is a tool row on the chat surfaces, which already shows
   the responses before and after it apart, so no break goes in: one would
   start the later stretch with blank lines. *)
let test_keeper_adds_no_break_across_a_masc_tool_row () =
  let base_path = temp_workspace () in
  let events = ref [] in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic fixture marker"
      ~parameters:
        [ { Agent_core.Types.name = "marker"
          ; description = "Fixture marker"
          ; param_type = String
          ; required = true
          }
        ]
      (fun _ ->
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit (response_text ~turn_id:"turn-row-1" ~message_id:"msg-1" "확인할게요.")
         ; Emit_and_read mcp_call
         ; Emit (response_text ~turn_id:"turn-row-1" ~message_id:"msg-2" "완료")
         ; Emit (result_text ~turn_id:"turn-row-1" "완료")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~on_event:(fun event -> events := event :: !events)
               ~base_path
               ~cli_path
               ~goal:"USE_TOOL"
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn ->
             let indexed_texts =
               List.filter_map
                 (function
                   | Agent_core.Types.ContentBlockDelta
                       { index; delta = Agent_core.Types.TextDelta text } ->
                     Some (index, text)
                   | _ -> None)
                 (List.rev !events)
             in
             check (list string) "text on each side of the tool row, unbroken"
               [ "확인할게요."; "완료" ] (List.map snd indexed_texts);
             check bool "responses retain separate content identities" true
               (match indexed_texts with
                | [ (before, _); (after, _) ] -> before <> after
                | _ -> false);
             check string "Keeper response" "완료" (keeper_response_text turn)))
;;

(* [--tools] narrows the CLI's built-in set to the names it lists, and the
   CLI defers MCP tool schemas only while its own [ToolSearch] is among them.
   A posture that drops the name therefore sends every masc tool schema
   inline on every request, so each posture keeps it. *)
let test_every_posture_names_the_schema_lookup () =
  check
    string
    "none carries the lookup alone"
    "ToolSearch"
    (Runtime_native_tools.claude_code_tools_arg
       ~mcp_resources:false
       Runtime_native_tools.Native_none);
  check
    string
    "read carries it after the read set"
    "Read,Glob,Grep,ToolSearch"
    (Runtime_native_tools.claude_code_tools_arg
       ~mcp_resources:false
       Runtime_native_tools.Native_read);
  check
    string
    "a declared server adds the resource reader"
    "ToolSearch,ReadMcpResourceTool"
    (Runtime_native_tools.claude_code_tools_arg
       ~mcp_resources:true
       Runtime_native_tools.Native_none);
  check
    string
    "full is the whole built-in set, which already carries it"
    "default"
    (Runtime_native_tools.claude_code_tools_arg
       ~mcp_resources:false
       Runtime_native_tools.Native_full)
;;

let suites =
  [ ( "native action"
    , [ test_case "partial content boundary identity" `Quick test_partial_content_boundaries_keep_message_and_channel_identity
      ] )
  ; ( "tools and streaming"
    , [ test_case
            "projects typed tool history and lifecycle"
            `Quick
            test_keeper_projects_typed_tool_history_and_lifecycle
      ; test_case "projects MASC tool" `Quick test_keeper_projects_masc_tool
      ; test_case
            "checkpointless repeated reads cross Owner autonomous cycles"
            `Quick
            test_checkpointless_reads_cross_unified_owner_cycles
      ; test_case
            "distinguishes native and MASC tool provenance"
            `Quick
            test_keeper_distinguishes_native_and_masc_tool_provenance
      ; test_case
            "a MASC call opens no native block"
            `Quick
            test_keeper_masc_call_opens_no_native_block
      ; test_case
            "streams text and tool events"
            `Quick
            test_keeper_streams_text_and_tool_events
      ; test_case
            "two Claude responses stream apart"
            `Quick
            test_keeper_streams_two_claude_responses_apart
      ; test_case "thinking stays ahead of tools and outside answer text" `Quick
            test_keeper_preserves_claude_thinking_before_tools
      ; test_case "native completion through adapter, journal, SSE and TUI" `Quick test_native_completion_reaches_tui
      ; test_case "root heartbeat through receiver, scoped redaction, autonomous journal and TUI" `Quick
            (fun () -> test_root_heartbeat_reaches_scoped_journal_and_tui ())
      ; test_case "root Agent retry through adapter, held content and both journals" `Quick
            (fun () -> test_root_heartbeat_reaches_scoped_journal_and_tui ~retry:true ())
      ; test_case
            "no break across a MASC tool row"
            `Quick
            test_keeper_adds_no_break_across_a_masc_tool_row
      ; test_case
            "every posture names the schema lookup"
            `Quick
            test_every_posture_names_the_schema_lookup
      ] )
  ]
