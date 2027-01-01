open Masc_tui_protocol
open Test_protocol_net_fixture

let test_chat_queue_pages () =
  let page = parse_json
      {|{"state":"Queued","operations":[{"operation_id":"op-x","sequence":"101","state":"Queued","input":{"message":"hello"}}]}|} in
  let rows = expect_ok "server queue after sequence" (Wire_chat_operations.decode_chat_queue ~after:(Some 100L) page) in
  Alcotest.(check (list string)) "server ids" ["op-x"]
    (List.map (fun (op : Wire_chat_operations.chat_operation) -> Keeper_chat_operation.Operation_id.to_string op.id) rows);
  Alcotest.(check bool) "a repeated cursor cannot advance a read" true
    (Result.is_error (Wire_chat_operations.decode_chat_queue ~after:(Some 101L) page));
  let queued raw =
    Wire_chat_operations.decode_chat_operation
      (`Assoc [ "operation_id", `String "op-x"; "sequence", `String raw; "state", `String "Queued" ])
  in
  List.iter (fun n ->
    let row = expect_ok "full-width decimal sequence" (queued (Int64.to_string n)) in
    Alcotest.(check int64) "exact queue order" n row.sequence)
    [ 0L; 9_007_199_254_740_993L; Int64.max_int ];
  List.iter (fun raw ->
    Alcotest.(check bool) "invalid queue cursor" true (Result.is_error (queued raw)))
    [ "00"; "+1"; "-0"; "0x10"; "1_0"; " 7"; "9223372036854775808" ];
  Alcotest.(check bool) "incomplete provenance is rejected" true
    (Result.is_error (Wire_chat_history.decode_chat_history (parse_json
      {|[{"id":"row","role":"user","content":"hi","ts":42,"delivery_key":{"kind":"operation","operation_id":"op-x"}}]|})))

let test_agui_chat_stream_and_history_provenance () =
  (* BUG-1: Real server AG-UI SSE frames *)
  (* The response head: RUN_STARTED carries the acceptance in metadata.masc
     (RFC-agui-1-0-conformance D2 「응답 머리」). *)
  let accepted_running =
    expect_ok "RUN_STARTED with a running interactive acceptance"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "RUN_STARTED",
              "timestamp": 1795252000000,
              "threadId": "keeper:alpha-leader",
              "runId": "keeper-operation-run-tui-99-1",
              "protocolVersion": "1.0",
              "metadata": {
                "masc": {
                  "operationId": "tui-99-1",
                  "state": "Running",
                  "queuedCount": 0,
                  "interactive": {
                    "outcome": "applied",
                    "chatControlToken": "ctrl-tok-77",
                    "signalled": true,
                    "resumed": false
                  }
                }
              }
            }|}))
  in
  (match accepted_running with
  | Wire_chat_stream.Chunk_accepted
      {
        operation_id = "tui-99-1";
        queued_count = 0;
        state = Keeper_chat_operation.State_name.Running;
        interactive_outcome =
          Some (Wire_turn_interrupt.Interactive_applied Wire_turn_interrupt.Applied_signalled);
        control_token = Some "ctrl-tok-77";
      } ->
      ()
  | _ -> Alcotest.fail "unexpected Chunk_accepted decode");
  (* A Steer that cut nothing carries the server's reason; a receipt that
     reports two interrupt results is refused. *)
  let steer_receipt fields =
    Wire_chat_stream.decode_chat_stream_chunk
      (parse_json
         (Printf.sprintf
            {|{"type": "RUN_STARTED", "timestamp": 1795252000100,
               "threadId": "keeper:alpha-leader",
               "runId": "keeper-operation-run-tui-99-3", "protocolVersion": "1.0",
               "metadata": {"masc": {"operationId": "tui-99-3", "state": "Queued",
                 "queuedCount": 1, "interactive": {"outcome": "applied",
                   "chatControlToken": "ctrl-tok-78", "resumed": false, %s}}}}|}
            fields))
  in
  (match steer_receipt {|"signalled": false, "interruptSkipped": "not_current"|} with
  | Ok
      (Wire_chat_stream.Chunk_accepted
        {
          interactive_outcome =
            Some
              (Wire_turn_interrupt.Interactive_applied
                (Wire_turn_interrupt.Applied_skipped Wire_turn_interrupt.Skipped_not_current));
          _;
        }) ->
      ()
  | Ok _ | Error _ -> Alcotest.fail "a skipped Steer did not decode its reason");
  Alcotest.(check bool) "a signalled and skipped receipt is refused" true
    (Result.is_error
       (steer_receipt {|"signalled": true, "interruptSkipped": "settling"|}));
  let accepted_queued =
    expect_ok "RUN_STARTED with a queued acceptance"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "RUN_STARTED",
              "timestamp": 1795252000500,
              "threadId": "keeper:alpha-leader",
              "runId": "keeper-operation-run-tui-99-2",
              "protocolVersion": "1.0",
              "metadata": {
                "masc": {
                  "operationId": "tui-99-2",
                  "state": "Queued",
                  "queuedCount": 1
                }
              }
            }|}))
  in
  (match accepted_queued with
  | Wire_chat_stream.Chunk_accepted
      {
        operation_id = "tui-99-2";
        queued_count = 1;
        state = Keeper_chat_operation.State_name.Queued;
        interactive_outcome = None;
        control_token = None;
      } ->
      ()
  | _ -> Alcotest.fail "unexpected queued Chunk_accepted decode");
  (* A chat stream's head always carries the acceptance. RUN_STARTED without
     it is the /ag-ui/events prime, which is not a chat chunk. *)
  Alcotest.(check bool) "RUN_STARTED without the acceptance is refused" true
    (Result.is_error
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json
             {|{"type":"RUN_STARTED","timestamp":1,"threadId":"default","runId":"session-1","protocolVersion":"1.0"}|})));
  let turn_started =
    expect_ok "KEEPER_TURN_STARTED strips keeper-operation-run- prefix"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001000,
              "name": "masc.KEEPER_TURN_STARTED",
              "value": {},
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match turn_started with
  | Wire_chat_stream.Chunk_run_started { operation_id = Some "tui-99-1" } -> ()
  | _ -> Alcotest.fail "expected Chunk_run_started with stripped operation_id");
  (* Finding #5: unprefixed arbitrary runId must NOT be treated as operation_id *)
  let turn_started_unprefixed =
    expect_ok "KEEPER_TURN_STARTED with unprefixed runId yields operation_id=None"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001000,
              "name": "masc.KEEPER_TURN_STARTED",
              "value": {},
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "arbitrary-run-42"
                }
              }
            }|}))
  in
  (match turn_started_unprefixed with
  | Wire_chat_stream.Chunk_run_started { operation_id = None } -> ()
  | _ -> Alcotest.fail "expected operation_id=None for unprefixed runId");
  (* A turn's end is not the run's: the run ends with RUN_FINISHED or
     RUN_ERROR from the operation record. *)
  List.iter
    (fun name ->
      match
        Wire_chat_stream.decode_chat_stream_chunk
          (parse_json
             (Printf.sprintf
                {|{"type":"CUSTOM","timestamp":1,"name":%S,"value":{},"metadata":{"masc":{"threadId":"keeper:alpha-leader","runId":"keeper-operation-run-tui-99-1"}}}|}
                name))
      with
      | Ok Wire_chat_stream.Chunk_ignored -> ()
      | Ok _ | Error _ -> Alcotest.failf "%s is not ignored" name)
    [ "masc.KEEPER_TURN_FINISHED"; "masc.KEEPER_TURN_FAILED" ];
  let text_delta =
    expect_ok "TEXT_MESSAGE_CONTENT without operation_id"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TEXT_MESSAGE_CONTENT",
              "timestamp": 1795252002.0,
              "messageId": "msg-a",
              "delta": "안녕하세요",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match text_delta with
  | Wire_chat_stream.Chunk_text_delta
      {
        operation_id = Some "tui-99-1";
        delta = "안녕하세요";
        owner = Wire_chat_journal.Server_text;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_text_delta");
  let text_delta_no_run =
    expect_ok "TEXT_MESSAGE_CONTENT without runId or operation_id"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1.0,"delta":"!","metadata":{"masc":{"threadId":"t"}}}|}))
  in
  (match text_delta_no_run with
  | Wire_chat_stream.Chunk_text_delta
      {
        operation_id = None;
        delta = "!";
        owner = Wire_chat_journal.Server_text;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_text_delta with None operation_id");
  (* Issue #54530: runtime attempt boundary & textResponse *)
  let attempt_started =
    expect_ok "CUSTOM KEEPER_RUNTIME_ATTEMPT_STARTED decodes as Chunk_runtime_attempt_started"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252002.1,
              "name": "masc.KEEPER_RUNTIME_ATTEMPT_STARTED",
              "value": {
                "runtime_id": "rt-2",
                "attempt_index": 2
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match attempt_started with
  | Wire_chat_stream.Chunk_runtime_attempt_started
      {
        operation_id = Some "tui-99-1";
        runtime_id = Some "rt-2";
        attempt_index = Some 2;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_runtime_attempt_started with runtime_id & attempt_index");
  let text_delta_owned =
    expect_ok "TEXT_MESSAGE_CONTENT decodes textResponse"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TEXT_MESSAGE_CONTENT",
              "timestamp": 1795252002.2,
              "delta": "attempt 2",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1",
                  "textResponse": {
                    "content_generation": 2,
                    "stream_scope": 1
                  }
                }
              }
            }|}))
  in
  (match text_delta_owned with
  | Wire_chat_stream.Chunk_text_delta
      {
        operation_id = Some "tui-99-1";
        delta = "attempt 2";
        owner =
          Wire_chat_journal.Observed_response
            { content_generation = 2; stream_scope = 1 };
      } ->
      ()
  | _ -> Alcotest.fail "expected Observed_response on TEXT_MESSAGE_CONTENT");
  let server_text =
    expect_ok "TEXT_MESSAGE_CONTENT without textResponse is server text"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TEXT_MESSAGE_CONTENT",
              "timestamp": 1795252002.3,
              "delta": "reconcile",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match server_text with
  | Wire_chat_stream.Chunk_text_delta
      {
        operation_id = None;
        delta = "reconcile";
        owner = Wire_chat_journal.Server_text;
      } ->
      ()
  | _ -> Alcotest.fail "expected Server_text on TEXT_MESSAGE_CONTENT");
  ignore
    (expect_err "TEXT_MESSAGE_CONTENT rejects a textResponse named twice"
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json
             {|{
               "type": "TEXT_MESSAGE_CONTENT",
               "timestamp": 1.0,
               "delta": "bad",
               "metadata": {
                 "masc": {
                   "threadId": "t",
                   "textResponse": { "content_generation": 1, "stream_scope": 0 },
                   "textResponse": { "content_generation": 1, "stream_scope": 1 }
                 }
               }
             }|})));
  let reasoning_frame ?(masc_extra = {|,"reasoningResponse":{"content_generation":4,"stream_scope":2}|}) kind =
    Printf.sprintf
      {|{"type":"%s","timestamp":1795252001200,"messageId":"keeper-reasoning-keeper-operation-run-tui-99-1-4-2-0",%s"metadata":{"masc":{"threadId":"keeper:alpha-leader","runId":"keeper-operation-run-tui-99-1","thinkingBlockIndex":0%s}}}|}
      kind
      (if String.equal kind "REASONING_MESSAGE_CONTENT" then {|"delta":"checking logs",|}
       else if String.equal kind "REASONING_MESSAGE_START" then {|"role":"reasoning",|}
       else "")
      masc_extra
  in
  let think_delta =
    expect_ok "REASONING_MESSAGE_CONTENT"
      (Wire_chat_stream.decode_chat_stream_chunk (parse_json (reasoning_frame "REASONING_MESSAGE_CONTENT")))
  in
  (match think_delta with
  | Wire_chat_stream.Chunk_thinking_delta { operation_id = Some "tui-99-1"; delta = "checking logs"; owner = _ }
    ->
      ()
  | _ -> Alcotest.fail "expected Chunk_thinking_delta");
  List.iter
    (fun kind ->
      match Wire_chat_stream.decode_chat_stream_chunk (parse_json (reasoning_frame kind)) with
      | Ok Wire_chat_stream.Chunk_ignored -> ()
      | Ok _ | Error _ -> Alcotest.failf "expected %s to decode as Chunk_ignored" kind)
    [ "REASONING_START"; "REASONING_MESSAGE_START"; "REASONING_MESSAGE_END"; "REASONING_END" ];
  (match
     Wire_chat_stream.decode_chat_stream_chunk
       (parse_json (reasoning_frame ~masc_extra:"" "REASONING_MESSAGE_CONTENT"))
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "reasoning content without reasoningResponse decoded");
  (match
     Wire_chat_stream.decode_chat_stream_chunk
       (parse_json
          {|{"type":"CUSTOM","timestamp":1,"name":"masc.KEEPER_THINKING_DELTA","value":{"index":0,"delta":"x"},"metadata":{"masc":{"threadId":"t"}}}|})
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "the removed thinking CUSTOM decoded");
  let think_snap =
    expect_ok "CUSTOM KEEPER_THINKING_SNAPSHOT"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.3,
              "name": "masc.KEEPER_THINKING_SNAPSHOT",
              "value": {
                "index": 0,
                "snapshot": "full thought",
                "response": {"content_generation": 4, "stream_scope": 2}
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match think_snap with
  | Wire_chat_stream.Chunk_thinking_snapshot { snapshot = "full thought"; _ } -> ()
  | _ -> Alcotest.fail "expected Chunk_thinking_snapshot");
  (* TOOL_CALL_START / TOOL_CALL_ARGS / TOOL_CALL_END without toolCallId correlate by scope+block *)
  let tc_start =
    expect_ok "TOOL_CALL_START without toolCallId"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TOOL_CALL_START",
              "timestamp": 1795252001.4,
              "toolCallName": "masc_read_file",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "toolStreamScope": 2,
                  "toolCallBlockIndex": 1
                }
              }
            }|}))
  in
  (match tc_start with
  | Wire_chat_stream.Chunk_tool_start
      { tool_use_id = "scope-2-block-1"; tool_name = "masc_read_file"; _ } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_tool_start with scope-2-block-1");
  let tc_args =
    expect_ok "TOOL_CALL_ARGS"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TOOL_CALL_ARGS",
              "timestamp": 1795252001.5,
              "delta": "{\"path\":\"README.md\"}",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "toolStreamScope": 2,
                  "toolCallBlockIndex": 1
                }
              }
            }|}))
  in
  (match tc_args with
  | Wire_chat_stream.Chunk_tool_args
      { tool_use_id = "scope-2-block-1"
      ; arguments = Wire_chat_stream.Args_appended "{\"path\":\"README.md\"}"; _ }
    ->
      ()
  | _ -> Alcotest.fail "expected Chunk_tool_args");
  (* A provider snapshot that rewrites the text comes as a masc CUSTOM whose
     value names the same occurrence; it replaces the row's arguments. *)
  (match
     expect_ok "masc.KEEPER_TOOL_CALL_ARGS_REPLACED"
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json
             {|{
               "type": "CUSTOM",
               "timestamp": 1795252001.6,
               "name": "masc.KEEPER_TOOL_CALL_ARGS_REPLACED",
               "value": {
                 "threadId": "keeper:alpha-leader",
                 "toolStreamScope": 2,
                 "toolCallBlockIndex": 1,
                 "toolCallId": "keeper-tool-run-1-0-2-1",
                 "snapshot": "{\"path\":\"CHANGELOG.md\"}"
               },
               "metadata": { "masc": { "threadId": "keeper:alpha-leader" } }
             }|}))
   with
   | Wire_chat_stream.Chunk_tool_args
       { tool_use_id = "scope-2-block-1"
       ; arguments = Wire_chat_stream.Args_replaced "{\"path\":\"CHANGELOG.md\"}"; _ } -> ()
   | _ -> Alcotest.fail "expected Chunk_tool_args replacing the arguments");
  let tc_end =
    expect_ok "TOOL_CALL_END closes arguments before result settlement"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TOOL_CALL_END",
              "timestamp": 1795252001.6,
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "toolStreamScope": 2,
                  "toolCallBlockIndex": 1
                }
              }
            }|}))
  in
  (match tc_end with
  | Wire_chat_stream.Chunk_tool_block_end { tool_use_id = "scope-2-block-1"; _ } -> ()
  | _ -> Alcotest.fail "argument end must leave the tool unsettled");
  let tool_res =
    expect_ok "CUSTOM KEEPER_TOOL_RESULT_READY"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.7,
              "name": "masc.KEEPER_TOOL_RESULT_READY",
              "value": {
                "toolStreamScope": 2,
                "toolCallBlockIndex": 1,
                "executionId": "ex-1"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match tool_res with
  | Wire_chat_stream.Chunk_tool_end
      {
        tool_use_id = "scope-2-block-1";
        execution_id = Some "ex-1";
        ok = None;
        output_preview = None;
        _;
      } ->
      ()
  | _ ->
      Alcotest.fail
        "expected Chunk_tool_end with execution_id=Some ex-1 from KEEPER_TOOL_RESULT_READY");
  let native_start =
    expect_ok "CUSTOM KEEPER_NATIVE_TOOL_START"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.8,
              "name": "masc.KEEPER_NATIVE_TOOL_START",
              "value": {
                "toolCallId": "nt-1",
                "toolCallName": "Bash",
                "toolStreamScope": 1,
                "toolCallBlockIndex": 0
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  let native_occurrence =
    match native_start with
    | Wire_chat_stream.Chunk_tool_start
        { tool_use_id; tool_name = "Bash"; stream_scope = Some 1; _ } ->
        tool_use_id
    | _ -> Alcotest.fail "expected scoped Chunk_tool_start from KEEPER_NATIVE_TOOL_START"
  in
  Alcotest.(check string) "native tool uses namespaced stream occurrence when a provider ID is also present"
    "native:scope-1-block-0" native_occurrence;
  let native_end =
    expect_ok "CUSTOM KEEPER_NATIVE_TOOL_END error_reported -> ok=Some false"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.9,
              "name": "masc.KEEPER_NATIVE_TOOL_END",
              "value": {
                "toolCallId": "nt-1",
                "toolCallName": "Bash",
                "toolStreamScope": 1,
                "toolCallBlockIndex": 0,
                "completion": {
                  "kind": "error_reported",
                  "exit_code": 1
                }
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match native_end with
  | Wire_chat_stream.Chunk_tool_end
      { tool_use_id; tool_name = Some "Bash"; ok = Some false; _ } ->
      Alcotest.(check string) "native tool completion settles its original occurrence"
        native_occurrence tool_use_id
  | _ -> Alcotest.fail "expected native Chunk_tool_end with ok=Some false");
  let native_nonzero =
    expect_ok "CUSTOM KEEPER_NATIVE_TOOL_END completion_reported with nonzero exit_code -> ok=Some false"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.95,
              "name": "masc.KEEPER_NATIVE_TOOL_END",
              "value": {
                "toolCallId": "nt-2",
                "toolCallName": "Bash",
                "completion": {
                  "kind": "completion_reported",
                  "exit_code": 2
                }
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match native_nonzero with
  | Wire_chat_stream.Chunk_tool_end { tool_use_id = "native:nt-2"; ok = Some false; _ } -> ()
  | _ -> Alcotest.fail "expected ok=Some false for nonzero native exit_code");
  let approval_req =
    expect_ok "CUSTOM KEEPER_TOOL_APPROVAL_REQUESTED decodes Chunk_tool_approval_event"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.96,
              "name": "masc.KEEPER_TOOL_APPROVAL_REQUESTED",
              "value": {
                "tool_call_id": "tc-apr-1",
                "approval_id": "apr-1",
                "tool_call_name": "masc_git_push",
                "args": "{}",
                "question": "Allow?",
                "because": "policy"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match approval_req with
  | Wire_chat_stream.Chunk_tool_approval_event
      { tool_use_id = "tc-apr-1"; tool_name = Some "masc_git_push"; refresh_approvals = true; _ } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_tool_approval_event for KEEPER_TOOL_APPROVAL_REQUESTED");
  let provider_only =
    expect_ok "native tool without occurrence coordinates"
      (Wire_chat_stream.decode_chat_stream_chunk (parse_json
         {|{
              "type": "CUSTOM",
              "name": "masc.KEEPER_NATIVE_TOOL_START",
              "value": {
                "toolCallId": "nt-1",
                "toolCallName": "Bash"
              },
              "metadata": {
                "masc": {}
              }
            }|}))
  in
  (match provider_only with
  | Wire_chat_stream.Chunk_tool_start { tool_use_id; stream_scope = None; _ } ->
      Alcotest.(check string) "provider ID identifies an unscoped native tool" "native:nt-1" tool_use_id
  | _ -> Alcotest.fail "expected unscoped native Chunk_tool_start");
  let reply_details =
    expect_ok "CUSTOM KEEPER_REPLY_DETAILS"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252002.5,
              "name": "masc.KEEPER_REPLY_DETAILS",
              "value": {
                "reply": "안녕하세요!",
                "turn_outcome": "completed",
                "turn_ref": "trace-1#5"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match reply_details with
  | Wire_chat_stream.Chunk_reply_details
      {
        operation_id = Some "tui-99-1";
        reply = "안녕하세요!";
        turn_outcome = Some "completed";
        turn_ref = Some "trace-1#5";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_reply_details");
  let run_finished outcome =
    Wire_chat_stream.decode_chat_stream_chunk
      (parse_json
         (Printf.sprintf
            {|{
              "type": "RUN_FINISHED",
              "threadId": "keeper:alpha-leader",
              "timestamp": 1795252003000,
              "runId": "keeper-operation-run-tui-99-1",
              "outcome": {"type": %S}
            }|}
            outcome))
  in
  (match expect_ok "RUN_FINISHED success" (run_finished "success") with
  | Wire_chat_stream.Chunk_turn_done
      { operation_id = Some "tui-99-1"; turn_ref = None; reply = None } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_turn_done from RUN_FINISHED success");
  (match expect_ok "RUN_FINISHED cancelled" (run_finished "cancelled") with
  | Wire_chat_stream.Chunk_run_cancelled { operation_id = Some "tui-99-1" } -> ()
  | _ -> Alcotest.fail "expected Chunk_run_cancelled from RUN_FINISHED cancelled");
  Alcotest.(check bool) "an unknown run outcome is refused" true
    (Result.is_error (run_finished "interrupted"));
  Alcotest.(check bool) "RUN_FINISHED without an outcome is refused" true
    (Result.is_error
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json
             {|{"type":"RUN_FINISHED","threadId":"t","timestamp":1,"runId":"keeper-operation-run-tui-99-1"}|})));
  let run_err =
    expect_ok "RUN_ERROR"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "RUN_ERROR",
              "timestamp": 1795252004.0,
              "message": "provider unavailable",
              "code": "turn_failed"
            }|}))
  in
  (* RUN_ERROR names no run; the store keeps the operation the stream
     already has. *)
  (match run_err with
  | Wire_chat_stream.Chunk_error
      {
        operation_id = None;
        code = Some "turn_failed";
        message = "provider unavailable";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_error");
  (* A frame with runId and its stream fields at the top, the shape before
     AG-UI 1.0, is refused: they belong in metadata.masc. *)
  (match
     Wire_chat_stream.decode_chat_stream_chunk
       (parse_json
          {|{"type":"TEXT_MESSAGE_CONTENT","delta":"x","runId":"keeper-operation-run-tui-99-1"}|})
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "decoded a TEXT_MESSAGE_CONTENT without metadata.masc");
  (* A TOOL_CALL frame's toolCallId is the server's id for the occurrence.
     The row is named by the occurrence, and the provider's id comes from
     metadata.masc.providerToolCallId only. *)
  let tool_start masc =
    Wire_chat_stream.decode_chat_stream_chunk
      (parse_json
         (Printf.sprintf
            {|{"type":"TOOL_CALL_START","timestamp":1,"toolCallId":"keeper-tool-keeper-operation-run-op-1-17-2-0","toolCallName":"Read","metadata":{"masc":%s}}|}
            masc))
  in
  (match tool_start {|{"threadId":"t","toolStreamScope":2,"toolCallBlockIndex":0,"providerToolCallId":"toolu_7"}|} with
  | Ok (Wire_chat_stream.Chunk_tool_start
          { tool_use_id = "scope-2-block-0"; provider_tool_call_id = Some "toolu_7"; _ }) -> ()
  | _ -> Alcotest.fail "expected the provider id from metadata.masc.providerToolCallId");
  (match tool_start {|{"threadId":"t","toolStreamScope":2,"toolCallBlockIndex":0}|} with
  | Ok (Wire_chat_stream.Chunk_tool_start
          { tool_use_id = "scope-2-block-0"; provider_tool_call_id = None; _ }) -> ()
  | _ -> Alcotest.fail "the server toolCallId was read as the provider id");
  (* Known non-visual frames decode to Chunk_ignored; unknown frames return Error *)
  Alcotest.(check bool) "TEXT_MESSAGE_START -> Chunk_ignored" true
    (expect_ok "text start"
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json {|{"type":"TEXT_MESSAGE_START","timestamp":1.0,"messageId":"m1","role":"assistant","metadata":{"masc":{"threadId":"t"}}}|}))
    = Wire_chat_stream.Chunk_ignored);
  Alcotest.(check bool) "KEEPER_STREAM_PING -> Chunk_ignored" true
    (expect_ok "ping"
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json {|{"type":"CUSTOM","timestamp":1.0,"name":"masc.KEEPER_STREAM_PING","value":null,"metadata":{"masc":{"threadId":"t"}}}|}))
    = Wire_chat_stream.Chunk_ignored);
  ignore
    (expect_err "unknown CUSTOM rejected"
       (Wire_chat_stream.decode_chat_stream_chunk
          (parse_json {|{"type":"CUSTOM","timestamp":1.0,"name":"MYSTERY_FRAME","value":{},"metadata":{"masc":{"threadId":"t"}}}|}))
      : string);
  (* BUG-2 & BUG-7: /chat/history/page with role=request_failure, delivery_key, transcript_slot, failure_kind *)
  let page =
    expect_ok "history page with request_failure & provenance"
      (Wire_chat_history.decode_chat_history_page
         (parse_json
            {|{
              "messages": [
                {
                  "id": "msg-100-1",
                  "role": "user",
                  "speaker_authority":"owner",
                  "content": "음",
                  "ts": 1795252000.0,
                  "delivery_key": { "kind": "operation", "operation_id": "tui-99-1" },
                  "transcript_slot": { "kind": "accepted_user" }
                },
                {
                  "id": "msg-100-2",
                  "role": "request_failure",
                  "content": "provider failed",
                  "ts": 1795252005.0,
                  "failure_kind": "turn_exception",
                  "delivery_key": { "kind": "operation", "operation_id": "tui-99-1" },
                  "transcript_slot": { "kind": "settled_failure" }
                }
              ],
              "has_more": false,
              "next_cursor": null
            }|}))
  in
  Alcotest.(check int) "2 history rows decoded" 2 (List.length page.messages);
  let u_msg = List.nth page.messages 0 in
  let f_msg = List.nth page.messages 1 in
  Alcotest.(check (option string)) "user operation_id" (Some "tui-99-1") (Wire_chat_history.accepted_input_operation u_msg);
  Alcotest.(check bool) "failure role is Role_request_failure" true
    (f_msg.role = Wire_chat_history.Role_request_failure);
  Alcotest.(check (option string)) "failure operation_id" (Some "tui-99-1") (Wire_chat_history.terminal_operation f_msg);
  Alcotest.(check (option string)) "failure_kind" (Some "turn_exception") f_msg.failure_kind;
  (* A system row that holds a step of an approval has no text of its own. *)
  let system_row lifecycle =
    `List
      [ `Assoc
          ([ "id", `String "step"; "role", `String "system"; "content", `String ""
           ; "ts", `Float 1795252000.0 ]
           @ lifecycle) ]
    |> Wire_chat_history.decode_chat_history
    |> Result.map (List.map (fun (row : Wire_chat_history.chat_message) -> row.role))
  in
  let step phase =
    [ ( "approval_lifecycle"
      , `Assoc
          [ "approval_id", `String "appr-1"; "phase", `String phase
          ; "tool_name", `String "masc_exec"; "held_tool", `String "WebSearch"
          ; "decided_by", `String "auto_judge" ] ) ]
  in
  Alcotest.(check bool) "a step of an approval is not a broadcast" true
    (expect_ok "approval step" (system_row (step "resolved_approved"))
     = [ Wire_chat_history.Role_approval
           { tool_name = Some "masc_exec"
           ; held_tool = Some "WebSearch"
           ; phase = Keeper_approval_lifecycle.Approval_resolved_approved
           ; decided_by = Some Keeper_approval_lifecycle.Auto_judge
           ; call_summary = None } ]);
  Alcotest.(check bool) "a system row without a step stays one" true
    (expect_ok "system row" (system_row []) = [ Wire_chat_history.Role_system ]);
  ignore (expect_err "a step this reader does not know" (system_row (step "unheard_of")) : string);
  (* Persisted blocks thinking & trace extraction (visible, redacted, partial, fail-closed) *)
  let thinking_page =
    expect_ok "history page with thinking and trace blocks"
      (Wire_chat_history.decode_chat_history_page
         (parse_json
            {|{
              "messages": [
                {
                  "id": "msg-think-1",
                  "role": "assistant",
                  "content": "Done.",
                  "ts": 1795252100.0,
                  "blocks": [
                    { "t": "thinking", "content": "Plan step 1" },
                    { "t": "image", "src": "/api/v1/media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "cap": "Report" },
                    { "t": "image", "src": "https://example.invalid/api/v1/media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
                    { "t": "image", "src": "/api/v1/media/not-a-sha256-token-long-enough" },
                    { "t": "trace", "trace": [
                      { "kind": "think", "text": "Inspect file" },
                      { "kind": "reason", "text": "Check diff", "detail": "2 hunks" }
                    ]}
                  ]
                },
                {
                  "id": "msg-think-2",
                  "role": "assistant",
                  "content": "Redacted reply.",
                  "ts": 1795252105.0,
                  "blocks": [
                    { "t": "thinking", "content": "", "redacted": true }
                  ]
                },
                {
                  "id": "msg-think-3",
                  "role": "assistant",
                  "content": "Mixed reply.",
                  "ts": 1795252110.0,
                  "blocks": [
                    { "t": "thinking", "content": "Visible thought" },
                    { "t": "trace", "trace": [
                      { "kind": "think", "text": "", "content_withheld": true }
                    ]}
                  ]
                },
                {
                  "id": "msg-think-4",
                  "role": "assistant",
                  "content": "Malformed redacted flag.",
                  "ts": 1795252115.0,
                  "blocks": [
                    { "t": "thinking", "content": "MUST_NOT_LEAK", "redacted": "yes" }
                  ]
                }
              ],
              "has_more": false,
              "next_cursor": null
            }|}))
  in
  let reply = List.hd thinking_page.messages in
  Alcotest.(check string) "retained media preserves original reply" "Done." reply.content;
  Alcotest.(check (list (pair string (option string)))) "only canonical workspace image is retained"
    [ ("/api/v1/media/" ^ String.make 64 'a', Some "Report") ]
    (List.map (fun (image : Wire_chat_history.retained_image) -> image.media_path, image.caption)
       reply.retained_images);
  (match (List.nth thinking_page.messages 0).thinking with
  | Some (Wire_chat_history.Thinking_visible s) ->
      Alcotest.(check string) "blocks thinking extracted"
        "Plan step 1\n\nInspect file\n\nCheck diff\n2 hunks" s
  | Some (Wire_chat_history.Thinking_redacted | Wire_chat_history.Thinking_partial _) | None ->
      Alcotest.fail "expected Thinking_visible");
  (match (List.nth thinking_page.messages 1).thinking with
  | Some Wire_chat_history.Thinking_redacted -> ()
  | Some (Wire_chat_history.Thinking_visible _ | Wire_chat_history.Thinking_partial _) | None ->
      Alcotest.fail "expected Thinking_redacted");
  (match (List.nth thinking_page.messages 2).thinking with
  | Some (Wire_chat_history.Thinking_partial s) ->
      Alcotest.(check string) "mixed visible+withheld preserves partial signal"
        "Visible thought" s
  | Some (Wire_chat_history.Thinking_visible _ | Wire_chat_history.Thinking_redacted) | None ->
      Alcotest.fail "expected Thinking_partial");
  Alcotest.(check bool) "non-bool redacted fails closed without exposing content"
    true (Option.is_none (List.nth thinking_page.messages 3).thinking);
  let open Wire_turn_interrupt in
  let operation = `Operation_id "tui-99-1" in
  let decode ?(target = operation) ?expected_control_token fields =
    decode_turn_interrupt_response ~keeper:"alpha" ~target ~expected_control_token
      (`Assoc (("actor", `String "operator") :: ("keeper_name", `String "alpha") :: fields))
  in
  let tokens = ["request_id", `String "tui-99-1"; "chat_control_token", `String "ctrl-88"] in
  let stopped = ("signalled", `Bool true) :: tokens in
  let paused = ["signalled", `Bool false; "reason", `String "paused_pending_admission";
                "paused", `Bool true] @ tokens in
  Alcotest.(check bool) "a signal is distinct from an invalidated pending control" true
    (decode stopped = Ok Signal_sent
     && decode ~expected_control_token:"ctrl-87" paused = Ok Pending_control_invalidated);
  List.iter (fun fields ->
      Alcotest.(check bool) "unbound or contradictory responses have no effect" true
        (Result.is_error (decode fields)))
    [ tokens; paused; ["signalled", `Bool true; "request_id", `String "tui-99-1"];
      ("request_id", `String "other") :: stopped; ("interrupt_token", `String "other") :: stopped;
      ("cancelled", `Bool true) :: stopped; ("error", `String "failed") :: stopped;
      ("reason", `String "settling") :: stopped; ("signalled", `Bool false) :: tokens;
      ("signalled", `Bool false) :: ("reason", `String "unknown") :: tokens ];
  Alcotest.(check bool) "the old control cannot confirm its own invalidation" true
    (Result.is_error (decode ~expected_control_token:"ctrl-88" paused));
  let failure = ["request_id", `String "tui-99-1"; "signalled", `Bool false;
                 "reason", `String "owner_unavailable"; "incident_id", `String "case";
                 "error_code", `String "unavailable"; "detail", `String "owner unavailable"] in
  Alcotest.(check bool) "only a public incident confirms a control failure" true
    (decode failure = Ok (Interrupt_failed { detail = "owner unavailable"; incident_id = "case" })
     && Result.is_error (decode (List.remove_assoc "incident_id" failure)))

(* Every Keeper input is a [user] row; only [speaker_authority] says whether
   the operator wrote it. *)
let test_chat_history_speaker () =
  let rows =
    expect_ok "user rows by speaker"
      (Wire_chat_history.decode_chat_history
         (parse_json
            {|[
              {"id":"u-1","role":"user","content":"a","ts":1.0,
               "speaker_authority":"owner","surface":{"kind":"dashboard"}},
              {"id":"u-2","role":"user","content":"b","ts":2.0,
               "speaker_id":"leader-1","speaker_name":"leader-1",
               "speaker_authority":"keeper","surface":{"kind":"broadcast"}},
              {"id":"u-3","role":"user","content":"c","ts":3.0,
               "speaker_id":"reviewer-2","speaker_authority":"keeper",
               "surface":{"kind":"agent"}},
              {"id":"u-4","role":"user","content":"d","ts":4.0,
               "speaker_id":"U1","speaker_name":"slack-author",
               "speaker_authority":"external",
               "surface":{"kind":"slack","channel_id":"C1"}},
              {"id":"u-5","role":"user","content":"e","ts":5.0,
               "speaker_id":"someone"},
              {"id":"u-6","role":"operator","content":"f","ts":6.0},
              {"id":"u-8","role":"user","content":"h","ts":8.0,
               "speaker_id":"codex-session","speaker_name":"codex-session",
               "speaker_authority":"agent_session","surface":{"kind":"agent"}}
            ]|}))
  in
  let role_of id =
    (List.find (fun (m : Wire_chat_history.chat_message) -> String.equal m.id id) rows)
      .role
  in
  Alcotest.(check bool) "owner row is the operator's" true
    (role_of "u-1" = Wire_chat_history.Role_user);
  Alcotest.(check bool) "keeper broadcast names the keeper and the route" true
    (role_of "u-2"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_keeper "leader-1";
          surface = Some Wire_chat_history.Surface_broadcast;
        });
  Alcotest.(check bool) "keeper without a name is named by its id" true
    (role_of "u-3"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_keeper "reviewer-2";
          surface = Some Wire_chat_history.Surface_agent;
        });
  Alcotest.(check bool) "connector author keeps its name and route" true
    (role_of "u-4"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "slack-author";
          surface =
            Some
              (Wire_chat_history.Surface_slack
                 { server_name = None; channel_name = None });
        });
  Alcotest.(check bool) "row without an authority is unresolved, not the operator's"
    true
    (role_of "u-5"
    = Wire_chat_history.Role_peer
        { peer = Wire_chat_history.Peer_unresolved (Some "someone"); surface = None });
  Alcotest.(check bool) "operator role is the operator's" true
    (role_of "u-6" = Wire_chat_history.Role_user);
  Alcotest.(check bool) "agent session keeps the name it gave, not the operator's"
    true
    (role_of "u-8"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_agent_session "codex-session";
          surface = Some Wire_chat_history.Surface_agent;
        });
  ignore
    (expect_err "unknown speaker_authority rejected"
       (Wire_chat_history.decode_chat_history
          (parse_json
             {|[{"id":"u-7","role":"user","content":"g","ts":7.0,
                 "speaker_authority":"admin"}]|}))
      : string);
  ignore
    (expect_err "unknown surface kind on a peer row rejected"
       (Wire_chat_history.decode_chat_history
          (parse_json
             {|[{"id":"u-8","role":"user","content":"h","ts":8.0,
                 "speaker_id":"leader-1","speaker_authority":"keeper",
                 "surface":{"kind":"pigeon"}}]|}))
      : string)

let test_connector_location_wire_decoding () =
  let rows =
    expect_ok "decode connector surfaces with locations"
      (Wire_chat_history.decode_chat_history
         (parse_json
            {|
              [
                {"id":"d-full","role":"user","content":"a","ts":1.0,
                 "speaker_id":"U1","speaker_name":"minsu","speaker_authority":"external",
                 "external_message_id":"301",
                 "surface":{"kind":"discord","guild_id":"100","channel_id":"200",
                            "server_name":"연구실","channel_name":"general"}},
                {"id":"d-no-origin","role":"user","content":"b","ts":2.0,
                 "speaker_id":"U1","speaker_name":"minsu","speaker_authority":"external",
                 "surface":{"kind":"discord","guild_id":"100","channel_id":"200",
                            "server_name":"연구실","channel_name":"general"}},
                {"id":"d-partial","role":"user","content":"c","ts":3.0,
                 "speaker_id":"U1","speaker_name":"minsu","speaker_authority":"external",
                 "surface":{"kind":"discord","channel_id":"200","server_name":null,"channel_name":"   "}},
                {"id":"s-full","role":"user","content":"d","ts":4.0,
                 "speaker_id":"U2","speaker_name":"alice","speaker_authority":"external",
                 "surface":{"kind":"slack","team_id":"T1","channel_id":"C1",
                            "server_name":"Acme","channel_name":"ops"}},
                {"id":"tg-group","role":"user","content":"e","ts":5.0,
                 "speaker_id":"U3","speaker_name":"bob","speaker_authority":"external",
                 "surface":{"kind":"gate","label":"telegram",
                            "address":{"chat_id":"-100999"},
                            "server_name":"운영팀 그룹"}},
                {"id":"gate-other","role":"user","content":"f","ts":6.0,
                 "speaker_id":"U4","speaker_name":"carol","speaker_authority":"external",
                 "surface":{"kind":"gate","label":"imessage","channel_name":"family"}}
              ]
            |}))
  in
  let role_of id =
    (List.find (fun (m : Wire_chat_history.chat_message) -> String.equal m.id id) rows).role
  in
  Alcotest.(check bool) "discord keeps reply_origin AND location" true
    (role_of "d-full"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "minsu";
          surface =
            Some
              (Wire_chat_history.Surface_discord
                 {
                   reply_origin =
                     Some
                       {
                         Wire_discord_reply.guild_id = Some "100";
                         channel_id = "200";
                         original_message_id = "301";
                       };
                   location =
                     {
                       Wire_chat_history.server_name = Some "연구실";
                       channel_name = Some "general";
                     };
                 });
        });
  Alcotest.(check bool) "discord keeps location even when reply_origin is None" true
    (role_of "d-no-origin"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "minsu";
          surface =
            Some
              (Wire_chat_history.Surface_discord
                 {
                   reply_origin = None;
                   location =
                     {
                       Wire_chat_history.server_name = Some "연구실";
                       channel_name = Some "general";
                     };
                 });
        });
  Alcotest.(check bool) "discord null/blank location fields decode as None" true
    (role_of "d-partial"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "minsu";
          surface =
            Some
              (Wire_chat_history.Surface_discord
                 {
                   reply_origin = None;
                   location = { server_name = None; channel_name = None };
                 });
        });
  Alcotest.(check bool) "slack decodes workspace server_name and channel_name" true
    (role_of "s-full"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "alice";
          surface =
            Some
              (Wire_chat_history.Surface_slack
                 { server_name = Some "Acme"; channel_name = Some "ops" });
        });
  Alcotest.(check bool) "telegram gate decodes into closed Surface_telegram" true
    (role_of "tg-group"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "bob";
          surface =
            Some
              (Wire_chat_history.Surface_telegram
                 { server_name = Some "운영팀 그룹"; channel_name = None });
        });
  Alcotest.(check bool) "other gate preserves label and location" true
    (role_of "gate-other"
    = Wire_chat_history.Role_peer
        {
          peer = Wire_chat_history.Peer_external "carol";
          surface =
            Some
              (Wire_chat_history.Surface_gate
                 {
                   label = "imessage";
                   location = { server_name = None; channel_name = Some "family" };
                 });
        });
  (* Fail-closed on malformed location field types *)
  List.iter
    (fun (label, payload) ->
      ignore
        (expect_err label (Wire_chat_history.decode_chat_history (parse_json payload))
          : string))
    [
      ( "discord server_name int rejected",
        {|[{"id":"bad-1","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"discord","channel_id":"200","server_name":123}}]|} );
      ( "discord channel_name object rejected",
        {|[{"id":"bad-2","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"discord","channel_id":"200","channel_name":{}}}]|} );
      ( "slack channel_name array rejected",
        {|[{"id":"bad-3","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"slack","channel_id":"C1","channel_name":["ops"]}}]|} );
      ( "telegram server_name bool rejected",
        {|[{"id":"bad-4","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"gate","label":"telegram","server_name":true}}]|} );
    ];
  (* Wire_observer keeper_chat_appended location decoding + fail-closed rejection *)
  (match
     Wire_observer.event_of_json
       (parse_json
          {|{"type":"keeper_chat_appended","name":"alpha","ts_unix":100.0,
             "connector":"discord","server_name":"연구실","channel_name":"general"}|})
   with
  | Ok
      (Wire_observer.Keeper_chat_appended
        {
          keeper = "alpha";
          connector = Some "discord";
          server_name = Some "연구실";
          channel_name = Some "general";
          _;
        }) -> ()
  | Ok _ | Error _ -> Alcotest.fail "expected keeper_chat_appended with connector location");
  ignore
    (expect_err "keeper_chat_appended rejects non-string server_name"
       (Wire_observer.event_of_json
          (parse_json
             {|{"type":"keeper_chat_appended","name":"alpha","ts_unix":100.0,
                "connector":"discord","server_name":42}|}))
      : string);
  ignore
    (expect_err "keeper_chat_appended rejects non-string channel_name"
       (Wire_observer.event_of_json
          (parse_json
             {|{"type":"keeper_chat_appended","name":"alpha","ts_unix":100.0,
                "connector":"discord","channel_name":[]}|}))
      : string)

(* A page the TUI cannot read in full is refused, never read around: a new
   event type could carry text the rebuilt reply would silently miss. *)
let test_wire_chat_journal_refusals () =
  let page ?(schema = "masc.keeper_chat_events.v2") ?(operation_id = "op-1")
      ?(has_more = false) ?(next_since_seq = `Null) events =
    `Assoc
      [
        ("schema", `String schema);
        ("operation_id", `String operation_id);
        ( "events",
          `List
            (List.map
               (fun event ->
                 `Assoc
                   [
                     ("v", `Int 2); ("seq", `Int 0); ("ts", `Float 1.0);
                     ("event", event);
                   ])
               events) );
        ("has_more", `Bool has_more);
        ("next_since_seq", next_since_seq);
        ("next_since_offset", `Int 0);
      ]
  in
  let decode json = Wire_chat_journal.decode_page ~operation_id:"op-1" json in
  let text_delta fields =
    `Assoc (("type", `String "text_delta") :: ("delta", `String "x") :: fields)
  in
  let owner = `Assoc [ ("content_generation", `Int 1); ("stream_scope", `Int 0) ] in
  ignore (expect_ok "a plain page" (decode (page [ text_delta [] ])));
  ignore
    (expect_err "another schema"
       (decode (page ~schema:"masc.keeper_chat_events.v1" [])));
  ignore (expect_err "another operation" (decode (page ~operation_id:"op-2" [])));
  ignore
    (expect_err "an event type the server does not journal"
       (decode (page [ `Assoc [ ("type", `String "brand_new_event") ] ])));
  ignore
    (expect_err "an owner sent both ways"
       (decode
          (page [ text_delta [ ("response", owner); ("stream_scope", `Int 0) ] ])));
  ignore
    (expect_err "a response with a third index"
       (decode
          (page
             [
               text_delta
                 [
                   ( "response",
                     `Assoc
                       [
                         ("content_generation", `Int 1);
                         ("stream_scope", `Int 0);
                         ("index", `Int 0);
                       ] );
                 ];
             ])));
  ignore
    (expect_err "more pages without a seq" (decode (page ~has_more:true [])));
  (* Only the older format wrote a bare scope, on model text: it is not
     server text. *)
  ignore
    (expect_err "a bare scope"
       (decode (page [ text_delta [ ("stream_scope", `Int 3) ] ])));
  match
    decode (page ~has_more:true ~next_since_seq:(`Int 4) [ text_delta [] ])
  with
  | Ok
      {
        events =
          [ Wire_chat_journal.Text_delta { owner = Wire_chat_journal.Server_text; _ } ];
        next = Some { last_seq = 4; next_offset = 0 };
      } ->
      ()
  | Ok _ -> Alcotest.fail "server text and the cursor pair were misread"
  | Error detail -> Alcotest.failf "a server text page was refused: %s" detail

(* A Discord row lists channel and server rows with the stance each one
   carries. *)
let test_connector_server_rows_decode () =
  let discord ~bindings =
    parse_json
      (Printf.sprintf
         {|{"data":{"gateConnectors":[{"connectorId":"discord",
            "displayName":"Discord","connection":"CONNECTED",
            "enabled":true,"configState":{"state":"ENABLED","reason":null},
            "error":null,"bindings":%s,"gateway":null}]}}|}
         bindings)
  in
  let read targets =
    Printf.sprintf
      {|{"__typename":"GateConnectorBindingsRead","targets":%s}|} targets
  in
  let decode_bindings json =
    match Wire_connectors.decode_connectors json with
    | Ok [ row ] -> Ok row.configured_bindings
    | Ok _ -> Error "expected one connector"
    | Error message -> Error message
  in
  (match
     decode_bindings
       (discord
          ~bindings:
            (read
               {|[{"kind":"CHANNEL","id":"C1","keeperName":"alpha",
                   "stance":{"trigger":null,"unmentioned":"WAKE"}},
                  {"kind":"SERVER","id":"S1","keeperName":"beta",
                   "stance":{"trigger":"all","unmentioned":"IGNORE"}},
                  {"kind":"CHANNEL","id":"C2","keeperName":"gamma",
                   "stance":{"trigger":null,"unmentioned":"PASSIVE"}}]|}))
   with
   | Ok
       (Some
         (Wire_connectors.Bindings_read
          [
            {
              target = Wire_connectors.Channel_target "C1";
              keeper_name = "alpha";
              stance =
                Some { trigger = None; unmentioned = Wire_connectors.Unmentioned_wake };
            };
            {
              target = Wire_connectors.Server_target "S1";
              keeper_name = "beta";
              stance =
                Some
                  {
                    trigger = Some "all";
                    unmentioned = Wire_connectors.Unmentioned_ignore;
                  };
            };
            {
              target = Wire_connectors.Channel_target "C2";
              keeper_name = "gamma";
              stance =
                Some
                  { trigger = None; unmentioned = Wire_connectors.Unmentioned_passive };
            };
          ])) ->
       ()
   | Ok _ -> Alcotest.fail "the rows must give channel and server targets"
   | Error message -> Alcotest.fail message);
  (match
     decode_bindings
       (discord
          ~bindings:
            (read
               {|[{"kind":"GUILD","id":"S1","keeperName":"beta",
                   "stance":{"trigger":null,"unmentioned":"WAKE"}}]|}))
   with
   | Ok _ -> Alcotest.fail "an unknown target kind must not decode"
   | Error _ -> ());
  (match
     decode_bindings
       (discord
          ~bindings:
            (read
               {|[{"kind":"SERVER","id":"S1","keeperName":"beta",
                   "stance":{"trigger":null,"unmentioned":"SHOUT"}}]|}))
   with
   | Ok _ -> Alcotest.fail "an unknown unmentioned stance must not decode"
   | Error _ -> ());
  (match
     decode_bindings
       (discord
          ~bindings:
            {|{"__typename":"GateConnectorBindingsUnreadable",
               "reason":"store broken"}|})
   with
   | Ok (Some (Wire_connectors.Bindings_unreadable reason)) ->
       Alcotest.(check string) "an unreadable store keeps its reason"
         "store broken" reason
   | Ok (Some (Wire_connectors.Bindings_read _) | None) ->
       Alcotest.fail "an unreadable store must not read as no bindings"
   | Error message -> Alcotest.fail message);
  (* A connector that keeps no binding rows (Slack) answers null, which is
     not an empty list of rows. *)
  (match decode_bindings (discord ~bindings:"null") with
   | Ok None -> ()
   | Ok (Some (Wire_connectors.Bindings_read _ | Wire_connectors.Bindings_unreadable _)) ->
       Alcotest.fail "null bindings must read as a connector without rows"
   | Error message -> Alcotest.fail message);
  let slack_gateway ?(row_enabled = true) ?row_config_state config_state =
    let top_config_state =
      match row_config_state with
      | Some s -> s
      | None -> {|{"state":"ENABLED","reason":null}|}
    in
    parse_json
      (Printf.sprintf
         {|{"data":{"gateConnectors":[{"connectorId":"slack",
            "displayName":"Slack","connection":"OFFLINE",
            "enabled":%b,"configState":%s,"error":null,
            "bindings":null,
            "gateway":{"state":"DISCONNECTED","botTokenPresent":null,
              "configState":%s,
              "triggerPolicy":"mention_or_thread","lastReadyAt":null,
              "directory":null}}]}}|}
         row_enabled top_config_state config_state)
  in
  (match
     Wire_connectors.decode_connectors
       (slack_gateway ~row_enabled:false
          ~row_config_state:{|{"state":"DISABLED","reason":null}|}
          {|{"state":"DISABLED","reason":null}|})
   with
  | Ok [ row ] ->
      Alcotest.(check bool) "disabled row enabled=false" false row.enabled;
      Alcotest.(check (option string)) "disabled row error=None" None row.error;
      (match row.config_state with
      | Wire_connectors.Config_disabled -> ()
      | Wire_connectors.Config_enabled | Wire_connectors.Config_invalid _ ->
          Alcotest.fail "expected row config_state Config_disabled")
  | Ok ([] | _ :: _ :: _) -> Alcotest.fail "expected one disabled connector row"
  | Error message -> Alcotest.fail message);
  let decode_config_state json =
    match Wire_connectors.decode_connectors json with
    | Ok [ { Wire_connectors.gateway = Some gw; _ } ] -> Ok gw.Wire_connectors.config_state
    | Ok [ { Wire_connectors.gateway = None; _ } ]
    | Ok []
    | Ok (_ :: _ :: _) ->
        Error "expected one connector with gateway"
    | Error message -> Error message
  in
  (match decode_config_state (slack_gateway {|{"state":"ENABLED","reason":null}|}) with
   | Ok Wire_connectors.Config_enabled -> ()
   | Ok (Wire_connectors.Config_disabled | Wire_connectors.Config_invalid _) ->
       Alcotest.fail "expected Config_enabled"
   | Error message -> Alcotest.fail message);
  (match decode_config_state (slack_gateway {|{"state":"DISABLED","reason":null}|}) with
   | Ok Wire_connectors.Config_disabled -> ()
   | Ok (Wire_connectors.Config_enabled | Wire_connectors.Config_invalid _) ->
       Alcotest.fail "expected Config_disabled"
   | Error message -> Alcotest.fail message);
  (match
     decode_config_state
       (slack_gateway {|{"state":"INVALID","reason":"slack.enabled must be a boolean"}|})
   with
   | Ok (Wire_connectors.Config_invalid "slack.enabled must be a boolean") -> ()
   | Ok (Wire_connectors.Config_enabled | Wire_connectors.Config_disabled | Wire_connectors.Config_invalid _) ->
       Alcotest.fail "expected Config_invalid with reason"
   | Error message -> Alcotest.fail message);
  (* A gateway always carries its config state; an answer without one, or an
     INVALID one without a reason, is refused. *)
  List.iter
    (fun config_state ->
      match decode_config_state (slack_gateway config_state) with
      | Error (_ : string) -> ()
      | Ok (Wire_connectors.Config_enabled | Wire_connectors.Config_disabled | Wire_connectors.Config_invalid _) ->
          Alcotest.failf "configState %s must be rejected" config_state)
    [ {|{"state":"INVALID","reason":null}|}; "null" ]

(* A Discord reply is text, files with or without text, or one voice message.
   The text-only request keeps the fields it had before files. *)
let test_discord_reply_body_wire () =
  let open Wire_discord_reply in
  let file ?(mime_type = "image/png") tag : Wire_attachment.t =
    let id = Printf.sprintf "att_%064d" tag in
    { id; attachment_id = id; sha256 = None;
      url = "/api/v1/attachments/" ^ id; mime_type;
      kind = Wire_attachment.Kind_image; bytes = 8; width = None;
      height = None; filename = None; origin = None; retention = None }
  in
  let workspace : Wire_common.expected_workspace =
    { base_path = "/workspace"; masc_root = "/workspace/.masc" }
  in
  let target =
    { keeper = "alpha"; chat_id = "row";
      origin =
        { guild_id = Some "100000"; channel_id = "100002";
          original_message_id = "100003" } }
  in
  let sent body =
    Yojson.Safe.to_string
      (encode ~workspace (Send { target; operation_id = "op"; body }))
  in
  let receipt outcome =
    decode (Status { target; operation_id = "op" })
      (`Assoc ([ "operation_id", `String "op"; "keeper_name", `String target.keeper;
                "chat_id", `String target.chat_id; "channel_id", `String target.origin.channel_id;
                "original_message_id", `String target.origin.original_message_id ] @ outcome))
  in
  let delivered id = receipt [ "state", `String "delivered"; "message_id", `String id ] in
  let maximum = "18446744073709551615" in
  Alcotest.(check bool) "largest unsigned message ID" true (delivered maximum = Ok (Delivered maximum));
  List.iter (fun id ->
    Alcotest.(check bool) "invalid receipt ID" true (Result.is_error (delivered id)))
    [ "0"; "0123"; "18446744073709551616" ];
  let receipt reason = receipt [ "state", `String "refused"; "reason", `String reason ] in
  Alcotest.(check bool) "a locally refused request never reached Discord" true
    (receipt "local_request_refused" = Ok (Refused Local_request_refused));
  Alcotest.(check bool) "a Discord rejection stays distinct" true
    (receipt "discord_rejected" = Ok (Refused Discord_rejected));
  let wire fields =
    Yojson.Safe.to_string
      (`Assoc
         ([ ("expected_workspace", Wire_common.encode_expected_workspace workspace);
            ("operation_id", `String "op");
            ("keeper_name", `String "alpha");
            ("chat_id", `String "row") ]
          @ fields))
  in
  let ids (files : Wire_attachment.t list) =
    `List
      (List.map (fun (f : Wire_attachment.t) -> `String f.attachment_id) files)
  in
  let refusal = function
    | Empty_reply -> "empty"
    | Too_many_files -> "too many"
    | Repeated_file f -> "repeated " ^ f.attachment_id
    | Voice_needs_one_file -> "voice needs one file"
    | Voice_carries_no_text -> "voice carries no text"
    | Voice_needs_audio f -> "voice needs audio " ^ f.attachment_id
  in
  let body ~content ~delivery files =
    match make_body ~content ~delivery files with
    | Ok body -> body
    | Error error -> Alcotest.failf "refused: %s" (refusal error)
  in
  let refused label expected ~content ~delivery files =
    match make_body ~content ~delivery files with
    | Ok _ -> Alcotest.failf "%s: accepted" label
    | Error error -> Alcotest.(check string) label expected (refusal error)
  in
  Alcotest.(check string) "text keeps its whitespace and names no file field"
    (wire [ ("content", `String "  reply  ") ])
    (sent (body ~content:"  reply  " ~delivery:As_files []));
  let first = file 1 and second = file 2 in
  Alcotest.(check string) "files keep their order beside the text"
    (wire
       [ ("content", `String "see");
         ("attachment_ids", ids [ first; second ]) ])
    (sent (body ~content:"see" ~delivery:As_files [ first; second ]));
  Alcotest.(check string) "blank text beside files is the empty string"
    (wire [ ("content", `String ""); ("attachment_ids", ids [ first ]) ])
    (sent (body ~content:"  \n " ~delivery:As_files [ first ]));
  List.iteri
    (fun index mime_type ->
      let sound = file ~mime_type (100 + index) in
      Alcotest.(check string) ("voice message of " ^ mime_type)
        (wire
           [ ("content", `String "");
             ("attachment_ids", ids [ sound ]);
             ("as_voice_message", `Bool true) ])
        (sent (body ~content:"  " ~delivery:As_voice_message [ sound ])))
    [ "audio/mpeg"; "audio/wav"; "audio/ogg"; "audio/mp4"; "audio/webm" ];
  let many count = List.init count (fun index -> file (index + 1)) in
  Alcotest.(check int) "the most files one reply carries" max_files
    (List.length
       (body_files (body ~content:"" ~delivery:As_files (many max_files))));
  refused "one file more than the limit" "too many" ~content:""
    ~delivery:As_files (many (max_files + 1));
  refused "blank text and no file" "empty" ~content:"   " ~delivery:As_files [];
  refused "the same attachment id twice" ("repeated " ^ first.attachment_id)
    ~content:"x" ~delivery:As_files [ first; second; first ];
  let sound = file ~mime_type:"audio/ogg" 3 in
  refused "voice without a file" "voice needs one file" ~content:""
    ~delivery:As_voice_message [];
  refused "voice with two files" "voice needs one file" ~content:""
    ~delivery:As_voice_message [ sound; file ~mime_type:"audio/wav" 4 ];
  refused "voice with text" "voice carries no text" ~content:"hi"
    ~delivery:As_voice_message [ sound ];
  let midi = file ~mime_type:"audio/midi" 5 in
  refused "MIDI is not sound" ("voice needs audio " ^ midi.attachment_id)
    ~content:"" ~delivery:As_voice_message [ midi ];
  refused "an image is not sound" ("voice needs audio " ^ first.attachment_id)
    ~content:"" ~delivery:As_voice_message [ first ]

let suites =
  [ ( "chat"
    , [ Alcotest.test_case "discord reply body wire" `Quick
            test_discord_reply_body_wire
      ; Alcotest.test_case "queued operation pages" `Quick test_chat_queue_pages
      ; Alcotest.test_case "agui_chat_stream_and_history_provenance" `Quick
            test_agui_chat_stream_and_history_provenance
      ; Alcotest.test_case "chat_history_speaker" `Quick
            test_chat_history_speaker
      ; Alcotest.test_case "wire_chat_journal refusals" `Quick
            test_wire_chat_journal_refusals
      ; Alcotest.test_case "Connector binding rows: Discord server targets, stances & unbind body" `Quick
            test_connector_server_rows_decode
      ; Alcotest.test_case "Connector location wire decoding (chat history & Wire_observer)" `Quick
            test_connector_location_wire_decoding
      ] )
  ]
