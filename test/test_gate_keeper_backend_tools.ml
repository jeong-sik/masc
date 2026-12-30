open Alcotest
open Masc
open Test_gate_keeper_backend_fixture

let test_keeper_stream_bridge_preserves_interleaved_thinking_and_tool () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockDelta { index = 0; delta = ThinkingDelta "think A" };
        ContentBlockStart
          { index = 1;
            content_type = "tool_use";
            tool_id = Some "tc-1";
            tool_name = Some "masc_board_list" };
        ContentBlockDelta { index = 1; delta = InputJsonDelta "{\"limit\":" };
        ContentBlockDelta { index = 1; delta = InputJsonSnapshot "{\"limit\":1}" };
        ContentBlockStop { index = 1 };
        ContentBlockDelta { index = 2; delta = ThinkingDelta "think B" };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_thinking_delta {response=_; index = first_index; delta = first };
      Keeper_chat_events.Model_content_activity
        {content_index=0; channel=Model_thinking; state=Content_observed; _};
      Keeper_chat_events.Agent_core_content_block_start
        { index = tool_index;
          content_type;
          tool_call_id = Some block_tool_id;
          tool_call_name = Some block_tool_name };
      Keeper_chat_events.Tool_call_start { tool_call_id; tool_call_name; _ };
      Keeper_chat_events.Tool_call_args { tool_call_id = args_id_a; delta = args_a; _ };
      Keeper_chat_events.Tool_call_args_snapshot
        { tool_call_id = snapshot_id; snapshot; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Tool_call_end { tool_call_id = end_id; _ };
      Keeper_chat_events.Agent_core_thinking_delta {response=_; index = last_index; delta = last };
      Keeper_chat_events.Model_content_activity
        {content_index=2; channel=Model_thinking; state=Content_observed; _} ] ->
      check int "first thinking index" 0 first_index;
      check string "first thinking" "think A" first;
      check int "tool block index" 1 tool_index;
      check string "content type" "tool_use" content_type;
      check string "block tool id" "tc-1" block_tool_id;
      check string "block tool name" "masc_board_list" block_tool_name;
      check (option string) "tool id" (Some "tc-1") tool_call_id;
      check string "tool name" "masc_board_list" tool_call_name;
      check (option string) "args id a" (Some "tc-1") args_id_a;
      check (option string) "snapshot id" (Some "tc-1") snapshot_id;
      check string "args a" "{\"limit\":" args_a;
      check string "snapshot" "{\"limit\":1}" snapshot;
      check int "tool stop index" 1 stop_index;
      check (option string) "end id" (Some "tc-1") end_id;
      check int "last thinking index" 2 last_index;
      check string "last thinking" "think B" last
  | _ ->
      failf "unexpected stream bridge events: %s"
        (String.concat ", "
           (List.map
              (function
                | Keeper_chat_events.Agent_core_content_block_start _ ->
                    "agent_core_block_start"
                | Keeper_chat_events.Agent_core_content_block_stop _ ->
                    "agent_core_block_stop"
                | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _) -> "agent_core_thinking"
                | Keeper_chat_events.Tool_call_start _ -> "tool_start"
                | Keeper_chat_events.Tool_call_admitted _ -> "tool_admitted"
                | Keeper_chat_events.Tool_call_args _ -> "tool_args"
                | Keeper_chat_events.Tool_call_args_snapshot _ ->
                    "tool_args_snapshot"
                | Keeper_chat_events.Tool_call_end _ -> "tool_end"
                | Keeper_chat_events.Text_delta _ -> "text"
                | Keeper_chat_events.Event_error _ -> "error"
                | _ -> "other")
              events))

let test_keeper_stream_bridge_preserves_tool_args_snapshot () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockDelta { index = 0; delta = ThinkingDelta "think A" };
        ContentBlockStart
          { index = 1;
            content_type = "tool_use";
            tool_id = Some "tc-snapshot";
            tool_name = Some "masc_board_list" };
        ContentBlockDelta
          { index = 1; delta = InputJsonSnapshot "{\"limit\":1}" };
        ContentBlockDelta
          { index = 1; delta = InputJsonSnapshot "{\"limit\":2}" };
        ContentBlockStop { index = 1 };
        ContentBlockDelta { index = 2; delta = ThinkingDelta "think B" };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_thinking_delta {response=_; index = first_index; delta = first };
      Keeper_chat_events.Model_content_activity
        {content_index=0; channel=Model_thinking; state=Content_observed; _};
      Keeper_chat_events.Agent_core_content_block_start
        { index = tool_index;
          content_type;
          tool_call_id = Some block_tool_id;
          tool_call_name = Some block_tool_name };
      Keeper_chat_events.Tool_call_start { tool_call_id; tool_call_name; _ };
      Keeper_chat_events.Tool_call_args_snapshot
        { tool_call_id = snapshot_id_a; snapshot = snapshot_a; _ };
      Keeper_chat_events.Tool_call_args_snapshot
        { tool_call_id = snapshot_id_b; snapshot = snapshot_b; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Tool_call_end { tool_call_id = end_id; _ };
      Keeper_chat_events.Agent_core_thinking_delta {response=_; index = last_index; delta = last };
      Keeper_chat_events.Model_content_activity
        {content_index=2; channel=Model_thinking; state=Content_observed; _} ] ->
      check int "first thinking index" 0 first_index;
      check string "first thinking" "think A" first;
      check int "tool block index" 1 tool_index;
      check string "content type" "tool_use" content_type;
      check string "block tool id" "tc-snapshot" block_tool_id;
      check string "block tool name" "masc_board_list" block_tool_name;
      check (option string) "tool id" (Some "tc-snapshot") tool_call_id;
      check string "tool name" "masc_board_list" tool_call_name;
      check (option string) "snapshot id a" (Some "tc-snapshot") snapshot_id_a;
      check (option string) "snapshot id b" (Some "tc-snapshot") snapshot_id_b;
      check string "snapshot a" "{\"limit\":1}" snapshot_a;
      check string "snapshot b" "{\"limit\":2}" snapshot_b;
      check int "tool stop index" 1 stop_index;
      check (option string) "end id" (Some "tc-snapshot") end_id;
      check int "last thinking index" 2 last_index;
      check string "last thinking" "think B" last
  | _ ->
      failf "unexpected stream bridge snapshot events: %s"
        (String.concat ", "
           (List.map
              (function
                | Keeper_chat_events.Agent_core_content_block_start _ ->
                    "agent_core_block_start"
                | Keeper_chat_events.Agent_core_content_block_stop _ ->
                    "agent_core_block_stop"
                | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _) -> "agent_core_thinking"
                | Keeper_chat_events.Tool_call_start _ -> "tool_start"
                | Keeper_chat_events.Tool_call_admitted _ -> "tool_admitted"
                | Keeper_chat_events.Tool_call_args _ -> "tool_args"
                | Keeper_chat_events.Tool_call_args_snapshot _ ->
                    "tool_args_snapshot"
                | Keeper_chat_events.Tool_call_end _ -> "tool_end"
                | Keeper_chat_events.Text_delta _ -> "text"
                | Keeper_chat_events.Event_error _ -> "error"
                | _ -> "other")
              events))

let agent_core_interleaving_event_label = function
  | Keeper_chat_events.Agent_core_thinking_delta { delta; _ } ->
      Some ("thinking:" ^ delta)
  | Keeper_chat_events.Agent_core_content_block_start { tool_call_name = Some name; _ } ->
      Some ("block_start:" ^ name)
  | Keeper_chat_events.Agent_core_content_block_stop { index } ->
      Some ("block_stop:" ^ string_of_int index)
  | Keeper_chat_events.Tool_call_start { tool_call_name; _ } ->
      Some ("tool_start:" ^ tool_call_name)
  | Keeper_chat_events.Tool_call_args_snapshot { tool_call_id; _ } ->
      Some ("tool_snapshot:" ^ Option.value ~default:"<provider-id-absent>" tool_call_id)
  | Keeper_chat_events.Tool_call_end { tool_call_id; _ } ->
      Some ("tool_end:" ^ Option.value ~default:"<provider-id-absent>" tool_call_id)
  | _ -> None

let trajectory_interleaving_label = function
  | Trajectory.Withheld_thinking _ -> "thinking:[withheld]"
  | Trajectory.Tool_call entry -> "tool:" ^ entry.Trajectory.tool_name

let receipt_detail_of_tool_call tool_name : Keeper_agent_result.tool_call_detail =
  { tool_name
  ; provider =
      Llm_provider.Provider_config.string_of_provider_kind
        Llm_provider.Provider_config.OpenAI_compat
  ; execution_outcome = Tool_result.Ok
  ; command_result = None
  ; typed_outcome = Some Keeper_tool_outcome.Progress
  ; latency_ms = 1.0
  ; task_id = None
  ; route_evidence = None
  ; input_fingerprint = None
  ; output_fingerprint = None
  }

let trajectory_entry_of_tool_call ~ts ~turn (call_id, tool_name, input)
  : Trajectory.tool_call_entry =
  { ts
  ; ts_iso = Types_core.iso8601_of_unix_seconds ts
  ; turn
  ; tool_name
  ; args = input
  ; result = Some {|{"ok":true}|}
  ; duration_ms = 1
  ; error = None
  ; disposition = Some Completed
  ; execution_id = Some ("exec-" ^ call_id)
  }

let test_agent_core_interleaving_matches_masc_receipt_and_progress_facts () =
  let open Llm_provider.Types in
  let thinking_before_read =
    Thinking { content = "inspect board first"; signature = Some "sig-read" }
  in
  let read_tool =
    ToolUse
      { id = "tc-read"
      ; name = "masc_board_list"
      ; input = `Assoc [ "limit", `Int 1 ]
      }
  in
  let thinking_before_done =
    Thinking { content = "complete after evidence"; signature = Some "sig-done" }
  in
  let done_tool =
    ToolUse
      { id = "tc-done"
      ; name = "keeper_task_done"
      ; input =
          `Assoc
            [ "task_id", `String "task-1"
            ; "result", `String "evidence captured"
            ]
      }
  in
  let stream_events =
    translate_agent_core_stream_events
      [ ContentBlockDelta { index = 0; delta = ThinkingDelta "inspect board first" }
      ; ContentBlockStart
          { index = 1
          ; content_type = "tool_use"
          ; tool_id = Some "tc-read"
          ; tool_name = Some "masc_board_list"
          }
      ; ContentBlockDelta
          { index = 1; delta = InputJsonSnapshot {|{"limit":1}|} }
      ; ContentBlockStop { index = 1 }
      ; ContentBlockDelta
          { index = 2; delta = ThinkingDelta "complete after evidence" }
      ; ContentBlockStart
          { index = 3
          ; content_type = "tool_use"
          ; tool_id = Some "tc-done"
          ; tool_name = Some "keeper_task_done"
          }
      ; ContentBlockDelta
          { index = 3
          ; delta =
              InputJsonSnapshot
                {|{"task_id":"task-1","result":"evidence captured"}|}
          }
      ; ContentBlockStop { index = 3 }
      ]
  in
  check (list string) "stream bridge keeps Thinking -> ToolUse order"
    [ "thinking:inspect board first"
    ; "block_start:masc_board_list"
    ; "tool_start:masc_board_list"
    ; "tool_snapshot:tc-read"
    ; "block_stop:1"
    ; "tool_end:tc-read"
    ; "thinking:complete after evidence"
    ; "block_start:keeper_task_done"
    ; "tool_start:keeper_task_done"
    ; "tool_snapshot:tc-done"
    ; "block_stop:3"
    ; "tool_end:tc-done"
    ]
    (List.filter_map agent_core_interleaving_event_label stream_events);
  let calls =
    List.filter_map
      (function
        | ToolUse { id; name; input } -> Some (id, name, input)
        | _ -> None)
      [ thinking_before_read; read_tool; thinking_before_done; done_tool ]
  in
  match calls with
  | [ first; second ] ->
      let receipt_details =
        List.map (fun (_, name, _) -> receipt_detail_of_tool_call name) calls
      in
      check (list string) "MASC receipt detail order matches AGENT_CORE canonical order"
        [ "masc_board_list"; "keeper_task_done" ]
        (Keeper_agent_result.tool_names_of_calls receipt_details);
      check (list string) "typed receipt outcome survives JSON projection"
        [ "Progress"; "Progress" ]
        (List.map
           (fun detail ->
              let open Yojson.Safe.Util in
              Keeper_agent_result.tool_call_detail_to_json detail
              |> member "typed_outcome"
              |> member "kind"
              |> to_string)
           receipt_details);
      let base_dir = temp_base_path "gate-keeper-agent_core-masc-interleaving" in
      Fun.protect
        ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
        (fun () ->
           let keeper_name = "interleave-keeper" in
           let trace_id = "trace-agent_core-masc-interleaving" in
           let turn = 7 in
           let acc =
             Trajectory.create_accumulator ~masc_root:base_dir ~keeper_name
               ~trace_id ()
           in
           Keeper_agent_run_thinking_trajectory.persist_response_content
             ~keeper_name ~trajectory_acc:(Some acc) ~turn
             [ thinking_before_read ];
           check bool "first entry accepted" true
             (Trajectory.record_entry acc
                (trajectory_entry_of_tool_call ~ts:1.1 ~turn first) = Trajectory.Recorded);
           (match Trajectory.flush_pending acc with
            | Trajectory_buffer.Flushed {rows=1; cleanup_failure=None} -> ()
            | state -> failf "interleaved tool append not acknowledged: %s"
                (Trajectory_buffer.outcome_label state));
           Keeper_agent_run_thinking_trajectory.persist_response_content
             ~keeper_name ~trajectory_acc:(Some acc) ~turn
             [ thinking_before_done ];
           check bool "second entry accepted" true
             (Trajectory.record_entry acc
                (trajectory_entry_of_tool_call ~ts:1.3 ~turn second) = Trajectory.Recorded);
           (match Trajectory.flush_pending acc with
            | Trajectory_buffer.Flushed {rows=1; cleanup_failure=None} -> ()
            | state -> failf "interleaved tool append not acknowledged: %s"
                (Trajectory_buffer.outcome_label state));
           check (list string) "MASC trajectory JSONL keeps interleaved facts"
             [ "thinking:[withheld]"
             ; "tool:masc_board_list"
             ; "thinking:[withheld]"
             ; "tool:keeper_task_done"
             ]
             (Trajectory.read_recent_lines ~masc_root:base_dir ~keeper_name
                ~trace_id
              |> List.map trajectory_interleaving_label))
  | _ -> failf "expected two projected tool calls, got %d" (List.length calls)

let test_keeper_stream_bridge_ignores_replayed_tool_start () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "keeper_memory_search" };
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"loop\"}" };
        ContentBlockStop { index = 2 };
      ]
  in
  check bool "no protocol error for replayed start" false
    (has_stream_protocol_error events);
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = first_index; tool_call_id = Some first_block_id; _ };
      Keeper_chat_events.Tool_call_start { tool_call_id; tool_call_name; _ };
      Keeper_chat_events.Agent_core_content_block_start
        { index = replay_index; tool_call_id = Some replay_block_id; _ };
      Keeper_chat_events.Tool_call_args { tool_call_id = args_id; delta; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Tool_call_end { tool_call_id = end_id; _ } ] ->
      check int "first block index" 2 first_index;
      check string "first block tool id" "tc-repeat" first_block_id;
      check (option string) "tool id" (Some "tc-repeat") tool_call_id;
      check string "tool name" "keeper_memory_search" tool_call_name;
      check int "replay block index" 2 replay_index;
      check string "replay block tool id" "tc-repeat" replay_block_id;
      check (option string) "args id" (Some "tc-repeat") args_id;
      check string "args" "{\"q\":\"loop\"}" delta;
      check int "stop index" 2 stop_index;
      check (option string) "end id" (Some "tc-repeat") end_id
  | _ ->
      fail
        "expected replayed block start, one tool start, one args delta, and one end"

let test_keeper_stream_bridge_quarantines_duplicate_start_after_payload () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockStart
          { index = 2
          ; content_type = "tool_use"
          ; tool_id = Some "tc-ambiguous"
          ; tool_name = Some "Read"
          }
      ; ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"path\":" }
      ; ContentBlockStart
          { index = 2
          ; content_type = "tool_use"
          ; tool_id = Some "tc-ambiguous"
          ; tool_name = Some "Read"
          }
      ]
  in
  match List.rev events with
  | Keeper_chat_events.Agent_core_stream_protocol_error error :: _ ->
    check string "typed ambiguous start" "tool_start_duplicate_index"
      (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind);
    (match error.quarantined_occurrence with
     | Some occurrence ->
       check int "ambiguous start scope" 0 occurrence.stream_scope;
       check int "ambiguous start block" 2 occurrence.block_index
     | None -> fail "ambiguous repeated start did not quarantine its occurrence")
  | _ -> fail "ambiguous repeated start emitted no terminal protocol error"

let test_keeper_stream_bridge_quarantines_args_after_stop () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockStart
          { index = 2
          ; content_type = "tool_use"
          ; tool_id = Some "tc-late"
          ; tool_name = Some "Read"
          }
      ; ContentBlockDelta { index = 2; delta = InputJsonSnapshot "{}" }
      ; ContentBlockStop { index = 2 }
      ; ContentBlockDelta
          { index = 2; delta = InputJsonSnapshot "{\"late\":true}" }
      ]
  in
  match List.rev events with
  | Keeper_chat_events.Agent_core_stream_protocol_error error :: _ ->
    check string "typed late args" "tool_args_without_start"
      (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind);
    (match error.quarantined_occurrence with
     | Some occurrence ->
       check int "late args scope" 0 occurrence.stream_scope;
       check int "late args block" 2 occurrence.block_index
     | None -> fail "late args did not quarantine the closed occurrence")
  | _ -> fail "late args emitted no terminal protocol error"

let test_keeper_stream_bridge_terminalizes_superseded_attempt_tool () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-attempt-boundary" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let first =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-first-attempt"
              ; tool_name = Some "Read"
              })
       in
       let superseded =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope
           first.bridge_state
       in
       (match superseded.chat_events with
        | [ Keeper_chat_events.Agent_core_stream_protocol_error error
          ; Keeper_chat_events.Agent_core_runtime_attempt_started _
          ] ->
          check string "typed attempt terminal" "tool_attempt_superseded"
            (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind);
          (match error.quarantined_occurrence with
           | Some occurrence ->
             check int "superseded scope" 0 occurrence.stream_scope;
             check int "superseded block" 0 occurrence.block_index
           | None -> fail "superseded attempt did not name its exact occurrence")
        | _ -> fail "attempt boundary did not terminalize the open tool");
       let fallback =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:1 superseded.bridge_state
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-fallback"
              ; tool_name = Some "Write"
              })
       in
       check bool "fallback scope opens an independent tool" true
         (List.exists
            (function
              | Keeper_chat_events.Tool_call_start
                  { occurrence; tool_call_id = Some "tc-fallback"; _ } ->
                occurrence.stream_scope = 1
              | _ -> false)
            fallback.chat_events))

let test_keeper_stream_bridge_preserves_authoritative_attempt_tool () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-sealed-attempt-boundary" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0 state event
       in
       let started =
         translate (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-sealed-attempt"
              ; tool_name = Some "Read"
              })
       in
       let finalized =
         translate started.bridge_state (ContentBlockStop { index = 0 })
       in
       let preserved =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Preserve_previous_scope
           finalized.bridge_state
       in
       match preserved.chat_events with
       | [ Keeper_chat_events.Agent_core_runtime_attempt_started _ ] -> ()
       | _ -> fail "authoritative prior tool was quarantined at fallback boundary")

let test_keeper_stream_bridge_does_not_requarantine_failed_attempt_tool () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-failed-attempt-boundary" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0 state event
       in
       List.iter
         (fun (label, failure_event) ->
            let started =
              translate (Keeper_chat_agent_core_stream_bridge.empty_state ())
                (ContentBlockStart
                   { index = 0
                   ; content_type = "tool_use"
                   ; tool_id = Some ("tc-" ^ label)
                   ; tool_name = Some "Read"
                   })
            in
            let finalized =
              translate started.bridge_state (ContentBlockStop { index = 0 })
            in
            let failed = translate finalized.bridge_state failure_event in
            let quarantines =
              List.filter
                (function
                  | Keeper_chat_events.Agent_core_stream_protocol_error
                      { quarantined_occurrence = Some _; _ } -> true
                  | _ -> false)
                failed.chat_events
            in
            check int (label ^ " first quarantine count") 1
              (List.length quarantines);
            let fallback =
              Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
                ~previous_scope:Keeper_chat_events.Abandon_previous_scope
                failed.bridge_state
            in
            match fallback.chat_events with
            | [ Keeper_chat_events.Agent_core_runtime_attempt_started _ ] -> ()
            | _ -> fail (label ^ " re-quarantined the same occurrence"))
         [ ( "sse-error"
           , SSEError
               { message = "provider failed"
               ; error_type = Some "server_error"
               ; provider_status = None
               ; report = Provider_stated
               ; raw = {|{"error":"provider failed"}|}
               } )
         ; "incomplete", StreamIncomplete { reason = "max_output_tokens" }
         ])

let test_keeper_stream_bridge_freezes_late_events_after_incomplete () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-incomplete-late-events" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate ~stream_scope state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope state event
       in
       let started =
         translate ~stream_scope:0
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-incomplete"
              ; tool_name = Some "Read"
              })
       in
       let finalized =
         translate ~stream_scope:0 started.bridge_state
           (ContentBlockStop { index = 0 })
       in
       let failed =
         translate ~stream_scope:0 finalized.bridge_state
           (StreamIncomplete { reason = "max_output_tokens" })
       in
       let first_quarantine =
         List.find_map
           (function
             | Keeper_chat_events.Agent_core_stream_protocol_error
                 ({ quarantined_occurrence = Some _; _ } as error) -> Some error
             | _ -> None)
           failed.chat_events
       in
       (match first_quarantine with
        | Some { kind = Keeper_chat_events.Sse_stream_incomplete; _ } -> ()
        | Some _ -> fail "incomplete stream recorded the wrong first quarantine kind"
        | None -> fail "incomplete stream did not quarantine the finalized tool");
       let terminalized =
         translate ~stream_scope:0 failed.bridge_state
           (MessageDelta { stop_reason = Some EndTurn; usage = None })
       in
       let late_events =
         [ ContentBlockDelta
             { index = 0; delta = InputJsonDelta {|{"late":true}|} }
         ; ContentBlockStart
             { index = 0
             ; content_type = "tool_use"
             ; tool_id = Some "tc-incomplete"
             ; tool_name = Some "Read"
             }
         ; ContentBlockDelta { index = 0; delta = TextDelta "late" }
         ; ContentBlockStop { index = 0 }
         ]
       in
       let after_late =
         List.fold_left
           (fun state event ->
              let rejected = translate ~stream_scope:0 state event in
              check int "late event is suppressed after first quarantine" 0
                (List.length rejected.chat_events);
              rejected.bridge_state)
           terminalized.bridge_state late_events
       in
       let fallback =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope after_late
       in
       (match fallback.chat_events with
        | [ Keeper_chat_events.Agent_core_runtime_attempt_started _ ] -> ()
        | _ -> fail "fallback re-quarantined an already frozen occurrence");
       let fresh =
         translate ~stream_scope:1 fallback.bridge_state
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-fallback-fresh"
              ; tool_name = Some "Write"
              })
       in
       check bool "fallback scope reuses the index independently" true
         (List.exists
            (function
              | Keeper_chat_events.Tool_call_start
                  { occurrence; tool_call_id = Some "tc-fallback-fresh"; _ } ->
                occurrence.stream_scope = 1 && occurrence.block_index = 0
              | _ -> false)
            fresh.chat_events))

let test_keeper_stream_bridge_terminal_quarantine_is_write_once () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-terminal-quarantine" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0 state event
       in
       let started =
         translate (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-terminal"
              ; tool_name = Some "Read"
              })
       in
       let finalized =
         translate started.bridge_state (ContentBlockStop { index = 0 })
       in
       let terminal =
         translate finalized.bridge_state
           (MessageDelta { stop_reason = Some EndTurn; usage = None })
       in
       let first_late =
         translate terminal.bridge_state
           (ContentBlockDelta
              { index = 0; delta = InputJsonDelta {|{"late":true}|} })
       in
       (match first_late.chat_events with
        | [ Keeper_chat_events.Agent_core_stream_protocol_error
                { kind = Keeper_chat_events.Stream_event_after_terminal
                ; quarantined_occurrence = Some occurrence
                ; _
                }
          ] ->
          check int "terminal quarantine scope" 0 occurrence.stream_scope;
          check int "terminal quarantine block" 0 occurrence.block_index
        | _ -> fail "first terminal violation did not quarantine exactly once");
       let second_late =
         translate first_late.bridge_state (ContentBlockStop { index = 0 })
       in
       check int "second terminal violation is frozen" 0
         (List.length second_late.chat_events))

let test_keeper_stream_bridge_quarantines_transport_failed_scope () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-transport-failure" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let run events =
         List.fold_left
           (fun state event ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                 ~base_dir ~stream_scope:0 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           events
       in
       List.iter
         (fun (label, events) ->
            let failed =
              Keeper_chat_agent_core_stream_bridge.fail_stream (run events)
                ~reason:"transport failed"
            in
            match failed.chat_events with
            | [ Keeper_chat_events.Agent_core_stream_protocol_error error ] ->
              check string (label ^ " kind") "sse_stream_incomplete"
                (Keeper_chat_events.stream_protocol_error_kind_to_string
                   error.kind);
              check bool (label ^ " exact occurrence") true
                (Option.exists
                   (fun
                     (occurrence : Keeper_chat_events.tool_stream_occurrence)
                     -> occurrence.block_index = 0)
                   error.quarantined_occurrence)
            | _ -> fail (label ^ " did not quarantine one exact occurrence"))
         [ ( "active"
           , [ ContentBlockStart
                 { index = 0
                 ; content_type = "tool_use"
                 ; tool_id = Some "active"
                 ; tool_name = Some "Read"
                 }
             ] )
         ; ( "finalized"
           , [ ContentBlockStart
                 { index = 0
                 ; content_type = "tool_use"
                 ; tool_id = Some "finalized"
                 ; tool_name = Some "Read"
                 }
             ; ContentBlockStop { index = 0 }
             ] )
         ; ( "finalized in a stopped message"
           , [ MessageStart { id = "message"; model = "m"; usage = None }
             ; ContentBlockStart
                 { index = 0
                 ; content_type = "tool_use"
                 ; tool_id = Some "stopped"
                 ; tool_name = Some "Read"
                 }
             ; ContentBlockStop { index = 0 }
             ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
             ; MessageStop
             ] )
         ])

(* A turn also fails with no provider stream open: the provider refused the
   request before streaming, or the failure came after the last response had
   stopped. [fail_stream] then has no stream to call incomplete. A stream that
   opened and never stopped is still reported once. *)
let test_keeper_stream_bridge_reports_an_incomplete_stream_only_when_one_was_open () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-none-open" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let run events =
         List.fold_left
           (fun state event ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                 ~base_dir ~stream_scope:0 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           events
       in
       let stream_errors_of state =
         (Keeper_chat_agent_core_stream_bridge.fail_stream state ~reason:"turn failed").chat_events
         |> List.filter_map (function
           | Keeper_chat_events.Agent_core_stream_protocol_error error ->
             Some (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind)
           | _ -> None)
       in
       let stream_errors events = stream_errors_of (run events) in
       let message_start = MessageStart { id = "message"; model = "m"; usage = None } in
       check (list string) "refused before any stream" [] (stream_errors []);
       check (list string) "failed after the last response stopped" []
         (stream_errors
            [ Connected
            ; message_start
            ; ContentBlockStart
                { index = 0; content_type = "text"; tool_id = None; tool_name = None }
            ; ContentBlockDelta { index = 0; delta = TextDelta "done" }
            ; ContentBlockStop { index = 0 }
            ; MessageDelta { stop_reason = Some EndTurn; usage = None }
            ; MessageStop
            ]);
       check (list string) "connected and never started" [ "sse_stream_incomplete" ]
         (stream_errors [ Connected ]);
       check (list string) "started and never stopped" [ "sse_stream_incomplete" ]
         (stream_errors [ Connected; message_start ]);
       (* The provider named its stop reason and the message never stopped:
          the bridge cannot tell this from a stream that was cut there. *)
       check (list string) "stop reason seen and never stopped" [ "sse_stream_incomplete" ]
         (stream_errors
            [ Connected
            ; message_start
            ; MessageDelta { stop_reason = Some EndTurn; usage = None }
            ]);
       (* The usual shape of a refusal on a later request: the response before
          it stopped and its tool has its result. *)
       let stopped_with_a_tool =
         run
           [ Connected
           ; message_start
           ; ContentBlockStart
               { index = 0
               ; content_type = "tool_use"
               ; tool_id = Some "committed"
               ; tool_name = Some "Read"
               }
           ; ContentBlockStop { index = 0 }
           ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
           ; MessageStop
           ]
       in
       check (list string) "the response stopped and its tool has its result" []
         (stream_errors_of
            (Keeper_chat_agent_core_stream_bridge.record_tool_result
               stopped_with_a_tool
               { stream_scope = 0; provider_message_id = Some "message"; block_index = 0 }));
       (* A new runtime attempt starts with no stream of its own. *)
       check (list string) "a new attempt that was refused before any stream" []
         (stream_errors_of
            (Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
               ~previous_scope:Keeper_chat_events.Abandon_previous_scope
               (run [ Connected; message_start ])).bridge_state))

let test_keeper_stream_bridge_reports_a_stream_left_open_at_an_attempt_boundary () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-left-open" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let run events =
         List.fold_left
           (fun state event ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                 ~base_dir ~stream_scope:0 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           events
       in
       (* What the boundary records before the new attempt starts: each stream
          error's kind and whether it names a tool occurrence. *)
       let boundary previous_scope state =
         let started =
           Keeper_chat_agent_core_stream_bridge.start_runtime_attempt ~previous_scope state
         in
         (match List.rev started.chat_events with
          | Keeper_chat_events.Agent_core_runtime_attempt_started _ :: _ -> ()
          | _ -> fail "the attempt start is not the last event of its boundary");
         List.filter_map
           (function
             | Keeper_chat_events.Agent_core_stream_protocol_error error ->
               Some
                 ( Keeper_chat_events.stream_protocol_error_kind_to_string error.kind
                 , Option.is_some error.quarantined_occurrence )
             | _ -> None)
           started.chat_events
       in
       let abandoned = boundary Keeper_chat_events.Abandon_previous_scope in
       let errors = list (pair string bool) in
       let message_start = MessageStart { id = "message"; model = "m"; usage = None } in
       let tool_block =
         [ ContentBlockStart
             { index = 0
             ; content_type = "tool_use"
             ; tool_id = Some "tool"
             ; tool_name = Some "Read"
             }
         ; ContentBlockStop { index = 0 }
         ]
       in
       let committed state =
         Keeper_chat_agent_core_stream_bridge.record_tool_result state
           { stream_scope = 0; provider_message_id = Some "message"; block_index = 0 }
       in
       check errors "a stream left open is reported, with no tool named"
         [ "sse_stream_incomplete", false ]
         (abandoned (run [ Connected; message_start ]));
       check errors "connected and never started" [ "sse_stream_incomplete", false ]
         (abandoned (run [ Connected ]));
       check errors "an attempt that opened no stream" [] (abandoned (run []));
       check errors "a response that stopped" []
         (abandoned
            (run
               [ Connected
               ; message_start
               ; MessageDelta { stop_reason = Some EndTurn; usage = None }
               ; MessageStop
               ]));
       (* The attempt reported its own failure: one diagnosis is enough. *)
       check errors "a stream that timed out" []
         (abandoned (run [ Connected; message_start; Timeout "no bytes" ]));
       check errors "a stream the provider declared incomplete" []
         (abandoned (run [ Connected; message_start; StreamIncomplete { reason = "cut" } ]));
       (* The accumulator sealed the scope: nothing of it is abandoned. *)
       check errors "a preserved scope" []
         (boundary Keeper_chat_events.Preserve_previous_scope (run [ Connected; message_start ]));
       (* A tool without a result is superseded and names its occurrence. *)
       check errors "an open stream with a tool that has no result"
         [ "tool_attempt_superseded", true ]
         (abandoned (run ([ Connected; message_start ] @ tool_block)));
       (* A tool that has its result stays: only the stream is reported. *)
       check errors "an open stream whose tool has its result"
         [ "sse_stream_incomplete", false ]
         (abandoned (committed (run ([ Connected; message_start ] @ tool_block))));
       check errors "a stopped response whose tool has its result" []
         (abandoned
            (committed
               (run
                  ([ Connected; message_start ]
                   @ tool_block
                   @ [ MessageDelta { stop_reason = Some StopToolUse; usage = None }
                     ; MessageStop
                     ]))));
       (* The provider named its stop reason and the message never stopped. *)
       check errors "a stop reason and no stop" [ "sse_stream_incomplete", false ]
         (abandoned
            (run
               [ Connected
               ; message_start
               ; MessageDelta { stop_reason = Some EndTurn; usage = None }
               ]));
       (* Two tools, the first with its result: only the second is superseded. *)
       let second_tool_block =
         [ ContentBlockStart
             { index = 1
             ; content_type = "tool_use"
             ; tool_id = Some "second"
             ; tool_name = Some "Read"
             }
         ; ContentBlockStop { index = 1 }
         ]
       in
       let mixed =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope
           (committed (run ([ Connected; message_start ] @ tool_block @ second_tool_block)))
       in
       check (list int) "only the tool without a result is superseded" [ 1 ]
         (List.filter_map
            (function
              | Keeper_chat_events.Agent_core_stream_protocol_error
                  { kind = Keeper_chat_events.Tool_attempt_superseded
                  ; quarantined_occurrence = Some occurrence
                  ; _
                  } -> Some occurrence.block_index
              | _ -> None)
            mixed.chat_events);
       (* Text that was still streaming is ended before the next attempt
          starts, after the stream error. *)
       let left_open =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope
           (run
              [ Connected
              ; message_start
              ; ContentBlockStart
                  { index = 0; content_type = "text"; tool_id = None; tool_name = None }
              ; ContentBlockDelta { index = 0; delta = TextDelta "partial" }
              ])
       in
       check (list string) "open text is ended between the error and the attempt start"
         [ "stream error"; "content ended"; "attempt started" ]
         (List.filter_map
            (function
              | Keeper_chat_events.Agent_core_stream_protocol_error _ -> Some "stream error"
              | Keeper_chat_events.Model_content_activity
                  { state = Keeper_chat_events.Content_ended; _ } -> Some "content ended"
              | Keeper_chat_events.Agent_core_runtime_attempt_started _ -> Some "attempt started"
              | _ -> None)
            left_open.chat_events);
       (* The accumulator, not the caller, decides that the scope is abandoned:
          its second attempt finds the first one's scope unsealed. *)
       let accum = Keeper_stream_tool_accum.create () in
       let first_disposition = Keeper_stream_tool_accum.start_runtime_attempt accum in
       let streamed =
         List.fold_left
           (fun state event ->
              Keeper_stream_tool_accum.on_event accum event;
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
                 ~stream_scope:(Keeper_stream_tool_accum.current_stream_scope accum)
                 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
              ~previous_scope:first_disposition
              (Keeper_chat_agent_core_stream_bridge.empty_state ())).bridge_state
           [ Connected; message_start ]
       in
       check errors "the accumulator's own disposition for an unsealed open stream"
         [ "sse_stream_incomplete", false ]
         (boundary (Keeper_stream_tool_accum.start_runtime_attempt accum) streamed))

let test_keeper_stream_bridge_terminalizes_conflicting_message_tool () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ MessageStart { id = "message-a"; model = "m"; usage = None }
      ; ContentBlockStart
          { index = 0
          ; content_type = "tool_use"
          ; tool_id = Some "tc-message"
          ; tool_name = Some "Read"
          }
      ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"path\":" }
      ; MessageStart { id = "message-b"; model = "m"; usage = None }
      ]
  in
  let error =
    List.find_map
      (function
        | Keeper_chat_events.Agent_core_stream_protocol_error error
          when error.kind = Keeper_chat_events.Tool_message_start_conflict ->
          Some error.quarantined_occurrence
        | _ -> None)
      events
  in
  match error with
  | None -> fail "conflicting MessageStart left its open tool unterminated"
  | Some quarantined_occurrence ->
    (match quarantined_occurrence with
     | Some occurrence ->
       check int "message conflict scope" 0 occurrence.stream_scope;
       check int "message conflict block" 0 occurrence.block_index
     | None -> fail "message conflict did not name the exact tool occurrence")

let test_keeper_stream_bridge_rejects_replayed_tool_name_drift () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "keeper_memory_search" };
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "masc_board_list" };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { tool_call_id = Some first_block_id;
          tool_call_name = Some first_block_name;
          _ };
      Keeper_chat_events.Tool_call_start
        { tool_call_id = first_start_id; tool_call_name = first_start_name; _ };
      Keeper_chat_events.Agent_core_content_block_start
        { tool_call_id = Some replay_block_id;
          tool_call_name = Some replay_block_name;
          _ };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind;
          index = Some index;
          tool_call_id = Some error_tool_id;
          reason = Some reason;
          _ } ] ->
      check string "first block id" "tc-repeat" first_block_id;
      check string "first block name" "keeper_memory_search" first_block_name;
      check (option string) "first start id" (Some "tc-repeat") first_start_id;
      check string "first start name" "keeper_memory_search" first_start_name;
      check string "replay block id" "tc-repeat" replay_block_id;
      check string "replay block name" "masc_board_list" replay_block_name;
      check string "kind" "tool_start_duplicate_index"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "index" 2 index;
      check string "error tool id" "tc-repeat" error_tool_id;
      check bool "reason names original tool" true
        (string_contains reason "existing tool tc-repeat/keeper_memory_search");
      check bool "reason names incoming tool" true
        (string_contains reason "incoming tool tc-repeat/masc_board_list")
  | _ ->
      fail
        "expected same-id different-name tool start replay to fail closed"

let test_keeper_stream_bridge_rejects_conflicting_tool_index_reuse () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-first";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"first\"}" };
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-second";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"second\"}" };
        ContentBlockStop { index = 2 };
      ]
  in
  check bool "protocol error for conflicting reused index" true
    (has_stream_protocol_error events);
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = first_block_index; tool_call_id = Some first_block_id; _ };
      Keeper_chat_events.Tool_call_start { tool_call_id = first_start; _ };
      Keeper_chat_events.Tool_call_args { tool_call_id = first_args; delta = args_a; _ };
      Keeper_chat_events.Agent_core_content_block_start
        { index = second_block_index; tool_call_id = Some second_block_id; _ };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = duplicate_kind;
          index = Some duplicate_index;
          tool_call_id = Some duplicate_tool_id;
          reason = Some duplicate_reason;
          _ } ] ->
      check int "first block index" 2 first_block_index;
      check string "first block id" "tc-first" first_block_id;
      check (option string) "first start" (Some "tc-first") first_start;
      check (option string) "first args id" (Some "tc-first") first_args;
      check string "first args" "{\"q\":\"first\"}" args_a;
      check int "second block index" 2 second_block_index;
      check string "second block id" "tc-second" second_block_id;
      check string "duplicate kind" "tool_start_duplicate_index"
        (Keeper_chat_events.stream_protocol_error_kind_to_string
           duplicate_kind);
      check int "duplicate index" 2 duplicate_index;
      check string "duplicate tool id" "tc-first" duplicate_tool_id;
      check bool "duplicate reason names incoming tool" true
        (string_contains duplicate_reason "incoming tool tc-second")
  | _ ->
      fail
        "expected conflicting reused-index tool start to fail closed without forged tool events"

let test_keeper_stream_bridge_isolates_tool_blocks_across_messages () =
  let open Agent_core.Types in
  (* Block indices may restart only after Agent Core successfully seals the
     provider call. [stream_scope = 1] below is that exact boundary; MessageStop
     alone does not mint it. *)
  let events =
    let base_dir = temp_base_path "gate-keeper-stream-scope" in
    Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
      (fun () ->
         let redact_text text = text in
         let scoped_events =
           [ 0, ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "call_first";
            tool_name = Some "keeper_tasks_list" }
           ; 0, ContentBlockDelta
               { index = 2; delta = InputJsonDelta "{\"a\":1}" }
           ; 0, MessageDelta { stop_reason = Some StopToolUse; usage = None }
           ; 0, MessageStop
           ; 1, ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "call_second";
            tool_name = Some "keeper_tasks_list" }
           ; 1, ContentBlockDelta
               { index = 2; delta = InputJsonDelta "{\"b\":2}" }
           ]
         in
         let _, reversed =
           List.fold_left
             (fun (state, reversed) (stream_scope, event) ->
                let translated =
                  Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                    ~base_dir ~stream_scope state event
                in
                translated.bridge_state,
                List.rev_append translated.chat_events reversed)
             (Keeper_chat_agent_core_stream_bridge.empty_state (), [])
             scoped_events
         in
         List.rev reversed)
  in
  check bool "no protocol error across message boundary" false
    (has_stream_protocol_error events);
  let tool_starts =
    List.filter_map
      (function
        | Keeper_chat_events.Tool_call_start { tool_call_id; _ } -> tool_call_id
        | _ -> None)
      events
  in
  check (list string) "both messages start their tool cleanly"
    [ "call_first"; "call_second" ] tool_starts;
  let tool_ends =
    List.filter_map
      (function
        | Keeper_chat_events.Tool_call_end { tool_call_id; _ } -> tool_call_id
        | _ -> None)
      events
  in
  check bool "message-1 tool closed at MessageStop" true
    (List.mem "call_first" tool_ends);
  let second_args =
    List.filter_map
      (function
        | Keeper_chat_events.Tool_call_args
            { tool_call_id = Some "call_second"; delta; _ } ->
            Some delta
        | _ -> None)
      events
  in
  check (list string) "message-2 args routed to its own fresh block"
    [ "{\"b\":2}" ] second_args

(* One response with one tool call, admitted under the name it was given. *)
let report_a_call ?(turn = 0) stream =
  let open Agent_core.Types in
  let id = Printf.sprintf "turn-%d" (turn + 1) in
  feed stream
    [ MessageStart { id; model = "test-model"; usage = None }
    ; ContentBlockStart
        { index = 0; content_type = "tool_use"; tool_id = Some "call-1"; tool_name = Some "WebSearch" }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{}" }
    ; ContentBlockStop { index = 0 }
    ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
    ; MessageStop
    ];
  let tool_source_map : Agent_core.Hooks.admitted_tool_source_map =
    { admitted_tool_sources =
        [ { planned_index = 0
          ; source_tool_use_ordinal = 0
          ; name_resolution = Agent_core.Hooks.Registered_name
          } ]
    ; source_tool_use_count = 1
    }
  in
  match
    Keeper_turn_stream.on_observation stream
      (Keeper_hooks_agent_core.Turn_collected { turn; tool_source_map })
  with
  | Ok () -> ()
  | Error detail -> fail detail

let report_its_result stream =
  Keeper_turn_stream.on_tool_result_ready stream ~tool_call_id:"call-1" ~turn:0 ~planned_index:0
    ~execution_id:(Ids.Execution_id.of_string "exec-1") ~is_error:(Some false)

(* What the turn has for its reader after the stream closed is the ending,
   which the turn publishes itself. *)
let test_turn_stream_publishes_nothing_after_it_closed () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-closed-stream" in
  Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    let keeper_name = "closed-stream-keeper" in
    let published = ref [] in
    let stream =
      turn_stream ~base_dir
        ~redaction:(Keeper_secret_redaction.snapshot ~base_path:base_dir ~keeper_name)
        ~publish:(fun event -> published := event :: !published)
        ()
    in
    let text () = String.concat "" (stream_text_deltas (List.rev !published)) in
    feed stream
      [ MessageStart { id = "turn-1"; model = "codex"; usage = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta "The answer" }
      ];
    let (_ : Keeper_chat_agent_core_stream_bridge.state) = Keeper_turn_stream.close stream in
    check string "text held for redaction is published by the close" "The answer" (text ());
    let before = List.length !published in
    feed stream [ ContentBlockDelta { index = 0; delta = TextDelta " and a late word" } ];
    Keeper_turn_stream.publish stream Keeper_chat_events.Text_message_end;
    check int "a late report publishes nothing" before (List.length !published))

let test_turn_stream_shows_what_a_call_made_behind_its_result () =
  let base_dir = temp_base_path "gate-keeper-made-attachments" in
  Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    let keeper_name = "made-attachments-keeper" in
    let published = ref [] in
    let reads = ref [] in
    let during_read = ref (fun () -> ()) in
    let made_by execution_id =
      Agent_core_sha256.digest_string (Ids.Execution_id.to_string execution_id)
    in
    let stream =
      turn_stream ~base_dir
        ~redaction:(Keeper_secret_redaction.snapshot ~base_path:base_dir ~keeper_name)
        ~stored_attachments:(fun execution_id ->
          reads := execution_id :: !reads;
          !during_read ();
          [ made_by execution_id ])
        ~publish:(fun event -> published := event :: !published)
        ()
    in
    report_a_call stream;
    (* Reading the attachment can yield. Reuse the provider id and block
       in another scope after the first result but before its file. *)
    during_read := (fun () -> report_a_call ~turn:1 stream);
    check bool "the result is taken" true (Result.is_ok (report_its_result stream));
    check
      (list (pair string (option string)))
      "the result, and then the file, under the same call"
      [ "result", Some "call-1"
      ; Agent_core_sha256.to_hex (made_by (Ids.Execution_id.of_string "exec-1")), Some "call-1"
      ]
      (List.rev !published
       |> List.filter_map (function
         | Keeper_chat_events.Tool_result_ready { tool_call_id; _ } -> Some ("result", tool_call_id)
         | Keeper_chat_events.Attachment_emitted { attachment_id; tool_call_id; _ } ->
           Some (Agent_core_sha256.to_hex attachment_id, tool_call_id)
         | _ -> None));
    let starts = List.filter_map (function
      | Keeper_chat_events.Tool_call_start { occurrence; _ } -> Some occurrence
      | _ -> None) !published
    and results = List.filter_map (function
      | Keeper_chat_events.Tool_result_ready { occurrence; _ } -> Some occurrence
      | _ -> None) !published
    and files = List.filter_map (function
      | Keeper_chat_events.Attachment_emitted
          { role = Attachment_tool (Some occurrence); _ } -> Some occurrence
      | _ -> None) !published in
    (match starts with
     | [second; first] ->
       check bool "the provider id was reused in a different scope" true
         (first.stream_scope <> second.stream_scope);
       check bool "only the first call owns the result and file" true
         (results = [first] && files = [first])
     | _ -> fail "expected the original and the interleaved call");
    let (_ : Keeper_chat_agent_core_stream_bridge.state) = Keeper_turn_stream.close stream in
    let before = !reads in
    check bool "a late result is ignored" true (Result.is_ok (report_its_result stream));
    check bool "a closed stream does not reload any attachments" true (!reads = before))

exception Turn_stopped

(* One fiber is still writing an event when the turn stops, and the result of a
   call that ran waits behind it. The rows of the stopped turn name that run. *)
let test_turn_stream_keeps_a_result_that_waited_while_the_turn_stopped () =
  let base_dir = temp_base_path "gate-keeper-stopped-turn" in
  Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    let keeper_name = "stopped-turn-keeper" in
    let written, finish_writing = Eio.Promise.create () in
    let disk_is_slow = ref false in
    let stream =
      turn_stream ~base_dir
        ~redaction:(Keeper_secret_redaction.snapshot ~base_path:base_dir ~keeper_name)
        ~publish:(fun _ -> if !disk_is_slow then Eio.Promise.await written)
        ()
    in
    report_a_call stream;
    disk_is_slow := true;
    (match
       Eio.Switch.run (fun sw ->
         Eio.Fiber.fork ~sw (fun () ->
           Keeper_turn_stream.publish stream Keeper_chat_events.Text_message_end);
         Eio.Fiber.fork ~sw (fun () ->
           match report_its_result stream with
           | Ok () -> ()
           | Error detail -> fail detail);
         Eio.Switch.fail sw Turn_stopped;
         Eio.Promise.resolve finish_writing ())
     with
     | () -> fail "the turn was not stopped"
     | exception Turn_stopped -> ());
    check (list (option string)) "the call's row names its run" [ Some "exec-1" ]
      (List.map
         (fun (call : Keeper_chat_store.tool_call) ->
            Option.map Ids.Execution_id.to_string call.execution_id)
         (Keeper_turn_stream.tool_calls_for_failure stream)))

let test_turn_stream_names_a_result_of_a_call_it_never_saw () =
  let base_dir = temp_base_path "gate-keeper-unknown-result" in
  Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    let keeper_name = "unknown-result-keeper" in
    let published = ref [] in
    let stream =
      turn_stream ~base_dir
        ~redaction:(Keeper_secret_redaction.snapshot ~base_path:base_dir ~keeper_name)
        ~stored_attachments:(fun _ -> fail "unmapped results have no files to read")
        ~publish:(fun event -> published := event :: !published)
        ()
    in
    check bool "the caller is told" true (Result.is_error (report_its_result stream));
    match !published with
    | [ Keeper_chat_events.Agent_core_stream_protocol_error
          { kind = Keeper_chat_events.Tool_occurrence_mapping_invalid; _ } ] -> ()
    | events ->
      failf "expected one protocol error and no result, got %d events" (List.length events))

let test_keeper_stream_bridge_rejects_tool_start_missing_identity () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 5;
            content_type = "tool_use";
            tool_id = None;
            tool_name = None };
      ]
  in
  match events with
  | [
      Keeper_chat_events.Agent_core_content_block_start
        { index = block_index; content_type; tool_call_id; tool_call_name };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some error_index; reason = Some reason; _ };
    ] ->
      check int "block index" 5 block_index;
      check string "content type" "tool_use" content_type;
      check (option string) "tool id" None tool_call_id;
      check (option string) "tool name" None tool_call_name;
      check string "kind" "tool_start_missing_identity"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "error index" 5 error_index;
      check string "reason" "tool-use block start missed tool id or name" reason
  | _ -> fail "expected tool-use start without identity to fail closed"

let test_keeper_stream_bridge_rejects_non_tool_start_with_tool_identity () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 6;
            content_type = "text";
            tool_id = Some "tc-not-tool";
            tool_name = Some "keeper_memory_search" };
      ]
  in
  let has_tool_start =
    List.exists
      (function
        | Keeper_chat_events.Tool_call_start _ -> true
        | Keeper_chat_events.Tool_call_admitted _ -> false
        | _ -> false)
      events
  in
  check bool "non-tool block is not promoted to tool call" false has_tool_start;
  match events with
  | [
      Keeper_chat_events.Agent_core_content_block_start
        { index = block_index; content_type; tool_call_id; tool_call_name };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some error_index; reason = Some reason; _ };
    ] ->
      check int "block index" 6 block_index;
      check string "content type" "text" content_type;
      check (option string) "tool id" (Some "tc-not-tool") tool_call_id;
      check (option string) "tool name" (Some "keeper_memory_search")
        tool_call_name;
      check string "kind" "tool_start_missing_identity"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "error index" 6 error_index;
      check string "reason" "non-tool content block carried tool id or name"
        reason
  | _ -> fail "expected non-tool start with tool identity to fail closed"

let test_keeper_stream_bridge_preserves_native_tool_origin () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockStart
          { index = 7
          ; content_type = Runtime_native_tools.stream_content_type
          ; tool_id = Some "native-1"
          ; tool_name = Some "commandExecution"
          }
      ; ContentBlockStop { index = 7 }
      ]
  in
  let has_dynamic_tool_event =
    List.exists
      (function
        | Keeper_chat_events.Tool_call_start _ | Keeper_chat_events.Tool_call_admitted _
        | Keeper_chat_events.Tool_call_end _ -> true
        | _ -> false)
      events
  in
  check bool "native observation is not a MASC tool call" false has_dynamic_tool_event;
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = 7
        ; content_type
        ; tool_call_id = Some "native-1"
        ; tool_call_name = Some "commandExecution"
        }
    ; Native_tool_start native_start
    ; Agent_core_content_block_stop { index = 7 }
    ; Native_tool_end (native_end, completion)
    ] ->
    check string
      "typed native content origin"
      Runtime_native_tools.stream_content_type
      content_type;
    check bool
      "a block stop reports only that the end was observed"
      true
      (completion = Runtime_native_tools.end_observed);
    List.iter
      (fun (label, (tool : Keeper_chat_events.native_tool)) ->
        check int (label ^ " stream scope") 0 tool.occurrence.stream_scope;
        check (option string) (label ^ " provider message id") None
          tool.occurrence.provider_message_id;
        check int (label ^ " block index") 7 tool.occurrence.block_index;
        check (option string) (label ^ " tool id") (Some "native-1")
          tool.tool_call_id;
        check (option string) (label ^ " tool name") (Some "commandExecution")
          tool.tool_call_name)
      [ "native start", native_start; "native end", native_end ]
  | _ -> fail "expected native lifecycle observations around the content block"

let test_keeper_stream_bridge_rejects_tool_args_without_start () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockDelta { index = 7; delta = InputJsonSnapshot "{\"x\":1}" } ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some index; event_type = _; reason = _; raw_bytes = _ }
    ] ->
      check string "kind" "tool_args_without_start"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "index" 7 index;
      check bool "no tool event forged" true
        (not
           (List.exists
              (function
                | Keeper_chat_events.Tool_call_args _ -> true
                | Keeper_chat_events.Tool_call_args_snapshot _ -> true
                | _ -> false)
              events))
  | _ -> fail "expected a stream protocol error for missing tool start"

let test_keeper_stream_bridge_timeout_quarantines_the_open_tool_once () =
  let open Agent_core.Types in
  let events, state =
    translate_agent_core_stream
      [ ContentBlockStart
          { index = 0
          ; content_type = "tool_use"
          ; tool_id = Some "tc-timeout"
          ; tool_name = Some "keeper_memory_search"
          }
      ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"q\":" }
      ; Timeout "idle timeout after 120.0s"
      ]
  in
  (match
     List.filter
       (function
         | Keeper_chat_events.Agent_core_stream_protocol_error _ -> true
         | _ -> false)
       events
   with
   | [ Keeper_chat_events.Agent_core_stream_protocol_error
         { kind = Keeper_chat_events.Sse_timeout
         ; tool_call_id = Some "tc-timeout"
         ; quarantined_occurrence = Some _
         ; _
         } ] -> ()
   | _ -> fail "the open tool block was not quarantined under sse_timeout exactly once");
  check bool "a timeout publishes no turn terminal" false
    (List.exists
       (function
         | Keeper_chat_events.Event_error _ | Keeper_chat_events.Run_finished _ -> true
         | _ -> false)
       events);
  (* When the timed-out attempt was the last one, the turn's Completion path
     calls [fail_stream]. The timeout is already the recorded scope failure,
     so nothing is added under another kind. *)
  let after_terminal =
    Keeper_chat_agent_core_stream_bridge.fail_stream state ~reason:"TimeoutError"
  in
  check (list string) "fail_stream adds nothing after a recorded timeout" []
    (stream_protocol_error_kinds
       after_terminal.Keeper_chat_agent_core_stream_bridge.chat_events)

let suites =
  [ ( "streamed tools"
    , [ test_case "stream bridge preserves interleaved thinking and tool" `Quick
            test_keeper_stream_bridge_preserves_interleaved_thinking_and_tool
      ; test_case "stream bridge preserves tool args snapshots" `Quick
            test_keeper_stream_bridge_preserves_tool_args_snapshot
      ; test_case "AGENT_CORE interleaving matches MASC receipt/progress facts" `Quick
            test_agent_core_interleaving_matches_masc_receipt_and_progress_facts
      ; test_case "stream bridge accepts duplicate start before payload" `Quick
            test_keeper_stream_bridge_ignores_replayed_tool_start
      ; test_case "stream bridge quarantines duplicate start after payload" `Quick
            test_keeper_stream_bridge_quarantines_duplicate_start_after_payload
      ; test_case "stream bridge quarantines args after stop" `Quick
            test_keeper_stream_bridge_quarantines_args_after_stop
      ; test_case "stream bridge terminalizes superseded attempt tool" `Quick
            test_keeper_stream_bridge_terminalizes_superseded_attempt_tool
      ; test_case "stream bridge preserves authoritative attempt tool" `Quick
            test_keeper_stream_bridge_preserves_authoritative_attempt_tool
      ; test_case "stream bridge does not re-quarantine failed attempt tool"
            `Quick
            test_keeper_stream_bridge_does_not_requarantine_failed_attempt_tool
      ; test_case "stream bridge freezes late events after incomplete" `Quick
            test_keeper_stream_bridge_freezes_late_events_after_incomplete
      ; test_case "stream bridge terminal quarantine is write-once" `Quick
            test_keeper_stream_bridge_terminal_quarantine_is_write_once
      ; test_case "stream bridge quarantines transport-failed scope" `Quick
            test_keeper_stream_bridge_quarantines_transport_failed_scope
      ; test_case "stream bridge reports an incomplete stream only when one was open" `Quick
            test_keeper_stream_bridge_reports_an_incomplete_stream_only_when_one_was_open
      ; test_case "stream bridge reports a stream left open at an attempt boundary" `Quick
            test_keeper_stream_bridge_reports_a_stream_left_open_at_an_attempt_boundary
      ; test_case "stream bridge terminalizes conflicting message tool" `Quick
            test_keeper_stream_bridge_terminalizes_conflicting_message_tool
      ; test_case "stream bridge rejects replayed tool name drift" `Quick
            test_keeper_stream_bridge_rejects_replayed_tool_name_drift
      ; test_case "stream bridge rejects conflicting tool index reuse" `Quick
            test_keeper_stream_bridge_rejects_conflicting_tool_index_reuse
      ; test_case "stream bridge isolates tool blocks across messages" `Quick
            test_keeper_stream_bridge_isolates_tool_blocks_across_messages
      ; test_case "a turn's stream publishes nothing after it closed" `Quick
            test_turn_stream_publishes_nothing_after_it_closed
      ; test_case "what a call made is shown behind its result" `Quick
            test_turn_stream_shows_what_a_call_made_behind_its_result
      ; test_case "a result that waited while the turn stopped is kept" `Quick
            test_turn_stream_keeps_a_result_that_waited_while_the_turn_stopped
      ; test_case "a result of a call the stream never saw is an error" `Quick
            test_turn_stream_names_a_result_of_a_call_it_never_saw
      ; test_case "stream bridge rejects tool start missing identity" `Quick
            test_keeper_stream_bridge_rejects_tool_start_missing_identity
      ; test_case "stream bridge rejects non-tool start with tool identity" `Quick
            test_keeper_stream_bridge_rejects_non_tool_start_with_tool_identity
      ; test_case "stream bridge preserves native tool origin" `Quick
            test_keeper_stream_bridge_preserves_native_tool_origin
      ; test_case "stream bridge rejects tool args without start" `Quick
            test_keeper_stream_bridge_rejects_tool_args_without_start
      ; test_case "stream bridge timeout quarantines the open tool once" `Quick
            test_keeper_stream_bridge_timeout_quarantines_the_open_tool_once
      ] )
  ]
