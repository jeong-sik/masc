open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* A response to an operation that already settled has a head with the end
   state, then the replay, then the run's end from the record
   (RFC-agui-1-0-conformance D2). The head does not end the stream: the
   replayed text and the run's end, a failure's message included, still
   reach the buffer. *)
let test_settled_head_keeps_the_stream_open_until_the_run_end () =
  let accepted state =
    Wire_chat_stream.Chunk_accepted
      {
        operation_id = "op-s";
        queued_count = 0;
        state;
        interactive_outcome = None;
        control_token = None;
      }
  in
  let apply chunk fleet =
    Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha" ~request_id:"req-s" chunk fleet
  in
  let buffer (fleet : Fleet_state.t) = Fleet_state.String_map.find "alpha" fleet.chat_streams in
  let fresh =
    Fleet_chat_stream.start_chat_stream ~keeper:"alpha" ~request_id:"req-s"
      (Model.initial ~auth_session:Rbac.admin_session ()).fleet
  in
  let after_head = apply (accepted Keeper_chat_operation.State_name.Succeeded) fresh in
  Alcotest.(check bool) "the head does not end the stream" false (buffer after_head).ended;
  let replayed =
    apply
      (Wire_chat_stream.Chunk_text_delta
         { operation_id = Some "op-s"; delta = "Build passed."; owner = Wire_chat_journal.Server_text })
      after_head
  in
  Alcotest.(check string) "the replayed text" "Build passed." (buffer replayed).text;
  let finished =
    apply (Wire_chat_stream.Chunk_turn_done { operation_id = Some "op-s"; turn_ref = None; reply = None }) replayed
  in
  Alcotest.(check bool) "the run's end ends the stream" true
    ((buffer finished).ended && (buffer finished).terminal_seen);
  let failed =
    fresh
    |> apply (accepted Keeper_chat_operation.State_name.Failed)
    |> apply
         (Wire_chat_stream.Chunk_error
            {
              operation_id = Some "op-s";
              code = Some "Turn_exception";
              message = "The operation could not complete.";
            })
  in
  Alcotest.(check (option string)) "the failure's message"
    (Some "The operation could not complete.") (buffer failed).last_error

let test_a_replaced_response_cannot_name_the_operation () =
  let apply chunk fleet =
    Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha" ~request_id:"req-r" chunk fleet
  in
  let buffer (fleet : Fleet_state.t) = Fleet_state.String_map.find "alpha" fleet.chat_streams in
  let text ~operation_id ~stream_scope delta =
    let owner = Wire_chat_journal.Observed_response { content_generation = 1; stream_scope } in
    Wire_chat_stream.Chunk_text_delta { operation_id; delta; owner }
  in
  let delayed =
    let operation_id = Some "op-old" in
    let owner : Wire_chat_journal.response_owner = { content_generation = 1; stream_scope = 1 } in
    [ "text", text ~operation_id ~stream_scope:1 "The first answer."
    ; "thinking", Wire_chat_stream.Chunk_thinking_delta { operation_id; owner; delta = "old" }
    ; "snapshot", Wire_chat_stream.Chunk_thinking_snapshot { operation_id; owner; snapshot = "old" }
    ; "tool", Wire_chat_stream.Chunk_tool_start
        { operation_id; tool_use_id = "call-old"; provider_tool_call_id = None;
          stream_scope = Some 1; tool_name = "Read"; args_preview = None }
    ]
  in
  let deliver_delayed fleet =
    List.fold_left
      (fun fleet (kind, chunk) ->
        let next = apply chunk fleet in
        Alcotest.(check (option string)) ("late " ^ kind ^ " keeps the operation")
          (buffer fleet).operation_id (buffer next).operation_id;
        next)
      fleet delayed
  in
  let unnamed =
    Fleet_chat_stream.start_chat_stream ~keeper:"alpha" ~request_id:"req-r"
      (Model.initial ~auth_session:Rbac.admin_session ()).fleet
    |> apply (Wire_chat_stream.Chunk_run_started { operation_id = None })
    |> apply
         (Wire_chat_stream.Chunk_model_response_start
            { operation_id = None; content_generation = 1; stream_scope = 2 })
    |> apply (text ~operation_id:None ~stream_scope:2 "The second")
    |> deliver_delayed
  in
  let operation_id = Some "op-live" in
  let live =
    unnamed
    |> apply (text ~operation_id ~stream_scope:2 " answer.")
    |> deliver_delayed
    |> apply (Wire_chat_stream.Chunk_continuation_checkpoint
                { operation_id; request_id = Some "req-r"; message = "Continuing" })
    |> buffer
  in
  Alcotest.(check (option string)) "current text names the operation" operation_id live.operation_id;
  Alcotest.(check string) "only current text appears" "The second answer." live.text;
  Alcotest.(check string) "no old thinking" "" live.thinking;
  Alcotest.(check bool) "no old tool" true (List.is_empty live.tools);
  Alcotest.(check (option string)) "the current operation's checkpoint reaches the request"
    (Some "Continuing") live.checkpoint_notice

(* 8. Verifier regressions: P1-3 asks scope, P1-4 tx guards & /btw EOF,
      P1-5 routes & goal confirmation dive, P1-6 overlay keys & blocking gates,
      P2-1 config target isolation & bool toggle, P2-2 mixed-tab selection *)
(* RUN_FINISHED with outcome cancelled: the queued operation never ran. The
   stream ends with no reply and no error, the history read settles the
   request, and a /btw waiting on it fails with the cancel reason. *)
let test_cancelled_run_settles_without_an_error () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m_hist, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  let m_hist, _ =
    Update.step ~now:t0 m_hist
      (Msg.Http_reply
         {
           epoch = m_hist.epoch;
           reply =
             Msg.Reply_chat_history
               {
                 keeper = "alpha";
                 result = Ok { messages = []; has_more = false; next_cursor = None };
               };
         })
  in
  let m_sent =
    { m_hist with drafts = Drafts.insert_text "later" m_hist.drafts }
  in
  let m_sent, _ = Update.execute_action ~now:t0 m_sent Keymap.Submit_followup in
  let request_id =
    match Drafts.active_tx_for_keeper ~keeper:"alpha" m_sent.drafts with
    | Some tx -> tx.request_id
    | None -> Alcotest.fail "missing tx"
  in
  let chunk m ~request_id ~is_btw chunk =
    Update.step ~now:t1 m
      (Msg.Chat_stream_chunk
         { epoch = m.Model.epoch; keeper = "alpha"; request_id; is_btw; position = None; chunk })
  in
  let m_queued, _ =
    chunk m_sent ~request_id ~is_btw:false
      (Wire_chat_stream.Chunk_accepted
         {
           operation_id = "op-q";
           queued_count = 1;
           state = Keeper_chat_operation.State_name.Queued;
           interactive_outcome = None;
           control_token = None;
         })
  in
  let m_cancelled, cmds =
    chunk m_queued ~request_id ~is_btw:false
      (Wire_chat_stream.Chunk_run_cancelled { operation_id = Some "op-q" })
  in
  let buf = Fleet_state.String_map.find "alpha" m_cancelled.fleet.chat_streams in
  Alcotest.(check bool) "the stream ended" true (buf.ended && not buf.active);
  Alcotest.(check (option string)) "a cancel is not an error" None buf.last_error;
  Alcotest.(check string) "no reply text" "" buf.text;
  Alcotest.(check bool) "the history read settles the request" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = "alpha"; _ }; _ } -> true
         | _ -> false)
       cmds);
  Alcotest.(check bool) "the request waits for the history" true
    (List.exists
       (fun (tx : Drafts.pending_message) ->
         String.equal tx.request_id request_id
         && Drafts.equal_tx_state tx.state Drafts.Confirming_delivery)
       m_cancelled.drafts.pending_txs);
  let m_btw, btw_cmds = Update.execute_slash ~now:t0 m_hist (Slash.Btw "ping") in
  Alcotest.(check bool) "a side question names its reply mode" true
    (List.exists
       (function
         | Cmd.Http_post_stream
             { req = Cmd.Stream_keeper_chat { request; is_btw = true }; _ } ->
             request.mode = Wire_chat_submit.Side_question && request.message = "ping"
         | _ -> false)
       btw_cmds);
  let btw_id =
    match m_btw.drafts.btw with
    | Drafts.Btw_sending { request_id; _ } -> request_id
    | Drafts.Btw_idle
    | Drafts.Btw_streaming _
    | Drafts.Btw_answered _
    | Drafts.Btw_failed _ ->
        Alcotest.fail "expected Btw_sending"
  in
  let m_btw_cancelled, _ =
    chunk m_btw ~request_id:btw_id ~is_btw:true
      (Wire_chat_stream.Chunk_run_cancelled { operation_id = Some "op-b" })
  in
  let check_cancelled label (m : Model.t) =
    match m.drafts.btw with
    | Drafts.Btw_failed { reason; _ } ->
        Alcotest.(check string) label "Cancelled" reason
    | Drafts.Btw_idle
    | Drafts.Btw_sending _
    | Drafts.Btw_streaming _
    | Drafts.Btw_answered _ ->
        Alcotest.fail "expected a cancelled /btw to fail"
  in
  check_cancelled "/btw names the cancel" m_btw_cancelled;
  (* A continuation whose turn streamed text and then waited (a gate, a
     retry) goes back to the queue with no answer; its cancel does not claim
     that nothing ran. *)
  let m_btw2, _ = Update.execute_slash ~now:t0 m_hist (Slash.Btw "again") in
  let btw2_id =
    match m_btw2.drafts.btw with
    | Drafts.Btw_sending { request_id; _ } -> request_id
    | Drafts.Btw_idle
    | Drafts.Btw_streaming _
    | Drafts.Btw_answered _
    | Drafts.Btw_failed _ ->
        Alcotest.fail "expected Btw_sending"
  in
  let m_streamed, _ =
    chunk m_btw2 ~request_id:btw2_id ~is_btw:true
      (Wire_chat_stream.Chunk_text_delta
         { operation_id = Some "op-b2"; delta = "checking";
           owner = Wire_chat_journal.Server_text })
  in
  (match m_streamed.drafts.btw with
   | Drafts.Btw_streaming _ -> ()
   | Drafts.Btw_idle
   | Drafts.Btw_sending _
   | Drafts.Btw_answered _
   | Drafts.Btw_failed _ ->
       Alcotest.fail "expected the /btw to stream");
  let m_streamed_cancelled, _ =
    chunk m_streamed ~request_id:btw2_id ~is_btw:true
      (Wire_chat_stream.Chunk_run_cancelled { operation_id = Some "op-b2" })
  in
  check_cancelled "a /btw cancelled between turns names the cancel" m_streamed_cancelled

let test_agui_chat_stream_lifecycle_15_bugs () =
  let mk_msg ~id ~role ~content ?provenance ?failure_kind
      ?turn_ref ts : Wire_chat_history.chat_message =
    {
      id;
      role;
      content;
      ts_unix = ts;
      turn_ref;
      model_used = None;
      tool_call_id = None;
      tool_call_name = None;
      execution_id = None;
      provenance;
      failure_kind;
      thinking = None;
      retained_images = [];
      tool_meta = None;
      trace_tools = [];
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:36 () in
  let m0 =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha-leader" ]
        |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha-leader"
             {
               messages =
                 [
                   mk_msg ~id:"old-1" ~role:Wire_chat_history.Role_user ~content:"이전 질문" 10.0;
                   mk_msg ~id:"old-2" ~role:Wire_chat_history.Role_assistant ~content:"OK" 11.0;
                 ];
               has_more = false;
               next_cursor = None;
             }
        |> Fleet_transcript_view.move_chat_scroll ~max_scroll:10 ~delta:5;
      drafts = Drafts.set_active_keeper "alpha-leader" m0.drafts;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  (* BUG-12: Keeper_chat Focus Mode fetches Get_keeper_turns + Get_chat_history *)
  let dive_cmds = View_fetches.fetches_for_current_view m0 in
  Alcotest.(check bool) "Keeper_chat dive fetches Get_keeper_turns" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
         | _ -> false)
       dive_cmds);

  (* BUG-3, BUG-11, BUG-14: Idle submit gets Mode_direct, session-unique request_id, resets scroll *)
  let m1 = { m0 with drafts = Drafts.insert_text "음" m0.drafts } in
  let m2, _ = Update.execute_action ~now:t0 m1 Keymap.Submit_steer in
  Alcotest.(check int) "submit_composer resets chat_scroll_offset to 0" 0
    m2.fleet.chat_scroll_offset;
  let tx_a =
    match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m2.drafts with
    | Some tx -> tx
    | None -> Alcotest.fail "missing tx_a"
  in
  Alcotest.(check bool) "request_id is session-unique (not chat-1)" true
    ((not (String.equal tx_a.request_id "chat-1"))
    && String.starts_with ~prefix:"tui-" tx_a.request_id
    && String.length tx_a.request_id <= 128);
  Alcotest.(check bool) "idle send uses honest Mode_direct (no 조향)" true
    (Drafts.equal_delivery_mode tx_a.mode Drafts.Mode_direct);
  Alcotest.(check bool) "phase is Phase_sending" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m2 ~keeper:"alpha-leader")
       Chat_live_phase.Phase_sending);

  (* BUG-12: Chunk_accepted updates chat_control_token & transitions to Pending_processing *)
  let m3, _ =
    Update.step ~now:t1 m2
      (Msg.Chat_stream_chunk
         {
           epoch = m2.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = tx_a.request_id;
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Running;
                 interactive_outcome =
                   Some (Wire_turn_interrupt.Interactive_applied Wire_turn_interrupt.Applied_signalled);
                 control_token = Some "ctrl-tok-fresh";
               };
         })
  in
  Alcotest.(check (option string)) "Chunk_accepted updates chat_control_token"
    (Some "ctrl-tok-fresh")
    (Fleet_turns.chat_control_token_for ~keeper:"alpha-leader" m3.fleet);

  (* Live streaming phases: Thinking -> Tool_running -> Streaming *)
  let m4, _ =
    Update.step ~now:t1 m3
      (Msg.Chat_stream_chunk
         {
           epoch = m3.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_thinking_delta
               { operation_id = None; delta = "reasoning...";
                 owner = { Wire_chat_journal.content_generation = 0; stream_scope = 0 } };
         })
  in
  Alcotest.(check bool) "phase -> Phase_thinking" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m4 ~keeper:"alpha-leader")
       Chat_live_phase.Phase_thinking);
  let m5, _ =
    Update.step ~now:t1 m4
      (Msg.Chat_stream_chunk
         {
           epoch = m4.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_tool_start
               {
                 operation_id = None;
                 tool_use_id = "scope-1-block-0";
                 provider_tool_call_id = None;
                 stream_scope = Some 1;
                 tool_name = "masc_status";
                 args_preview = None;
               };
         })
  in
  Alcotest.(check bool) "phase -> Phase_tool_running" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m5 ~keeper:"alpha-leader")
       (Chat_live_phase.Phase_tool_running "masc_status"));
  let m6, _ =
    Update.step ~now:t1 m5
      (Msg.Chat_stream_chunk
         {
           epoch = m5.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_tool_end
               {
                 operation_id = None;
                 tool_use_id = "scope-1-block-0";
                 tool_name = None;
                 execution_id = None;
                 ok = None;
                 output_preview = None;
               };
         })
  in
  let m7, _ =
    Update.step ~now:t1 m6
      (Msg.Chat_stream_chunk
         {
           epoch = m6.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_text_delta
               {
                 operation_id = None;
                 delta = "OK";
                 owner = Wire_chat_journal.Server_text;
               };
         })
  in
  Alcotest.(check bool) "phase -> Phase_streaming" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m7 ~keeper:"alpha-leader")
       Chat_live_phase.Phase_streaming);

  (* BUG-9 & BUG-4: Submitting Follow_up B while A is streaming does NOT wipe A's stream,
     pending_txs_for_keeper is chronological [A; B], and active_tx_for_keeper stays A *)
  let m8 = { m7 with drafts = Drafts.insert_text "..?" m7.drafts } in
  let m9, _ = Update.execute_action ~now:t1 m8 Keymap.Submit_followup in
  let keeper_txs = Drafts.pending_txs_for_keeper ~keeper:"alpha-leader" m9.drafts in
  Alcotest.(check (list string)) "pending_txs_for_keeper is chronological (oldest-first)"
    [ "음"; "..?" ]
    (List.map (fun (tx : Drafts.pending_message) -> tx.body) keeper_txs);
  let tx_b = List.nth keeper_txs 1 in
  Alcotest.(check bool) "active_tx_for_keeper keeps oldest executing tx A (not newest B)"
    true
    (match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m9.drafts with
    | Some tx -> String.equal tx.request_id tx_a.request_id
    | None -> false);
  let buf_after_followup =
    Fleet_state.String_map.find "alpha-leader" m9.fleet.chat_streams
  in
  Alcotest.(check string) "Follow_up submit does NOT wipe active stream A"
    tx_a.request_id buf_after_followup.request_id;
  Alcotest.(check string) "Stream A text preserved" "OK" buf_after_followup.text;
  let m10, _ =
    Update.step ~now:t1 m9
      (Msg.Chat_stream_chunk
         {
           epoch = m9.epoch;
           keeper = "alpha-leader";
           request_id = tx_b.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = tx_b.request_id;
                 queued_count = 1;
                 state = Keeper_chat_operation.State_name.Queued;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  Alcotest.(check string) "Queued acceptance for B does NOT hijack active stream A"
    tx_a.request_id
    (Fleet_state.String_map.find "alpha-leader" m10.fleet.chat_streams).request_id;

  (* BUG-5: Chat_transcript.project_transcript orders History -> Active User A -> Stream A -> Queued B *)
  let sections = Chat_transcript.project_transcript ~model:m10 ~keeper:"alpha-leader" in
  Alcotest.(check int) "4 chronological sections (hist, active user A, stream A, queued B)"
    4 (List.length sections);
  (match sections with
  | [
      Chat_transcript.Section_history _;
      Chat_transcript.Section_pending [ { tx = pa; _ } ];
      Chat_transcript.Section_stream sp;
      Chat_transcript.Section_pending [ { tx = pb; _ } ];
    ] ->
      Alcotest.(check string) "pre-stream pending is A" tx_a.request_id pa.request_id;
      Alcotest.(check string) "stream belongs to A" tx_a.request_id sp.buf.request_id;
      Alcotest.(check string) "post-stream pending is queued B" tx_b.request_id pb.request_id
  | _ -> Alcotest.fail "unexpected transcript section projection order");

  (* BUG-13: Interrupt without active_turn sends request_id (NOT interrupt_token) and sets Interrupting *)
  let m_int, cmds_int =
    Update.step ~now:t1 m10 (Msg.Key_event (key Keymap.Input.Escape))
  in
  let int_body_opt =
    List.find_map
      (function
        | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _ as req; _ } ->
            Some (Cmd.post_request_body req)
        | _ -> None)
      cmds_int
  in
  (match int_body_opt with
  | Some (`Assoc fields) ->
      Alcotest.(check bool) "interrupt without UUID turn sends request_id" true
        (List.assoc_opt "request_id" fields = Some (`String tx_a.request_id));
      Alcotest.(check bool) "interrupt without UUID turn omits interrupt_token" true
        (Option.is_none (List.assoc_opt "interrupt_token" fields))
  | _ -> Alcotest.fail "expected Post_keeper_turn_interrupt with request_id");
  Alcotest.(check bool) "interrupt sets Phase_interrupting (not premature stream error)" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m_int ~keeper:"alpha-leader")
       Chat_live_phase.Phase_interrupting);
  Alcotest.(check (option string)) "no premature last_error before server ack" None
    (Fleet_state.String_map.find "alpha-leader" m_int.fleet.chat_streams).last_error;

  (* Unrelated replies with identical text cannot settle a stream. *)
  let m_done_a, _ =
    Update.step ~now:t2 m10
      (Msg.Chat_stream_chunk
         {
           epoch = m10.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_turn_done
               { operation_id = Some tx_a.request_id; turn_ref = None; reply = None };
         })
  in
  let buf_done_a =
    Fleet_state.String_map.find "alpha-leader" m_done_a.fleet.chat_streams
  in
  let hist_old =
    match Observed.to_option (Fleet_state.String_map.find "alpha-leader" m_done_a.fleet.chat_histories) with
    | Some p -> p.messages
    | None -> []
  in
  Alcotest.(check bool) "repeated reply text keeps the open operation visible"
    false (Chat_live_phase.stream_reply_already_persisted hist_old buf_done_a);

  (* Two operations may produce the same reply. *)
  let buf_turn2_ok : Fleet_state.chat_stream_buffer =
    {
      buf_done_a with
      request_id = "op-ok-2";
      operation_id = Some "op-ok-2";
      turn_ref = None;
      text = "OK";
    }
  in
  let hist_turn1_ok =
    [
      mk_msg ~id:"hist-ok-1" ~role:Wire_chat_history.Role_assistant ~content:"OK"
        ?provenance:(operation_provenance "op-ok-1" Terminal_result) 30.0;
    ]
  in
  Alcotest.(check bool)
    "back-to-back 'OK' with different operation_id does NOT prematurely vanish"
    false (Chat_live_phase.stream_reply_already_persisted hist_turn1_ok buf_turn2_ok);
  let hist_turn2_ok =
    hist_turn1_ok
    @ [
        mk_msg ~id:"hist-ok-2" ~role:Wire_chat_history.Role_assistant ~content:"OK"
          ?provenance:(operation_provenance "op-ok-2" Terminal_result) 31.0;
      ]
  in
  Alcotest.(check bool)
    "matching operation_id persists Turn 2's 'OK' cleanly"
    true (Chat_live_phase.stream_reply_already_persisted hist_turn2_ok buf_turn2_ok);
  let waited turn_ref =
    [ mk_msg ~id:"hist-waited" ~role:Wire_chat_history.Role_assistant ~content:"OK" ~turn_ref
        ?provenance:(run_provenance "op-ok-2" Terminal_result) 32.0 ] in
  let paused = { buf_turn2_ok with turn_ref = Some "trace#2" } in
  Alcotest.(check bool) "words said before an approval are drawn once" true
    (Chat_live_phase.stream_reply_already_persisted (waited "trace#2") paused);
  Alcotest.(check bool) "the words of an earlier run do not hide a later one" false
    (Chat_live_phase.stream_reply_already_persisted (waited "trace#1") paused);

  (* BUG-8: Now B starts executing (RUN_STARTED) and takes over chat_streams;
     a late RUN_ERROR from older A MUST NOT clobber B's active stream! *)
  let m_b_run, _ =
    Update.step ~now:t2 m_done_a
      (Msg.Chat_stream_chunk
         {
           epoch = m_done_a.epoch;
           keeper = "alpha-leader";
           request_id = tx_b.request_id;
           is_btw = false;
           position = None;
           chunk = Wire_chat_stream.Chunk_run_started { operation_id = Some tx_b.request_id };
         })
  in
  let m_b_delta, _ =
    Update.step ~now:t2 m_b_run
      (Msg.Chat_stream_chunk
         {
           epoch = m_b_run.epoch;
           keeper = "alpha-leader";
           request_id = tx_b.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_text_delta
               {
                 operation_id = None;
                 delta = "응답 B";
                 owner = Wire_chat_journal.Server_text;
               };
         })
  in
  let m_late_err, cmds_late_err =
    Update.step ~now:t2 m_b_delta
      (Msg.Chat_stream_chunk
         {
           epoch = m_b_delta.epoch;
           keeper = "alpha-leader";
           request_id = tx_a.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_error
               {
                 operation_id = Some tx_a.request_id;
                 code = Some "turn_failed";
                 message = "stale error from A";
               };
         })
  in
  let buf_after_late_err =
    Fleet_state.String_map.find "alpha-leader" m_late_err.fleet.chat_streams
  in
  Alcotest.(check string) "Late RUN_ERROR from older A does NOT clobber active stream B"
    tx_b.request_id buf_after_late_err.request_id;
  Alcotest.(check string) "Active stream B text intact" "응답 B" buf_after_late_err.text;
  Alcotest.(check (option string)) "Active stream B has no stale error" None
    buf_after_late_err.last_error;
  (* BUG-6 & BUG-14: Chunk_error triggers Get_chat_history *)
  Alcotest.(check bool) "Chunk_error triggers Get_chat_history" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = "alpha-leader"; _ }; _ } ->
             true
         | _ -> false)
       cmds_late_err);

  (* BUG-6 & BUG-7: Persisted Role_user + Role_request_failure for A removes Failed_retryable A completely *)
  let m_reconciled, _ =
    Update.step ~now:t2 m_late_err
      (Msg.Http_reply
         {
           epoch = m_late_err.epoch;
           reply =
             Msg.Reply_chat_history
               {
                 keeper = "alpha-leader";
                 result =
                   Ok
                     {
                       messages =
                         [
                           mk_msg ~id:"old-1" ~role:Wire_chat_history.Role_user ~content:"이전 질문" 10.0;
                           mk_msg ~id:"old-2" ~role:Wire_chat_history.Role_assistant ~content:"OK" 11.0;
                           mk_msg ~id:"srv-u-a" ~role:Wire_chat_history.Role_user ~content:"음"
                             ?provenance:(operation_provenance tx_a.request_id Accepted_user) 20.0;
                           mk_msg ~id:"srv-f-a" ~role:Wire_chat_history.Role_request_failure
                             ~content:"stale error from A" ?provenance:(operation_provenance tx_a.request_id Settled_failure) ~failure_kind:"turn_exception" 21.0;
                         ];
                       has_more = false;
                       next_cursor = None;
                     };
               };
         })
  in
  Alcotest.(check (list string)) "Persisted Role_request_failure removes Failed_retryable tx A"
    [ tx_b.request_id ]
    (List.map
       (fun (tx : Drafts.pending_message) -> tx.request_id)
       (Drafts.pending_txs_for_keeper ~keeper:"alpha-leader" m_reconciled.drafts));

  (* BUG-14: Embedded Keepers split-pane Keeper_chat receives SSE refresh on Chat_operation *)
  let m_embedded =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Keepers; inspector = None };
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha-leader"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
    }
  in
  let _, emb_cmds =
    Update.step ~now:t1 m_embedded
      (Msg.Sse_event
         {
           epoch = m_embedded.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 1;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Keeper_chat_appended
                        {
                          keeper = "alpha-leader";
                          connector = None;
                          server_name = None;
                          channel_name = None;
                          at_unix = 101.0;
                        });
               };
         })
  in
  Alcotest.(check bool) "Embedded Keepers chat preview refreshes on Keeper_chat_appended" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = "alpha-leader"; _ }; _ } ->
             true
         | _ -> false)
       emb_cmds);

  (* A clock tick has no operation or delivery evidence. *)
  let _, idle_tick_cmds =
    Update.step ~now:(Clock.Mono.after_s t0 5.0) m0 (Msg.Tick { wall_unix = 200.0 })
  in
  Alcotest.(check int) "Idle Tick emits 0 HTTP cmds" 0 (List.length idle_tick_cmds);
  let m_conf =
    let d =
      m0.drafts
      |> Drafts.insert_text "confirm me"
      |> fun d0 ->
      match
        Drafts.enqueue_submission ~now:t0 ~keeper:"alpha-leader"
          ~mode:Drafts.Mode_direct d0
      with
      | Some (d1, tx) -> Drafts.mark_confirming ~now:t0 ~request_id:tx.request_id d1
      | None -> Alcotest.fail "enqueue failed"
    in
    { m0 with drafts = d }
  in
  (* Finding #1: Esc and Ctrl+X during Confirming_delivery pop cleanly & never corrupt tx state *)
  let m_conf_esc, cmds_conf_esc =
    Update.step ~now:t0 m_conf (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc during Confirming_delivery exits Keepers Focus Mode" true
    (not m_conf_esc.nav.zoomed);
  Alcotest.(check bool) "Esc during Confirming_delivery emits 0 interrupt POSTs" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_conf_esc);
  Alcotest.(check bool) "Confirming_delivery tx state remains intact after Esc" true
    (match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m_conf_esc.drafts with
    | Some { state = Drafts.Confirming_delivery; _ } -> true
    | _ -> false);
  let m_conf_ctrlx, cmds_conf_ctrlx =
    Update.step ~now:t0 m_conf
      (Msg.Key_event (key ~ctrl:true (Keymap.Input.Char "x")))
  in
  Alcotest.(check bool) "Ctrl+X during Confirming_delivery emits 0 interrupt POSTs" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_conf_ctrlx);
  Alcotest.(check bool) "Confirming_delivery tx state remains intact after Ctrl+X" true
    (match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m_conf_ctrlx.drafts with
    | Some { state = Drafts.Confirming_delivery; _ } -> true
    | _ -> false);

  (* Finding #4 & #1: Accepted_queued keeps has_active_chat_stream = false;
     Esc during Queued exits Focus Mode cleanly without corrupting Queued state *)
  let m_q_submit, _ =
    Update.execute_action ~now:t0
      { m0 with drafts = Drafts.insert_text "wait behind autonomous" m0.drafts }
      Keymap.Submit_steer
  in
  let tx_q =
    match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m_q_submit.drafts with
    | Some tx -> tx
    | None -> Alcotest.fail "missing queued tx"
  in
  let m_q_acc, _ =
    Update.step ~now:t0 m_q_submit
      (Msg.Chat_stream_chunk
         {
           epoch = m_q_submit.epoch;
           keeper = "alpha-leader";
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
  Alcotest.(check bool) "Accepted_queued sets has_active_chat_stream = false" false
    (Fleet_turns.has_active_chat_stream ~keeper:"alpha-leader" m_q_acc.fleet);
  Alcotest.(check bool) "Accepted_queued phase is Phase_queued 1" true
    (Chat_live_phase.equal_live_chat_phase
       (Chat_live_phase.live_chat_phase ~model:m_q_acc ~keeper:"alpha-leader")
       (Chat_live_phase.Phase_queued 1));
  let m_q_esc, cmds_q_esc =
    Update.step ~now:t0 m_q_acc (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc during Queued exits Keepers Focus Mode cleanly" true
    (not m_q_esc.nav.zoomed);
  Alcotest.(check bool) "Esc during Queued emits 0 interrupt POSTs" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
         | _ -> false)
       cmds_q_esc);
  Alcotest.(check bool) "Queued tx state stays Queued after Esc" true
    (match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m_q_esc.drafts with
    | Some { state = Drafts.Queued; _ } -> true
    | _ -> false);
  (* Finding #4: Terminal Accepted_succeeded keeps active=false, enters Confirming_delivery & fetches history *)
  let m_acc_done, cmds_acc_done =
    Update.step ~now:t0 m_q_submit
      (Msg.Chat_stream_chunk
         {
           epoch = m_q_submit.epoch;
           keeper = "alpha-leader";
           request_id = tx_q.request_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = tx_q.request_id;
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Succeeded;
                 interactive_outcome = Some Wire_turn_interrupt.Interactive_replayed;
                 control_token = None;
               };
         })
  in
  Alcotest.(check bool) "Accepted_succeeded sets has_active_chat_stream = false" false
    (Fleet_turns.has_active_chat_stream ~keeper:"alpha-leader" m_acc_done.fleet);
  Alcotest.(check bool) "Accepted_succeeded moves tx to Confirming_delivery (not Pending_processing)" true
    (match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m_acc_done.drafts with
    | Some { state = Drafts.Confirming_delivery; _ } -> true
    | _ -> false);
  Alcotest.(check bool) "Accepted_succeeded triggers Get_chat_history" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = "alpha-leader"; _ }; _ } ->
             true
         | _ -> false)
       cmds_acc_done);

  let t_p9 = Clock.Mono.after_s t0 3600.0 in
  let pending, _ = Update.step ~now:t_p9 m_conf (Msg.Tick { wall_unix = 3800.0 }) in
  let tx = Option.get (Drafts.active_tx_for_keeper ~keeper:"alpha-leader" pending.drafts) in
  Alcotest.(check bool) "elapsed time keeps the operation unconfirmed" true
    (tx.state = Drafts.Confirming_delivery);
  let op = Option.value tx.operation_id ~default:tx.request_id in
  let m_c3, _ = Update.step ~now:t_p9 pending (Msg.Http_reply { epoch = pending.epoch;
      reply = Msg.Reply_chat_status { keeper = "alpha-leader"; operation_id = op; requested_at = t_p9;
          result = Ok { id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string op); sequence = 0L; state = Keeper_chat_operation.State_name.Failed;
                        message = None; failure_detail = Some "operation failed";
                        batch_execution_id = None } } }) in
  Alcotest.(check bool) "the persisted failure ends the pending operation" false
    (Drafts.has_active_tx_for ~keeper:"alpha-leader" m_c3.drafts);
  (* [X] dismisses failed pending txs cleanly in Dive Keeper_chat *)
  let m_dismissed, _ =
    Update.step ~now:t_p9 m_c3 (Msg.Key_event (char_key "X"))
  in
  Alcotest.(check int) "[X] dismisses failed pending txs in Keeper_chat" 0
    (List.length (Drafts.pending_txs_for_keeper ~keeper:"alpha-leader" m_dismissed.drafts));
  (* Finding #3: [X] also dismisses failed pending txs in Nav.Keepers embedded Keeper_chat *)
  let m_emb_fail =
    {
      m_c3 with
      nav = { m_c3.nav with workspace = Nav.Keepers; inspector = None };
      fleet =
        m_c3.fleet
        |> Fleet_roster.select_keeper "alpha-leader"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
    }
  in
  let m_emb_dismissed, _ =
    Update.step ~now:t_p9 m_emb_fail (Msg.Key_event (char_key "X"))
  in
  Alcotest.(check int) "[X] dismisses failed pending txs in embedded Keepers Keeper_chat" 0
    (List.length (Drafts.pending_txs_for_keeper ~keeper:"alpha-leader" m_emb_dismissed.drafts));
  let m_emb_mem =
    {
      m_emb_fail with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory m_emb_fail.fleet;
    }
  in
  let m_emb_mem_x, _ =
    Update.step ~now:t_p9 m_emb_mem (Msg.Key_event (char_key "X"))
  in
  Alcotest.(check int) "[X] does NOT dismiss chat errors when embedded tab is Keeper_memory" 1
    (List.length (Drafts.pending_txs_for_keeper ~keeper:"alpha-leader" m_emb_mem_x.drafts))

(* "대화는 자꾸 끊기고": a plain Enter on a busy Keeper used to steer, and the
   steer named the turn row's interrupt token, so it cut whichever turn held
   the Keeper, another Keeper's delegated reply included. Enter now queues,
   and the steer chord cuts a request this TUI is streaming or an autonomous
   turn, never a request another client sent. *)
let test_busy_enter_queues_and_steer_cuts_only_own_request () =
  let keeper = "alpha" in
  let turn_row ?(lane = Wire_keeper_turns.Lane_chat) ~interrupt_token () :
      Wire_keeper_turns.keeper_turn_row =
    {
      keeper_name = keeper;
      chat_control_token = Some "ctrl-1";
      state =
        Wire_keeper_turns.Turn_active
          {
            lane;
            turn_ref = None;
            started_at_unix = 100.0;
            interrupt_token;
            preview_observed_through = None;
            preview = None;
          };
    }
  in
  let with_turn ?lane ~interrupt_token (m : Model.t) =
    {
      m with
      fleet =
        Fleet_turns.apply_turns ~observed_at:t0
          [ turn_row ?lane ~interrupt_token () ]
          m.fleet;
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:36 () in
  let m0 =
    {
      m0 with
      fleet =
        Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper keeper ]
          m0.fleet
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
      drafts = Drafts.set_active_keeper keeper m0.drafts;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let press ?alt text (m : Model.t) =
    let typed =
      {
        m with
        drafts = m.drafts |> Drafts.set_focus true |> Drafts.insert_text text;
      }
    in
    Update.step ~now:t0 typed (Msg.Key_event (key ?alt Keymap.Input.Enter))
  in
  let one_request label cmds : Wire_chat_submit.chat_submit_request =
    match
      List.filter_map
        (function
          | Cmd.Http_post_stream
              { req = Cmd.Stream_keeper_chat { request; is_btw = false }; _ } ->
              Some request
          | _ -> None)
        cmds
    with
    | [ request ] -> request
    | requests ->
        Alcotest.failf "%s: expected one chat submit, got %d" label
          (List.length requests)
  in
  let queued (request : Wire_chat_submit.chat_submit_request) =
    match request.mode with
    | Wire_chat_submit.Follow_up -> true
    | Wire_chat_submit.Side_question -> false
    | Wire_chat_submit.Steer _ | Wire_chat_submit.Steer_autonomous_turn _ -> false
  in
  let warned (m : Model.t) =
    match m.toast with
    | Some { level = Model.Toast_warning; _ } -> true
    | Some
        { level = Model.Toast_info | Model.Toast_success | Model.Toast_error; _ }
    | None ->
        false
  in
  let tx_mode request_id (m : Model.t) =
    match
      List.find_opt
        (fun (tx : Drafts.pending_message) ->
          String.equal tx.request_id request_id)
        m.drafts.pending_txs
    with
    | Some tx -> tx.mode
    | None -> Alcotest.failf "no pending tx %s" request_id
  in
  let feed (m : Model.t) ~request_id chunk =
    Update.step ~now:t0 m
      (Msg.Chat_stream_chunk
         { epoch = m.epoch; keeper; request_id; is_btw = false; position = None; chunk })
  in
  (* Idle: Enter sends request A, and A streams a partial reply. *)
  let m1, cmds1 = press "first" m0 in
  let a = one_request "idle Enter" cmds1 in
  Alcotest.(check bool) "idle Enter sends with no interrupt" true (queued a);
  let m2, _ =
    feed m1 ~request_id:a.request_id
      (Wire_chat_stream.Chunk_text_delta
         {
           operation_id = Some a.request_id;
           delta = "partial reply";
           owner = Wire_chat_journal.Server_text;
         })
  in
  let m2 = with_turn ~interrupt_token:"turn-of-a" m2 in
  (* Busy with A: Enter queues B behind A and keeps A streaming. *)
  let m3, cmds3 = press "second" m2 in
  let b = one_request "busy Enter" cmds3 in
  Alcotest.(check bool) "busy Enter sends no admission intent" true (queued b);
  Alcotest.(check bool) "busy Enter records a follow-up" true
    (Drafts.equal_delivery_mode (tx_mode b.request_id m3) Drafts.Mode_follow_up);
  Alcotest.(check (option string)) "busy Enter keeps A's live buffer"
    (Some a.request_id)
    (Option.map
       (fun (s : Fleet_state.chat_stream_buffer) -> s.request_id)
       (Fleet_state.String_map.find_opt keeper m3.fleet.chat_streams));
  Alcotest.(check bool) "busy Enter raises no warning" false (warned m3);
  (* The steer chord cuts A, the request this TUI is streaming. *)
  let m4, cmds4 = press ~alt:true "third" m3 in
  let steering = one_request "own steer" cmds4 in
  (match steering.mode with
  | Wire_chat_submit.Steer { control_token; operation_id } ->
      Alcotest.(check string) "steer carries the Keeper's control token"
        "ctrl-1" control_token;
      Alcotest.(check string) "steer names A, this TUI's own request"
        a.request_id operation_id
  | Wire_chat_submit.Steer_autonomous_turn _ | Wire_chat_submit.Follow_up | Wire_chat_submit.Side_question ->
      Alcotest.fail "the steer chord must cut this TUI's own streaming request");
  Alcotest.(check bool) "own steer raises no fallback warning" false (warned m4);
  let interrupt model operation_id =
    let _, commands = Update_action_steps.request_keeper_interrupt ~now:t2 ~keeper
        ~target:(`Operation_id operation_id) model in
    match commands with
    | [Cmd.Http_post { req = (Cmd.Post_keeper_turn_interrupt _ as req); _ }] ->
        Yojson.Safe.Util.(Cmd.post_request_body req |> member "expected_control_token" |> to_string_option)
    | _ -> Alcotest.fail "expected a single targeted stop"
  in
  let newer = { m4 with fleet = Fleet_turns.update_chat_control_token ~keeper ~token:"later" m4.fleet } in
  Alcotest.(check (option string)) "pending Steer interrupts with the exact submitted control"
    (Some "ctrl-1") (interrupt newer steering.request_id);
  Alcotest.(check (option string)) "running request does not borrow a pending Steer's control"
    None (interrupt newer a.request_id);
  Alcotest.(check (option string)) "a queued follow-up cannot expire another admission"
    None (interrupt newer b.request_id);
  (* Another sender's turn holds the Keeper; this TUI streams nothing. *)
  let foreign = with_turn ~interrupt_token:"delegated-turn" m0 in
  let f1, cmds_f1 = press ~alt:true "steer attempt" foreign in
  Alcotest.(check bool) "steer on a foreign turn queues instead" true
    (queued (one_request "foreign steer" cmds_f1));
  Alcotest.(check bool) "the queue fallback raises a warning toast" true
    (warned f1);
  let f2, cmds_f2 = press "plain send" foreign in
  Alcotest.(check bool) "Enter on a foreign turn queues" true
    (queued (one_request "foreign Enter" cmds_f2));
  Alcotest.(check bool) "a queued Enter raises no warning" false (warned f2);
  (* An autonomous turn holds the Keeper. Nobody waits for its reply, so the
     steer names the token the Owner published with it. *)
  let autonomous =
    with_turn ~lane:Wire_keeper_turns.Lane_proactive ~interrupt_token:"autonomous-turn"
      m0
  in
  let h1, cmds_h1 = press ~alt:true "change course" autonomous in
  (match (one_request "autonomous steer" cmds_h1).mode with
  | Wire_chat_submit.Steer_autonomous_turn { control_token; interrupt_token } ->
      Alcotest.(check string) "autonomous steer carries the control token"
        "ctrl-1" control_token;
      Alcotest.(check string) "autonomous steer names the Owner's turn token"
        "autonomous-turn" interrupt_token
  | Wire_chat_submit.Steer _ | Wire_chat_submit.Follow_up | Wire_chat_submit.Side_question ->
      Alcotest.fail "the steer chord must cut a running autonomous turn");
  Alcotest.(check bool) "autonomous steer raises no fallback warning" false
    (warned h1);
  let h2, cmds_h2 = press "plain send" autonomous in
  Alcotest.(check bool) "Enter on an autonomous turn still queues" true
    (queued (one_request "autonomous Enter" cmds_h2));
  Alcotest.(check bool) "that queued Enter raises no warning" false (warned h2);
  (* A maintenance run is not a steer target either. *)
  let maintenance =
    with_turn ~lane:Wire_keeper_turns.Lane_maintenance ~interrupt_token:"maintenance-turn"
      m0
  in
  let i1, cmds_i1 = press ~alt:true "steer attempt" maintenance in
  Alcotest.(check bool) "steer on a maintenance run queues instead" true
    (queued (one_request "maintenance steer" cmds_i1));
  Alcotest.(check bool) "the maintenance fallback warns" true (warned i1);
  (* A finished and the turn row already shows the next turn, which is not
     A. The steer must not reach that turn through its token. *)
  let done_m, _ =
    feed m2 ~request_id:a.request_id
      (Wire_chat_stream.Chunk_turn_done
         {
           operation_id = Some a.request_id;
           turn_ref = None;
           reply = Some "partial reply";
         })
  in
  let after = with_turn ~interrupt_token:"next-turn" done_m in
  let g1, cmds_g1 = press ~alt:true "late steer" after in
  Alcotest.(check bool) "a steer after A finished queues" true
    (queued (one_request "late steer" cmds_g1));
  Alcotest.(check bool) "the late steer fallback warns" true (warned g1)

(* ---------- Cut reply rebuilt from the operation journal ---------- *)

let unowned text =
  Wire_chat_journal.Text_delta
    { text; owner = Wire_chat_journal.Server_text }

let owned ~generation ~scope text =
  Wire_chat_journal.Text_delta
    {
      text;
      owner =
        Wire_chat_journal.Observed_response
          { content_generation = generation; stream_scope = scope };
    }

let journal_page ?next events : Wire_chat_journal.page = { events; next }

let rebuilt events =
  Cut_reply.text (Cut_reply.apply_page (journal_page events) Cut_reply.start)

let from_label = function
  | Wire_chat_journal.From_start -> "start"
  | Wire_chat_journal.After { last_seq; next_offset } ->
      Printf.sprintf "after seq %d at %d" last_seq next_offset

let test_cut_reply_follows_the_connector_fold () =
  let open Wire_chat_journal in
  Alcotest.(check (option string))
    "an attempt boundary drops the earlier attempt and its late bytes"
    (Some "second")
    (rebuilt
       [
         Run_started;
         owned ~generation:1 ~scope:0 "first";
         Runtime_attempt_started;
         owned ~generation:1 ~scope:0 "late";
         owned ~generation:2 ~scope:0 "second";
         Event_error;
       ]);
  Alcotest.(check (option string)) "a new run starts the text over" (Some "b")
    (rebuilt [ Run_started; unowned "a"; Run_started; Other; unowned "b" ]);
  Alcotest.(check (option string))
    "an older response of the admitted generation is dropped" (Some "AC")
    (rebuilt
       [
         owned ~generation:1 ~scope:4 "A";
         owned ~generation:1 ~scope:3 "B";
         owned ~generation:1 ~scope:5 "C";
       ]);
  Alcotest.(check (option string)) "the first terminal event ends the reply"
    (Some "kept")
    (rebuilt [ unowned "kept"; Run_finished; unowned "after" ]);
  Alcotest.(check (option string)) "a cut with no text draws nothing" None
    (rebuilt [ Run_started; Event_error ]);
  let cursor = { last_seq = 2; next_offset = 300 } in
  let first =
    Cut_reply.apply_page
      (journal_page ~next:cursor [ unowned "Hel" ])
      Cut_reply.start
  in
  Alcotest.(check (option string)) "a page with more asks for the next one"
    (Some "after seq 2 at 300")
    (Option.map from_label (Cut_reply.next_page first));
  Alcotest.(check (option string)) "nothing is drawn before the last page" None
    (Cut_reply.text first);
  let last = Cut_reply.apply_page (journal_page [ unowned "lo" ]) first in
  Alcotest.(check (option string)) "the pages join into one reply"
    (Some "Hello") (Cut_reply.text last);
  Alcotest.(check (option string)) "the last page ends reading" None
    (Option.map from_label (Cut_reply.next_page last));
  let ended =
    Cut_reply.apply_page
      (journal_page ~next:cursor [ unowned "x"; Event_error; unowned "y" ])
      Cut_reply.start
  in
  Alcotest.(check (option string))
    "a terminal event ends reading though the server has more" None
    (Option.map from_label (Cut_reply.next_page ended));
  Alcotest.(check (option string)) "a page after the end changes nothing"
    (Some "x")
    (Cut_reply.text (Cut_reply.apply_page (journal_page [ unowned "z" ]) ended));
  Alcotest.(check (option string)) "no journal asks nothing" None
    (Option.map from_label (Cut_reply.next_page Cut_reply.no_journal));
  Alcotest.(check (option string)) "no journal draws nothing" None
    (Cut_reply.text Cut_reply.no_journal)

let failure_row ~id ~operation_id =
  chat_row ~id ~role:Wire_chat_history.Role_request_failure
    ?provenance:(operation_provenance operation_id Settled_failure)
    "Keeper request failed: cancelled"

let journal_gets cmds =
  List.filter_map
    (function
      | Cmd.Http_get
          { req = Cmd.Get_chat_operation_events { operation_id; from; _ }; _ }
        ->
          Some (operation_id, from_label from)
      | _ -> None)
    cmds

let journal_reply ~operation_id ~from result (m : Model.t) =
  Update.step ~now:t2 m
    (Msg.Http_reply
       {
         epoch = m.epoch;
         reply =
           Msg.Reply_chat_operation_events
             { keeper = "alpha"; operation_id; from; result };
       })

(* A request that waits for an approval keeps its stream open. Its words are a
   row by then. Its tool is not, and neither is what the next run writes. *)
let test_words_before_an_approval_leave_the_open_stream () =
  let operation_id = Some "op-wait" and words = "The image waits for approval." in
  let apply chunk (m : Model.t) =
    { m with
      fleet =
        Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha" ~request_id:"req-wait" chunk
          m.fleet
    }
  in
  let says delta =
    Wire_chat_stream.Chunk_text_delta
      { operation_id; delta; owner = Wire_chat_journal.Server_text }
  in
  let live (m : Model.t) =
    List.find_map
      (function
        | Chat_transcript.Section_stream (live : Chat_transcript.stream_projection) ->
            Some (live.show_text, live.show_tools)
        | Chat_transcript.Section_history _
        | Chat_transcript.Section_pending _
        | Chat_transcript.Section_active_turn _ -> None)
      (Chat_transcript.project_transcript ~model:m ~keeper:"alpha")
  in
  let m0 = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let waiting =
    { m0 with
      fleet =
        Fleet_chat_stream.start_chat_stream ~keeper:"alpha" ~request_id:"req-wait" m0.fleet
    }
    |> apply (Wire_chat_stream.Chunk_run_started { operation_id })
    |> apply
         (Wire_chat_stream.Chunk_tool_start
            { operation_id; tool_use_id = "tool-1"; provider_tool_call_id = None
            ; stream_scope = None; tool_name = "keeper_generate_image"; args_preview = None })
    |> apply (says words)
    |> apply
         (Wire_chat_stream.Chunk_reply_details
            { operation_id; reply = words; turn_outcome = Some "external_effect_pending"
            ; turn_ref = Some "trace#1" })
  in
  Alcotest.(check (option (pair bool bool))) "the stream draws words that have no row yet"
    (Some (true, true)) (live waiting);
  let row : Wire_chat_history.chat_message =
    chat_row ~id:"a-wait" ~role:Wire_chat_history.Role_assistant
      ?provenance:(run_provenance "op-wait" Terminal_result) words
  in
  let stored, _ =
    history_reply ~keeper:"alpha" [ { row with turn_ref = Some "trace#1" } ] waiting
  in
  Alcotest.(check (option (pair bool bool))) "the row takes the words and leaves the tool"
    (Some (false, true)) (live stored);
  let resumed =
    stored
    |> apply (Wire_chat_stream.Chunk_run_started { operation_id })
    |> apply (says "Here is the image.")
  in
  Alcotest.(check (option bool)) "the run that goes on draws its own words" (Some true)
    (Option.map fst (live resumed))

let test_cut_reply_reads_the_operation_journal () =
  let m0 = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let history =
    [
      chat_row ~id:"u-cut" ~role:Wire_chat_history.Role_user ?provenance:(operation_provenance "op-cut" Accepted_user)
        "question";
      failure_row ~id:"f-cut" ~operation_id:"op-cut";
      (* The same operation's settled failure: the reply is drawn once. *)
      failure_row ~id:"f-cut-settled" ~operation_id:"op-cut";
      chat_row ~id:"a-done" ~role:Wire_chat_history.Role_assistant
        ?provenance:(operation_provenance "op-done" Terminal_result) "delivered reply";
      (* A failure settled after a delivered reply is not a cut. *)
      failure_row ~id:"f-done" ~operation_id:"op-done";
      (* The words said before the approval are already a row. *)
      chat_row ~id:"a-waited" ~role:Wire_chat_history.Role_assistant
        ?provenance:(run_provenance "op-waited" Terminal_result) "waiting for approval";
      failure_row ~id:"f-waited" ~operation_id:"op-waited";
    ]
  in
  let m1, cmds1 = history_reply ~keeper:"alpha" history m0 in
  Alcotest.(check (list (pair string string)))
    "the history reply asks the cut operation's journal from its start"
    [ ("op-cut", "start") ] (journal_gets cmds1);
  Alcotest.(check (list (pair string string)))
    "only the first failure row of the cut operation stands for it"
    [ ("f-cut", "op-cut") ]
    (Fleet_transcript_view.cut_reply_rows ~keeper:"alpha" m1.fleet);
  Alcotest.(check string) "the request names the operation and the page size"
    "/api/v1/keepers/alpha/chat/events?operation_id=op-cut&limit=2000"
    (Cmd.get_request_path
       (Cmd.Get_chat_operation_events
          {
            keeper = "alpha";
            operation_id = "op-cut";
            from = Wire_chat_journal.From_start;
          }));
  Alcotest.(check (list (pair string string)))
    "the planner asks the same page while no answer is held"
    [ ("op-cut", "start") ]
    (journal_gets (View_fetches.fetches_for_current_view m1));
  let cursor : Wire_chat_journal.cursor = { last_seq = 1; next_offset = 240 } in
  let m2, cmds2 =
    journal_reply ~operation_id:"op-cut" ~from:Wire_chat_journal.From_start
      (Ok (journal_page ~next:cursor [ unowned "cut " ]))
      m1
  in
  Alcotest.(check (list (pair string string)))
    "a page with more asks for the next page"
    [ ("op-cut", "after seq 1 at 240") ] (journal_gets cmds2);
  Alcotest.(check string) "the next page sends both cursors back"
    "/api/v1/keepers/alpha/chat/events?operation_id=op-cut&since_seq=1&since_offset=240&limit=2000"
    (Cmd.get_request_path
       (Cmd.Get_chat_operation_events
          {
            keeper = "alpha";
            operation_id = "op-cut";
            from = Wire_chat_journal.After cursor;
          }));
  Alcotest.(check (list (pair string string)))
    "nothing is drawn before the last page" []
    (Fleet_state.String_map.bindings
       (Fleet_transcript_view.cut_replies_by_row ~keeper:"alpha" m2.fleet));
  let m2_dup, cmds2_dup =
    journal_reply ~operation_id:"op-cut" ~from:Wire_chat_journal.From_start
      (Ok (journal_page ~next:cursor [ unowned "cut " ]))
      m2
  in
  Alcotest.(check (list (pair string string)))
    "a second answer to the first page asks nothing" []
    (journal_gets cmds2_dup);
  let m3, cmds3 =
    journal_reply ~operation_id:"op-cut" ~from:(Wire_chat_journal.After cursor)
      (Ok (journal_page [ unowned "reply"; Wire_chat_journal.Event_error ]))
      m2_dup
  in
  Alcotest.(check (list (pair string string)))
    "the reply is drawn once, under the first failure row"
    [ ("f-cut", "cut reply") ]
    (Fleet_state.String_map.bindings
       (Fleet_transcript_view.cut_replies_by_row ~keeper:"alpha" m3.fleet));
  Alcotest.(check (list (pair string string))) "the last page asks nothing more"
    [] (journal_gets cmds3);
  Alcotest.(check (list (pair string string)))
    "a rebuilt reply is not asked again" []
    (journal_gets (View_fetches.fetches_for_current_view m3));
  Alcotest.(check bool) "the answer lands on its own keeper's key" true
    (match Fleet_transcript_view.cut_reply_for ~keeper:"beta" ~operation_id:"op-cut" m3.fleet with
    | Observed.Unreported -> true
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Failed _ ->
        false);
  (* Not on screen: the Memory tab does not read journals. *)
  let on_memory =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let _, memory_cmds = history_reply ~keeper:"alpha" history on_memory in
  Alcotest.(check (list (pair string string)))
    "a history reply under another tab reads no journal" []
    (journal_gets memory_cmds);
  (* The Keepers split shows the selected keeper's Chat pane. *)
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let with_roster, _ =
    Update.step ~now:t1 base
      (Msg.Http_reply
         {
           epoch = base.epoch;
           reply =
             roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  let split =
    {
      with_roster with
      nav = { with_roster.nav with workspace = Nav.Keepers; inspector = None };
      fleet = { with_roster.fleet with keeper_dive_tab = Nav.Keeper_chat };
    }
  in
  let _, split_cmds = history_reply ~keeper:"alpha" history split in
  Alcotest.(check (list (pair string string)))
    "the Keepers split's Chat pane reads the journal too"
    [ ("op-cut", "start") ] (journal_gets split_cmds)

let test_cut_reply_journal_failures () =
  let history =
    [
      failure_row ~id:"f-gone" ~operation_id:"op-gone";
      failure_row ~id:"f-broken" ~operation_id:"op-broken";
    ]
  in
  let m1, _ = history_reply ~keeper:"alpha" history (in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ())) in
  let incidents_before = Incidents.count m1.incidents in
  let gone, _ =
    journal_reply ~operation_id:"op-gone" ~from:Wire_chat_journal.From_start
      (Error (Msg.Http_error { status = 410; body = ""; api_error = None }))
      m1
  in
  Alcotest.(check int) "a pruned journal is not an incident" incidents_before
    (Incidents.count gone.incidents);
  Alcotest.(check (list (pair string string)))
    "a pruned journal is not asked again, only the broken one is"
    [ ("op-broken", "start") ]
    (journal_gets (View_fetches.fetches_for_current_view gone));
  let broken, _ =
    journal_reply ~operation_id:"op-broken" ~from:Wire_chat_journal.From_start
      (Error (Msg.Http_error { status = 503; body = "journal unreadable"; api_error = None }))
      gone
  in
  Alcotest.(check int) "a failed read records an incident"
    (incidents_before + 1)
    (Incidents.count broken.incidents);
  Alcotest.(check bool) "the failure lands on the operation's slot" true
    (match
       Fleet_transcript_view.cut_reply_for ~keeper:"alpha" ~operation_id:"op-broken"
         broken.fleet
     with
    | Observed.Failed { retryable = true; _ } -> true
    | Observed.Failed { retryable = false; _ }
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
        false);
  Alcotest.(check (list (pair string string)))
    "a retryable failure is asked again from the start"
    [ ("op-broken", "start") ]
    (journal_gets (View_fetches.fetches_for_current_view broken));
  Alcotest.(check (list (pair string string))) "neither draws anything" []
    (Fleet_state.String_map.bindings
       (Fleet_transcript_view.cut_replies_by_row ~keeper:"alpha" broken.fleet))

(* The first page of a long journal landed and a later page fails. The partial
   read draws nothing, so the failure replaces it. A stale partial read would
   be asked for the same page again at every trigger. *)
let test_cut_reply_failure_after_the_first_page () =
  let history = [ failure_row ~id:"f-long" ~operation_id:"op-long" ] in
  let m0, _ =
    history_reply ~keeper:"alpha" history (in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()))
  in
  let cursor : Wire_chat_journal.cursor = { last_seq = 1; next_offset = 240 } in
  let page2 = Wire_chat_journal.After cursor in
  let after_first, _ =
    journal_reply ~operation_id:"op-long" ~from:Wire_chat_journal.From_start
      (Ok (journal_page ~next:cursor [ unowned "cut " ]))
      m0
  in
  let slot_failure (m : Model.t) =
    match
      Fleet_transcript_view.cut_reply_for ~keeper:"alpha" ~operation_id:"op-long" m.fleet
    with
    | Observed.Failed { retryable; _ } -> Some retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Absent
    | Observed.Unreported ->
        None
  in
  let operation_error ?(padding = "") code =
    let json = Keeper_chat_operation_read.public_error_json ~code
        ~message:"read refused" ~incident_id:"test-journal-refusal" ()
      |> Yojson.Safe.to_string in
    Error (Msg.Http_error { status = 400; body = padding ^ json; api_error = None })
  in
  List.iter (fun refusal ->
    let code = Keeper_chat_operation_read.cursor_refusal_to_wire refusal in
    let refused, cmds = journal_reply ~operation_id:"op-long" ~from:page2
        (operation_error code) after_first in
    Alcotest.(check (option bool)) "the continuation refusal permits a new read"
      (Some true) (slot_failure refused);
    Alcotest.(check (list (pair string string))) "failure schedules no immediate GET"
      [] (journal_gets cmds);
    Alcotest.(check (list (pair string string))) "the next view read starts at the beginning"
      [ ("op-long", "start") ] (journal_gets (View_fetches.fetches_for_current_view refused));
    let landed, _ = journal_reply ~operation_id:"op-long" ~from:Wire_chat_journal.From_start
        (Ok (journal_page [ unowned "replacement reply" ])) refused in
    let shown = Fleet_transcript_view.cut_replies_by_row ~keeper:"alpha" landed.fleet in
    Alcotest.(check (option string)) "the new journal replaces the stale prefix"
      (Some "replacement reply") (Fleet_state.String_map.find_opt "f-long" shown))
    Keeper_chat_operation_read.all_of_cursor_refusal;
  let unrelated, _ = journal_reply ~operation_id:"op-long" ~from:page2
      (operation_error "invalid_input") after_first in
  Alcotest.(check (option bool)) "another HTTP 400 stays non-retryable"
    (Some false) (slot_failure unrelated);
  let large_refusal, _ = journal_reply ~operation_id:"op-long" ~from:page2
      (operation_error ~padding:(String.make Wire_common.max_error_json_parse_bytes ' ')
         "cursor_mismatch") after_first in
  Alcotest.(check (option bool)) "oversized error payloads keep the usual bound"
    (Some false) (slot_failure large_refusal);
  let first_page_refusal, _ = journal_reply ~operation_id:"op-long"
      ~from:Wire_chat_journal.From_start (operation_error "cursor_mismatch") m0 in
  Alcotest.(check (option bool)) "an already initial request is not retried as a cursor"
    (Some false) (slot_failure first_page_refusal);
  let not_found =
    Error (Msg.Http_error { status = 404; body = "no such page"; api_error = None })
  in
  let incidents_before = Incidents.count after_first.incidents in
  let gone, gone_cmds =
    journal_reply ~operation_id:"op-long" ~from:page2 not_found after_first
  in
  Alcotest.(check (option bool))
    "a non-retryable failure replaces the partial read" (Some false)
    (slot_failure gone);
  Alcotest.(check int) "the failure records one incident"
    (incidents_before + 1)
    (Incidents.count gone.incidents);
  Alcotest.(check (list (pair string string))) "the failed reply asks nothing"
    [] (journal_gets gone_cmds);
  Alcotest.(check (list (pair string string)))
    "the planner does not ask the failed page again" []
    (journal_gets (View_fetches.fetches_for_current_view gone));
  Alcotest.(check (list (pair string string)))
    "a chat history landing does not ask it again" []
    (journal_gets (snd (history_reply ~keeper:"alpha" history gone)));
  let duplicate, duplicate_cmds =
    journal_reply ~operation_id:"op-long" ~from:page2 not_found gone
  in
  Alcotest.(check int) "a second failure of the same page records nothing"
    (Incidents.count gone.incidents)
    (Incidents.count duplicate.incidents);
  Alcotest.(check (list (pair string string)))
    "a second failure of the same page asks nothing" []
    (journal_gets duplicate_cmds);
  let down, _ =
    journal_reply ~operation_id:"op-long" ~from:page2
      (Error
         (Msg.Http_error
            { status = 503; body = "journal unreadable"; api_error = None }))
      after_first
  in
  Alcotest.(check (option bool)) "a retryable failure replaces the partial read"
    (Some true) (slot_failure down);
  Alcotest.(check (list (pair string string)))
    "a retryable failure asks again from the start"
    [ ("op-long", "start") ]
    (journal_gets (View_fetches.fetches_for_current_view down))

let test_live_chat_runtime_attempt_and_text_ownership () =
  let keeper = "alpha" in
  let req = "req-retry-1" in
  let obs gen scope =
    Wire_chat_journal.Observed_response
      { content_generation = gen; stream_scope = scope }
  in
  let delta ~owner text =
    Wire_chat_stream.Chunk_text_delta { operation_id = Some req; delta = text; owner }
  in
  let f0 =
    Fleet_state.empty
    |> Fleet_chat_stream.start_chat_stream ~keeper ~request_id:req
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (Wire_chat_stream.Chunk_run_started { operation_id = Some req })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (Wire_chat_stream.Chunk_thinking_delta
            { operation_id = Some req; delta = "attempt 1 thought";
              owner = { Wire_chat_journal.content_generation = 0; stream_scope = 0 } })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (Wire_chat_stream.Chunk_tool_start
            {
              operation_id = Some req;
              tool_use_id = "tu-1";
              provider_tool_call_id = None;
              stream_scope = None;
              tool_name = "read_file";
              args_preview = Some "a.ml";
            })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (Wire_chat_stream.Chunk_tool_end
            {
              operation_id = Some req;
              tool_use_id = "tu-1";
              tool_name = Some "read_file";
              execution_id = None;
              ok = Some true;
              output_preview = Some "ok";
            })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:(obs 1 0) "Attempt 1 partial ")
  in
  let f1 =
    Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
      (Wire_chat_stream.Chunk_runtime_attempt_started
         { operation_id = Some req; runtime_id = Some "rt-2"; attempt_index = Some 2 })
      f0
  in
  let buf1 = Fleet_state.String_map.find keeper f1.chat_streams in
  Alcotest.(check string) "attempt boundary discards unfinished text" "" buf1.text;
  Alcotest.(check string) "attempt boundary discards unfinished thinking" ""
    buf1.thinking;
  Alcotest.(check int) "attempt boundary preserves completed tools" 1
    (List.length buf1.tools);
  (* Late delta from retired attempt 1 is dropped; attempt 2 text is accepted. *)
  let f2 =
    f1
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:(obs 1 0) "STALE_LATE_TEXT")
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:(obs 2 0) "Attempt 2 ")
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:Wire_chat_journal.Server_text "scope ")
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:(obs 2 2) "final.")
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:(obs 2 1) "PRECEDING_SCOPE_DROPPED")
  in
  let buf2 = Fleet_state.String_map.find keeper f2.chat_streams in
  Alcotest.(check string)
    "stale retired and out-of-scope deltas dropped while attempt 2 accepted"
    "Attempt 2 scope final." buf2.text;
  (* Post-RUN_FINISHED late delta is ignored and does not resurrect buffer. *)
  let f3 =
    f2
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (Wire_chat_stream.Chunk_turn_done
            { operation_id = Some req; turn_ref = None; reply = None })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:req
         (delta ~owner:(obs 3 0) "LATE_AFTER_DONE")
  in
  let buf3 = Fleet_state.String_map.find keeper f3.chat_streams in
  Alcotest.(check string) "late delta after RUN_FINISHED ignored"
    "Attempt 2 scope final." buf3.text;
  Alcotest.(check bool) "buffer stays inactive after late delta" false buf3.active;
  Alcotest.(check bool) "buffer stays ended after late delta" true buf3.ended;
  (* /btw side-query also honors runtime attempt retry and response ownership. *)
  let t0 = Clock.Mono.zero in
  let drafts0, btw_id =
    Drafts.start_btw ~now:t0 ~keeper ~prompt:"status?" Drafts.empty
  in
  let m0 = { (Model.initial ~auth_session:Rbac.admin_session ()) with drafts = drafts0 } in
  let feed_btw m chunk =
    fst
      (Update.step ~now:t0 m
         (Msg.Chat_stream_chunk
            { epoch = m.epoch; keeper; request_id = btw_id; is_btw = true; position = None; chunk }))
  in
  let m_btw =
    m0
    |> (fun m -> feed_btw m (Wire_chat_stream.Chunk_run_started { operation_id = Some btw_id }))
    |> (fun m -> feed_btw m (delta ~owner:(obs 1 0) "btw attempt 1"))
    |> (fun m ->
         feed_btw m
           (Wire_chat_stream.Chunk_runtime_attempt_started
              { operation_id = Some btw_id; runtime_id = None; attempt_index = None }))
    |> (fun m -> feed_btw m (delta ~owner:(obs 1 0) "stale btw"))
    |> (fun m -> feed_btw m (delta ~owner:(obs 2 0) "btw clean"))
    |> (fun m ->
         feed_btw m
           (Wire_chat_stream.Chunk_turn_done
              { operation_id = Some btw_id; turn_ref = None; reply = None }))
  in
  (match m_btw.drafts.btw with
   | Drafts.Btw_answered { reply; _ } ->
       Alcotest.(check string) "/btw retires attempt 1 and keeps attempt 2"
         "btw clean" reply
   | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _
   | Drafts.Btw_failed _ ->
       Alcotest.fail "expected Btw_answered");
  (* Resume re-sends from the seq it names, so the same position must not
     append twice to the [/btw] buffer. *)
  let drafts1, btw_id2 =
    Drafts.start_btw ~now:t0 ~keeper ~prompt:"dup?" Drafts.empty
  in
  let m_d0 = { (Model.initial ~auth_session:Rbac.admin_session ()) with drafts = drafts1 } in
  let feed_pos ~seq m chunk =
    let pos = { Chat_frame_position.seq; index = 0 } in
    fst
      (Update.step ~now:t0 m
         (Msg.Chat_stream_chunk
            { epoch = m.epoch; keeper; request_id = btw_id2; is_btw = true; position = Some pos; chunk }))
  in
  let m_d1 =
    m_d0
    |> (fun m -> feed_pos ~seq:10 m (Wire_chat_stream.Chunk_run_started { operation_id = Some btw_id2 }))
    |> (fun m -> feed_pos ~seq:11 m (delta ~owner:(obs 1 0) "dup-once"))
    |> (fun m -> feed_pos ~seq:11 m (delta ~owner:(obs 1 0) "dup-once"))
    |> (fun m ->
         feed_pos ~seq:12 m
           (Wire_chat_stream.Chunk_turn_done
              { operation_id = Some btw_id2; turn_ref = None; reply = None }))
  in
  (match m_d1.drafts.btw with
   | Drafts.Btw_answered { reply; _ } ->
      Alcotest.(check string) "/btw drops a repeated position" "dup-once" reply
   | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _
   | Drafts.Btw_failed _ ->
      Alcotest.fail "expected Btw_answered");
  (* A response's first text sends TEXT_MESSAGE_START at (seq, 0) and its
     content at (seq, 1). The content passes the watermark (seq, 0) the start
     left; resuming from that seq re-sends both and drops both. *)
  let drafts2, btw_id3 =
    Drafts.start_btw ~now:t0 ~keeper ~prompt:"index?" Drafts.empty
  in
  let m_i0 = { (Model.initial ~auth_session:Rbac.admin_session ()) with drafts = drafts2 } in
  let feed_at ~seq ~index m chunk =
    let pos = { Chat_frame_position.seq; index } in
    fst
      (Update.step ~now:t0 m
         (Msg.Chat_stream_chunk
            { epoch = m.epoch; keeper; request_id = btw_id3; is_btw = true; position = Some pos; chunk }))
  in
  let m_i1 =
    m_i0
    |> (fun m -> feed_at ~seq:20 ~index:0 m (Wire_chat_stream.Chunk_run_started { operation_id = Some btw_id3 }))
    |> (fun m -> feed_at ~seq:21 ~index:0 m Wire_chat_stream.Chunk_ignored)
    |> (fun m -> feed_at ~seq:21 ~index:1 m (delta ~owner:(obs 1 0) "first"))
    |> (fun m -> feed_at ~seq:21 ~index:0 m Wire_chat_stream.Chunk_ignored)
    |> (fun m -> feed_at ~seq:21 ~index:1 m (delta ~owner:(obs 1 0) "first"))
    |> (fun m -> feed_at ~seq:22 ~index:0 m (delta ~owner:(obs 1 0) " second"))
    |> (fun m ->
         feed_at ~seq:23 ~index:0 m
           (Wire_chat_stream.Chunk_turn_done
              { operation_id = Some btw_id3; turn_ref = None; reply = None }))
  in
  match m_i1.drafts.btw with
  | Drafts.Btw_answered { reply; _ } ->
      Alcotest.(check string)
        "/btw keeps a higher index of the same seq and drops its resend"
        "first second" reply
  | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _
  | Drafts.Btw_failed _ ->
      Alcotest.fail "expected Btw_answered"

let suites =
  [ ( "chat_stream"
    , [ Alcotest.test_case "AG-UI chat stream lifecycle, ownership, provenance dedup & SSOT phase (15 bugs)"
            `Quick test_agui_chat_stream_lifecycle_15_bugs
      ; Alcotest.test_case
            "Busy Enter queues; steer cuts only this TUI's own request"
            `Quick test_busy_enter_queues_and_steer_cuts_only_own_request
      ; Alcotest.test_case "a settled head keeps the stream open until the run's end" `Quick
            test_settled_head_keeps_the_stream_open_until_the_run_end
      ; Alcotest.test_case "a replaced response cannot name the operation" `Quick
            test_a_replaced_response_cannot_name_the_operation
      ; Alcotest.test_case "words before an approval leave the open stream" `Quick
            test_words_before_an_approval_leave_the_open_stream
      ; Alcotest.test_case "a cancelled run settles without an error" `Quick
            test_cancelled_run_settles_without_an_error
      ; Alcotest.test_case
            "Live chat and /btw honor runtime attempt boundary and text ownership"
            `Quick test_live_chat_runtime_attempt_and_text_ownership
      ; Alcotest.test_case
            "R4 hygiene: error reason ANSI scrub and btw_max_scroll scrubbed height"
            `Quick (fun () ->
              let has_substr haystack needle =
                let hlen = String.length haystack and nlen = String.length needle in
                if nlen = 0 then true
                else
                  let rec loop i =
                    if i + nlen > hlen then false
                    else if String.equal (String.sub haystack i nlen) needle then true
                    else loop (i + 1)
                  in
                  loop 0
              in
              let ansi_secret =
                "Bear" ^ "er \x1b[31m" ^ "ansi_tok_999" ^ "\x1b[0m failed"
              in
              let detail_ansi =
                Msg.http_error_detail
                  (Msg.Http_error
                     { status = 500; body = ansi_secret; api_error = None })
              in
              Alcotest.(check bool)
                "ANSI-obfuscated Bearer token is redacted in http_error_detail"
                false
                (has_substr detail_ansi "ansi_tok_999");
              let pem_lines =
                "-----BEGIN " ^ "PRIVATE KEY-----\n"
                ^ String.concat "\n"
                    (List.init 25 (fun i -> Printf.sprintf "MIIE_LINE_%02d_KEYDATA" i))
                ^ "\n-----END " ^ "PRIVATE KEY-----"
              in
              let detail_pem =
                Msg.http_error_detail
                  (Msg.Http_error
                     { status = 500; body = "err " ^ pem_lines; api_error = None })
              in
              Alcotest.(check bool)
                "multi-line PEM block is redacted in http_error_detail"
                false
                (has_substr detail_pem "MIIE_LINE_00_KEYDATA");
              let m_base = Model.initial ~cols:80 ~rows:20 () in
              let m_raw =
                {
                  m_base with
                  drafts =
                    {
                      m_base.drafts with
                      btw =
                        Drafts.Btw_answered
                          {
                            keeper = "alpha";
                            prompt = "check";
                            reply = "prefix\n" ^ pem_lines ^ "\nsuffix";
                          };
                    };
                }
              in
              let m_scrubbed =
                {
                  m_base with
                  drafts =
                    {
                      m_base.drafts with
                      btw =
                        Drafts.Btw_answered
                          {
                            keeper = "alpha";
                            prompt = "check";
                            reply = "prefix\n[redacted]\nsuffix";
                          };
                    };
                }
              in
              Alcotest.(check int)
                "btw_max_scroll matches scrubbed reply height"
                (Chat_submit.btw_max_scroll m_scrubbed)
                (Chat_submit.btw_max_scroll m_raw);
              Alcotest.(check int)
                "collapsed PEM block needs zero scroll in 20-row viewport" 0
                (Chat_submit.btw_max_scroll m_raw))
      ; Alcotest.test_case "The cut reply follows the connectors' fold"
            `Quick test_cut_reply_follows_the_connector_fold
      ; Alcotest.test_case
            "A cut reply reads its operation's journal once per page"
            `Quick test_cut_reply_reads_the_operation_journal
      ; Alcotest.test_case
            "A pruned journal draws nothing; a failed read is an incident"
            `Quick test_cut_reply_journal_failures
      ; Alcotest.test_case
            "A failure after the first page replaces the partial read"
            `Quick test_cut_reply_failure_after_the_first_page
      ] )
  ]
