open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let suites =
  [ ( "chat_observer"
    , [ Alcotest.test_case
            "Wave 4 Layer 1: SSE context auto-refresh, live retry/checkpoint stream & /ctl keeper control"
            `Quick
            (fun () ->
              let t0 = Clock.Mono.zero in
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let ws : Wire_common.workspace_identity =
                {
                  base_path = "/tmp/w4";
                  masc_root = "/tmp/w4/.masc";
                  workspace_sha256 = Some "abc";
                  instance_id = Some "inst-1";
                }
              in
              let m_ws =
                {
                  m0 with
                  server_identity =
                    { m0.server_identity with workspace = Some ws };
                  fleet =
                    m0.fleet
                    |> Fleet_roster.select_keeper "alpha"
                    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
                  nav =
                    {
                      m0.nav with
                      workspace = Nav.Keepers;
                      zoomed = true;
                    };
                }
              in
              (* 1. SSE Keeper_turn_complete auto-refreshes viewed Keeper_context *)
              let _m_sse, sse_cmds =
                Update.step ~now:t0 m_ws
                  (Msg.Sse_event
                     {
                       epoch = m_ws.epoch;
                       event =
                         Msg.Sse_observer_delivery
                           {
                             cursor = Some 10;
                             decoded =
                               Wire_observer.Event
                                 (Wire_observer.Keeper_turn_complete
                                    {
                                      keeper = "alpha";
                                      turn = Some 7;
                                      model = Some "claude-sonnet";
                                      input_tokens = Some 1200;
                                      cache_read_tokens = None;
                                      cache_creation_tokens = None;
                                      output_tokens = Some 300;
                                      cost_usd = Some 0.01;
                                      tool_calls = Some 2;
                                      at_unix = 1795252000.0;
                                    });
                           };
                     })
              in
              let has_turn_records_refetch =
                List.exists
                  (function
                    | Cmd.Http_get
                        {
                          req =
                            Cmd.Get_keeper_context_turn_records
                              { keeper = "alpha"; _ };
                          _;
                        } ->
                        true
                    | _ -> false)
                  sse_cmds
              in
              Alcotest.(check bool)
                "Keeper_turn_complete auto-refreshes viewed Keeper_context"
                true has_turn_records_refetch;
              (* 2. /ctl resume emits Post_keeper_lifecycle with non-empty UUID & workspace *)
              let _m_res, res_cmds =
                Update.execute_slash ~now:t0 m_ws
                  (Slash.Ctl { action = Slash.Ctl_resume; target = Some "alpha" })
              in
              let resume_ok =
                List.exists
                  (function
                    | Cmd.Http_post
                        {
                          req =
                            Cmd.Post_keeper_lifecycle
                              {
                                keeper = "alpha";
                                op = Wire_keeper_lifecycle.Keeper_resume { operator_operation_id };
                                expected_workspace = Some (base_path, _);
                                modal_submission_id = None;
                                _;
                              };
                          _;
                        } ->
                        String.length operator_operation_id > 8
                        && String.equal base_path "/tmp/w4"
                    | _ -> false)
                  res_cmds
              in
              Alcotest.(check bool)
                "/ctl resume posts directive with UUID & expected_workspace"
                true resume_ok;
              (* 3. /ctl shutdown opens 2-step confirmation modal & blocks mismatched confirm *)
              let m_shut, shut_cmds =
                Update.execute_slash ~now:t0 m_ws
                  (Slash.Ctl { action = Slash.Ctl_shutdown; target = Some "alpha" })
              in
              Alcotest.(check int)
                "/ctl shutdown emits no immediate HTTP POST" 0
                (List.length shut_cmds);
              Alcotest.(check bool)
                "/ctl shutdown opens Keeper_control_confirm modal" true
                (Option.equal Nav.equal_overlay m_shut.nav.overlay
                   (Some
                      (Nav.Inline_action
                         (Nav.Keeper_control_confirm
                            {
                              keeper = "alpha";
                              action = Nav.Keeper_act_shutdown;
                            }))));
              let m_bad_confirm =
                {
                  m_shut with
                  inline_modal =
                    Option.map
                      (Modal_form.modal_update_active_field (fun _ -> "wrong"))
                      m_shut.inline_modal;
                }
              in
              let m_bad_after, bad_cmds =
                Update_nav_submit.submit_inline_modal ~now:t0 m_bad_confirm
              in
              Alcotest.(check int) "mismatched confirm sends no POST" 0
                (List.length bad_cmds);
              Alcotest.(check bool) "mismatched confirm sets modal error" true
                (match m_bad_after.inline_modal with
                | Some { error = Some _; _ } -> true
                | _ -> false);
              let m_good_confirm =
                {
                  m_shut with
                  inline_modal =
                    Option.map
                      (Modal_form.modal_update_active_field (fun _ -> "alpha"))
                      m_shut.inline_modal;
                }
              in
              let _m_ok_after, ok_cmds =
                Update_nav_submit.submit_inline_modal ~now:t0 m_good_confirm
              in
              Alcotest.(check bool) "exact keeper confirmation posts shutdown" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_keeper_lifecycle
                               { keeper = "alpha"; op = Wire_keeper_lifecycle.Keeper_shutdown;
                                 modal_submission_id = Some _; _ };
                           _;
                         } ->
                         true
                     | _ -> false)
                   ok_cmds);
              (* Operator note reads and saves are owned by the opened draft. *)
              let open_note m =
                let next, cmds =
                  Update.execute_slash ~now:t0 m
                    (Slash.Ctl { action = Slash.Ctl_note; target = None })
                in
                match cmds with
                | [ Cmd.Http_get
                      { req = Cmd.Get_keeper_operator_note
                          { keeper = "alpha"; modal_prefill_id = Some id }; _ } ] ->
                    next, id
                | _ -> Alcotest.fail "expected an owned note read"
              in
              let receive_at ~now (m : Model.t) reply =
                Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })
              in
              let receive m reply = fst (receive_at ~now:t0 m reply) in
              let note : Wire_keeper_control.keeper_operator_note =
                {
                  keeper = "alpha";
                  delivery = Pending;
                  text = "existing note";
                  created_at = 1795252000.0;
                  created_by = "admin";
                }
              in
              let read_result ?(keeper = "alpha") ?(requested_at = t0) modal_prefill_id result =
                Msg.Reply_keeper_operator_note_loaded
                  { keeper; modal_prefill_id; requested_at; result }
              in
              let loaded id = read_result id (Ok note) in
              let save_result modal_submission_id result =
                Msg.Reply_keeper_operator_note_saved
                  { keeper = "alpha"; modal_submission_id; result }
              in
              let saved id = save_result (Some id) (Ok note) in
              let edit value (m : Model.t) =
                {
                  m with
                  inline_modal =
                    Option.map (Modal_form.modal_update_active_field (fun _ -> value))
                      m.inline_modal;
                }
              in
              let field (m : Model.t) =
                Option.map (Modal_form.modal_field_raw_value ~key:"text") m.inline_modal
              in
              let submit m expected_text =
                let next, cmds = Update_nav_submit.submit_inline_modal ~now:t0 m in
                match cmds with
                | [ Cmd.Http_post
                      { req = Cmd.Post_keeper_operator_note
                          { keeper = "alpha"; text; modal_submission_id = Some id }; _ } ] ->
                    Alcotest.(check string) "submitted draft" expected_text text;
                    next, id
                | _ -> Alcotest.fail "expected an owned note save"
              in
              let first, first_id = open_note m_ws in
              let consumed = { note with delivery = Consumed { at = note.created_at +. 1.; turn = 17 } } in
              let history = receive first (read_result (Some first_id) (Ok consumed)) in
              let stored = Keeper_context_store.get_keeper ~keeper:"alpha" history.keeper_context in
              Alcotest.(check bool) "a delivered note remains in history without priming another send"
                true (field history = Some "" && Observed.to_option stored.operator_note = Some consumed);
              Alcotest.(check (option string)) "passive read leaves the form alone"
                (Some "") (field (receive first (loaded None)));
              let primed = receive first (loaded (Some first_id)) in
              Alcotest.(check (option string)) "owned read prefills a pristine draft"
                (Some note.text) (field primed);
              let cleared = first |> edit "draft" |> edit "" in
              Alcotest.(check (option string)) "late read preserves deliberate clear"
                (Some "") (field (receive cleared (loaded (Some first_id))));
              let saving, old_save_id = submit primed note.text in
              let reopened, read_id = open_note saving in
              Alcotest.(check bool) "reopened note owns a different read"
                true (not (Int.equal first_id read_id));
              Alcotest.(check (option string)) "old read cannot prefill reopened note"
                (Some "") (field (receive reopened (loaded (Some first_id))));
              let rewritten = edit "new draft" reopened in
              Alcotest.(check (option string)) "old save preserves reopened draft"
                (Some "new draft") (field (receive rewritten (saved old_save_id)));
              let new_saving, new_save_id = submit rewritten "new draft" in
              let after_old_save = receive new_saving (saved old_save_id) in
              Alcotest.(check (option string)) "old save does not settle the new save"
                (Some "new draft") (field after_old_save);
              Alcotest.(check (option string)) "new save closes its own draft"
                None (field (receive after_old_save (saved new_save_id)));
              let slash_save m text =
                fst (Update.execute_slash ~now:t0 m
                       (Slash.Ctl { action = Slash.Ctl_note; target = Some text }))
              in
              let shared ~keeper (m : Model.t) =
                let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
                Option.map (fun (n : Wire_keeper_control.keeper_operator_note) -> n.text)
                  (Observed.to_option ks.operator_note)
              in
              let rereads cmds =
                cmds |> List.filter_map (function
                    | Cmd.Http_get
                        { req = Cmd.Get_keeper_operator_note { keeper = "alpha"; modal_prefill_id }; _ } ->
                        Some modal_prefill_id
                    | _ -> None)
              in
              let changed = { note with text = "confirmed write" } in
              let committed, post_read = receive_at ~now:t1 (slash_save first changed.text)
                  (save_result None (Ok changed)) in
              let missing = Error (Msg.Http_error { status = 404; body = ""; api_error = None }) in
              let unavailable = Error (Msg.Transport (Health.Other_io "disconnected")) in
              List.iter (fun old_result ->
                  let late, cmds = receive_at ~now:t2 committed (read_result None old_result) in
                  Alcotest.(check (option string)) "a pre-save GET cannot overwrite the shared note"
                    (Some changed.text) (shared ~keeper:"alpha" late);
                  Alcotest.(check int) "ignored passive read needs no repeat" 0 (List.length cmds))
                [Ok note; missing; unavailable];
              let other = { note with keeper = "beta" } in
              let other_state, _ = receive_at ~now:t2 committed
                  (read_result ~keeper:"beta" None (Ok other)) in
              Alcotest.(check (option string)) "write boundary belongs to its Keeper"
                (Some other.text) (shared ~keeper:"beta" other_state);
              let waiting, discarded = receive_at ~now:t2 committed
                  (read_result (Some first_id) missing) in
              Alcotest.(check (list (option int))) "late original prefill does not duplicate the post-save read"
                [] (rereads discarded);
              let fresh_owner previous cmds =
                match rereads cmds with
                | [Some id] when not (Int.equal previous id) -> id
                | _ -> Alcotest.fail "expected one fresh prefill for the still-pristine draft"
              in
              let fresh_id = fresh_owner first_id post_read in
              let receive_latest m reply = fst (receive_at ~now:t2 m reply) in
              let fresh = read_result ~requested_at:t2 (Some fresh_id) (Ok changed) in
              Alcotest.(check (option string)) "reissued read settles the pristine draft"
                (Some changed.text) (field (receive_latest waiting fresh));
              Alcotest.(check (option string)) "editing before the reissued read protects the draft"
                (Some "typed") (field (receive_latest (edit "typed" waiting) fresh));
              let seeded = receive m_ws (loaded None) in
              let last_read (m : Model.t) =
                Observed.is_stale (Keeper_context_store.get_keeper ~keeper:"alpha" m.keeper_context).operator_note
              in
              let in_flight, saving_id = submit (edit changed.text primed) changed.text in
              let closed, _ = Update.step ~now:t0 in_flight (Msg.Key_event (key Keymap.Input.Escape)) in
              Alcotest.(check (option string)) "Escape closes the sending editor" None (field closed);
              let reopened, pending_id = open_note closed in
              let before_save = receive reopened (read_result (Some pending_id) (Ok note)) in
              let before_save = receive before_save (read_result None missing) in
              Alcotest.(check (option string)) "earlier GET cannot prefill a reopened editor during save"
                (Some "") (field before_save);
              Alcotest.(check bool) "the shared observation remains stale during a single save" true
                (last_read before_save && shared ~keeper:"alpha" before_save = Some note.text);
              let still_pending, cmds = Update_nav_submit.submit_inline_modal ~now:t0 before_save in
              Alcotest.(check bool) "Enter on a waiting editor preserves its owner and emits no write" true
                (cmds = [] && match still_pending.inline_modal with
                 | Some { note_prefill_id = Some id; error = None; submitting = false; _ } -> Int.equal id pending_id
                 | Some _ | None -> false);
              ignore (submit (edit "typed while waiting" before_save) "typed while waiting");
              List.iter (fun (result, from_disk) ->
                  let settled, cmds = receive_at ~now:t1 before_save (save_result (Some saving_id) result) in
                  let readback_id = fresh_owner pending_id cmds in
                  let settled = receive_latest settled (read_result (Some pending_id) (Ok note)) in
                  Alcotest.(check (option string)) "only post-settlement read can fill reopened editor"
                    (Some "") (field settled);
                  let fresh = read_result ~requested_at:t2 (Some readback_id) (Ok from_disk) in
                  Alcotest.(check (option string)) "reopened editor settles from disk after success or failure"
                    (Some from_disk.text) (field (receive_latest settled fresh));
                  let dirty, cmds = receive_at ~now:t1 (edit "keep typed draft" before_save)
                      (save_result (Some saving_id) result) in
                  Alcotest.(check bool) "settling an isolated save keeps a newer typed draft"
                    true (field dirty = Some "keep typed draft" && rereads cmds = []))
                [Ok changed, changed; unavailable, note];
              let overlapping = slash_save (slash_save seeded "first save") "second save" in
              let draft, draft_id = open_note overlapping in
              Alcotest.(check bool) "overlap keeps the previous note as last read" true (last_read draft);
              let mid, first_cmds = receive_at ~now:t1 draft (save_result None (Ok changed)) in
              Alcotest.(check (option string)) "overlapping save receipt cannot publish the final note"
                (Some note.text) (shared ~keeper:"alpha" mid);
              Alcotest.(check (list (option int))) "other write is still unsettled" [] (rereads first_cmds);
              let deferred, cmds = receive_at ~now:t2 mid (read_result (Some draft_id) (Ok note)) in
              Alcotest.(check (list (option int))) "overlap defers the owned read until writes settle"
                [] (rereads cmds);
              let earlier = { note with text = "earlier write" } in
              let settled, final_cmds = receive_at ~now:t2 deferred (save_result None (Ok earlier)) in
              let readback_id = fresh_owner draft_id final_cmds in
              Alcotest.(check (option string)) "late success still leaves the old observation"
                (Some note.text) (shared ~keeper:"alpha" settled);
              Alcotest.(check bool) "readback retains the last observation as stale" true (last_read settled);
              Alcotest.(check bool) "overlapping success cannot claim the shared value is saved" false
                (match settled.toast with Some { level = Model.Toast_success; _ } -> true | _ -> false);
              let authoritative = { note with text = "read from disk" } in
              let reconciled = receive_latest settled (read_result ~requested_at:t2 (Some readback_id) (Ok authoritative)) in
              Alcotest.(check (option string)) "fresh GET owns shared note and pristine draft"
                (Some authoritative.text) (shared ~keeper:"alpha" reconciled);
              Alcotest.(check (option string)) "fresh GET settles the awaiting draft"
                (Some authoritative.text) (field reconciled);
              let after_late_context = receive_latest reconciled (read_result None missing) in
              Alcotest.(check (option string)) "late Context read cannot replace the reconciled disk note"
                (Some authoritative.text) (shared ~keeper:"alpha" after_late_context);
              let failed, cmds = receive_at ~now:t2 (edit "private draft" mid) (save_result None unavailable) in
              Alcotest.(check (list (option int))) "a later failure still reconciles the first successful save"
                [None] (rereads cmds);
              Alcotest.(check (option string)) "passive read-back keeps a typed draft"
                (Some "private draft")
                (field (receive_latest failed (read_result ~requested_at:t2 None (Ok authoritative))));
              let mismatch = Msg.Workspace_mismatch
                { expected_instance = Some "old"; observed_instance = Some "new";
                  observed_workspace_sha256 = None; message = "workspace changed" } in
              let reset, cmds = receive_at ~now:t2 (edit "dirty" first)
                  (read_result (Some first_id) (Error mismatch)) in
              Alcotest.(check bool) "discarded draft GET still re-handshakes on mismatch" true
                (not (Epoch.equal reset.epoch first.epoch) && has_get_health cmds);
              let wrong_keeper =
                Wire_keeper_control.decode_keeper_operator_note ~keeper:"alpha"
                  (Yojson.Safe.from_string {|{"keeper":"beta","note":{"text":"foreign","created_at":1}}|})
                |> Result.map_error (fun detail -> Msg.Decode_error detail)
              in
              Alcotest.(check bool) "mismatched note receipt is rejected" true (Result.is_error wrong_keeper);
              let rejected = receive seeded (read_result None wrong_keeper) in
              let rejected = receive (slash_save rejected "write") (save_result None wrong_keeper) in
              Alcotest.(check (option string)) "foreign GET and POST never replace the Keeper note"
                (Some note.text) (shared ~keeper:"alpha" rejected);
              (* 5. Checkpoints 403 latches checkpoints_auth_denied without incident storm *)
              let m_denied, _ =
                Update.step ~now:t0 m_ws
                  (Msg.Http_reply
                     {
                       epoch = m_ws.epoch;
                       reply =
                         Msg.Reply_keeper_checkpoints
                           {
                             keeper = "alpha";
                             result =
                               Error
                                 (Msg.Http_error
                                    {
                                      status = 403;
                                      body = "admin required";
                                      api_error = None;
                                    });
                           };
                     })
              in
              Alcotest.(check bool) "checkpoints 403 latches auth_denied" true
                (Keeper_context_store.get_keeper ~keeper:"alpha"
                   m_denied.keeper_context)
                  .checkpoints_auth_denied)
      ; Alcotest.test_case
            "observer keeper_chat_operation_event live streaming, dedup, and history retirement"
            `Quick
            (fun () ->
              let t0 = Clock.Mono.of_ns 1_000_000L in
              let keeper = "alpha" in
              let m0 =
                let m =
                  Model.initial ~auth_session:Rbac.admin_session
                    ~cols:140 ~rows:40 ()
                in
                let fleet =
                  m.fleet
                  |> Fleet_roster.apply_keepers ~observed_at:t0
                       [ sample_keeper keeper ]
                  |> Fleet_roster.select_keeper keeper
                  |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
                  |> Fleet_turns.update_chat_control_token ~keeper ~token:"ctrl-1"
                in
                {
                  m with
                  nav = { m.nav with workspace = Nav.Keepers; inspector = None };
                  fleet;
                }
              in
              let step_observer m ~operation_id ~seq chunk =
                Update.step ~now:t0 m
                  (Msg.Sse_event
                     {
                       epoch = m.epoch;
                       event =
                         Msg.Sse_observer_delivery
                           {
                             cursor = seq;
                             decoded =
                               Wire_observer.Event
                                 (Wire_observer.Keeper_chat_stream_frame
                                    {
                                      keeper;
                                      operation_id;
                                      position = Option.map (fun seq -> Chat_frame_position.first ~seq) seq;
                                      frame = None;
                                      chunk;
                                      at_unix = 1795252090.0;
                                    });
                           };
                     })
              in
              (* 1. Lone terminal / ignored observer frames do not spawn a ghost buffer. *)
              let m_ghost1, cmds_ghost1 =
                step_observer m0 ~operation_id:"op-ghost" ~seq:(Some 1)
                  (Some
                     (Wire_chat_stream.Chunk_turn_done
                        { operation_id = Some "op-ghost"; turn_ref = None; reply = None }))
              in
              Alcotest.(check bool) "lone observer RUN_FINISHED spawns no ghost buffer"
                true (Fleet_state.String_map.is_empty m_ghost1.fleet.chat_streams);
              Alcotest.(check int) "lone observer RUN_FINISHED emits no cmds" 0
                (List.length cmds_ghost1);
              let m_ghost2, _ =
                step_observer m0 ~operation_id:"op-ghost" ~seq:(Some 2)
                  (Some
                     (Wire_chat_stream.Chunk_reply_details
                        {
                          operation_id = Some "op-ghost";
                          reply = "final";
                          turn_outcome = None;
                          turn_ref = None;
                        }))
              in
              Alcotest.(check bool) "lone observer reply_details spawns no ghost buffer"
                true (Fleet_state.String_map.is_empty m_ghost2.fleet.chat_streams);
              (* 2. Observer frames stream live text/thinking/tools without direct POST. *)
              let m1, _ =
                step_observer m0 ~operation_id:"op-obs-1" ~seq:(Some 1)
                  (Some (Wire_chat_stream.Chunk_run_started { operation_id = Some "op-obs-1" }))
              in
              let m2, _ =
                step_observer m1 ~operation_id:"op-obs-1" ~seq:(Some 2)
                  (Some
                     (Wire_chat_stream.Chunk_thinking_delta
                        { operation_id = None; delta = "reasoning";
                          owner = { Wire_chat_journal.content_generation = 0; stream_scope = 0 } }))
              in
              let m3, _ =
                step_observer m2 ~operation_id:"op-obs-1" ~seq:(Some 3)
                  (Some
                     (Wire_chat_stream.Chunk_tool_start
                        {
                          operation_id = None;
                          tool_use_id = "tu-obs-1";
                          provider_tool_call_id = None;
                          stream_scope = Some 0;
                          tool_name = "masc_status";
                          args_preview = None;
                        }))
              in
              let m4, _ =
                step_observer m3 ~operation_id:"op-obs-1" ~seq:(Some 4)
                  (Some
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = None;
                          delta = "Hel";
                          owner = Wire_chat_journal.Server_text;
                        }))
              in
              (* Duplicate seq = 4 MUST NOT double-append text. *)
              let m4_dup, _ =
                step_observer m4 ~operation_id:"op-obs-1" ~seq:(Some 4)
                  (Some
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = None;
                          delta = "Hel";
                          owner = Wire_chat_journal.Server_text;
                        }))
              in
              let m5, _ =
                step_observer m4_dup ~operation_id:"op-obs-1" ~seq:(Some 5)
                  (Some
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = None;
                          delta = "lo";
                          owner = Wire_chat_journal.Server_text;
                        }))
              in
              let obs_buf = Fleet_state.String_map.find keeper m5.fleet.chat_streams in
              Alcotest.(check bool) "observer buffer marked from_observer" true
                obs_buf.from_observer;
              Alcotest.(check bool) "observer buffer active while streaming" true
                obs_buf.active;
              Alcotest.(check bool) "observer buffer not ended while streaming" false
                obs_buf.ended;
              Alcotest.(check string) "observer text deduped on duplicate seq" "Hello"
                obs_buf.text;
              Alcotest.(check string) "observer thinking streamed" "reasoning"
                obs_buf.thinking;
              Alcotest.(check int) "observer tool call streamed" 1
                (List.length obs_buf.tools);
              Alcotest.(check int) "observer stream never creates Drafts pending_txs" 0
                (List.length m5.drafts.pending_txs);
              Alcotest.(check bool) "observer stream is not steerable as own turn" true
                (match Chat_submit.resolve_steer ~keeper m5 with
                | Chat_submit.Steer_refused
                    (Chat_submit.Steer_turn_not_cuttable | Chat_submit.Steer_no_turn_row) ->
                    true
                | Chat_submit.Steer_own _ | Chat_submit.Steer_autonomous_turn _
                | Chat_submit.Steer_refused Chat_submit.Steer_no_control_token ->
                    false);
              (* 3. Observer RUN_FINISHED ends buffer, fetches history, and retires on persistence. *)
              let m6, cmds6 =
                step_observer m5 ~operation_id:"op-obs-1" ~seq:(Some 6)
                  (Some
                     (Wire_chat_stream.Chunk_turn_done
                        { operation_id = Some "op-obs-1"; turn_ref = None; reply = None }))
              in
              let obs_done = Fleet_state.String_map.find keeper m6.fleet.chat_streams in
              Alcotest.(check bool) "observer RUN_FINISHED sets active = false" false
                obs_done.active;
              Alcotest.(check bool) "observer RUN_FINISHED sets ended = true" true
                obs_done.ended;
              Alcotest.(check bool)
                "observer RUN_FINISHED triggers Get_chat_history when viewing chat" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = k; _ }; _ } ->
                         String.equal k keeper
                     | _ -> false)
                   cmds6);
              let persisted_row : Wire_chat_history.chat_message =
                {
                  id = "m-asst-obs-1";
                  role = Wire_chat_history.Role_assistant;
                  content = "Hello";
                  ts_unix = 1795252095.0;
                  turn_ref = None;
                  model_used = None;
                  tool_call_id = None;
                  tool_call_name = None;
                  execution_id = None;
                  provenance = operation_provenance "op-obs-1" Terminal_result;
                  failure_kind = None;
                  thinking = None;
                  retained_images = [];
                  tool_meta = None;
                  trace_tools = [];
                }
              in
              Alcotest.(check bool)
                "stream_reply_already_persisted recognizes persisted observer op" true
                (Chat_live_phase.stream_reply_already_persisted [ persisted_row ]
                   obs_done);
              let m_persisted =
                {
                  m6 with
                  fleet =
                    Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper
                      { messages = [ persisted_row ]; has_more = false; next_cursor = None }
                      m6.fleet;
                }
              in
              Alcotest.(check bool)
                "project_transcript omits retired observer buffer once persisted" false
                (List.exists
                   (function
                     | Chat_transcript.Section_stream _ -> true
                     | Chat_transcript.Section_history _
                     | Chat_transcript.Section_active_turn _
                     | Chat_transcript.Section_pending _ ->
                         false)
                   (Chat_transcript.project_transcript ~model:m_persisted ~keeper));
              (* 4. Active direct POST stream + simultaneous observer events do NOT double-append. *)
              let m_dir0 =
                {
                  m0 with
                  fleet =
                    Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"op-dir-1"
                      m0.fleet;
                }
              in
              let m_dir1, _ =
                Update.step ~now:t0 m_dir0
                  (Msg.Chat_stream_chunk
                     {
                       epoch = m_dir0.epoch;
                       keeper;
                       request_id = "op-dir-1";
                       is_btw = false;
                       position = None;
                       chunk =
                         Wire_chat_stream.Chunk_text_delta
                           {
                             operation_id = Some "op-dir-1";
                             delta = "Direct";
                             owner = Wire_chat_journal.Server_text;
                           };
                     })
              in
              let m_dir2, cmds_dir_obs =
                step_observer m_dir1 ~operation_id:"op-dir-1" ~seq:(Some 1)
                  (Some
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-dir-1";
                          delta = "Direct";
                          owner = Wire_chat_journal.Server_text;
                        }))
              in
              let m_dir3, cmds_dir_done =
                step_observer m_dir2 ~operation_id:"op-dir-1" ~seq:(Some 2)
                  (Some
                     (Wire_chat_stream.Chunk_turn_done
                        { operation_id = Some "op-dir-1"; turn_ref = None; reply = None }))
              in
              let dir_buf = Fleet_state.String_map.find keeper m_dir3.fleet.chat_streams in
              Alcotest.(check string)
                "simultaneous observer frame does not double-append active direct stream"
                "Direct" dir_buf.text;
              Alcotest.(check bool) "active direct stream remains from_observer = false"
                false dir_buf.from_observer;
              Alcotest.(check bool) "observer RUN_FINISHED does not close active direct stream"
                true dir_buf.active;
              Alcotest.(check int) "suppressed observer frames emit 0 cmds" 0
                (List.length cmds_dir_obs
                 + List.length cmds_dir_done);
              (* 5. History arriving before observer RUN_FINISHED retires active observer buffer. *)
              let m_race1, _ =
                step_observer m0 ~operation_id:"op-race-1" ~seq:(Some 1)
                  (Some
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = None;
                          delta = "Raced";
                          owner = Wire_chat_journal.Server_text;
                        }))
              in
              let race_row =
                {
                  persisted_row with
                  id = "m-asst-race-1";
                  content = "Raced";
                  provenance = operation_provenance "op-race-1" Terminal_result;
                }
              in
              let m_race2 =
                {
                  m_race1 with
                  fleet =
                    Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper
                      { messages = [ race_row ]; has_more = false; next_cursor = None }
                      m_race1.fleet;
                }
              in
              let race_buf = Fleet_state.String_map.find keeper m_race2.fleet.chat_streams in
              Alcotest.(check bool)
                "persisted history racing ahead retires active observer buffer" false
                race_buf.active;
              Alcotest.(check bool)
                "persisted history racing ahead marks observer buffer ended" true
                race_buf.ended;
              Alcotest.(check bool)
                "raced history produces zero duplicate Section_stream" false
                (List.exists
                   (function
                     | Chat_transcript.Section_stream _ -> true
                     | Chat_transcript.Section_history _
                     | Chat_transcript.Section_active_turn _
                     | Chat_transcript.Section_pending _ ->
                         false)
                   (Chat_transcript.project_transcript ~model:m_race2 ~keeper)))
      ; Alcotest.test_case
            "observer handoff after direct transport EOF/detach vs terminal completion and bounded seen_positions"
            `Quick
            (fun () ->
              let t0 = Clock.Mono.of_ns 2_000_000L in
              let keeper = "alpha" in
              let m0 =
                let m =
                  Model.initial ~auth_session:Rbac.admin_session
                    ~cols:140 ~rows:40 ()
                in
                let fleet =
                  m.fleet
                  |> Fleet_roster.apply_keepers ~observed_at:t0
                       [ sample_keeper keeper ]
                  |> Fleet_roster.select_keeper keeper
                  |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
                  |> Fleet_turns.update_chat_control_token ~keeper ~token:"ctrl-1"
                in
                {
                  m with
                  nav = { m.nav with workspace = Nav.Keepers; inspector = None };
                  fleet;
                }
              in
              let step_direct m ~request_id ~seq chunk =
                Update.step ~now:t0 m
                  (Msg.Chat_stream_chunk
                     {
                       epoch = m.epoch;
                       keeper;
                       request_id;
                       is_btw = false;
                       position = Option.map (fun seq -> Chat_frame_position.first ~seq) seq;
                       chunk;
                     })
              in
              let step_observer m ~operation_id ~seq chunk =
                Update.step ~now:t0 m
                  (Msg.Sse_event
                     {
                       epoch = m.epoch;
                       event =
                         Msg.Sse_observer_delivery
                           {
                             cursor = seq;
                             decoded =
                               Wire_observer.Event
                                 (Wire_observer.Keeper_chat_stream_frame
                                    {
                                      keeper;
                                      operation_id;
                                      position = Option.map (fun seq -> Chat_frame_position.first ~seq) seq;
                                      frame = None;
                                      chunk = Some chunk;
                                      at_unix = 1795252100.0;
                                    });
                           };
                     })
              in
              (* (a) Direct POST stream -> Chunk_accepted + Chunk_text_delta (seq=1)
                 -> transport EOF (Chat_stream_done Error Stream_eof without terminal)
                 -> observer dup seq=1 skipped + seq=2 applied + tool_start + turn_done. *)
              let m_sent, _ =
                let m_draft = { m0 with drafts = Drafts.insert_text "hello" m0.drafts } in
                Update.execute_action ~now:t0 m_draft Keymap.Submit_followup
              in
              let req_id =
                match Drafts.pending_txs_for_keeper ~keeper m_sent.drafts with
                | tx :: _ -> tx.request_id
                | [] -> Alcotest.fail "expected pending tx from Submit_chat"
              in
              let op_eof = "op-eof-1" in
              let m_acc, _ =
                step_direct m_sent ~request_id:req_id ~seq:None
                  (Wire_chat_stream.Chunk_accepted
                     {
                       operation_id = op_eof;
                       queued_count = 0;
                       state = Keeper_chat_operation.State_name.Running;
                       interactive_outcome = None;
                       control_token = None;
                     })
              in
              let m_d1, _ =
                step_direct m_acc ~request_id:req_id ~seq:(Some 1)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some op_eof;
                       delta = "Hel";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let buf_d1 = Fleet_state.String_map.find keeper m_d1.fleet.chat_streams in
              Alcotest.(check bool) "direct seq=1 recorded in seen_positions" true
                (Fleet_state.Position_set.mem (Chat_frame_position.first ~seq:1) buf_d1.seen_positions);
              Alcotest.(check bool) "direct stream terminal_seen=false before terminal"
                false buf_d1.terminal_seen;
              (* One event can produce several frames: a second frame of a
                 seen event is new, the same position again is not. *)
              let text_of fleet =
                (Fleet_state.String_map.find keeper fleet.Fleet_state.chat_streams).text
              in
              let second_frame = { Chat_frame_position.seq = 1; index = 1 } in
              let more =
                Wire_chat_stream.Chunk_text_delta
                  {
                    operation_id = Some op_eof;
                    delta = "lo";
                    owner = Wire_chat_journal.Server_text;
                  }
              in
              let with_second =
                Fleet_chat_stream.apply_chat_stream_chunk ~position:second_frame ~keeper
                  ~request_id:req_id more m_d1.fleet
              in
              Alcotest.(check string) "another frame of a seen event applies" "Hello"
                (text_of with_second);
              Alcotest.(check string) "the same position again is a duplicate" "Hello"
                (text_of
                   (Fleet_chat_stream.apply_chat_stream_chunk ~position:second_frame ~keeper
                      ~request_id:req_id more with_second));
              let m_eof, _ =
                Update.step ~now:t0 m_d1
                  (Msg.Chat_stream_done
                     {
                       epoch = m_d1.epoch;
                       keeper;
                       request_id = req_id;
                       is_btw = false;
                       result = Error (Msg.Transport Health.Stream_eof);
                     })
              in
              let buf_eof = Fleet_state.String_map.find keeper m_eof.fleet.chat_streams in
              Alcotest.(check bool) "transport EOF sets active=false" false buf_eof.active;
              Alcotest.(check bool) "transport EOF sets ended=true" true buf_eof.ended;
              Alcotest.(check bool) "transport EOF keeps terminal_seen=false" false
                buf_eof.terminal_seen;
              Alcotest.(check bool) "transport EOF keeps from_observer=false" false
                buf_eof.from_observer;
              (* Observer replay of seq=1 is deduplicated with 0 cmds and no double-append. *)
              let m_obs_dup, cmds_obs_dup =
                step_observer m_eof ~operation_id:op_eof ~seq:(Some 1)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some op_eof;
                       delta = "Hel";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let buf_obs_dup =
                Fleet_state.String_map.find keeper m_obs_dup.fleet.chat_streams
              in
              Alcotest.(check string) "observer dup seq=1 after EOF does not double-append"
                "Hel" buf_obs_dup.text;
              Alcotest.(check int) "observer dup seq=1 emits 0 cmds" 0
                (List.length cmds_obs_dup);
              (* Observer seq=2 takes over cleanly, preserving accumulated text and ownership. *)
              let m_obs2, _ =
                step_observer m_obs_dup ~operation_id:op_eof ~seq:(Some 2)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some op_eof;
                       delta = "lo";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let buf_obs2 = Fleet_state.String_map.find keeper m_obs2.fleet.chat_streams in
              Alcotest.(check bool) "handoff flips from_observer=true" true
                buf_obs2.from_observer;
              Alcotest.(check bool) "handoff restores active=true" true buf_obs2.active;
              Alcotest.(check bool) "handoff clears ended=false" false buf_obs2.ended;
              Alcotest.(check bool) "handoff keeps terminal_seen=false" false
                buf_obs2.terminal_seen;
              Alcotest.(check (option string)) "handoff clears last_error" None
                buf_obs2.last_error;
              Alcotest.(check string) "handoff produces exact combined text without dup"
                "Hello" buf_obs2.text;
              (* Post-handoff guards remain consistent for from_observer=true. *)
              Alcotest.(check bool)
                "handed-off observer buffer is not a local interrupt target" true
                (Option.is_none
                   (Chat_live_phase.explicit_interrupt_target ~model:m_obs2
                      ~keeper None));
              Alcotest.(check bool)
                "handed-off observer buffer is not an Esc interrupt target" true
                (Option.is_none
                   (Chat_live_phase.escape_interrupt_target ~model:m_obs2 ~keeper));
              Alcotest.(check bool)
                "handed-off observer buffer is not steerable as own direct stream" true
                (match Chat_submit.resolve_steer ~keeper m_obs2 with
                | Chat_submit.Steer_refused
                    (Chat_submit.Steer_turn_not_cuttable | Chat_submit.Steer_no_turn_row) ->
                    true
                | Chat_submit.Steer_own _ | Chat_submit.Steer_autonomous_turn _
                | Chat_submit.Steer_refused Chat_submit.Steer_no_control_token ->
                    false);
              Alcotest.(check bool)
                "chat_status_fetches still polls Confirming_delivery tx after observer handoff"
                true
                (List.exists
                   (function
                     | Cmd.Http_get
                         {
                           req = Cmd.Get_chat_status { keeper = k; operation_id };
                           _;
                         } ->
                         String.equal k keeper && String.equal operation_id op_eof
                     | _ -> false)
                   (View_fetches.chat_status_fetches ~keeper m_obs2));
              (* Observer tool_start + turn_done finish the handed-off stream cleanly. *)
              let m_obs3, _ =
                step_observer m_obs2 ~operation_id:op_eof ~seq:(Some 3)
                  (Wire_chat_stream.Chunk_tool_start
                     {
                       operation_id = Some op_eof;
                       tool_use_id = "tu-handoff-1";
                       provider_tool_call_id = None;
                       stream_scope = Some 0;
                       tool_name = "masc_status";
                       args_preview = None;
                     })
              in
              let m_obs4, cmds_obs4 =
                step_observer m_obs3 ~operation_id:op_eof ~seq:(Some 4)
                  (Wire_chat_stream.Chunk_turn_done
                     { operation_id = Some op_eof; turn_ref = None; reply = None })
              in
              let buf_obs4 = Fleet_state.String_map.find keeper m_obs4.fleet.chat_streams in
              Alcotest.(check int) "observer tool_start applied after handoff" 1
                (List.length buf_obs4.tools);
              Alcotest.(check bool) "observer turn_done sets active=false" false
                buf_obs4.active;
              Alcotest.(check bool) "observer turn_done sets ended=true" true
                buf_obs4.ended;
              Alcotest.(check bool) "observer turn_done sets terminal_seen=true" true
                buf_obs4.terminal_seen;
              Alcotest.(check string) "observer turn_done preserves combined text"
                "Hello" buf_obs4.text;
              Alcotest.(check bool)
                "observer turn_done after handoff emits Get_chat_history" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = k; _ }; _ } ->
                         String.equal k keeper
                     | _ -> false)
                   cmds_obs4);
              let m_obs_late, cmds_obs_late =
                step_observer m_obs4 ~operation_id:op_eof ~seq:(Some 5)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some op_eof;
                       delta = "LATE";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let buf_obs_late =
                Fleet_state.String_map.find keeper m_obs_late.fleet.chat_streams
              in
              Alcotest.(check string) "late observer delta after terminal_seen ignored"
                "Hello" buf_obs_late.text;
              Alcotest.(check int) "late observer delta after terminal_seen emits 0 cmds" 0
                (List.length cmds_obs_late);
              (* Direct finish_chat_stream with error clears last_error on observer takeover. *)
              let fleet_err_takeover =
                m0.fleet
                |> Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-err-eof"
                |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-err-eof"
                     (Wire_chat_stream.Chunk_accepted
                        {
                          operation_id = "op-err-eof";
                          queued_count = 0;
                          state = Keeper_chat_operation.State_name.Running;
                          interactive_outcome = None;
                          control_token = None;
                        })
                |> Fleet_chat_stream.finish_chat_stream ~keeper ~request_id:"req-err-eof"
                     ~error:(Some "socket reset")
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-err-eof" ~position:(Some (Chat_frame_position.first ~seq:10))
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-err-eof";
                          delta = "Recovered";
                          owner = Wire_chat_journal.Server_text;
                        })
              in
              let buf_err_takeover =
                Fleet_state.String_map.find keeper fleet_err_takeover.chat_streams
              in
              Alcotest.(check (option string))
                "observer takeover clears transport last_error" None
                buf_err_takeover.last_error;
              Alcotest.(check string) "observer takeover appends text after error EOF"
                "Recovered" buf_err_takeover.text;
              (* (b) Direct start_chat_stream -> Chunk_accepted + delta -> detach_chat_streams
                 -> observer takeover cleanly resumes without duplicate seq. *)
              let fleet_detached =
                m0.fleet
                |> Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-det-1"
                |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-det-1"
                     (Wire_chat_stream.Chunk_accepted
                        {
                          operation_id = "op-det-1";
                          queued_count = 0;
                          state = Keeper_chat_operation.State_name.Running;
                          interactive_outcome = None;
                          control_token = None;
                        })
                |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-det-1"
                     ~position:(Chat_frame_position.first ~seq:1)
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-det-1";
                          delta = "Before ";
                          owner = Wire_chat_journal.Server_text;
                        })
                |> Fleet_chat_stream.detach_chat_streams
              in
              let buf_det0 =
                Fleet_state.String_map.find keeper fleet_detached.chat_streams
              in
              Alcotest.(check bool) "detach_chat_streams sets active=false" false
                buf_det0.active;
              Alcotest.(check bool) "detach_chat_streams sets ended=true" true
                buf_det0.ended;
              Alcotest.(check bool) "detach_chat_streams keeps terminal_seen=false" false
                buf_det0.terminal_seen;
              let fleet_det_resumed =
                fleet_detached
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-det-1" ~position:(Some (Chat_frame_position.first ~seq:1))
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-det-1";
                          delta = "Before ";
                          owner = Wire_chat_journal.Server_text;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-det-1" ~position:(Some (Chat_frame_position.first ~seq:2))
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-det-1";
                          delta = "After";
                          owner = Wire_chat_journal.Server_text;
                        })
              in
              let buf_det1 =
                Fleet_state.String_map.find keeper fleet_det_resumed.chat_streams
              in
              Alcotest.(check bool) "observer takes over detached direct stream" true
                buf_det1.from_observer;
              Alcotest.(check bool) "resumed detached stream is active" true
                buf_det1.active;
              Alcotest.(check string)
                "resumed detached stream dedups seq=1 and appends seq=2"
                "Before After" buf_det1.text;
              (* (c) Direct start_chat_stream -> Chunk_accepted -> Chunk_turn_done
                 (terminal_seen = true) -> subsequent observer delta for same op ignored. *)
              let m_term0 =
                {
                  m0 with
                  fleet =
                    Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-term-1"
                      m0.fleet;
                }
              in
              let m_term1, _ =
                step_direct m_term0 ~request_id:"req-term-1" ~seq:None
                  (Wire_chat_stream.Chunk_accepted
                     {
                       operation_id = "op-term-1";
                       queued_count = 0;
                       state = Keeper_chat_operation.State_name.Running;
                       interactive_outcome = None;
                       control_token = None;
                     })
              in
              let m_term2, _ =
                step_direct m_term1 ~request_id:"req-term-1" ~seq:(Some 1)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some "op-term-1";
                       delta = "Direct done";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let m_term3, _ =
                step_direct m_term2 ~request_id:"req-term-1" ~seq:(Some 2)
                  (Wire_chat_stream.Chunk_turn_done
                     {
                       operation_id = Some "op-term-1";
                       turn_ref = None;
                       reply = None;
                     })
              in
              let buf_term3 =
                Fleet_state.String_map.find keeper m_term3.fleet.chat_streams
              in
              Alcotest.(check bool) "direct turn_done sets terminal_seen=true" true
                buf_term3.terminal_seen;
              let m_term_obs, cmds_term_obs =
                step_observer m_term3 ~operation_id:"op-term-1" ~seq:(Some 3)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some "op-term-1";
                       delta = "SHOULD_IGNORE";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let buf_term_obs =
                Fleet_state.String_map.find keeper m_term_obs.fleet.chat_streams
              in
              Alcotest.(check string)
                "observer delta after direct Chunk_turn_done is ignored"
                "Direct done" buf_term_obs.text;
              Alcotest.(check bool)
                "observer delta after direct Chunk_turn_done leaves from_observer=false"
                false buf_term_obs.from_observer;
              Alcotest.(check bool)
                "observer delta after direct Chunk_turn_done leaves active=false"
                false buf_term_obs.active;
              Alcotest.(check int)
                "observer delta after direct Chunk_turn_done emits 0 cmds" 0
                (List.length cmds_term_obs);
              (* Direct Chunk_error also sets terminal_seen=true and blocks observer replay. *)
              let fleet_err_term =
                m0.fleet
                |> Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-err-term"
                |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-err-term"
                     (Wire_chat_stream.Chunk_accepted
                        {
                          operation_id = "op-err-term";
                          queued_count = 0;
                          state = Keeper_chat_operation.State_name.Running;
                          interactive_outcome = None;
                          control_token = None;
                        })
                |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-err-term"
                     (Wire_chat_stream.Chunk_error
                        {
                          operation_id = Some "op-err-term";
                          code = Some "failed";
                          message = "boom";
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-err-term" ~position:(Some (Chat_frame_position.first ~seq:1))
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-err-term";
                          delta = "NOPE";
                          owner = Wire_chat_journal.Server_text;
                        })
              in
              let buf_err_term =
                Fleet_state.String_map.find keeper fleet_err_term.chat_streams
              in
              Alcotest.(check bool) "direct Chunk_error sets terminal_seen=true" true
                buf_err_term.terminal_seen;
              Alcotest.(check string) "observer delta after direct Chunk_error ignored"
                "" buf_err_term.text;
              (* Inactive direct buffer on op-term-1 allows observer takeover for a NEW op-other. *)
              let m_new_op, _ =
                step_observer m_term3 ~operation_id:"op-new-2" ~seq:(Some 1)
                  (Wire_chat_stream.Chunk_text_delta
                     {
                       operation_id = Some "op-new-2";
                       delta = "New op";
                       owner = Wire_chat_journal.Server_text;
                     })
              in
              let buf_new_op =
                Fleet_state.String_map.find keeper m_new_op.fleet.chat_streams
              in
              Alcotest.(check bool) "observer takes over for different op when direct inactive"
                true buf_new_op.from_observer;
              Alcotest.(check string) "new op text streamed" "New op" buf_new_op.text;
              (* (d) Persisted history terminal after transport EOF seals terminal_seen=true
                 so delayed observer frames do not revive an already-persisted op. *)
              let persisted_eof_row : Wire_chat_history.chat_message =
                {
                  id = "m-asst-eof-hist";
                  role = Wire_chat_history.Role_assistant;
                  content = "Final persisted";
                  ts_unix = 1795252110.0;
                  turn_ref = None;
                  model_used = None;
                  tool_call_id = None;
                  tool_call_name = None;
                  execution_id = None;
                  provenance = operation_provenance op_eof Terminal_result;
                  failure_kind = None;
                  thinking = None;
                  retained_images = [];
                  tool_meta = None;
                  trace_tools = [];
                }
              in
              let fleet_eof_hist =
                m_eof.fleet
                |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper
                     {
                       messages = [ persisted_eof_row ];
                       has_more = false;
                       next_cursor = None;
                     }
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:op_eof ~position:(Some (Chat_frame_position.first ~seq:2))
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some op_eof;
                          delta = "STALE";
                          owner = Wire_chat_journal.Server_text;
                        })
              in
              let buf_eof_hist =
                Fleet_state.String_map.find keeper fleet_eof_hist.chat_streams
              in
              Alcotest.(check bool)
                "persisted history terminal sets terminal_seen=true on EOF buffer" true
                buf_eof_hist.terminal_seen;
              Alcotest.(check string)
                "delayed observer delta after persisted history is ignored"
                "Hel" buf_eof_hist.text;
              (* (f) 3-member coalesced batch preserves execution_id across
                 KEEPER_RUNTIME_ATTEMPT_STARTED for all siblings and retires
                 cleanly against primary's persisted Terminal_result row. *)
              let fleet_batch =
                Fleet_state.empty
                (* seq 0: RUN_STARTED for all 3 members *)
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-1" ~position:(Some (Chat_frame_position.first ~seq:0))
                     (Wire_chat_stream.Chunk_run_started
                        { operation_id = Some "op-batch-1" })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-2" ~position:(Some (Chat_frame_position.first ~seq:0))
                     (Wire_chat_stream.Chunk_run_started
                        { operation_id = Some "op-batch-2" })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-3" ~position:(Some (Chat_frame_position.first ~seq:0))
                     (Wire_chat_stream.Chunk_run_started
                        { operation_id = Some "op-batch-3" })
                (* seq 1: KEEPER_CHAT_BATCH_BOUND for all 3 members *)
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-1" ~position:(Some (Chat_frame_position.first ~seq:1))
                     (Wire_chat_stream.Chunk_batch_bound
                        {
                          operation_id = "op-batch-1";
                          execution_id = "op-batch-1";
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-2" ~position:(Some (Chat_frame_position.first ~seq:1))
                     (Wire_chat_stream.Chunk_batch_bound
                        {
                          operation_id = "op-batch-2";
                          execution_id = "op-batch-1";
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-3" ~position:(Some (Chat_frame_position.first ~seq:1))
                     (Wire_chat_stream.Chunk_batch_bound
                        {
                          operation_id = "op-batch-3";
                          execution_id = "op-batch-1";
                        })
                (* seq 2: KEEPER_RUNTIME_ATTEMPT_STARTED for all 3 members *)
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-1" ~position:(Some (Chat_frame_position.first ~seq:2))
                     (Wire_chat_stream.Chunk_runtime_attempt_started
                        {
                          operation_id = Some "op-batch-1";
                          runtime_id = Some "rt-1";
                          attempt_index = Some 1;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-2" ~position:(Some (Chat_frame_position.first ~seq:2))
                     (Wire_chat_stream.Chunk_runtime_attempt_started
                        {
                          operation_id = Some "op-batch-2";
                          runtime_id = Some "rt-1";
                          attempt_index = Some 1;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-3" ~position:(Some (Chat_frame_position.first ~seq:2))
                     (Wire_chat_stream.Chunk_runtime_attempt_started
                        {
                          operation_id = Some "op-batch-3";
                          runtime_id = Some "rt-1";
                          attempt_index = Some 1;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-3" ~position:(Some (Chat_frame_position.first ~seq:3))
                     (Wire_chat_stream.Chunk_text_delta
                        {
                          operation_id = Some "op-batch-3";
                          delta = "Batch reply";
                          owner = Wire_chat_journal.Server_text;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-batch-3" ~position:(Some (Chat_frame_position.first ~seq:4))
                     (Wire_chat_stream.Chunk_turn_done
                        {
                          operation_id = Some "op-batch-3";
                          turn_ref = None;
                          reply = None;
                        })
              in
              let buf_batch =
                Fleet_state.String_map.find keeper fleet_batch.chat_streams
              in
              Alcotest.(check (option string))
                "3-member batch preserves primary execution_id across attempt start"
                (Some "op-batch-1") buf_batch.execution_id;
              Alcotest.(check string)
                "sibling attempt starts did not wipe batch reply text"
                "Batch reply" buf_batch.text;
              let primary_persisted : Wire_chat_history.chat_message =
                {
                  persisted_eof_row with
                  id = "m-batch-primary-reply";
                  content = "Batch reply";
                  provenance =
                    operation_provenance "op-batch-1" Terminal_result;
                }
              in
              Alcotest.(check bool)
                "3-member batch stream retires when primary Terminal_result is in history"
                true
                (Chat_live_phase.stream_reply_already_persisted
                   [ primary_persisted ] buf_batch);
              (* (g) Terminal_effect_settled (wire label "external_effect_completed")
                 connector turn ignores discarded diagnostic prose and retires cleanly
                 once its tool row is in history. *)
              let fleet_tool_only =
                Fleet_state.empty
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-ext-effect" ~position:(Some (Chat_frame_position.first ~seq:0))
                     (Wire_chat_stream.Chunk_run_started
                        { operation_id = Some "op-ext-effect" })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-ext-effect" ~position:(Some (Chat_frame_position.first ~seq:1))
                     (Wire_chat_stream.Chunk_tool_start
                        {
                          operation_id = Some "op-ext-effect";
                          tool_use_id = "tu-ext-1";
                          provider_tool_call_id = None;
                          stream_scope = Some 1;
                          tool_name = "masc_surface_post";
                          args_preview = None;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-ext-effect" ~position:(Some (Chat_frame_position.first ~seq:2))
                     (Wire_chat_stream.Chunk_reply_details
                        {
                          operation_id = Some "op-ext-effect";
                          reply = "discarded internal diagnostic";
                          turn_outcome = Some "external_effect_completed";
                          turn_ref = None;
                        })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-ext-effect" ~position:(Some (Chat_frame_position.first ~seq:3))
                     (Wire_chat_stream.Chunk_external_effect_completed
                        { operation_id = Some "op-ext-effect" })
                |> Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                     ~operation_id:"op-ext-effect" ~position:(Some (Chat_frame_position.first ~seq:4))
                     (Wire_chat_stream.Chunk_turn_done
                        {
                          operation_id = Some "op-ext-effect";
                          turn_ref = None;
                          reply = None;
                        })
              in
              let buf_tool_only =
                Fleet_state.String_map.find keeper fleet_tool_only.chat_streams
              in
              Alcotest.(check string)
                "terminal_effect_settled does not copy discarded diagnostic prose"
                "" buf_tool_only.text;
              Alcotest.(check bool) "tool_only_settled is marked true" true
                buf_tool_only.tool_only_settled;
              let persisted_tool_row : Wire_chat_history.chat_message =
                {
                  persisted_eof_row with
                  id = "m-tool-ext-1";
                  role = Wire_chat_history.Role_tool;
                  content = "{\"ok\":true}";
                  tool_call_name = Some "masc_surface_post";
                  provenance =
                    operation_provenance "op-ext-effect"
                      (Tool_delivery { ordinal = 0 });
                }
              in
              Alcotest.(check bool)
                "tool-only stream retires once its persisted tool row lands in history"
                true
                (Chat_live_phase.stream_reply_already_persisted
                   [ persisted_tool_row ] buf_tool_only);
              (* (e) seen_positions stays bounded at Chat_stream_buffer.max_seen_positions by pruning oldest. *)
              let overflow = 10 in
              let total_seqs = Chat_stream_buffer.max_seen_positions + overflow in
              let fleet_bounded =
                let rec loop i fl =
                  if i > total_seqs then fl
                  else
                    let fl' =
                      Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper
                        ~operation_id:"op-bounded" ~position:(Some (Chat_frame_position.first ~seq:i))
                        (Wire_chat_stream.Chunk_text_delta
                           {
                             operation_id = Some "op-bounded";
                             delta = "";
                             owner = Wire_chat_journal.Server_text;
                           })
                        fl
                    in
                    loop (i + 1) fl'
                in
                loop 1 m0.fleet
              in
              let buf_bounded =
                Fleet_state.String_map.find keeper fleet_bounded.chat_streams
              in
              Alcotest.(check int) "seen_positions cardinal capped at max_seen_positions"
                Chat_stream_buffer.max_seen_positions
                (Fleet_state.Position_set.cardinal buf_bounded.seen_positions);
              Alcotest.(check bool) "oldest seq pruned when exceeding max_seen_positions"
                false (Fleet_state.Position_set.mem (Chat_frame_position.first ~seq:1) buf_bounded.seen_positions);
              Alcotest.(check bool) "newest seq retained when exceeding max_seen_positions"
                true (Fleet_state.Position_set.mem (Chat_frame_position.first ~seq:total_seqs) buf_bounded.seen_positions))
      ; Alcotest.test_case
            "R6: wire_observer decodes dashboard_observation, schedule & pending-confirm invalidations"
            `Quick
            (fun () ->
              let check_ok label json pred =
                match Wire_observer.event_of_json json with
                | Ok ev -> Alcotest.(check bool) label true (pred ev)
                | Error err -> Alcotest.fail (label ^ ": " ^ err)
              in
              check_ok "dashboard_observation via workspace_dataset_changed"
                (`Assoc
                   [
                     ("type", `String "workspace_dataset_changed");
                     ("dataset", `String "dashboard_observation");
                     ("topic", `String "logs");
                     ("scope", `String "workspace");
                   ])
                (function
                  | Wire_observer.Observation_changed { topic = `Logs; _ } -> true
                  | _ -> false);
              check_ok "schedule_store_invalidated maps to Schedule_store_changed"
                (`Assoc [ ("type", `String "schedule_store_invalidated") ])
                (function
                  | Wire_observer.Schedule_store_changed -> true
                  | _ -> false);
              check_ok
                "operator_pending_confirm_invalidated maps to Pending_confirms_changed"
                (`Assoc
                   [ ("type", `String "operator_pending_confirm_invalidated") ])
                (function
                  | Wire_observer.Pending_confirms_changed -> true
                  | _ -> false))
      ] )
  ]
