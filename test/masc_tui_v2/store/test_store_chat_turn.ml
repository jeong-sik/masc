open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_live_chat_activity_uses_open_content_and_tool_receipts () =
  let open Chat_live_phase in
  let keeper = "alpha-leader" and request_id = "activity-request" in
  let model = Model.initial ~auth_session:Rbac.admin_session ~cols:56 ~rows:20 () in
  let model =
    { model with fleet = Fleet_chat_stream.start_chat_stream ~keeper ~request_id model.fleet }
  in
  let apply ?(request_id = request_id) m chunk =
    fst (Update.step ~now:t1 m
           (Msg.Chat_stream_chunk
              { epoch = m.epoch; keeper; request_id; is_btw = false; position = None; chunk }))
  in
  let apply_json m json =
    match Wire_chat_stream.decode_chat_stream_chunk (Yojson.Safe.from_string json) with
    | Ok chunk -> apply m chunk
    | Error error -> Alcotest.fail error
  in
  let check_phase label expected model =
    Alcotest.(check bool) label true
      (equal_live_chat_phase (live_chat_phase ~model ~keeper) expected)
  in
  let custom m name value =
    apply_json m
      (Printf.sprintf {|{"type":"CUSTOM","name":"%s","value":%s,"metadata":{"masc":{}}}|} name value)
  in
  let content m ~scope ~block channel state =
    custom m "masc.KEEPER_MODEL_CONTENT_ACTIVITY"
      (Printf.sprintf
         {|{"generation":3,"stream_scope":%d,"block_index":%d,"channel":"%s","state":"%s"}|}
         scope block channel state)
  in
  let stop m scope =
    custom m "masc.KEEPER_STREAM_MESSAGE_STOP"
      (Printf.sprintf {|{"content_generation":3,"stream_scope":%d}|} scope)
  in
  let start ?(generation = 3) m scope =
    custom m "masc.KEEPER_STREAM_MESSAGE_START"
      (Printf.sprintf
         {|{"content_generation":%d,"stream_scope":%d,"provider_message_id":"message","model":"model"}|}
         generation scope)
  in
  let m =
    apply_json model
      {|{"type":"TEXT_MESSAGE_CONTENT","delta":"Earlier reply text","metadata":{"masc":{"textResponse":{"content_generation":3,"stream_scope":1}}}}|}
  in
  let m = content m ~scope:1 ~block:0 "text" "observed" in
  let thinking = content m ~scope:1 ~block:1 "thinking" "observed" in
  check_phase "new reasoning takes precedence over retained reply bytes" Phase_thinking thinking;
  check_phase "the reasoning detail preference leaves activity visible" Phase_thinking
    { thinking with fleet = { thinking.fleet with chat_thinking_mode = Thinking_hidden } };
  let finished_thinking = content thinking ~scope:1 ~block:1 "thinking" "ended" in
  check_phase "closing reasoning returns to the open text block" Phase_streaming finished_thinking;
  let repeated = content finished_thinking ~scope:1 ~block:1 "thinking" "observed" in
  check_phase "replayed activity cannot reopen an ended block" Phase_streaming repeated;
  let stopped = stop repeated 1 in
  check_phase "response stop clears activity while the turn is open" Phase_awaiting_turn stopped;
  let next = content stopped ~scope:2 ~block:1 "thinking" "observed" in
  check_phase "a previous response stop cannot hide new reasoning" Phase_thinking (stop next 1);
  let other_request = apply ~request_id:"other-request" next
      (Wire_chat_stream.Chunk_model_response_stop
         { operation_id = None; owner = { content_generation = 3; stream_scope = 2 } }) in
  check_phase "a different request cannot stop this response" Phase_thinking other_request;
  let start_tool m =
    apply_json m
      {|{"type":"TOOL_CALL_START","toolCallId":"keeper-tool-r-1-2-2","toolCallName":"Read","metadata":{"masc":{"toolStreamScope":2,"toolCallBlockIndex":2,"providerToolCallId":"provider-id"}}}|}
  in
  let close_tool_block m =
    apply_json m
      {|{"type":"TOOL_CALL_END","toolCallId":"keeper-tool-r-1-2-2","metadata":{"masc":{"toolStreamScope":2,"toolCallBlockIndex":2,"providerToolCallId":"provider-id"}}}|}
  in
  let tool = start_tool (stop next 2) in
  let args_ended = close_tool_block tool in
  check_phase "end of argument input leaves the tool pending" (Phase_tool_waiting "Read") args_ended;
  let same_response = close_tool_block (start_tool next) in
  let trailing_text = content same_response ~scope:2 ~block:3 "text" "observed" in
  check_phase "fresh content can follow a closed tool without a result in the same response"
    Phase_streaming trailing_text;
  check_phase "same-response model output leaves the tool result pending"
    (Phase_tool_waiting "Read") (stop trailing_text 2);
  (* A block that opened before the tool closed has one activity line, written
     when it opened. Its later deltas show the output that followed the close. *)
  check_phase "a tool closed inside open reasoning leaves its result pending"
    (Phase_tool_waiting "Read") same_response;
  check_phase "reasoning that continues after the tool closed ranks above the pending result"
    Phase_thinking
    (apply_json same_response
       {|{"type":"REASONING_MESSAGE_CONTENT","messageId":"keeper-reasoning-run-3-2-1","delta":"more","metadata":{"masc":{"threadId":"keeper:alpha","reasoningResponse":{"content_generation":3,"stream_scope":2},"thinkingBlockIndex":1}}}|});
  let text_open_then_tool_closed =
    close_tool_block (start_tool (content next ~scope:2 ~block:3 "text" "observed"))
  in
  let text_delta delta =
    Printf.sprintf
      {|{"type":"TEXT_MESSAGE_CONTENT","delta":"%s","metadata":{"masc":{"textResponse":{"content_generation":3,"stream_scope":2}}}}|}
      delta
  in
  check_phase "a tool closed inside an open text block leaves its result pending"
    (Phase_tool_waiting "Read") text_open_then_tool_closed;
  check_phase "text that continues after the tool closed ranks above the pending result"
    Phase_streaming (apply_json text_open_then_tool_closed (text_delta "more"));
  check_phase "an empty delta is no output after the close"
    (Phase_tool_waiting "Read") (apply_json text_open_then_tool_closed (text_delta ""));
  check_phase "server text cannot be ranked against the pending result"
    (Phase_tool_waiting "Read")
    (apply_json text_open_then_tool_closed
       {|{"type":"TEXT_MESSAGE_CONTENT","delta":"more","metadata":{"masc":{}}}|});
  check_phase "a reasoning snapshot after the tool closed ranks above the pending result"
    Phase_thinking
    (custom same_response "masc.KEEPER_THINKING_SNAPSHOT"
       {|{"snapshot":"more","response":{"content_generation":3,"stream_scope":2}}|});
  check_phase "a same-scope prelude leaves the tool result pending"
    (Phase_tool_waiting "Read") (start args_ended 2);
  let next_response = start args_ended 3 in
  let buffer (m : Model.t) = Fleet_state.String_map.find keeper m.fleet.chat_streams in
  check_phase "a new prelude clears still-open reasoning from a lost stop"
    Phase_awaiting_turn (start thinking 2);
  let fresh_run = apply model (Wire_chat_stream.Chunk_run_started { operation_id = None }) in
  check_phase "delayed activity cannot take over a prelude that has no content yet"
    Phase_awaiting_turn (content (start fresh_run 3) ~scope:2 ~block:9 "text" "observed");
  check_phase "a delayed tool start cannot reopen the retired tool"
    Phase_awaiting_turn (start_tool next_response);
  check_phase "a stopped newer response still excludes a replayed older tool"
    Phase_awaiting_turn (start_tool (stop next_response 3));
  check_phase "a newer generation resets the scope and retires the old tool"
    Phase_awaiting_turn (start ~generation:4 args_ended 0);
  let new_gen_tool = start_tool (start ~generation:4 args_ended 1) in
  check_phase "a higher scope in an older generation leaves the current tool running"
    (Phase_tool_running "Read") (start ~generation:3 new_gen_tool 9);
  let delta m scope text =
    apply_json m (Printf.sprintf
      {|{"type":"TEXT_MESSAGE_CONTENT","delta":"%s","metadata":{"masc":{"textResponse":{"content_generation":3,"stream_scope":%d}}}}|}
      text scope)
  in
  let thoughts m name key scope value =
    custom m name (Printf.sprintf
      {|{"index":0,"%s":"%s","response":{"content_generation":3,"stream_scope":%d}}|}
      key value scope)
  in
  let reasoning m scope value =
    apply_json m (Printf.sprintf
      {|{"type":"REASONING_MESSAGE_CONTENT","messageId":"keeper-reasoning-run-3-%d-0","delta":"%s","metadata":{"masc":{"threadId":"keeper:alpha","reasoningResponse":{"content_generation":3,"stream_scope":%d},"thinkingBlockIndex":0}}}|}
      scope value scope)
  in
  Alcotest.(check string) "a prelude excludes stale bytes before its first content"
    "Earlier reply text" (buffer (delta next_response 2 " late")).text;
  let old_run = apply_json next_response
      {|{"type":"TEXT_MESSAGE_CONTENT","delta":"late","metadata":{"masc":{"runId":"keeper-operation-run-other","textResponse":{"content_generation":3,"stream_scope":2}}}}|} in
  Alcotest.(check (option string)) "a rejected delta cannot bind its operation to the live request"
    (buffer next_response).operation_id (buffer old_run).operation_id;
  let owned_activity = content fresh_run ~scope:3 ~block:0 "thinking" "observed" in
  let matching_start = start owned_activity 3 in
  let next_attempt =
    Wire_chat_stream.Chunk_runtime_attempt_started
      { operation_id = None; runtime_id = None; attempt_index = None }
  in
  let matching_retry = apply matching_start next_attempt in
  Alcotest.(check string) "retry retires a matching prelude received after content activity alone"
    "" (buffer (delta matching_retry 3 "late")).text;
  let after_owned_start = content (start fresh_run 1) ~scope:3 ~block:0 "thinking" "observed" in
  let retry_after_match = apply (start after_owned_start 3) next_attempt in
  Alcotest.(check string) "a prior owned prelude cannot mask the retry boundary of a later matching start"
    "" (buffer (delta retry_after_match 3 "late")).text;
  let current_bytes = delta next_response 3 " fresh" in
  Alcotest.(check string) "only this response can append text after its prelude"
    "Earlier reply text fresh" (buffer (delta current_bytes 2 " late")).text;
  let current_thought = thoughts next_response "masc.KEEPER_THINKING_SNAPSHOT" "snapshot" 3 "current" in
  let current_thought = reasoning current_thought 3 "+" in
  let late = thoughts current_thought "masc.KEEPER_THINKING_SNAPSHOT" "snapshot" 2 "stale" in
  let late = reasoning late 2 "stale" in
  Alcotest.(check string) "late reasoning cannot replace or append to the current thought"
    "current+" (buffer late).thinking;
  let retrying =
    apply next_response
      (Wire_chat_stream.Chunk_provider_retry
         { operation_id = None; runtime_id = None; attempt = 1;
           max_retries = 2; retry_delay_ms = 125; error_status = None })
  in
  let retrying = reasoning retrying 2 "stale" in
  Alcotest.(check (option string)) "stale reasoning preserves the retry notice"
    (Some "retry 1/2 (125ms)") (buffer retrying).retry_notice;
  let resumed = thoughts retrying "masc.KEEPER_THINKING_SNAPSHOT" "snapshot" 3 "resumed" in
  Alcotest.(check (option string)) "accepted reasoning clears the retry notice"
    None (buffer resumed).retry_notice;
  let retry = apply next_response next_attempt in
  Alcotest.(check string) "retry retires a prelude even if that response sent no text"
    "" (buffer (delta retry 3 " late")).text;
  check_phase "replaying a prelude cannot reopen a stopped response"
    Phase_awaiting_turn (content (start (stop next_response 3) 3) ~scope:3 ~block:9 "text" "observed");
  (* Starts, stops and thinking always name their response; a frame
     without one is refused, never applied as a response nobody owns. *)
  List.iter (fun (label, frame) ->
      Alcotest.(check bool) label true
        (Result.is_error (Wire_chat_stream.decode_chat_stream_chunk (Yojson.Safe.from_string frame))))
    [ "a negative generation is refused",
      {|{"type":"CUSTOM","name":"masc.KEEPER_STREAM_MESSAGE_START","value":{"content_generation":-1,"stream_scope":9},"metadata":{"masc":{}}}|}
    ; "a prelude without a generation is refused",
      {|{"type":"CUSTOM","name":"masc.KEEPER_STREAM_MESSAGE_START","value":{"stream_scope":9},"metadata":{"masc":{}}}|}
    ; "a stop without a response is refused",
      {|{"type":"CUSTOM","name":"masc.KEEPER_STREAM_MESSAGE_STOP","value":null,"metadata":{"masc":{}}}|}
    ; "a thinking snapshot without a response is refused",
      {|{"type":"CUSTOM","name":"masc.KEEPER_THINKING_SNAPSHOT","value":{"index":0,"snapshot":"more"},"metadata":{"masc":{}}}|}
    ; "a thinking delta without a response is refused",
      {|{"type":"thinking_delta","delta":"more"}|} ];
  check_phase "a newer response prelude retires the earlier tool before any content"
    Phase_awaiting_turn next_response;
  check_phase "the first content sets activity after the new response prelude"
    Phase_thinking (content next_response ~scope:3 ~block:1 "thinking" "observed");
  check_phase "fresh content can follow an unadmitted tool in the next response"
    Phase_thinking (content args_ended ~scope:3 ~block:1 "thinking" "observed");
  let next_tool = apply_json args_ended
      {|{"type":"TOOL_CALL_START","toolCallName":"Write","metadata":{"masc":{"toolStreamScope":3,"toolCallBlockIndex":1}}}|} in
  check_phase "a tool-only response also retires the earlier unadmitted tool"
    Phase_awaiting_turn
    (custom next_tool "masc.KEEPER_TOOL_RESULT_READY"
       {|{"toolStreamScope":3,"toolCallBlockIndex":1,"executionId":"exec-write"}|});
  let settled = custom args_ended "masc.KEEPER_TOOL_RESULT_READY"
      {|{"toolStreamScope":2,"toolCallBlockIndex":2,"executionId":"exec-read"}|} in
  check_phase "the matching tool result clears the tool activity" Phase_awaiting_turn settled;
  let quarantined = custom tool "masc.KEEPER_STREAM_PROTOCOL_ERROR"
      {|{"kind":"sse_stream_incomplete","quarantined_occurrence":{"toolStreamScope":2,"toolCallBlockIndex":2}}|} in
  check_phase "a quarantined tool occurrence is no longer pending" Phase_awaiting_turn quarantined;
  let retry =
    apply args_ended
      (Wire_chat_stream.Chunk_runtime_attempt_started
         { operation_id = None; runtime_id = None; attempt_index = None })
  in
  check_phase "retry retires pending tools from the previous attempt" Phase_awaiting_turn retry

let test_active_turn_preview_visibility_and_queued_followup () =
  let keeper = "e-masc-the-leader" in
  let hist_page : Wire_chat_history.chat_history_page =
    {
      messages =
        [
          {
            id = "hist-1";
            role = Wire_chat_history.Role_assistant;
            content = "Previous turn summary";
            ts_unix = 1795498418.0;
            turn_ref = Some "trace-1#15204";
            model_used = None;
            tool_call_id = None;
            tool_call_name = None;
            execution_id = None;
            provenance = None;
            failure_kind = None;
            thinking = None;
            retained_images = [];
            tool_meta = None;
            trace_tools = [];
          };
        ];
      has_more = false;
      next_cursor = None;
    }
  in
  let active_preview_waiting : Wire_keeper_turns.turn_preview =
    {
      status_text =
        "ollama · waiting for provider response · last observed tool: Execute";
      activity = Wire_keeper_turns.Preview_waiting;
      text_tail = "";
      last_tool = Some "Execute";
      last_failure = None;
      updated_at_unix = 1795503086.0;
      revision = None;
      preparation = None;
      work_context = None;
      open_activities = None;
    }
  in
  let active_turn_no_tail : Wire_keeper_turns.active_turn =
    {
      lane = Wire_keeper_turns.Lane_proactive;
      turn_ref = Some "trace-1#15206";
      started_at_unix = 1795503055.0;
      interrupt_token = "itok-auto-15206";
      preview_observed_through = None;
      preview = Some active_preview_waiting;
    }
  in
  let turn_row_of turn : Wire_keeper_turns.keeper_turn_row =
    {
      keeper_name = keeper;
      chat_control_token = Some "ctrl-tok-1";
      state = Wire_keeper_turns.Turn_active turn;
    }
  in
  let m0 =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:36 () in
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper keeper
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
        |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper hist_page
        |> Fleet_turns.apply_turns ~observed_at:t0
             [ turn_row_of active_turn_no_tail ];
      drafts =
        base.drafts |> Drafts.set_active_keeper keeper |> Drafts.set_focus true;
    }
  in
  (* 1. Autonomous running turn without queued messages projects Phase_turn_running
     and Section_active_turn, without hijacking Esc away from Keepers Focus Mode back. *)
  let phase0 = Chat_live_phase.live_chat_phase ~model:m0 ~keeper in
  Alcotest.(check bool) "running autonomous turn reports Phase_turn_running" true
    (Chat_live_phase.equal_live_chat_phase phase0
       (Chat_live_phase.Phase_turn_running
          { turn = active_turn_no_tail; queued_count = 0 }));
  Alcotest.(check bool)
    "autonomous Phase_turn_running does not hijack Esc (is_phase_interruptible=false)"
    false
    (Chat_live_phase.is_phase_interruptible phase0);
  let m0_esc, cmds_m0_esc =
    Update.step ~now:t0
      { m0 with drafts = Drafts.set_focus false m0.drafts }
      (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc during autonomous turn exits Keepers Focus Mode cleanly"
    true
    (not m0_esc.nav.zoomed);
  Alcotest.(check bool) "Esc during autonomous turn emits 0 interrupt POSTs" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_m0_esc);
  (* 2. Submitting a follow-up while autonomous turn runs queues the message,
     requests fresh Get_keeper_turns on Accepted_queued, and keeps the running
     turn visible ahead of the queued message. *)
  let m1, _ =
    Update.execute_action ~now:t0
      { m0 with drafts = Drafts.insert_text "go on" m0.drafts }
      Keymap.Submit_followup
  in
  let m_sending_esc, sending_esc_cmds =
    Update.step ~now:t0
      { m1 with drafts = Drafts.set_focus false m1.drafts }
      (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc leaves zoomed chat before the follow-up is accepted" true
    (not m_sending_esc.nav.zoomed);
  Alcotest.(check bool) "Esc before acceptance sends no turn interrupt" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       sending_esc_cmds);
  let sending_maintenance =
    {
      m1 with
      drafts = Drafts.set_focus false m1.drafts;
      fleet =
        Fleet_turns.apply_turns ~observed_at:t0
          [ turn_row_of { active_turn_no_tail with lane = Wire_keeper_turns.Lane_maintenance } ]
          m1.fleet;
    }
  in
  let _, maintenance_cmds =
    Update.step ~now:t0 sending_maintenance (Msg.Key_event (char_key ~ctrl:true "x"))
  in
  Alcotest.(check bool) "a sending follow-up cannot make a maintenance turn interruptible"
    false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       maintenance_cmds);
  let tx_q =
    match Drafts.active_tx_for_keeper ~keeper m1.drafts with
    | Some tx -> tx
    | None -> Alcotest.fail "expected queued follow-up tx"
  in
  let m2, cmds_acc =
    Update.step ~now:t1 m1
      (Msg.Chat_stream_chunk
         {
           epoch = m1.epoch;
           keeper;
           request_id = tx_q.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = tx_q.request_id;
                 queued_count = 1;
                 state = Keeper_chat_operation.State_name.Queued;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  Alcotest.(check bool) "Accepted_queued refreshes Get_keeper_turns" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
         | _ -> false)
       cmds_acc);
  let phase2 = Chat_live_phase.live_chat_phase ~model:m2 ~keeper in
  Alcotest.(check bool)
    "queued follow-up behind active turn keeps Phase_turn_running with queued_count=1"
    true
    (Chat_live_phase.equal_live_chat_phase phase2
       (Chat_live_phase.Phase_turn_running
          { turn = active_turn_no_tail; queued_count = 1 }));
  (* Esc while queued behind an autonomous turn still exits Focus Mode cleanly. *)
  let m2_esc, cmds_m2_esc =
    Update.step ~now:t1
      { m2 with drafts = Drafts.set_focus false m2.drafts }
      (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc while queued behind active turn exits Keepers Focus Mode"
    true
    (not m2_esc.nav.zoomed);
  Alcotest.(check bool) "Esc while queued behind active turn emits 0 interrupts"
    false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_m2_esc);
  Alcotest.(check bool) "Esc preserves the queued follow-up" true
    (match Drafts.active_tx_for_keeper ~keeper m2_esc.drafts with
    | Some tx -> Drafts.equal_tx_state tx.state Drafts.Queued
    | None -> false);
  (* 2c. An inactive stale stream (active = false) does not suppress Section_active_turn. *)
  let m2_stale_stream =
    let stale_buf : Fleet_state.chat_stream_buffer =
      {
        request_id = "old-req-0";
        operation_id = Some "old-req-0";
        execution_id = None;
        batch_bindings = [];
        turn_ref = None;
        run_started = true;
        interrupting = false;
        text = "Earlier unpersisted reply";
        text_ownership = Cut_reply.fresh_ownership;
        thinking = "";
        model_activity = Model_activity.idle;
        tools = [];
        active_runtime_id = None;
        attempt_index = None;
        retry_notice = None;
        checkpoint_notice = None;
        protocol_warning = None;
        active = false;
        ended = true;
        terminal_seen = true;
        tool_only_settled = false;
        last_error = None;
        from_observer = false;
        seen_positions = Fleet_state.Position_set.empty;
        attachments = [];
      }
    in
    {
      m2 with
      fleet =
        {
          m2.fleet with
          chat_streams =
            Fleet_state.String_map.add keeper stale_buf m2.fleet.chat_streams;
        };
    }
  in
  Alcotest.(check bool) "stale inactive stream does not hide Section_active_turn"
    true
    (List.exists
       (function
         | Chat_transcript.Section_active_turn _ -> true
         | Chat_transcript.Section_history _
         | Chat_transcript.Section_pending _
         | Chat_transcript.Section_stream _ ->
             false)
       (Chat_transcript.project_transcript ~model:m2_stale_stream ~keeper));
  (* 4. Ctrl+X interrupts the running autonomous turn without corrupting the
     queued follow-up tx, enters Phase_interrupting, and deduplicates repeats. *)
  let m_unfocused = { m2 with drafts = Drafts.set_focus false m2.drafts } in
  let m_int, cmds_int =
    Update.step ~now:t1 m_unfocused (Msg.Key_event (char_key ~ctrl:true "x"))
  in
  Alcotest.(check bool) "Ctrl+X interrupts running turn by interrupt_token" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_keeper_turn_interrupt
                   { keeper = k; target = `Turn_token "itok-auto-15206"; expected_control_token = None };
               _;
             }
           when String.equal k keeper ->
             true
         | _ -> false)
       cmds_int);
  Alcotest.(check bool) "Ctrl+X transitions observed turn into Phase_interrupting"
    true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m_int ~keeper)
       Chat_live_phase.Phase_interrupting);
  Alcotest.(check bool) "Ctrl+X keeps queued follow-up tx intact in Queued" true
    (match Drafts.active_tx_for_keeper ~keeper m_int.drafts with
    | Some { state = Drafts.Queued; _ } -> true
    | Some _ | None -> false);
  let _, cmds_int_dup =
    Update.step ~now:t1 m_int (Msg.Key_event (char_key ~ctrl:true "x"))
  in
  Alcotest.(check bool) "Repeated Ctrl+X while interrupting emits 0 duplicate POSTs"
    false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_int_dup);
  (* 4b. Maintenance turns cannot be interrupted via Ctrl+X. *)
  let maint_turn =
    { active_turn_no_tail with lane = Wire_keeper_turns.Lane_maintenance }
  in
  let m_maint =
    {
      m_unfocused with
      fleet =
        Fleet_turns.apply_turns ~observed_at:t1 [ turn_row_of maint_turn ]
          m_unfocused.fleet;
    }
  in
  let _, cmds_maint =
    Update.step ~now:t1 m_maint (Msg.Key_event (char_key ~ctrl:true "x"))
  in
  Alcotest.(check bool) "Ctrl+X refuses to interrupt Lane_maintenance" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_maint);
  (* 5. Roster refresh (apply_keepers with active_turn = None) preserves overlaid
     active_turn from fleet.turns and reflects it in the counts. *)
  let roster_row : Wire_keepers_roster.keeper_summary =
    {
      name = keeper;
      group = Some "core";
      company = "core";
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "ollama";
      model_id = Some "deepseek";
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.unreported;
      last_turn_at_unix = None;
      active_turn = None;
    }
  in
  let fleet_after_roster =
    Fleet_roster.apply_keepers ~observed_at:t1 [ roster_row ] m0.fleet
  in
  let refreshed_k =
    match Fleet_state.find_keeper ~name:keeper fleet_after_roster with
    | Some k -> k
    | None -> Alcotest.fail "keeper missing after apply_keepers"
  in
  Alcotest.(check bool) "apply_keepers overlays active_turn from fleet.turns"
    true
    (Option.is_some refreshed_k.active_turn);
  let hc = Fleet_roster.fleet_health_counts [ refreshed_k ] in
  Alcotest.(check int) "fleet_health_counts counts healthy+active_turn as working"
    1 hc.working;
  (* 6. Keeper_turn_changed SSE during Keepers Focus Mode refreshes only for the viewed
     keeper (ignoring preview_only churn from unrelated keepers). *)
  let m_work_dive = m0 in
  let _, cmds_sse_same =
    Update.step ~now:t1 m_work_dive
      (Msg.Sse_event
         {
           epoch = m_work_dive.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = None;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Keeper_turn_changed
                        { keeper; preview_only = true });
               };
         })
  in
  Alcotest.(check bool)
    "Keeper_turn_changed refreshes Get_keeper_turns for viewed keeper in Keepers Focus Mode"
    true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
         | _ -> false)
       cmds_sse_same);
  let _, cmds_sse_other =
    Update.step ~now:t1 m_work_dive
      (Msg.Sse_event
         {
           epoch = m_work_dive.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = None;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Keeper_turn_changed
                        { keeper = "unrelated-keeper"; preview_only = true });
               };
         })
  in
  Alcotest.(check bool)
    "Keeper_turn_changed ignores unrelated keeper preview churn in Keepers Focus Mode"
    false
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
         | _ -> false)
       cmds_sse_other);
  let m_queue =
    { m0 with
      drafts = Drafts.set_active_keeper keeper m0.drafts;
      nav =
        { m0.nav with
          workspace = Nav.Knowledge;
          inspector = None;
          overlay = Some (Nav.Queue_context Nav.Drawer_queue);
        };
    }
  in
  let queue_event event =
    let _, cmds =
      Update.step ~now:t1 m_queue
        (Msg.Sse_event
           {
             epoch = m_queue.epoch;
             event =
               Msg.Sse_observer_delivery
                 { cursor = None; decoded = Wire_observer.Event event };
           })
    in
    cmds
  in
  let queue_fetches_turns keeper =
    queue_event (Wire_observer.Keeper_turn_changed { keeper; preview_only = true })
    |> List.exists (function
         | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
         | _ -> false)
  in
  Alcotest.(check bool) "queue refreshes the selected Keeper outside Fleet"
    true (queue_fetches_turns keeper);
  Alcotest.(check bool) "queue ignores unrelated Keeper previews"
    false (queue_fetches_turns "unrelated-keeper");
  Alcotest.(check bool) "queue refreshes Task and Goal observations outside Work"
    true
    (queue_event
       (Wire_observer.Dataset_changed { dataset = `Backlog; keeper = None })
     |> List.exists (function
          | Cmd.Http_get { req = Cmd.Get_planning; _ } -> true
          | _ -> false));
  (* 8. Submitting while busy preserves a prior unpersisted stream buffer (tools/text)
     instead of wiping it with start_chat_stream. *)
  let prior_tool_buf : Fleet_state.chat_stream_buffer =
    {
      request_id = "prior-req";
      operation_id = Some "prior-req";
      execution_id = None;
      batch_bindings = [];
      turn_ref = None;
      run_started = true;
      interrupting = false;
      text = "Prior streamed answer";
      text_ownership = Cut_reply.fresh_ownership;
      thinking = "";
      model_activity = Model_activity.idle;
      tools =
        [
          {
            tool_use_id = "tu-1";
            provider_tool_call_id = None;
            stream_scope = None;
            tool_name = "Read";
            execution_id = None;
            args_preview = Some "README.md";
            progress_label = None;
            tool_state = Tool_settled;
            suspended_state = None;
            ok = Some true;
            output_preview = None;
          };
        ];
      active_runtime_id = None;
      attempt_index = None;
      retry_notice = None;
      checkpoint_notice = None;
      protocol_warning = None;
      active = false;
      ended = true;
      terminal_seen = true;
      tool_only_settled = false;
      last_error = None;
      from_observer = false;
      seen_positions = Fleet_state.Position_set.empty;
      attachments = [];
    }
  in
  let m0_with_prior =
    {
      m0 with
      fleet =
        {
          m0.fleet with
          chat_streams =
            Fleet_state.String_map.add keeper prior_tool_buf m0.fleet.chat_streams;
        };
      drafts = Drafts.insert_text "go on" m0.drafts;
    }
  in
  let m_busy_sent, _ =
    Update.execute_action ~now:t1 m0_with_prior Keymap.Submit_followup
  in
  let kept_buf = Fleet_state.String_map.find keeper m_busy_sent.fleet.chat_streams in
  Alcotest.(check string)
    "submitting while busy preserves prior stream buffer request_id"
    "prior-req" kept_buf.request_id;
  Alcotest.(check int)
    "submitting while busy preserves prior stream tool cards"
    1 (List.length kept_buf.tools);
  (* Completed tools leave the active stream waiting for the response. *)
  let tool_done_active : Fleet_state.chat_stream_buffer =
    {
      prior_tool_buf with
      text = "";
      active = true;
      ended = false;
      terminal_seen = false;
    }
  in
  let m_stream_wait =
    {
      m0 with
      fleet =
        {
          m0.fleet with
          turns = Observed.known ~observed_at:t1 [];
          chat_streams =
            Fleet_state.String_map.add keeper tool_done_active
              m0.fleet.chat_streams;
        };
    }
  in
  Alcotest.(check bool) "active stream with settled tools awaits the response"
    true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m_stream_wait ~keeper)
       Chat_live_phase.Phase_awaiting_turn);
  (* 10. Accepted_running emits Get_keeper_turns for live preview during wait. *)
  let _, cmds_acc_run =
    Update.step ~now:t1 m1
      (Msg.Chat_stream_chunk
         {
           epoch = m1.epoch;
           keeper;
           request_id = tx_q.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = tx_q.request_id;
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Running;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  Alcotest.(check bool) "Accepted_running refreshes Get_keeper_turns" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
         | _ -> false)
       cmds_acc_run);
  let m_orphan_modal =
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.Inline_action Nav.Board_new_post);
        };
      inline_modal = None;
    }
  in
  let m_escaped, _ =
    Update.step ~now:t1 m_orphan_modal (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc closes orphaned Inline_action overlay" true
    (Option.is_none m_escaped.nav.overlay)

let test_turn_preview_updates_keep_owner_and_skip_fleet_reads () =
  let keeper = "alpha" in
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let base =
    { base with nav = { base.nav with workspace = Nav.Keepers };
      freshness =
        { base.freshness with observer = Health.Live { last_event_ns = t0; revision = 1 };
                              last_wall_unix = 100.0 };
      server_identity =
        { base.server_identity with observer_instance_id = Some "before-restart" } }
  in
  let frame model json =
    let delivery =
      Wire_observer.decode_frame
        { id = None; data = Yojson.Safe.to_string json }
    in
    Update.step ~now:t1 model
      (Msg.Sse_event
         { epoch = model.epoch; event = Msg.Sse_observer_delivery delivery })
  in
  let preview revision text : Wire_keeper_turns.turn_preview =
    { status_text = "streaming"; activity = Preview_streaming; text_tail = text;
      last_tool = None; last_failure = None; updated_at_unix = 100.0; revision = Some revision;
      preparation = None; work_context = None; open_activities = None }
  in
  let row ~keeper_name ~token ~ref_id ~revision ~text : Wire_keeper_turns.keeper_turn_row =
    { keeper_name; chat_control_token = Some (keeper_name ^ "-control");
      state =
        Turn_active
          { lane = Lane_proactive; turn_ref = Some ref_id; started_at_unix = 90.0;
            interrupt_token = token;
            preview_observed_through = Some revision;
            preview = Some (preview revision text) } }
  in
  let missing_preview (turn_row : Wire_keeper_turns.keeper_turn_row) revision =
    match turn_row.state with
    | Turn_active turn ->
        { turn_row with
          state = Turn_active { turn with preview = None;
                                 preview_observed_through = Some revision } }
    | Turn_idle | Turn_unavailable _ -> Alcotest.fail "expected an active turn fixture"
  in
  let send_preview model ~owner_key ~revision ~text =
    frame model
      (`Assoc [
         "type", `String "keeper_turn_preview_changed";
         "name", `String keeper;
         "observation", `Assoc [
           "owner_key", `String owner_key;
           "preview", `Assoc [
             "status_text", `String "streaming"; "activity", `String "streaming";
             "text_tail", `String text; "last_tool", `Null;
             "updated_at_unix", `Float 100.0; "revision", `Int revision;
             "preparation", `Null
           ]
         ]
      ])
  in
  let update model ~token ~revision ~text =
    let owner_key = Digest.BLAKE256.(to_hex (string token)) in
    send_preview model ~owner_key ~revision ~text
  in
  let reply_step model rows =
    Update.step ~now:t2 model
      (Msg.Http_reply { epoch = model.epoch; reply = turns_reply ~started_at:t2 (Ok rows) })
  in
  let reply model rows = fst (reply_step model rows) in
  let active model name = Fleet_state.active_turn_for ~keeper:name model.Model.fleet in
  let presenting model name =
    Option.bind (active model name)
      (fun turn -> Chat_live_phase.live_turn_elapsed ~model ~keeper:name turn)
    |> Option.is_some
  in
  let check_preview label expected model name =
    Alcotest.(check (option string)) label expected
      (Option.bind (active model name)
         (fun turn -> Option.map (fun p -> p.Wire_keeper_turns.text_tail) turn.preview))
  in
  let has_fleet_read cmds =
    List.exists
      (function Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true | _ -> false)
      cmds
  in
  let a = row ~keeper_name:keeper ~token:"first-owner" ~ref_id:"trace#1"
      ~revision:8 ~text:"earlier response" in
  let other = row ~keeper_name:"beta" ~token:"other-owner" ~ref_id:"trace#3"
      ~revision:2 ~text:"other keeper" in
  let pending, cmds =
    update base ~token:"first-owner" ~revision:9 ~text:"new response"
  in
  Alcotest.(check bool) "preview asks for no fleet read" false (has_fleet_read cmds);
  check_preview "preview cannot manufacture a running slot" None pending keeper;
  let running = reply pending [ a; other ] in
  check_preview "initial snapshot can join an earlier-arriving preview"
    (Some "new response") running keeper;
  let refresh model =
    frame model
      (`Assoc [ "type", `String "dashboard_observation_changed";
                "topic", `String "keeper_turns"; "scope", `String "workspace" ])
  in
  let rereading, reread_cmds = refresh running in
  Alcotest.(check bool) "the turn observation starts a reread" true (has_fleet_read reread_cmds);
  Alcotest.(check bool) "the reread retains the previous turn without fresh-read authority" true
    (match rereading.fleet.turns with
     | Observed.Value { freshness = Observed.Stale; reading = Observed.Reading _; _ } ->
         Option.is_none (Chat_live_phase.fresh_turn_state ~model:rereading ~keeper)
         && Option.is_some (active rereading keeper)
     | Observed.Value { freshness = Observed.Fresh; _ }
     | Observed.Value { freshness = Observed.Stale;
                        reading = (Observed.Idle | Observed.Read_failed _); _ }
     | Observed.Absent | Observed.Unreported
     | Observed.Loading _ | Observed.Failed _ -> false);
  let zoomed =
    { running with
      nav = { running.nav with zoomed = true };
      fleet = { running.fleet with selected_keeper = Some keeper } }
  in
  Alcotest.(check bool) "the read owner is the zoomed Keeper" true
    (Model.is_zoomed_active zoomed);
  let lifecycle model name typ =
    frame model (`Assoc [ "type", `String typ; "name", `String name ])
  in
  List.iter
    (fun notification ->
      let pending, request = lifecycle zoomed keeper "keeper_turn_changed" in
      Alcotest.(check bool) "the visible Keeper starts an authoritative read" true
        (has_fleet_read request);
      let invalidated, commands = lifecycle pending "beta" notification in
      Alcotest.(check bool) "the other Keeper invalidates and queues without overlap" true
        (not (has_fleet_read commands) && invalidated.fleet.turns_refresh_queued);
      let awaiting, followup = reply_step invalidated [ a; other ] in
      let read_count =
        followup
        |> List.filter (function Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
                              | _ -> false)
        |> List.length
      in
      Alcotest.(check int) "the invalidated answer dispatches exactly one follow-up" 1
        read_count;
      Alcotest.(check bool) "the older response cannot grant fresh authority" true
        (Option.is_none (Chat_live_phase.fresh_turn_state ~model:awaiting ~keeper));
      let recovered, extra = reply_step awaiting [ a; other ] in
      Alcotest.(check bool) "the follow-up restores visible Keeper authority" true
        (not (has_fleet_read extra)
         && Option.is_some (Chat_live_phase.fresh_turn_state ~model:recovered ~keeper)))
    [ "keeper_turn_changed"; "keeper_turn_preview_changed" ];
  let repeated, repeat_cmds = refresh rereading in
  Alcotest.(check bool) "repeated notices retain display and defer the next read" true
    (not (has_fleet_read repeat_cmds) && repeated.fleet.turns_background_refresh);
  let trace, trace_cmds =
    frame repeated
      (`Assoc [ "type", `String "dashboard_observation_changed";
                "topic", `String "keeper_runtime_trace"; "scope", `String "workspace" ])
  in
  Alcotest.(check bool) "trace refresh does not supersede the turn observation" true
    (trace.fleet.turns_background_refresh && trace.fleet.turns == repeated.fleet.turns
     && not (has_fleet_read trace_cmds));
  let first_answer, followup_cmds = reply_step repeated [ a; other ] in
  Alcotest.(check bool) "the older answer launches the deferred read" true
    (has_fleet_read followup_cmds && first_answer.fleet.turns_background_refresh
     && Option.is_none (Chat_live_phase.fresh_turn_state ~model:first_answer ~keeper));
  let beta_changed model =
    frame model (`Assoc [ "type", `String "keeper_turn_changed"; "name", `String "beta" ])
  in
  let initial, initial_cmds =
    refresh { pending with fleet = { pending.fleet with turns = Observed.absent } }
  in
  Alcotest.(check bool) "the first authorized read reserves the missing observation" true
    (has_fleet_read initial_cmds && Observed.is_loading initial.fleet.turns);
  let initial_changed, _ = beta_changed initial in
  let initial_old = reply initial_changed [ a; other ] in
  Alcotest.(check bool) "a lifecycle notice invalidates an outstanding initial read" true
    (Observed.is_stale initial_old.fleet.turns && not (presenting initial_old "beta"));
  let ending, ending_cmds = beta_changed repeated in
  Alcotest.(check bool) "lifecycle change defers another read and withdraws only that Keeper" true
    (not (has_fleet_read ending_cmds) && presenting ending keeper && not (presenting ending "beta")
     && match ending.fleet.turns with
     | Observed.Value { reading = Observed.Reading { invalidated = true; _ }; _ } -> true
     | Observed.Value
         { reading = (Observed.Reading { invalidated = false; _ }
                     | Observed.Idle | Observed.Read_failed _); _ }
     | Observed.Absent | Observed.Unreported
     | Observed.Loading _ | Observed.Failed _ -> false);
  let old_answer = reply ending [ a; other ] in
  Alcotest.(check bool) "an old answer revives neither the changed Keeper nor authority" true
    (presenting old_answer keeper && not (presenting old_answer "beta")
     && Option.is_none (Chat_live_phase.fresh_turn_state ~model:old_answer ~keeper));
  let fresh_answer, settled_cmds = reply_step old_answer [ a; other ] in
  Alcotest.(check bool) "the follow-up settles once and restores display and authority" true
    (not (has_fleet_read settled_cmds) && not (Observed.is_loading fresh_answer.fleet.turns)
     && presenting fresh_answer keeper && presenting fresh_answer "beta"
     && Option.is_some (Chat_live_phase.fresh_turn_state ~model:fresh_answer ~keeper));
  let during_followup, _ = beta_changed first_answer in
  let older_followup = reply during_followup [ a; other ] in
  Alcotest.(check bool) "notice during the queued read survives that read's old answer" true
    (presenting older_followup keeper && not (presenting older_followup "beta")
     && Option.is_none (Chat_live_phase.fresh_turn_state ~model:older_followup ~keeper));
  let hidden = { rereading with nav = { rereading.nav with workspace = Nav.Knowledge } } in
  let after_gap, hidden_gap_cmds = Update.step ~now:t2 hidden (Msg.Stream_gap 1) in
  Alcotest.(check bool) "a hidden stream gap clears continuity without requesting turns" true
    (not (has_fleet_read hidden_gap_cmds) && not after_gap.fleet.turns_background_refresh
     && not (presenting (reply after_gap [ a; other ]) keeper));
  let fail model =
    Update.step ~now:t2 model
      (Msg.Http_reply { epoch = model.Model.epoch; reply =
          turns_reply ~started_at:t2 (Error (Msg.Transport Health.Timeout)) })
  in
  let failed, _ = fail rereading in
  let retrying, retry_cmds = refresh failed in
  Alcotest.(check bool) "retry tracks its read without live display after a failure" true
    (has_fleet_read retry_cmds && not retrying.fleet.turns_background_refresh
     && match retrying.fleet.turns with
        | Observed.Value { reading = Observed.Reading _; _ } -> true
        | Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ }
        | Observed.Absent | Observed.Unreported
        | Observed.Loading _ | Observed.Failed _ -> false);
  let changed_during_retry, _ = beta_changed retrying in
  let old_retry = reply changed_during_retry [ a; other ] in
  Alcotest.(check bool) "a lifecycle notice invalidates an outstanding retry" true
    (Observed.is_stale old_retry.fleet.turns && not (presenting old_retry "beta"));
  let queued_after_failure, recovery_cmds = fail repeated in
  Alcotest.(check bool) "failure also dispatches the deferred read" true
    (has_fleet_read recovery_cmds);
  let changed_during_queued_read, _ = beta_changed queued_after_failure in
  let old_queued = reply changed_during_queued_read [ a; other ] in
  Alcotest.(check bool) "a read queued before failure still honors later lifecycle changes" true
    (Observed.is_stale old_queued.fleet.turns
     && not (presenting old_queued keeper) && not (presenting old_queued "beta"));
  Alcotest.(check bool) "a successful answer restores fresh-read authority" true
    (Option.is_some (Chat_live_phase.fresh_turn_state
        ~model:(reply retrying [ a; other ]) ~keeper));
  Alcotest.(check (option string)) "the preview preserves the authoritative turn reference"
    (Some "trace#1") (Option.bind (active running keeper) (fun turn -> turn.turn_ref));
  check_preview "other keeper keeps its own preview" (Some "other keeper") running "beta";
  check_preview "a missing preview observed earlier cannot erase the event"
    (Some "new response") (reply running [ missing_preview a 8; other ]) keeper;
  let withdrawn = reply running [ missing_preview a 10; other ] in
  check_preview "a newer missing preview withdraws the previous text" None withdrawn keeper;
  check_preview "a delayed response cannot bring back withdrawn text"
    None (reply withdrawn [ a; other ]) keeper;
  let running, malformed_cmds =
    send_preview running ~owner_key:"invalid" ~revision:9000 ~text:"malformed response"
  in
  Alcotest.(check bool) "malformed preview asks for no fleet read" false
    (has_fleet_read malformed_cmds);
  let next, cmds =
    update running ~token:"second-owner" ~revision:11 ~text:"second owner response"
  in
  Alcotest.(check bool) "new-owner preview leaves lifecycle reads to lifecycle events"
    false (has_fleet_read cmds);
  let delayed = reply next [ a; other ] in
  check_preview "delayed old-owner reply does not borrow or lose the owner's preview"
    (Some "new response") delayed keeper;
  let delayed, cmds =
    frame delayed
      (`Assoc [ "type", `String "keeper_turn_changed"; "name", `String keeper ])
  in
  Alcotest.(check bool) "owner change still requests the authoritative snapshot"
    true (has_fleet_read cmds);
  let gap, gap_cmds = Update.step ~now:t2 delayed (Msg.Stream_gap 1) in
  Alcotest.(check bool) "a lost lifecycle event defers to the outstanding snapshot"
    false (has_fleet_read gap_cmds);
  let before_resync, resync_cmds = reply_step gap [ a; other ] in
  Alcotest.(check bool) "the invalidated answer launches one fresh read" true
    (has_fleet_read resync_cmds && Observed.is_stale before_resync.fleet.turns
     && Option.is_none (Chat_live_phase.fresh_turn_state ~model:before_resync ~keeper));
  let resynced, resynced_cmds = reply_step before_resync [ a; other ] in
  Alcotest.(check bool) "the gap recovery restores fresh authority and settles" true
    (not (has_fleet_read resynced_cmds)
     && Option.is_some (Chat_live_phase.fresh_turn_state ~model:resynced ~keeper));
  let hidden = { delayed with nav = { delayed.nav with workspace = Nav.Knowledge } } in
  let _, hidden_gap_cmds = Update.step ~now:t2 hidden (Msg.Stream_gap 1) in
  Alcotest.(check bool) "the background fleet waits until its view is opened"
    false (has_fleet_read hidden_gap_cmds);
  let b = row ~keeper_name:keeper ~token:"second-owner" ~ref_id:"trace#2"
      ~revision:10 ~text:"earlier second response" in
  let next = reply delayed [ b; other ] in
  check_preview "malformed observation did not block the next owner's earlier preview"
    (Some "second owner response") next keeper;
  let stale_event, _ =
    update next ~token:"first-owner" ~revision:9 ~text:"late old event"
  in
  check_preview "late old-owner observation leaves current owner alone"
    (Some "second owner response") stale_event keeper;
  let idle = reply stale_event [ { b with state = Turn_idle }; other ] in
  check_preview "terminal snapshot withdraws the preview" None idle keeper;
  Alcotest.(check (option string)) "control token still comes from the snapshot"
    (Some "alpha-control") (Fleet_turns.chat_control_token_for ~keeper idle.fleet);
  let after_restart = row ~keeper_name:keeper ~token:"restarted-owner" ~ref_id:"trace#4"
      ~revision:1 ~text:"after restart" in
  let check_restart label message =
    let reset, _ = Update.step ~now:t2 idle message in
    let fresh, cmds =
      update (reply reset [ after_restart ]) ~token:"restarted-owner"
        ~revision:2 ~text:"new process preview"
    in
    Alcotest.(check bool) "new process preview still needs no fleet read" false
      (has_fleet_read cmds);
    check_preview label (Some "new process preview") fresh keeper
  in
  let reconnect ~handshake ~needs_cold_resync =
    Msg.Sse_event
      { epoch = idle.epoch;
        event = Msg.Sse_observer_handshake
          { handshake; identity = None; needs_cold_resync } }
  in
  check_restart "cold reconnect retires the old process revision"
    (reconnect ~handshake:{ instance_id = "after-restart"; replay = Reset Instance_changed }
       ~needs_cold_resync:true);
  check_restart "a fresh observer instance retires the old process revision"
    (reconnect ~handshake:{ instance_id = "after-restart"; replay = Fresh }
       ~needs_cold_resync:false);
  check_restart "a new server epoch retires the old process revision"
    (Msg.Server_start_result (Ok ()))

let test_interrupt_reply_and_stream_completion_are_request_scoped () =
  let keeper = "alpha-leader" in
  let m_chat_run, starting =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:36 () in
    let base =
      {
        base with
        fleet =
          base.fleet
          |> Fleet_roster.select_keeper keeper
          |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
        nav =
          {
            base.nav with
            workspace = Nav.Keepers;
            zoomed = true;
          };
        drafts =
          base.drafts |> Drafts.set_active_keeper keeper
          |> Drafts.insert_text "hello" |> Drafts.set_focus false;
      }
    in
    let m_sub, _ = Update.execute_action ~now:t0 base Keymap.Submit_steer in
    let tx_s =
      match Drafts.active_tx_for_keeper ~keeper m_sub.drafts with
      | Some tx -> tx
      | None -> Alcotest.fail "missing submitted tx"
    in
    Update.step ~now:t0 m_sub
      (Msg.Chat_stream_chunk
         {
           epoch = m_sub.epoch;
           keeper;
           request_id = tx_s.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = tx_s.request_id;
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Running;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  Alcotest.(check bool) "the accepted stream already requested the current turn"
    true (Cmd.reads Cmd.Get_keeper_turns starting);
  let m_esc_int, interrupt_cmds =
    Update.step ~now:t1 m_chat_run (Msg.Key_event (key Keymap.Input.Escape))
  in
  let target =
    match List.find_map
      (function
        | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt { target; _ }; _ } ->
            Some target
        | _ -> None)
      interrupt_cmds
    with
    | Some target -> target
    | None -> Alcotest.fail "expected an operation interrupt"
  in
  let stream model =
    Fleet_state.String_map.find keeper model.Model.fleet.chat_streams
  in
  let request_id = (stream m_esc_int).request_id in
  Alcotest.(check bool) "Esc targets this chat operation" true
    (match target with
    | `Operation_id id -> String.equal id request_id
    | `Turn_token _ -> false);
  Alcotest.(check bool) "Esc marks the operation as interrupting" true
    (stream m_esc_int).interrupting;
  let reply_to target result model =
    Update.step ~now:t2 model
      (Msg.Http_reply
         { epoch = model.Model.epoch; reply = Msg.Reply_turn_interrupt { keeper; target; result } })
  in
  let m_late_reply, _ =
    reply_to (`Operation_id "earlier-operation")
      (Error (Msg.Transport (Health.Other_io "connection closed"))) m_esc_int
  in
  Alcotest.(check bool) "an earlier POST error leaves this operation interrupting"
    true (stream m_late_reply).interrupting;
  let settling, _ =
    reply_to target (Ok (Wire_turn_interrupt.Not_signalled Skipped_settling))
      m_esc_int
  in
  Alcotest.(check bool) "the settling receipt releases the interrupt"
    false (stream settling).interrupting;
  Alcotest.(check bool) "a settling receipt preserves the accepted draft" true
    (match Drafts.active_tx_for_keeper ~keeper settling.drafts with
    | Some tx -> Drafts.equal_tx_state tx.state Drafts.Pending_processing
    | None -> false);
  let signalled, commands = reply_to target (Ok Wire_turn_interrupt.Signal_sent) m_esc_int in
  Alcotest.(check bool) "a signal preserves the open stream until a terminal observation" true
    ((stream signalled).interrupting && not (stream signalled).ended);
  Alcotest.(check bool) "a signal refreshes chat history" true
    (Cmd.reads (Cmd.recent_chat_history ~keeper) commands);
  Alcotest.(check bool) "a signal queues a turn refresh without overlapping the existing read"
    true (signalled.fleet.turns_refresh_queued && not (Cmd.reads Cmd.Get_keeper_turns commands));
  let m_idle, followup =
    Update.step ~now:t2 signalled
      (Msg.Http_reply
         {
           epoch = signalled.epoch;
           reply =
             turns_reply ~started_at:t0
               (Ok
                  [
                    {
                      keeper_name = keeper;
                      chat_control_token = None;
                      state = Wire_keeper_turns.Turn_idle;
                    };
                  ]);
         })
  in
  Alcotest.(check bool) "settling the original read issues the queued refresh"
    true (Cmd.reads Cmd.Get_keeper_turns followup && not m_idle.fleet.turns_refresh_queued);
  Alcotest.(check bool) "an idle Owner observation cannot close this chat stream"
    false (stream m_idle).ended;
  Alcotest.(check bool) "the draft awaits completion of its own stream" true
    (match Drafts.active_tx_for_keeper ~keeper m_idle.drafts with
    | Some tx -> Drafts.equal_tx_state tx.state Drafts.Interrupting
    | None -> false);
  let m_delta, _ =
    Update.step ~now:t2 m_idle
      (Msg.Chat_stream_chunk
         {
           epoch = m_idle.epoch;
           keeper;
           request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_text_delta
               {
                 operation_id = Some request_id;
                 delta = "response in transit";
                 owner = Wire_chat_journal.Server_text;
               };
         })
  in
  Alcotest.(check string) "the stream still admits this operation's in-flight data"
    "response in transit" (stream m_delta).text;
  let m_completed, completion_cmds =
    Update.step ~now:t2 m_delta
      (Msg.Chat_stream_done
         { epoch = m_delta.epoch; keeper; request_id; is_btw = false; result = Ok () })
  in
  Alcotest.(check bool) "the matching stream completion clears the interrupt"
    false (stream m_completed).interrupting;
  Alcotest.(check bool) "the matching stream completion reconciles the draft" true
    (match Drafts.active_tx_for_keeper ~keeper m_completed.drafts with
    | Some tx -> Drafts.equal_tx_state tx.state Drafts.Confirming_delivery
    | None -> false);
  Alcotest.(check bool) "the completion requests persisted chat history" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = name; _ }; _ } ->
             String.equal name keeper
         | _ -> false)
       completion_cmds);
  let escaped, cmds =
    Update.step ~now:t2 m_esc_int (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc already awaiting an interrupt leaves zoomed chat" true
    (not escaped.nav.zoomed);
  Alcotest.(check bool) "leaving an interrupting chat sends no second interrupt"
    false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds);
  let m_submitted, _ =
    Update.execute_action ~now:t2
      { m_esc_int with drafts = Drafts.insert_text "next request" m_esc_int.drafts }
      Keymap.Submit_followup
  in
  let new_request_id =
    match List.find_opt
      (fun (tx : Drafts.pending_message) -> not (String.equal tx.request_id request_id))
      (Drafts.pending_txs_for_keeper ~keeper m_submitted.drafts)
    with
    | Some tx -> tx.request_id
    | None -> Alcotest.fail "missing second request"
  in
  let m_second_running, _ =
    Update.step ~now:t2 m_submitted
      (Msg.Chat_stream_chunk
         {
           epoch = m_submitted.epoch;
           keeper;
           request_id = new_request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = new_request_id;
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Running;
                 interactive_outcome = None;
                 control_token = Some "newer-control";
               };
         })
  in
  let m_second_interrupt, second_cmds =
    Update.step ~now:t2 m_second_running (Msg.Key_event (char_key ~ctrl:true "x"))
  in
  Alcotest.(check bool) "the new local stream supplies the running phase"
    true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m_second_running ~keeper)
       Chat_live_phase.Phase_awaiting_turn);
  Alcotest.(check bool) "an earlier pending interruption cannot block the current target"
    true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_keeper_turn_interrupt { target = `Operation_id id; _ }; _ } ->
             String.equal id new_request_id
         | _ -> false)
       second_cmds);
  let m_after_old_receipt, _ =
    reply_to target (Ok (Wire_turn_interrupt.Not_signalled Skipped_not_current))
      m_second_interrupt
  in
  Alcotest.(check bool) "the older result leaves the new stream interrupting"
    true (stream m_after_old_receipt).interrupting;
  Alcotest.(check (option string)) "the older result cannot replace the new control token"
    (Some "newer-control")
    (Fleet_turns.chat_control_token_for ~keeper m_after_old_receipt.fleet)

(* --- The open work of a running turn names it
       (RFC turn-activity-is-open-work D4, D5) --- *)

let open_response channel since =
  Wire_keeper_turns.Open_response
    { channel; started_at_unix = since -. 1.0; since_unix = since }

;;

let open_tool ?tool_use_id ?cohort ?reach name stage since =
  Wire_keeper_turns.Open_tool
    { tool_use_id; name; stage; started_at_unix = since -. 2.0; since_unix = since; cohort
    ; reach }

;;

let preview_reporting ?(activity = Wire_keeper_turns.Preview_streaming) open_activities last_tool
    : Wire_keeper_turns.turn_preview =
  { status_text = ""; activity; text_tail = ""; last_tool; last_failure = None; updated_at_unix = 100.0;
    revision = Some 1; preparation = None; work_context = None; open_activities }

;;

let running_turn_with ?(activity = Wire_keeper_turns.Preview_streaming) activities last_tool
    : Wire_keeper_turns.active_turn =
  { lane = Wire_keeper_turns.Lane_proactive; turn_ref = None; started_at_unix = 90.0;
    interrupt_token = "tok-open-work";
    preview_observed_through = Some 1;
    preview = Some (preview_reporting ~activity activities last_tool) }

;;

let test_addon_wait_in_chat () =
  let open Wire_keeper_turns in
  let preview = preview_reporting ~activity:Preview_preparing None None in
  let turn = running_turn_with None None in
  let visible state =
    let preparation = Some { phase = Prep_addon_start_wait; state; started_at_unix = 90. } in
    let running = { turn with preview = Some { preview with preparation } } in
    Chat_live_phase.active_turn_short_activity running |> Say.resolve Say.Lang_ko
  in
  Alcotest.(check string) "open wait" "Add-on 시작 대기 중" (visible Prep_active);
  Alcotest.(check string) "ending the wait does not promise readiness"
    "Add-on 대기 종료" (visible Prep_prepared);
  Alcotest.(check string) "cancellation ends the active wait" "Add-on 대기 취소" (visible Prep_cancelled);
  Alcotest.(check string) "a rejected wait did not complete" "Add-on 대기 중단" (visible Prep_rejected)

let test_compact_chat_phase_preserves_wait_and_turn_freshness () =
  let keeper = "alpha" and request_id = "draining" in
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let snapshot state =
    let row : Wire_keeper_turns.keeper_turn_row = { keeper_name = keeper; chat_control_token = None; state } in
    Fleet_turns.apply_turns ~observed_at:t0 [row] base.fleet
  in
  let badge_matches m glyph tone =
    match snd (Chat_live_phase.live_chat_phase_badges ~model:m ~keeper) with
    | Some (observed_glyph, observed_tone, _) -> observed_glyph = glyph && observed_tone = tone
    | None -> false
  in
  let draining =
    snapshot Wire_keeper_turns.Turn_idle
    |> Fleet_chat_stream.start_chat_stream ~keeper ~request_id
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id (Wire_chat_stream.Chunk_run_started { operation_id = None })
  in
  let m = { base with fleet = draining } in
  Alcotest.(check bool) "a draining chat is awaiting its response" true
    (Chat_live_phase.equal_live_chat_phase (Chat_live_phase.live_chat_phase ~model:m ~keeper)
       Chat_live_phase.Phase_awaiting_turn);
  Alcotest.(check bool) "confirmed idle does not signal active work from the draining stream" true
    (badge_matches m Glyph.Live_idle Theme.Status_active);
  let prefill = open_response (Wire_keeper_turns.Channel_prefill { processed_tokens = 8; total_tokens = 16 }) 95.0 in
  let observed =
    { (running_turn_with ~activity:Wire_keeper_turns.Preview_waiting (Some [prefill]) None)
      with lane = Wire_keeper_turns.Lane_chat }
  in
  let with_stream turn =
    snapshot (Wire_keeper_turns.Turn_active turn)
    |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper ~operation_id:request_id ~position:None
         (Wire_chat_stream.Chunk_run_started { operation_id = Some request_id })
  in
  let fleet = with_stream observed in
  let preparing_model = { base with fleet } in
  Alcotest.(check bool) "the active stream still owns its waiting phase" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:preparing_model ~keeper)
       Chat_live_phase.Phase_awaiting_turn);
  Alcotest.(check bool) "live prefill supplies the status strip while the stream is waiting" true
    (match snd (Chat_live_phase.live_chat_phase_badges ~model:preparing_model ~keeper) with
     | Some (_, tone, _) -> tone = Theme.Status_ai
     | None -> false);
  Alcotest.(check bool) "a stale prefill cannot replace the stream wait" true
    (badge_matches { base with fleet = Fleet_transcript_view.mark_stale_all fleet } Glyph.Live_idle Theme.Status_active);
  let other_lane = with_stream { observed with lane = Wire_keeper_turns.Lane_proactive } in
  Alcotest.(check bool) "another lane cannot replace the chat stream wait" true
    (badge_matches { base with fleet = other_lane } Glyph.Live_idle Theme.Status_active);
  let turn = running_turn_with None None in
  let preview = preview_reporting None None in
  let rejected : Wire_keeper_turns.turn_preparation =
    { phase = Wire_keeper_turns.Prep_tools; state = Wire_keeper_turns.Prep_rejected; started_at_unix = 90.0 }
  in
  List.iter (fun preview ->
      let fleet = snapshot (Wire_keeper_turns.Turn_active { turn with preview = Some preview }) in
      Alcotest.(check bool) "the current owner reports a fresh attempt requiring attention" true
        (badge_matches { base with fleet } Glyph.Action_required Theme.Status_attention);
      let stale = { base with fleet = Fleet_transcript_view.mark_stale_all fleet } in
      Alcotest.(check bool) "a retained attempt has historical provenance" true
        (badge_matches stale Glyph.Live_idle Theme.Status_historical))
    [{ preview with activity = Wire_keeper_turns.Preview_failed }; { preview with preparation = Some rejected }]

let ko phrase = Say.resolve Say.Lang_ko phrase

let kind_name = function
  | Fleet_live_state.Open_tool_running -> "tool running"
  | Fleet_live_state.Open_tool_called -> "tool called"
  | Fleet_live_state.Open_prefill -> "prefill"
  | Fleet_live_state.Open_reasoning -> "reasoning"
  | Fleet_live_state.Open_answer -> "answer"
  | Fleet_live_state.Open_nothing_yet -> "nothing yet"
  | Fleet_live_state.Open_nothing -> "nothing"

let test_open_work_of_preview_names_what_is_open () =
  let prefill = Wire_keeper_turns.Channel_prefill { processed_tokens = 16; total_tokens = 26 } in
  let prefill_work =
    Fleet_live_state.open_work_of_preview
      (preview_reporting (Some [ open_response prefill 5.0 ]) None)
  in
  Alcotest.(check (option string)) "prefill is open work before output"
    (Some "prefill")
    (Option.map (fun (work : Fleet_live_state.open_work) -> kind_name work.kind) prefill_work);
  (match
     Fleet_live_state.open_work_of_preview
       (preview_reporting
          (Some [ open_response Wire_keeper_turns.Channel_none 5.0; open_tool "Execute" Wire_keeper_turns.Tool_executing 12.0 ])
          None)
   with
  | Some { kind; since_unix; _ } ->
      Alcotest.(check (pair string (option (float 0.0001))))
        "a tool outranks the response that asked for it, from when it began to run"
        ("tool running", Some 12.0) (kind_name kind, since_unix)
  | None -> Alcotest.fail "the server reported open work");
  let legacy activity =
    Fleet_live_state.open_work_of_preview
      (preview_reporting ~activity None (Some "Read"))
    |> Option.map (fun (work : Fleet_live_state.open_work) -> ko work.phrase)
  in
  Alcotest.(check (option string)) "a server that does not report the open work" None
    (legacy Wire_keeper_turns.Preview_tool_observed);
  let of_activity activity =
    Fleet_live_state.open_work_of_preview (preview_reporting ~activity (Some []) None)
    |> Option.map (fun (work : Fleet_live_state.open_work) -> ko work.phrase)
  in
  Alcotest.(check (option string)) "a failed attempt is not open work" None
    (of_activity Wire_keeper_turns.Preview_failed);
  Alcotest.(check (option string)) "a turn still preparing is not open work" None
    (of_activity Wire_keeper_turns.Preview_preparing);

;;

let test_wire_reads_the_open_work () =
  let owner_key = String.make 64 'a' in
  let decode open_json =
    Wire_keeper_turns.decode_turn_preview_update
      (`Assoc
         [ "owner_key", `String owner_key
         ; "preview",
             `Assoc
               [ "status_text", `String ""; "activity", `String "tool";
                 "text_tail", `String ""; "updated_at_unix", `Float 100.0;
                 "revision", `Int 3; "open_activities", open_json ]
         ])
  in
  let open_of (result : (Wire_keeper_turns.turn_preview_update, string) result) =
    match result with
    | Error detail -> Alcotest.fail detail
    | Ok update -> update.preview.open_activities
  in
  Alcotest.(check bool) "each open activity is read with its kind, stage and clocks" true
    (open_of
       (decode
          (`List
             [ `Assoc [ "kind", `String "response"; "channel", `String "thinking";
                        "started_at_unix", `Float 9.0; "since_unix", `Float 10.0 ];
               `Assoc [ "kind", `String "tool"; "tool_use_id", `String "toolu_a";
                        "name", `String "Execute"; "stage", `String "executing";
                        "started_at_unix", `Float 9.0; "since_unix", `Float 11.0 ] ]))
     = Some
         [ open_response Wire_keeper_turns.Channel_thinking 10.0;
           open_tool ~tool_use_id:"toolu_a" "Execute" Wire_keeper_turns.Tool_executing 11.0 ]);
  Alcotest.(check bool) "a call with no id reads as one with no id" true
    (open_of
       (decode
          (`List [ `Assoc [ "kind", `String "tool"; "tool_use_id", `Null; "name", `String "Read";
                            "stage", `String "requested"; "started_at_unix", `Float 6.0;
                            "since_unix", `Float 8.0 ] ]))
     = Some [ open_tool "Read" Wire_keeper_turns.Tool_requested 8.0 ]);
  Alcotest.(check bool) "a server that leaves the field out sent no open work" true
    (open_of
       (Wire_keeper_turns.decode_turn_preview_update
          (`Assoc
             [ "owner_key", `String owner_key;
               "preview",
                 `Assoc [ "status_text", `String ""; "activity", `String "waiting";
                          "text_tail", `String ""; "updated_at_unix", `Float 100.0;
                          "revision", `Int 3 ] ]))
     = None);
  (match decode (`List [ `Assoc [ "kind", `String "guess"; "started_at_unix", `Float 1.0; "since_unix", `Float 1.0 ] ]) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown kind of open work was accepted");
  (match decode (`List [ `Assoc [ "kind", `String "tool"; "tool_use_id", `Null; "name", `String "Read"; "stage", `String "finished"; "started_at_unix", `Float 1.0; "since_unix", `Float 1.0 ] ]) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown tool stage was accepted");
  (* RFC open-tool-carries-cohort-and-reach. *)
  let tool_with extra =
    `List
      [ `Assoc
          ([ "kind", `String "tool"; "tool_use_id", `String "toolu_b"; "name", `String "WebFetch";
             "stage", `String "executing"; "started_at_unix", `Float 9.0;
             "since_unix", `Float 11.0 ]
           @ extra) ]
  in
  let batch = { Wire_keeper_turns.batch_index = 2; batch_size = 3; concurrent = true } in
  Alcotest.(check bool) "a call is read with its batch and where it reaches" true
    (open_of
       (decode
          (tool_with
             [ "cohort",
               `Assoc [ "batch_index", `Int 2; "batch_size", `Int 3; "concurrent", `Bool true ];
               "reach", `String "network" ]))
     = Some
         [ open_tool ~tool_use_id:"toolu_b" ~cohort:batch ~reach:Wire_keeper_turns.Reach_network
             "WebFetch" Wire_keeper_turns.Tool_executing 11.0 ]);
  Alcotest.(check bool) "null batch and reach read as not known" true
    (open_of (decode (tool_with [ "cohort", `Null; "reach", `Null ]))
     = Some [ open_tool ~tool_use_id:"toolu_b" "WebFetch" Wire_keeper_turns.Tool_executing 11.0 ]);
  (match decode (tool_with [ "reach", `String "elsewhere" ]) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown reach was accepted");
  let with_one activity = preview_reporting (Some [ activity ]) None in
  Alcotest.(check bool) "a preview whose call learned its reach is a new preview" false
    (Wire_keeper_turns.equal_turn_preview
       (with_one (open_tool "WebFetch" Wire_keeper_turns.Tool_executing 4.0))
       (with_one (open_tool ~reach:Wire_keeper_turns.Reach_network "WebFetch" Wire_keeper_turns.Tool_executing 4.0)));
  (* Calls planned to run at once are one piece, in the server's order; a
     lone call and the model's answer stay single. *)
  let a = open_tool ~tool_use_id:"a" ~cohort:batch "Execute" Wire_keeper_turns.Tool_executing 4.0 in
  let b = open_tool ~tool_use_id:"b" ~cohort:batch "WebFetch" Wire_keeper_turns.Tool_executing 4.0 in
  let lone =
    open_tool ~tool_use_id:"c" ~cohort:{ batch with batch_index = 3; batch_size = 1 } "Read"
      Wire_keeper_turns.Tool_executing 4.0
  in
  let thinking = open_response Wire_keeper_turns.Channel_thinking 3.0 in
  let shape activities =
    List.map
      (function
        | Chat_tool_groups.Progress_single _ -> "single"
        | Chat_tool_groups.Progress_batch { size; members } ->
            Printf.sprintf "batch %d of %d" (List.length members) size)
      (Chat_tool_groups.progress_pieces activities)
  in
  Alcotest.(check (list string)) "a batch gathers its calls" [ "single"; "batch 2 of 3"; "single" ]
    (shape [ thinking; a; lone; b ]);
  let beside stage =
    open_tool ~tool_use_id:"d" ~cohort:{ batch with batch_index = 0; batch_size = 1 } "Grep" stage 4.0
  in
  Alcotest.(check (list string)) "calls no batch planned are one piece while they run"
    [ "batch 2 of 2" ] (shape [ lone; beside Wire_keeper_turns.Tool_executing ]);
  Alcotest.(check (list string)) "a call that has not started runs beside nothing"
    [ "single"; "single" ] (shape [ lone; beside Wire_keeper_turns.Tool_requested ]);
  let with_open activities = preview_reporting (Some activities) None in
  Alcotest.(check bool) "two previews with different open work are different" false
    (Wire_keeper_turns.equal_turn_preview (with_open []) (with_open [ open_tool "Read" Wire_keeper_turns.Tool_executing 4.0 ]));
  Alcotest.(check bool) "and the same open work is the same preview" true
    (Wire_keeper_turns.equal_turn_preview (with_open [ open_tool "Read" Wire_keeper_turns.Tool_executing 4.0 ])
       (with_open [ open_tool "Read" Wire_keeper_turns.Tool_executing 4.0 ]))

let suites =
  [ ( "turn_preview"
    , [ Alcotest.test_case
            "Active turn preview visibility, queued follow-up separation, interrupt & Dive SSE refresh"
            `Quick test_active_turn_preview_visibility_and_queued_followup
      ; Alcotest.test_case "live chat activity follows content and tool receipts"
            `Quick test_live_chat_activity_uses_open_content_and_tool_receipts
      ; Alcotest.test_case "interrupt receipts and completion follow their own request"
            `Quick test_interrupt_reply_and_stream_completion_are_request_scoped
      ; Alcotest.test_case "preview events update only the observed turn owner without a fleet read"
            `Quick test_turn_preview_updates_keep_owner_and_skip_fleet_reads
      ; Alcotest.test_case "the open work of a preview names what the turn is doing"
            `Quick test_open_work_of_preview_names_what_is_open
      ; Alcotest.test_case "chat distinguishes Add-on waiting from readiness"
            `Quick test_addon_wait_in_chat
      ; Alcotest.test_case "compact chat phase preserves waiting and observation freshness"
            `Quick test_compact_chat_phase_preserves_wait_and_turn_freshness
      ; Alcotest.test_case "the turns wire reads the open work, and misses it from an older server"
            `Quick test_wire_reads_the_open_work
      ] )
  ]
