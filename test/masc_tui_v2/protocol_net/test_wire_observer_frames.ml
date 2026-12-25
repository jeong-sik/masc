open Masc_tui_protocol
open Test_protocol_net_fixture

(* Agent-core Custom payloads are untyped: provider telemetry arrives as a
   [ctor, object] tuple (keeper_event_bridge relays Telemetry_bus JSON). *)
let test_wire_observer_agent_core_payload_shapes () =
  let dec = Wire_observer.create_stream_decoder () in
  let frame id event_type payload =
    Printf.sprintf
      "id: %d\ndata: {\"type\":\"agent_core:%s\",\"event_type\":\"%s\",\"ts_unix\":1795252090.0,\"agent_name\":null,\"payload\":%s}\n\n"
      id event_type event_type payload
  in
  let chunk =
    frame 200 "telemetry_event"
      "[\"Streaming_first_chunk\",{\"provider\":\"anthropic\",\"ttfrc_ms\":412}]"
    ^ frame 201 "agent_completed" "{\"elapsed_s\":3.5,\"turn\":4}"
    ^ frame 202 "agent_completed" "[1,2]"
  in
  match
    List.map
      (fun (d : Wire_observer.delivery) -> d.decoded)
      (Wire_observer.feed_chunk dec chunk)
  with
  | [ Wire_observer.Event
        (Wire_observer.Agent_core { kind = Wire_observer.Telemetry; turn = None; _ });
      Wire_observer.Event
        (Wire_observer.Agent_core
           { kind = Wire_observer.Agent_completed { elapsed_s }; turn = Some 4; _ });
      Wire_observer.Undecodable _;
    ] ->
      Alcotest.(check (float 0.001)) "agent_completed elapsed_s" 3.5 elapsed_s
  | _ ->
      Alcotest.fail
        "telemetry tuple decodes; a kind that reads fields still needs an object"

(* 8. Wire_observer: tui_v2_dataset_changed & dashboard_observation_changed *)
let test_wire_observer () =
  let dec = Wire_observer.create_stream_decoder () in
  let chunk =
    "id: 100\ndata: {\"type\":\"tui_v2_dataset_changed\",\"dataset\":\"infra_sandboxes\",\"ts_unix\":1795252090.0}\n\n"
    ^ "id: 101\ndata: {\"type\":\"tui_v2_dataset_changed\",\"dataset\":\"wiki\"}\n\n"
    ^ "id: 103\ndata: {\"type\":\"dashboard_observation_changed\",\"payload\":{\"topic\":\"tool_metrics\",\"scope\":\"workspace\"}}\n\n"
  in
  let deliveries = Wire_observer.feed_chunk dec chunk in
  Alcotest.(check int) "3 deliveries" 3 (List.length deliveries);
  (match List.map (fun (d : Wire_observer.delivery) -> (d.cursor, d.decoded)) deliveries with
  | [ (Some 100, Wire_observer.Event (Wire_observer.Tui_dataset_changed Wire_observer.Tui_infra_sandboxes))
    ; (Some 101, Wire_observer.Event (Wire_observer.Tui_dataset_changed Wire_observer.Tui_wiki))
    ; (Some 103, Wire_observer.Event (Wire_observer.Observation_changed payload))
    ] ->
      Alcotest.(check bool) "observation topic tool_metrics" true (payload.topic = `Tool_metrics)
  | _ -> Alcotest.fail "unexpected observer decoded sequence");
  let req_cursor = Some { Sse_wire.instance_id = "inst-1"; event_id = 10 } in
  let headers =
    Sse_wire.observer_response_headers
      { instance_id = "inst-1"; replay = Sse_wire.Resumed_after_gap { missed_through = 25 } }
  in
  match Wire_observer.validate_handshake ~cursor:req_cursor ~headers with
  | Ok res -> Alcotest.(check bool) "gap triggers cold resync" true res.needs_cold_resync
  | Error _ -> Alcotest.fail "expected valid gap handshake"

(* A [workspace_dataset_changed] frame is read with the closed type the server
   writes it with. A name the server writes decodes to its constructor. A name
   this build does not know, the empty string included, another spelling, or a
   name under the other frame type is passed over like an unknown frame type.
   A frame without a [dataset] string is undecodable. *)
let test_wire_observer_dataset_names () =
  let decode data =
    (Wire_observer.decode_frame { Sse_wire.id = Some "10"; data }).decoded
  in
  (match decode {|{"type":"workspace_dataset_changed","dataset":"backlog"}|} with
  | Wire_observer.Event
      (Wire_observer.Dataset_changed { dataset = `Backlog; keeper = None }) -> ()
  | _ -> Alcotest.fail "expected backlog to decode to its constructor");
  (match
     decode
       {|{"type":"workspace_dataset_changed","dataset":"memory_health","keeper":"alpha"}|}
   with
  | Wire_observer.Event
      (Wire_observer.Dataset_changed
         { dataset = `Memory_health; keeper = Some "alpha" }) -> ()
  | _ -> Alcotest.fail "expected memory_health to carry its Keeper");
  List.iter
    (fun (frame_type, data) ->
      match decode data with
      | Wire_observer.Event (Wire_observer.Other seen) ->
          Alcotest.(check string) "passed over under its frame type" frame_type seen
      | _ -> Alcotest.fail ("expected the frame to be passed over: " ^ data))
    [
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":"no_such_dataset"}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":""}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":"tasks"}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":" Goals "}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":"wiki"}|} );
      ( "tui_v2_dataset_changed",
        {|{"type":"tui_v2_dataset_changed","dataset":"goals"}|} );
    ];
  List.iter
    (fun data ->
      match decode data with
      | Wire_observer.Undecodable _ -> ()
      | _ -> Alcotest.fail ("expected an undecodable frame for " ^ data))
    [
      {|{"type":"workspace_dataset_changed"}|};
      {|{"type":"workspace_dataset_changed","dataset":7}|};
      {|{"type":"tui_v2_dataset_changed"}|};
    ]

(* RFC a-notice-names-the-read-that-changed `4.5: a [dashboard_observation]
   notice whose topic this build does not know is told apart from a malformed
   one, under either frame type and with any scope. It keeps the name for the
   ledger. A known topic with a malformed scope, a blank topic, a topic that is
   not a string, or no topic stays undecodable. *)
let test_wire_observer_unknown_observation_topic () =
  let decode data =
    (Wire_observer.decode_frame { Sse_wire.id = Some "10"; data }).decoded
  in
  List.iter
    (fun data ->
      match decode data with
      | Wire_observer.Event (Wire_observer.Observation_topic_unknown name) ->
          Alcotest.(check string) "the notice keeps the topic name" "no_such_topic"
            name
      | _ -> Alcotest.fail ("expected a topic this build does not know: " ^ data))
    [
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":"workspace"}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":["keeper","alpha"]}|};
      {|{"type":"dashboard_observation_changed","payload":{"topic":"no_such_topic","scope":"workspace"}}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":["keeper",""]}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":["person","alice"]}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":7}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic"}|};
    ];
  List.iter
    (fun data ->
      match decode data with
      | Wire_observer.Undecodable _ -> ()
      | _ -> Alcotest.fail ("expected an undecodable frame for " ^ data))
    [
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"keeper_row","scope":["keeper",""]}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":" ","scope":"workspace"}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":7,"scope":"workspace"}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","scope":"workspace"}|};
    ]

let test_wire_observer_keeper_chat_operation_event () =
  let decode_op ?(cursor = "10") ~seq ag_ui_json =
    let data =
      Printf.sprintf
        {|{"type":"keeper_chat_operation_event","name":"alpha","operation_id":"op-1","seq":%d,"frame_index":0,"ts_unix":1795252090.0,"ag_ui_event":%s}|}
        seq ag_ui_json
    in
    Wire_observer.decode_frame { Sse_wire.id = Some cursor; data }
  in
  (match
     (decode_op ~seq:1
        {|{"type":"TEXT_MESSAGE_CONTENT","delta":"Hello","metadata":{"masc":{"textResponse":{"content_generation":0,"stream_scope":0}}}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           keeper = "alpha";
           operation_id = "op-1";
           position = Some { Chat_frame_position.seq = 1; index = 0 };
           frame = Some "TEXT_MESSAGE_CONTENT";
           chunk = Some (Wire_chat_stream.Chunk_text_delta { delta = "Hello"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected TEXT_MESSAGE_CONTENT to decode into Chunk_text_delta");
  (match
     (decode_op ~seq:2
        {|{"type":"REASONING_MESSAGE_CONTENT","messageId":"keeper-reasoning-r-1-0-0","delta":"plan","metadata":{"masc":{"reasoningResponse":{"content_generation":1,"stream_scope":0},"thinkingBlockIndex":0}}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           position = Some { Chat_frame_position.seq = 2; index = 0 };
           frame = Some "REASONING_MESSAGE_CONTENT";
           chunk = Some (Wire_chat_stream.Chunk_thinking_delta { delta = "plan"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected REASONING_MESSAGE_CONTENT to decode into Chunk_thinking_delta");
  (match
     (decode_op ~seq:3
        {|{"type":"TOOL_CALL_START","toolCallId":"keeper-tool-keeper-operation-run-op-1-17-0-0","toolCallName":"masc_status","metadata":{"masc":{"providerToolCallId":"tc-1"}}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           position = Some { Chat_frame_position.seq = 3; index = 0 };
           frame = Some "TOOL_CALL_START";
           chunk =
             Some
               (Wire_chat_stream.Chunk_tool_start
                  { tool_use_id = "tc-1"; tool_name = "masc_status"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected TOOL_CALL_START to decode into Chunk_tool_start");
  (match
     (decode_op ~seq:4
        {|{"type":"RUN_FINISHED","runId":"keeper-operation-run-op-1","outcome":{"type":"success"}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           position = Some { Chat_frame_position.seq = 4; index = 0 };
           frame = Some "RUN_FINISHED";
           chunk = Some (Wire_chat_stream.Chunk_turn_done { operation_id = Some "op-1"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected RUN_FINISHED to decode into Chunk_turn_done");
  (match (decode_op ~seq:5 {|{"type":"TEXT_MESSAGE_START","messageId":"m1","metadata":{"masc":{}}}|}).decoded with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         { frame = Some "TEXT_MESSAGE_START"; chunk = None; _ }) ->
      ()
  | _ -> Alcotest.fail "expected Chunk_ignored inner event to decode as chunk = None");
  let decode_position fields =
    Wire_observer.decode_frame
      { Sse_wire.id = Some "11"
      ; data =
          Printf.sprintf
            {|{"type":"keeper_chat_operation_event","name":"alpha","operation_id":"op-1",%s"ts_unix":1795252090.0,"ag_ui_event":{"type":"FUTURE_UNKNOWN_EVENT"}}|}
            fields
      }
  in
  (match (decode_position {|"seq":7,"frame_index":2,|}).decoded with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         { position = Some { Chat_frame_position.seq = 7; index = 2 }; _ }) ->
      ()
  | _ -> Alcotest.fail "seq and frame_index decode into the frame position");
  (match (decode_position "").decoded with
  | Wire_observer.Event (Wire_observer.Keeper_chat_stream_frame { position = None; _ }) -> ()
  | _ -> Alcotest.fail "a frame without seq and frame_index has no position");
  List.iter
    (fun fields ->
      match (decode_position fields).decoded with
      | Wire_observer.Event (Wire_observer.Keeper_chat_stream_frame _) ->
          Alcotest.failf "an observer frame with %s decoded" fields
      | _ -> ())
    [ {|"seq":7,|}; {|"frame_index":0,|}; {|"seq":-1,"frame_index":0,|} ];
  match (decode_op ~seq:6 {|{"type":"FUTURE_UNKNOWN_EVENT","foo":1}|}).decoded with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         { frame = Some "FUTURE_UNKNOWN_EVENT"; chunk = None; _ }) ->
      ()
  | _ ->
      Alcotest.fail
        "unknown inner ag_ui_event must never break outer observer SSE decoding"

(* RFC board-attention-failure-reaches-the-keeper D6: one Keeper's
   Board-attention counts as [Query.keeperBoardAttention] answers them. *)
let test_board_attention_status_wire () =
  let path = Wire_board_attention.keeper_board_attention_status_path ~keeper:" alpha 1 " in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "the trimmed keeper name travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables="
          ^ Wire_common.percent_encode {|{"keeper":"alpha 1"}|})
       path);
  let status =
    expect_ok "decode_board_attention_status"
      (Wire_board_attention.decode_board_attention_status
         (parse_json
            {|{"data":{"keeperBoardAttention":{"keepers":[{"keeperName":"alpha","waiting":{"count":2,"oldestCreatedAt":1.0},
               "failed":null,
               "held":[{"reason":"EXACT_COMPLETION_FAILED","count":1,"latestBlockedAt":4.0}]}],
               "errors":[{"__typename":"KeeperBoardAttentionRowsUnreadable","keeperName":"beta","ledger":"CANDIDATE","rows":3},
                         {"__typename":"KeeperBoardAttentionLedgerUnavailable","keeperName":"gamma","ledger":"PARTITION"}]}}}|}))
  in
  let expected : Wire_board_attention.board_attention_status =
    { keepers =
        [ { keeper_name = "alpha"
          ; waiting = Some { count = 2; oldest_created_at = 1.0 }
          ; failed = None
          ; held =
              [ { reason = Wire_board_attention.Board_attention_exact_completion_failed
                ; count = 1
                ; latest_blocked_at = 4.0
                } ]
          } ]
    ; errors =
        [ { keeper_name = "beta"
          ; ledger = Wire_board_attention.Board_attention_candidate_ledger
          ; problem = Wire_board_attention.Board_attention_rows_unreadable 3
          }
        ; { keeper_name = "gamma"
          ; ledger = Wire_board_attention.Board_attention_partition_ledger
          ; problem = Wire_board_attention.Board_attention_ledger_unavailable
          } ]
    }
  in
  Alcotest.(check bool) "the status decodes as the server answers it" true
    (status = expected);
  Alcotest.(check string) "a held reason is shown as the ledger's kind name"
    "exact_completion_failed"
    (Wire_board_attention.board_attention_held_reason_to_string
       Wire_board_attention.Board_attention_exact_completion_failed);
  (match
     Wire_board_attention.decode_board_attention_status
       (parse_json {|{"data":{"keeperBoardAttention":{"keepers":[{"keeperName":"alpha","waiting":null,"held":[]}],"errors":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a missing section must not read as none");
  (match
     Wire_board_attention.decode_board_attention_status
       (parse_json
          {|{"data":{"keeperBoardAttention":{"keepers":[],"errors":[{"__typename":"KeeperBoardAttentionRowsUnreadable","keeperName":"beta","ledger":"CANDIDATE","rows":-1}]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a negative row count must not decode");
  (match
     Wire_board_attention.decode_board_attention_status
       (parse_json
          {|{"data":{"keeperBoardAttention":{"keepers":[],"errors":[{"__typename":"Gone","keeperName":"beta"}]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown read problem must fail to decode");
  match
    Wire_board_attention.decode_board_attention_status
      (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an answer with errors and no data must fail to decode"

let suites =
  [ ( "observer"
    , [ Alcotest.test_case "wire_observer" `Quick test_wire_observer
      ; Alcotest.test_case "wire_observer dataset names" `Quick
            test_wire_observer_dataset_names
      ; Alcotest.test_case "wire_observer observation topic this build lacks"
            `Quick test_wire_observer_unknown_observation_topic
      ; Alcotest.test_case "wire_observer keeper_chat_operation_event" `Quick
            test_wire_observer_keeper_chat_operation_event
      ; Alcotest.test_case "wire_observer agent_core payload shapes" `Quick
            test_wire_observer_agent_core_payload_shapes
      ; Alcotest.test_case "Board-attention status wire" `Quick
            test_board_attention_status_wire
      ] )
  ]
