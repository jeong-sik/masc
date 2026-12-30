open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_verifier_regressions () =
  (* P1-3: Keeper_asks_changed and Agent_input_required emit single global Get_asks *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let _, cmds_ask1 =
    Update.step ~now:t0 m0
      (Msg.Sse_event
         {
           epoch = m0.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 1;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Approval_changed
                        (Wire_observer.Keeper_asks_changed { keeper = "alpha" }));
               };
         })
  in
  Alcotest.(check int) "Keeper_asks_changed emits 1 global Get_asks" 1
    (List.length cmds_ask1);
  let check_global_asks_cmd label cmds =
    match cmds with
    | [ Cmd.Http_get { req; _ } ]
      when String.equal (Cmd.get_request_path req)
             (Wire_approvals.keeper_asks_path ~include_resolved:false ()) ->
        ()
    | [ Cmd.Http_get _ ]
    | [
        ( Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ );
      ]
    | []
    | _ :: _ :: _ ->
        Alcotest.fail (label ^ ": expected single global Get_asks")
  in
  check_global_asks_cmd "Keeper_asks_changed" cmds_ask1;
  let _, cmds_ask2 =
    Update.step ~now:t0 m0
      (Msg.Sse_event
         {
           epoch = m0.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 2;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Agent_core
                        {
                          kind =
                            Wire_observer.Agent_input_required
                              {
                                elapsed_s = 0.5;
                                request_id = "r1";
                                question = "Proceed?";
                              };
                          agent = Some "beta";
                          tool = None;
                          task = None;
                          turn = None;
                          tool_use_id = None;
                          at_unix = 100.0;
                          run_id = None;
                          execution_id = None;
                        });
               };
         })
  in
  check_global_asks_cmd "Agent_input_required" cmds_ask2;

  (* P1-4: Failed_retryable not overwritten by clean EOF; duplicate prompt not
     falsely confirmed by pre-existing history; /btw finalizes cleanly on EOF *)
  let old_user_msg : Wire_chat_history.chat_message =
    {
      id = "old-u1";
      role = Wire_chat_history.Role_user;
      content = "continue";
      ts_unix = 10.0;
      turn_ref = None;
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
    }
  in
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
                 result =
                   Ok
                     {
                       messages = [ old_user_msg ];
                       has_more = false;
                       next_cursor = None;
                     };
               };
         })
  in
  let m_dup =
    { m_hist with drafts = Drafts.insert_text "continue" m_hist.drafts }
  in
  let m_dup, _ = Update.execute_action ~now:t0 m_dup Keymap.Submit_followup in
  let dup_tx_id =
    match Drafts.active_tx_for_keeper ~keeper:"alpha" m_dup.drafts with
    | Some tx -> tx.request_id
    | None -> Alcotest.fail "missing dup tx"
  in
  let m_dup, _ =
    Update.step ~now:t1 m_dup
      (Msg.Chat_stream_chunk
         {
           epoch = m_dup.epoch;
           keeper = "alpha";
           request_id = dup_tx_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = "op-dup";
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Running;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  (* Re-reading history containing ONLY old-u1 must NOT confirm new "continue" *)
  let m_dup_stale, _ =
    Update.step ~now:t1 m_dup
      (Msg.Http_reply
         {
           epoch = m_dup.epoch;
           reply =
             Msg.Reply_chat_history
               {
                 keeper = "alpha";
                 result =
                   Ok
                     {
                       messages = [ old_user_msg ];
                       has_more = false;
                       next_cursor = None;
                     };
               };
         })
  in
  Alcotest.(check bool) "old identical message does not falsely confirm new tx"
    true (Drafts.has_active_tx_for ~keeper:"alpha" m_dup_stale.drafts);
  (* A stream failure after acceptance leaves the durable operation unconfirmed. *)
  let m_err, _ =
    Update.step ~now:t1 m_dup_stale
      (Msg.Chat_stream_chunk
         {
           epoch = m_dup_stale.epoch;
           keeper = "alpha";
           request_id = dup_tx_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_error
               { operation_id = Some "op-dup"; code = Some "503"; message = "busy" };
         })
  in
  let m_err_eof, _ =
    Update.step ~now:t2 m_err
      (Msg.Chat_stream_done
         {
           epoch = m_err.epoch;
           keeper = "alpha";
           request_id = dup_tx_id;
           is_btw = false;
           result = Ok ();
         })
  in
  let final_state =
    match
      List.find_opt
        (fun (tx : Drafts.pending_message) -> String.equal tx.request_id dup_tx_id)
        m_err_eof.drafts.pending_txs
    with
    | Some tx -> tx.state
    | None -> Alcotest.fail "missing dup tx after error EOF"
  in
  Alcotest.(check bool) "stream failure after acceptance waits for operation evidence" true
    (Drafts.equal_tx_state final_state Drafts.Confirming_delivery);
  (* A checkpoint reply remains provisional through cancellation and retry. *)
  let m_btw, _ = Update.execute_slash ~now:t0 m_hist (Slash.Btw "ping") in
  let btw_id =
    match m_btw.drafts.btw with
    | Drafts.Btw_sending { request_id; _ } -> request_id
    | Drafts.Btw_idle | Drafts.Btw_streaming _
    | Drafts.Btw_answered _ | Drafts.Btw_failed _ ->
        Alcotest.fail "expected Btw_sending"
  in
  let chunk (m : Model.t) chunk =
    Update.step ~now:t1 m
      (Msg.Chat_stream_chunk
         { epoch = m.epoch; keeper = "alpha"; request_id = btw_id
         ; is_btw = true; position = None; chunk })
    |> fst
  in
  let operation_id = Some "op-b" in
  let reply m reply =
    chunk m (Wire_chat_stream.Chunk_reply_details
      { reply; operation_id; turn_outcome = None; turn_ref = None })
  in
  let provisional = reply m_btw "checkpoint" in
  (match provisional.drafts.btw with
   | Drafts.Btw_streaming { request_id; buffer; _ } ->
       Alcotest.(check string) "request kept" btw_id request_id;
       Alcotest.(check string) "provisional reply" "checkpoint" buffer
   | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_answered _ | Drafts.Btw_failed _ ->
       Alcotest.fail "checkpoint ended /btw");
  let cancelled = chunk provisional (Wire_chat_stream.Chunk_run_cancelled { operation_id }) in
  (match cancelled.drafts.btw with
   | Drafts.Btw_failed { reason; _ } -> Alcotest.(check string) "reason" "Cancelled" reason
   | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _ | Drafts.Btw_answered _ ->
       Alcotest.fail "cancellation was ignored");
  let continued = chunk provisional (Wire_chat_stream.Chunk_run_started { operation_id }) in
  let finished =
    chunk (reply continued "final")
      (Wire_chat_stream.Chunk_turn_done { operation_id; turn_ref = None; reply = None })
  in
  (match finished.drafts.btw with
   | Drafts.Btw_answered { reply; _ } -> Alcotest.(check string) "reply" "final" reply
   | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _ | Drafts.Btw_failed _ ->
       Alcotest.fail "expected /btw answer after operation settlement");
  let cut, _ =
    Update.step ~now:t2 provisional
      (Msg.Chat_stream_done
         { epoch = provisional.epoch; keeper = "alpha"; request_id = btw_id
         ; is_btw = true; result = Ok () })
  in
  (match cut.drafts.btw with
   | Drafts.Btw_failed _ -> ()
   | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _ | Drafts.Btw_answered _ ->
       Alcotest.fail "EOF must not publish a checkpoint as the answer");

  (* P1-5: Live server routes + Goal confirmation strip dives instead of fabricating *)
  Alcotest.(check string) "Get_artifacts path"
    Masc_tui_protocol.Wire_artifacts.published_artifacts_path
    (Cmd.get_request_path (Cmd.Get_artifacts { generation = 0 }));
  let decision via = Cmd.Post_gate_resolution { id = "g1"; via; approved = true; reason = None } in
  Alcotest.(check string) "dashboard Gate decision"
    "/api/v1/dashboard/gate/resolve" (Cmd.post_request_path (decision Dashboard_gate));
  Alcotest.(check string) "personal Keeper review"
    "/api/v1/keepers/patchbay-review" (Cmd.post_request_path (decision Keeper_review));
  Alcotest.(check bool) "route selection changes no decision fields" true
    (Yojson.Safe.equal (Cmd.post_request_body (decision Dashboard_gate))
       (Cmd.post_request_body (decision Keeper_review)));
  let board_post = Cmd.Post_board_create
    { modal_submission_id = 42; title = "t"; body = "b"; hearth = Some "goals"; attachment_ids = ["att-1"] } in
  Alcotest.(check string) "Post_board_create path" "/api/v1/tools/masc_board_post"
    (Cmd.post_request_path board_post);
  Alcotest.(check bool) "Board payload contains only the server fields" true
    (Yojson.Safe.equal (Cmd.post_request_body board_post)
       (`Assoc ["title", `String "t"; "body", `String "b"; "hearth", `String "goals";
                "attachment_ids", `List [`String "att-1"]]));
  Alcotest.(check string) "Post_task_cancel path"
    "/api/v1/dashboard/tasks/cancel"
    (Cmd.post_request_path
       (Cmd.Post_task_cancel
          {
            task_id = "t1";
            reason = None;
            expected_workspace =
              ({ base_path = "/repo"; masc_root = "/repo/.masc" }
                : Wire_common.expected_workspace);
          }));
  let m_goal, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply = Msg.Reply_planning_goals [ sample_goal () ];
         })
  in
  let m_goal_dived, cmds_goal =
    Update.execute_action ~now:t1 m_goal Keymap.Fast_approve_top
  in
  Alcotest.(check bool) "Goal fast-approve jumps to zoomed Goal instead of posting fake tokens"
    true
    (Option.is_none (Model.active_inspector m_goal_dived)
     && Nav.equal_workspace m_goal_dived.nav.workspace Nav.Work
     && Nav.equal_work_tab m_goal_dived.work.active_tab Nav.Work_pipeline
     && m_goal_dived.nav.zoomed
     &&
     match Work_store.selected_goal m_goal_dived.work with
     | Some g -> String.equal g.id "g-1"
     | None -> false);
  let is_http_post = function
    | Cmd.Http_post _ -> true
    | Cmd.Http_get _
    | Cmd.Http_put _ | Cmd.Http_delete _
    | Cmd.Http_post_stream _
    | Cmd.Sync_streams _
    | Cmd.Open_keeper_gift_windows _
    | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
    | Cmd.Voice_cmd _
    | Cmd.Copy_clipboard _
    | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
    | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
    | Cmd.Start_local_server
    | Cmd.Restart_tui
    | Cmd.Quit _ ->
        false
  in
  let posted_fake = List.exists is_http_post cmds_goal in
  Alcotest.(check bool) "Goal fast-approve emits 0 POSTs" false posted_fake;

  (* P1-6: Settings keyboard actions (Space/Ctrl+S/Ctrl+E) & blocking System_gate *)
  let schema_bool : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-rt";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields =
              [
                {
                  table = "turn";
                  key = "enabled";
                  full_key = "turn.enabled";
                  label = "Enabled";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_bool;
                  value = Wire_config.Val_bool false;
                  default_value = Some (Wire_config.Val_bool false);
                  provenance = Wire_config.Prov_default;
                  value_state = Wire_config.Inherited;
                  shipped_value = None;
                  reload_scope = Wire_config.Hot_reload;
                  secret = false;
                  writable = true;
                };
              ];
          };
        ];
    }
  in
  let m_set0 =
    let config =
      Config_store.empty
      |> Config_store.set_focus_mode Config_store.All_incl_defaults
      |> Config_store.set_tab Nav.Settings_keepers_companies
      |> Config_store.apply_schema ~observed_at:t0 schema_bool
    in
    {
      m0 with
      config;
      nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_keepers_companies) };
    }
  in
  (* Toggle bool once -> dirty=1; toggle again -> unstages back to dirty=0 (P2-1) *)
  let m_set1, _ =
    Update.step ~now:t0 m_set0 (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "bool toggle 1 stages dirty=1" 1
    (Config_store.dirty_count m_set1.config);
  let m_set_back, _ =
    Update.step ~now:t0 m_set1 (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "bool toggle 2 unstages back to dirty=0" 0
    (Config_store.dirty_count m_set_back.config);
  (* From dirty=1, Space triggers dry_run preview & Ctrl+S triggers atomic save *)
  let is_patch_post ~want_dry_run = function
    | Cmd.Http_post { req; _ } -> (
        match req with
        | Cmd.Post_config_patch { patch; _ } -> Bool.equal patch.dry_run want_dry_run
        | _ -> false)
    | _ -> false
  in
  let _, cmds_space =
    Update.step ~now:t0 m_set1 (Msg.Key_event (char_key " "))
  in
  let has_space_post =
    List.exists
      (function Cmd.Http_post _ -> true | _ -> false)
      cmds_space
  in
  Alcotest.(check bool) "Space in Settings emits ZERO network POSTs" false
    has_space_post;
  let _, cmds_dry =
    Update.step ~now:t0 m_set1 (Msg.Key_event (char_key "d"))
  in
  let has_dry_run =
    List.exists (is_patch_post ~want_dry_run:true) cmds_dry
  in
  Alcotest.(check bool) "'d' in Settings triggers dry_run patch" true
    has_dry_run;
  let _, cmds_save =
    Update.step ~now:t0 m_set1 (Msg.Key_event (char_key ~ctrl:true "s"))
  in
  let has_save =
    List.exists (is_patch_post ~want_dry_run:false) cmds_save
  in
  Alcotest.(check bool) "Ctrl+S in Settings triggers atomic save" true has_save;
  (* Shrink to 30x10 and regrow preserves Settings overlay (non-destructive) *)
  let m_tiny, _ =
    Update.step ~now:t0 m_set1 (Msg.Resize { cols = 30; rows = 10 })
  in
  let m_grown, _ =
    Update.step ~now:t0 m_tiny (Msg.Resize { cols = 140; rows = 40 })
  in
  Alcotest.(check bool) "Resize shrink+grow preserves Settings overlay" true
    (Option.equal Nav.equal_overlay m_grown.nav.overlay
       (Some (Nav.Settings Nav.Settings_keepers_companies)));
  (* Esc cannot close Auth_gate, CAN close Media_viewer *)
  let m_auth =
    { m0 with nav = { m0.nav with overlay = Some (Nav.System_gate Nav.Auth_gate) } }
  in
  let m_auth_after, _ =
    Update.step ~now:t0 m_auth (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc does not dismiss Auth_gate" true
    (Option.equal Nav.equal_overlay m_auth_after.nav.overlay
       (Some (Nav.System_gate Nav.Auth_gate)));
  (* P2-1: Config target switch drops old schema & rejects stale target reply *)
  let cfg_sw =
    Config_store.set_target (Wire_config.Target_keeper "alpha") m_set1.config
  in
  Alcotest.(check int) "target switch clears old visible_fields" 0
    (List.length (Config_store.visible_fields cfg_sw));
  let cfg_stale = Config_store.apply_schema ~observed_at:t1 schema_bool cfg_sw in
  Alcotest.(check int) "stale runtime schema ignored after target switch" 0
    (List.length (Config_store.visible_fields cfg_stale));
  (* Keeper Dive > Config tab switches target & accepts keeper schema reply *)
  let m_with_rt =
    {
      m_hist with
      config =
        Config_store.empty |> Config_store.apply_schema ~observed_at:t0 schema_bool;
    }
  in
  let m_kchat, _ =
    Update.execute_slash ~now:t0 m_with_rt (Slash.Keeper (Some "alpha"))
  in
  (* Cycle prev tab 2x from Keeper_chat wraps Keeper_identity -> Keeper_config *)
  let m_kid, _ =
    Update.execute_action ~now:t0 m_kchat (Keymap.Sub_tab Keymap.Prev)
  in
  let m_kcfg, cmds_kcfg =
    Update.execute_action ~now:t0 m_kid (Keymap.Sub_tab Keymap.Prev)
  in
  Alcotest.(check bool) "Keeper_config switched target to Target_keeper alpha"
    true
    (Config_store.equal_config_target m_kcfg.config.target
       (Wire_config.Target_keeper "alpha"));
  let fetched_keeper_schema =
    List.exists
      (function
        | Cmd.Http_get { req; _ } ->
            String.equal (Cmd.get_request_path req)
              (Wire_config.config_schema_path (Wire_config.Target_keeper "alpha"))
        | Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            false)
      cmds_kcfg
  in
  Alcotest.(check bool) "Keeper_config fetches keeper schema even with fresh runtime schema"
    true fetched_keeper_schema;
  let keeper_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_keeper "alpha";
      keeper = Some "alpha";
      file_exists = true;
      file_sha256 = "sha-alpha";
      sections =
        [
          {
            id = "keeper";
            category = Wire_config.Cat_keepers_companies;
            title = "Keeper";
            fields =
              [
                {
                  table = "keeper";
                  key = "model";
                  full_key = "keeper.model";
                  label = "Model";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_string;
                  value = Wire_config.Val_string "claude-opus";
                  default_value = None;
                  provenance = Wire_config.Prov_keeper;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Next_turn;
                  secret = false;
                  writable = true;
                };
              ];
          };
        ];
    }
  in
  let m_kcfg_loaded, _ =
    Update.step ~now:t1 m_kcfg
      (Msg.Http_reply
         {
           epoch = m_kcfg.epoch;
           reply =
             Msg.Reply_config_schema
               { target = keeper_schema.target; meta = []; result = Ok keeper_schema };
         })
  in
  Alcotest.(check int) "Keeper_config visible_fields populated after reply" 1
    (List.length (Config_store.visible_fields m_kcfg_loaded.config));
  (* P2-2: Scrolling Work_inbox past asks onto tool approval clears selected_open_ask *)
  let w_mix =
    Work_store.empty
    |> Work_store.set_tab Nav.Work_inbox
    |> Work_store.apply_asks ~observed_at:t0 [ sample_ask () ]
    |> Work_store.apply_tool_approvals ~observed_at:t0 [ sample_tool_approval () ]
  in
  Alcotest.(check bool) "index 0 selects open ask" true
    (Option.is_some (Work_store.selected_open_ask w_mix));
  let w_mix1 = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 w_mix in
  Alcotest.(check bool) "index 1 (on tool approval) has selected_open_ask=None"
    true (Option.is_none (Work_store.selected_open_ask w_mix1))

let test_round2_store_regressions () =
  (* R2-P1-1: open_global_settings resets BOTH target AND active_tab to Settings_general_ui *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m_stale_tab =
    {
      m0 with
      config =
        Config_store.set_target (Wire_config.Target_keeper "alpha") m0.config
        |> Config_store.set_tab Nav.Settings_keepers_companies;
    }
  in
  let m_set, _ =
    Update.step ~now:t0 m_stale_tab (Msg.Key_event (char_key ","))
  in
  Alcotest.(check bool) "R2-P1-1 global Settings resets config.target" true
    (Config_store.equal_config_target m_set.config.target
       Wire_config.Target_runtime);
  Alcotest.(check bool) "R2-P1-1 global Settings resets config.active_tab to Tab 1"
    true
    (Nav.equal_settings_tab m_set.config.active_tab Nav.Settings_general_ui);
  Alcotest.(check bool) "R2-P1-1 overlay opens on Settings_general_ui" true
    (Option.equal Nav.equal_overlay m_set.nav.overlay
       (Some (Nav.Settings Nav.Settings_general_ui)));

  (* R2-P1-2: Model.initial ~auth_session:Rbac.admin_session ?wall_unix seeds last_wall_unix immediately on frame 1 *)
  let m_wall = Model.initial ~auth_session:Rbac.admin_session ~wall_unix:1_795_252_092.0 () in
  Alcotest.(check (float 0.001)) "Model.initial ~auth_session:Rbac.admin_session seeds last_wall_unix"
    1_795_252_092.0 m_wall.freshness.last_wall_unix;
  let m_bad_wall = Model.initial ~auth_session:Rbac.admin_session ~wall_unix:(-5.0) () in
  Alcotest.(check (float 0.001)) "Model.initial ~auth_session:Rbac.admin_session clamps negative wall_unix to 0.0"
    0.0 m_bad_wall.freshness.last_wall_unix;

  (* R2-P1-5: [4] Keepers auto-fetches Get_chat_history for selected keeper + Get_sandboxes,
     and moving selection with j fetches Get_chat_history for the newly selected keeper. *)
  let m_fleet, _ =
    Update.step ~now:t0 m_wall
      (Msg.Http_reply
         {
           epoch = m_wall.epoch;
           reply =
             roster_reply
               (Ok (roster_of [ sample_keeper "alpha"; sample_keeper "beta" ]));
         })
  in
  let has_get pred cmds =
    List.exists
      (function
        | Cmd.Http_get { req; _ } -> pred req
        | Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            false)
      cmds
  in
  let is_chat_for name = function
    | Cmd.Get_chat_history { keeper; _ } -> String.equal keeper name
    | _ -> false
  in
  let is_sandboxes = function Cmd.Get_sandboxes -> true | _ -> false in
  let m_k, cmds_k = Update.step ~now:t1 m_fleet (Msg.Key_event (char_key "4")) in
  Alcotest.(check bool) "R2-P1-5 [4] Keepers auto-fetches Get_chat_history(alpha)"
    true (has_get (is_chat_for "alpha") cmds_k);
  Alcotest.(check bool) "R2-P1-5 [4] Keepers auto-fetches Get_sandboxes"
    true (has_get is_sandboxes cmds_k);
  let m_k2, cmds_k2 = Update.step ~now:t2 m_k (Msg.Key_event (char_key "j")) in
  Alcotest.(check (option string)) "R2-P1-5 j moves selected keeper to beta"
    (Some "beta")
    (Option.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
       (Fleet_roster.selected_keeper_summary m_k2.fleet));
  Alcotest.(check bool) "R2-P1-5 j on Keepers auto-fetches Get_chat_history(beta)"
    true (has_get (is_chat_for "beta") cmds_k2);

  (* Verifier-2 P1: Embedded [4] Keepers dive tabs (Keeper_memory, Keeper_sandbox,
     Keeper_config) must re-fetch on keeper switch and sync config.target so
     Reply_config_schema lands in model.config.schema instead of being dropped. *)
  let is_mem_diff_for name = function
    | Cmd.Get_memory_diff { keeper = Some k; _ } -> String.equal k name
    | _ -> false
  in
  let is_sandbox_for name = function
    | Cmd.Get_keeper_sandbox { keeper; _ } -> String.equal keeper name
    | _ -> false
  in
  let is_board_attention_status_for name = function
    | Cmd.Get_keeper_board_attention_status { keeper } -> String.equal keeper name
    | _ -> false
  in
  let is_schema_for name = function
    | Cmd.Get_config_schema (Wire_config.Target_keeper k) ->
        String.equal k name
    | _ -> false
  in
  let mem_diff = Tui_memory_diff_fixture.keeper_diff [] in
  let alpha_sandbox : Wire_infra.keeper_sandbox_response =
    {
      keeper = "alpha";
      probe_state = None;
      sandbox =
        Wire_infra.Sandbox_docker
          {
            keeper = "alpha";
            backend = "docker";
            network_mode = Wire_infra.Net_none;
            metrics_24h = Tui_sandbox_fixture.idle;
          };
    }
  in
  (* 1. Keeper_memory: loaded fresh for alpha, pressing j -> beta fetches beta's memory diff *)
  let m_kmem_alpha =
    {
      m_k with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory m_k.fleet;
      knowledge =
        Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha")
          ~window:Knowledge_state.Window_24h
          (Observed.known ~observed_at:t1 mem_diff)
          m_k.knowledge;
    }
  in
  let m_kmem_beta, cmds_kmem_beta =
    Update.step ~now:t2 m_kmem_alpha (Msg.Key_event (char_key "j"))
  in
  Alcotest.(check bool)
    "Keeper_memory move alpha->beta fetches Get_memory_diff(beta)" true
    (has_get (is_mem_diff_for "beta") cmds_kmem_beta);
  (* beta's diff lands; k returns to alpha, whose diff is still fresh *)
  let m_kmem_beta_loaded, _ =
    Update.step ~now:t2 m_kmem_beta
      (Msg.Http_reply
         {
           epoch = m_kmem_beta.epoch;
           reply =
             Msg.Reply_memory_diff
               {
                 keeper = Some "beta";
                 window = Knowledge_state.Window_24h;
                 result = Ok (Wire_memory_diff.Memory_diff_ready mem_diff);
               };
         })
  in
  let _, cmds_kmem_back =
    Update.step ~now:t2 m_kmem_beta_loaded (Msg.Key_event (char_key "k"))
  in
  Alcotest.(check bool)
    "Keeper_memory back to alpha does not ask alpha's fresh diff again" false
    (has_get (is_mem_diff_for "alpha") cmds_kmem_back);

  (* 2. Keeper_work_sandbox: loaded fresh for alpha, pressing j -> beta fetches beta's sandbox *)
  let m_ksb_alpha =
    {
      m_k with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox m_k.fleet;
      infra =
        Infra_store.set_keeper_sandbox ~keeper:"alpha"
          (Observed.known ~observed_at:t1 alpha_sandbox)
          m_k.infra;
    }
  in
  let m_ksb_beta, cmds_ksb_beta =
    Update.step ~now:t2 m_ksb_alpha (Msg.Key_event (char_key "j"))
  in
  Alcotest.(check bool)
    "Keeper_work_sandbox move alpha->beta fetches Get_keeper_sandbox(beta)" true
    (has_get (is_sandbox_for "beta") cmds_ksb_beta);
  (* RFC board-attention-failure-reaches-the-keeper D6: the work tab reads
     the Keeper's Board-attention counts, and the reply lands for that
     Keeper. *)
  Alcotest.(check bool)
    "Keeper_work_sandbox move alpha->beta reads beta's Board-attention status" true
    (has_get (is_board_attention_status_for "beta") cmds_ksb_beta);
  let beta_status : Wire_board_attention.board_attention_status =
    {
      keepers =
        [
          {
            keeper_name = "beta";
            waiting = None;
            failed = Some { count = 1; latest_failed_at = 3.0 };
            held = [];
          };
        ];
      errors = [];
    }
  in
  let m_status, _ =
    Update.step ~now:t2 m_ksb_beta
      (Msg.Http_reply
         {
           epoch = m_ksb_beta.epoch;
           reply =
             Msg.Reply_keeper_board_attention_status
               { keeper = "beta"; result = Ok beta_status };
         })
  in
  (match
     Runtime_tools_store.keeper_board_attention_status_for ~keeper:"beta"
       m_status.runtime
   with
   | Observed.Value { data = read; _ } when read = beta_status -> ()
   | Observed.Value _ | Observed.Failed _ | Observed.Loading _
   | Observed.Absent | Observed.Unreported ->
       Alcotest.fail "beta's Board-attention status did not reach the store");
  (* A failed read stays a failure in the store for that Keeper, so the work
     tab draws it as a failed read instead of dropping the section. *)
  let m_status_failed, _ =
    Update.step ~now:t2 m_ksb_beta
      (Msg.Http_reply
         {
           epoch = m_ksb_beta.epoch;
           reply =
             Msg.Reply_keeper_board_attention_status
               { keeper = "beta"; result = Error (Msg.Transport Health.Timeout) };
         })
  in
  (match
     Runtime_tools_store.keeper_board_attention_status_for ~keeper:"beta"
       m_status_failed.runtime
   with
   | Observed.Failed _ -> ()
   | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
       Alcotest.fail "a failed Board-attention read did not stay a failure in the store");
  (* Switching after alpha succeeded: beta's failed read records Failed for beta
     rather than turning alpha's cached Value stale and leaving beta "reading". *)
  let alpha_status : Wire_board_attention.board_attention_status =
    {
      keepers =
        [
          {
            keeper_name = "alpha";
            waiting = None;
            failed = None;
            held = [];
          };
        ];
      errors = [];
    }
  in
  let m_alpha_loaded, _ =
    Update.step ~now:t1 m_ksb_alpha
      (Msg.Http_reply
         {
           epoch = m_ksb_alpha.epoch;
           reply =
             Msg.Reply_keeper_board_attention_status
               { keeper = "alpha"; result = Ok alpha_status };
         })
  in
  let m_beta_after_alpha, cmds_beta_after_alpha =
    Update.step ~now:t2 m_alpha_loaded (Msg.Key_event (char_key "j"))
  in
  Alcotest.(check bool)
    "moving alpha(loaded)->beta still reads beta's Board-attention status" true
    (has_get (is_board_attention_status_for "beta") cmds_beta_after_alpha);
  let m_beta_failed_after_alpha, _ =
    Update.step ~now:t2 m_beta_after_alpha
      (Msg.Http_reply
         {
           epoch = m_beta_after_alpha.epoch;
           reply =
             Msg.Reply_keeper_board_attention_status
               { keeper = "beta"; result = Error (Msg.Transport Health.Timeout) };
         })
  in
  (match
     Runtime_tools_store.keeper_board_attention_status_for ~keeper:"beta"
       m_beta_failed_after_alpha.runtime
   with
   | Observed.Failed _ -> ()
   | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
       Alcotest.fail "beta's failed read after alpha's success was masked");
  (match
     Runtime_tools_store.keeper_board_attention_status_for ~keeper:"alpha"
       m_beta_failed_after_alpha.runtime
   with
   | Observed.Value { data = read; _ } when read = alpha_status -> ()
   | Observed.Value _ | Observed.Failed _ | Observed.Loading _
   | Observed.Absent | Observed.Unreported ->
       Alcotest.fail "alpha's Board-attention status should stay intact when beta fails");
  (* Non-retryable failure on alpha stays scoped to alpha: staying on alpha does
     not re-fetch without ~force, while moving to beta sees Absent and fetches beta. *)
  let m_alpha_forbidden, _ =
    Update.step ~now:t1 m_ksb_alpha
      (Msg.Http_reply
         {
           epoch = m_ksb_alpha.epoch;
           reply =
             Msg.Reply_keeper_board_attention_status
               {
                 keeper = "alpha";
                 result =
                   Error
                     (Msg.Http_error
                        { status = 403; body = ""; api_error = None });
               };
         })
  in
  (match
     Runtime_tools_store.keeper_board_attention_status_for ~keeper:"alpha"
       m_alpha_forbidden.runtime
   with
   | Observed.Failed { Observed.retryable = false; _ } -> ()
   | Observed.Failed { Observed.retryable = true; _ }
   | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
       Alcotest.fail "alpha's 403 read should record a non-retryable failure");
  Alcotest.(check bool)
    "staying on alpha does not retry a non-retryable Board-attention failure" false
    (has_get (is_board_attention_status_for "alpha")
       (View_fetches.fetches_for_current_view ~force:false m_alpha_forbidden));
  let m_beta_after_alpha_err, cmds_beta_after_alpha_err =
    Update.step ~now:t2 m_alpha_forbidden (Msg.Key_event (char_key "j"))
  in
  (match
     Runtime_tools_store.keeper_board_attention_status_for ~keeper:"beta"
       m_beta_after_alpha_err.runtime
   with
   | Observed.Absent -> ()
   | Observed.Failed _ | Observed.Value _ | Observed.Loading _ | Observed.Unreported ->
       Alcotest.fail "alpha's non-retryable failure leaked onto beta");
  Alcotest.(check bool)
    "moving alpha(non-retryable failed)->beta fetches beta's Board-attention status" true
    (has_get (is_board_attention_status_for "beta") cmds_beta_after_alpha_err);
  let beta_read = Infra_store.keeper_sandbox_read_for ~keeper:"beta" m_ksb_beta.infra in
  Alcotest.(check bool) "beta detail dispatch has an outstanding read" true
    (Option.equal Clock.Mono.equal (Infra_store.sandbox_requested_at beta_read) (Some t2));
  Alcotest.(check bool) "alpha detail stays settled" true
    (Option.is_none (Infra_store.keeper_sandbox_read_for ~keeper:"alpha" m_ksb_beta.infra).pending);
  Alcotest.(check bool) "pending beta read coalesces a refresh" false
    (has_get (is_sandbox_for "beta")
       (View_fetches.fetches_for_current_view ~force:true m_ksb_beta));

  (* 3. Keeper_config: switching to Keepers + moving alpha->beta syncs config.target
     and accepts Reply_config_schema into model.config.schema *)
  let m_kcfg_pulse =
    {
      m_fleet with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_config m_fleet.fleet;
    }
  in
  let m_kcfg_alpha, cmds_kcfg_alpha =
    Update.step ~now:t1 m_kcfg_pulse (Msg.Key_event (char_key "4"))
  in
  Alcotest.(check bool) "switch to Keepers on Keeper_config syncs target=alpha"
    true
    (Config_store.equal_config_target m_kcfg_alpha.config.target
       (Wire_config.Target_keeper "alpha"));
  Alcotest.(check bool) "switch to Keepers on Keeper_config fetches schema(alpha)"
    true (has_get (is_schema_for "alpha") cmds_kcfg_alpha);
  let m_kcfg_beta, cmds_kcfg_beta =
    Update.step ~now:t2 m_kcfg_alpha (Msg.Key_event (char_key "j"))
  in
  Alcotest.(check bool) "move alpha->beta on Keeper_config syncs target=beta"
    true
    (Config_store.equal_config_target m_kcfg_beta.config.target
       (Wire_config.Target_keeper "beta"));
  Alcotest.(check bool) "move alpha->beta on Keeper_config fetches schema(beta)"
    true (has_get (is_schema_for "beta") cmds_kcfg_beta);
  let beta_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_keeper "beta";
      keeper = Some "beta";
      file_exists = true;
      file_sha256 = "sha-beta";
      sections =
        [
          {
            id = "keeper";
            category = Wire_config.Cat_keepers_companies;
            title = "Keeper";
            fields =
              [
                {
                  table = "keeper";
                  key = "model";
                  full_key = "keeper.model";
                  label = "Model";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_string;
                  value = Wire_config.Val_string "claude-sonnet";
                  default_value = None;
                  provenance = Wire_config.Prov_keeper;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Next_turn;
                  secret = false;
                  writable = true;
                };
              ];
          };
        ];
    }
  in
  let m_kcfg_beta_loaded, _ =
    Update.step ~now:t2 m_kcfg_beta
      (Msg.Http_reply
         {
           epoch = m_kcfg_beta.epoch;
           reply =
             Msg.Reply_config_schema
               { target = beta_schema.target; meta = []; result = Ok beta_schema };
         })
  in
  Alcotest.(check bool)
    "Reply_config_schema(beta) lands in model.config.schema (not dropped)" true
    (match Observed.to_option m_kcfg_beta_loaded.config.schema with
     | Some s ->
         Config_store.equal_config_target s.target
           (Wire_config.Target_keeper "beta")
     | None -> false);
  (* 4. Reply_keepers_roster arriving while on Nav.Keepers + Keeper_config syncs target *)
  let m_empty_kcfg =
    {
      m_wall with
      nav = { m_wall.nav with workspace = Nav.Keepers };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_config m_wall.fleet;
    }
  in
  let m_roster_synced, cmds_roster_synced =
    Update.step ~now:t1 m_empty_kcfg
      (Msg.Http_reply
         {
           epoch = m_empty_kcfg.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  Alcotest.(check bool) "Reply_keepers_roster on Keepers+Keeper_config syncs target=alpha"
    true
    (Config_store.equal_config_target m_roster_synced.config.target
       (Wire_config.Target_keeper "alpha"));
  Alcotest.(check bool) "Reply_keepers_roster on Keepers+Keeper_config fetches schema(alpha)"
    true (has_get (is_schema_for "alpha") cmds_roster_synced)

let test_v25_data_pipeline_and_settings_2pane () =
  (* 1. HTTP 400 fix: Get_verifications `Pending maps to view AWAITING *)
  let verification_path =
    Cmd.get_request_path
      (Cmd.Get_verifications { view = `Pending; generation = 1; limit = 50; offset = 0 })
  in
  Alcotest.(check bool) "Get_verifications Pending -> view AWAITING" true
    (String.starts_with ~prefix:"/graphql?query=" verification_path
     && String.ends_with
          ~suffix:
            ("&variables="
             ^ Wire_common.percent_encode
                 {|{"view":"AWAITING","limit":50,"offset":0}|})
          verification_path);
  (* 2. View_fetches on Pulse fetches telemetry + scorecard sources *)
  let wall_slot = 1_795_251_600 in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~wall_unix:(Float.of_int (wall_slot + 300)) ()
  in
  let pulse_cmds = View_fetches.fetches_for_current_view ~force:true m0 in
  let has_path expected =
    List.exists
      (function
        | Cmd.Http_get { req; _ } ->
            String.equal (Cmd.get_request_path req) expected
        | Cmd.Http_post _ | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _ | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _ | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _ | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _ | Cmd.Start_local_server
        | Cmd.Restart_tui | Cmd.Quit _ ->
            false)
      pulse_cmds
  in
  Alcotest.(check bool) "Pulse fetches models/metrics(1440, 60)" true
    (has_path
       (Wire_model_metrics.models_metrics_path ~window_minutes:1440
          ~bucket_minutes:60));
  Alcotest.(check bool) "Pulse fetches runtime/metrics" true
    (has_path Wire_runtime_metrics.runtime_metrics_path);
  Alcotest.(check bool) "Pulse fetches the tool series (GraphQL)" true
    (has_path (Tool_usage.path Tool_usage.daily));
  Alcotest.(check bool) "Pulse fetches the Candle ledger (GraphQL)" true
    (has_path (Wire_candle.candle_ledger_path ~limit:50 ()));
  (* 3. Sandbox fallback, Candle read failure and runtime metrics denial. *)
  let k_masc =
    {
      (sample_keeper "alpha-builder") with
      group = Some "Platform Core";
      company = "Platform Core";
    }
  in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = roster_reply (Ok (roster_of [ k_masc ])) })
  in
  let extras : Wire_keepers_roster.keeper_roster_extras =
    {
      sandbox_profiles = [ ("alpha-builder", Wire_keepers_roster.Profile_microvm) ];
      candle_balances_milli = [ ("alpha-builder", 5000) ];
      candle_summary =
        Some
          (Wire_keepers_roster.Candle_ready
             {
               issued_milli = "10000";
               burned_milli = "2500";
               circulating_milli = "7500";
             });
      turn_pulses =
        [
          ( "alpha-builder"
          , {
              Wire_turn_pulse.known_since = Float.of_int (wall_slot - 3600);
              slots =
                [
                  {
                    starts_at = wall_slot - 3600;
                    ok = 2;
                    rested = 0;
                    failed = 0;
                    scheduled = 0;
                    reacted = 0;
                    chat = 0;
                    own = 2;
                    unknown = 0;
                  };
                  {
                    starts_at = wall_slot - 1800;
                    ok = 5;
                    rested = 0;
                    failed = 0;
                    scheduled = 0;
                    reacted = 0;
                    chat = 0;
                    own = 5;
                    unknown = 0;
                  };
                  {
                    starts_at = wall_slot;
                    ok = 3;
                    rested = 0;
                    failed = 0;
                    scheduled = 0;
                    reacted = 0;
                    chat = 0;
                    own = 3;
                    unknown = 0;
                  };
                ];
            } );
        ];
      diagnostics = [];
      roster_total = Some 1;
      roster_truncated = false;
    }
  in
  let m2, _ =
    Update.step ~now:t0 m1
      (Msg.Http_reply
         { epoch = m1.epoch; reply = roster_reply ~extras (Ok (roster_of [ k_masc ])) })
  in
  let ts : Wire_tool_series.series =
    {
      generated_at_unix = 1795254000.0;
      bucket_width = `Hour;
      utc_offset_min = 540;
      buckets =
        [
          {
            start_unix = 1795250000.0;
            activity =
              Wire_tool_series.Series_active
                { calls = 120; failures = 3; deferred = 0; p95_ms = 640.0 };
          };
        ];
    }
  in
  let ts_summary : Wire_tool_series.summary =
    {
      tool_filter = None;
      total_calls = 120;
      total_failures = 3;
      total_deferred = 0;
      p50_ms = None;
      p95_ms = Some 640.;
      failure_classes =
        {
          dependency_unavailable = 0;
          policy_rejection = 0;
          runtime_failure = 0;
          workflow_rejection = 0;
          operator_cancelled = 0;
          unclassified = 3;
        };
      series = ts;
    }
  in
  let series_reply =
    Msg.Reply_tool_series
      { query = Tool_usage.daily; started_at = t0; result = Ok ts_summary }
  in
  let m3, _ =
    Update.step ~now:t0 m2 (Msg.Http_reply { epoch = m2.epoch; reply = series_reply })
  in
  let err_404 =
    Msg.Http_error { status = 404; body = "not found"; api_error = None }
  in
  let err_401 =
    Msg.Http_error { status = 401; body = "unauthorized"; api_error = None }
  in
  let m4, _ =
    Update.step ~now:t1 m3
      (Msg.Http_reply
         { epoch = m3.epoch; reply = Msg.Reply_sandboxes (Error err_404) })
  in
  let m5, _ =
    Update.step ~now:t1 m4
      (Msg.Http_reply
         { epoch = m4.epoch; reply = Msg.Reply_candle_ledger (Error err_404) })
  in
  let m6, _ =
    Update.step ~now:t1 m5
      (Msg.Http_reply
         { epoch = m5.epoch; reply = Msg.Reply_runtime_metrics (Error err_401) })
  in
  Alcotest.(check int) "sandbox roster fallback records no incident" 0
    (Incidents.count m4.incidents);
  let check_unmeasured label (m : Model.t) =
    Alcotest.(check bool) label true
      (Option.is_none (Infra_store.sandbox_snapshot m.infra)
       && Option.is_none (Infra_store.fleet_sandbox_for ~keeper:k_masc.name m.infra))
  in
  let update (m : Model.t) reply =
    fst (Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let unavailable = update m4 (Msg.Reply_sandboxes
      (Ok (Wire_infra.Sandboxes_fleet_unavailable { message = "not available" }))) in
  let revived = update unavailable series_reply in
  Alcotest.(check bool) "tool activity cannot overwrite a failed inventory read" true
    (Observed.is_failed revived.infra.sandboxes);
  let pending = update m4 (Msg.Reply_sandboxes (Ok Wire_infra.Sandboxes_fleet_pending)) in
  check_unmeasured "pending probes stay unmeasured after a tool read"
    (update pending series_reply);
  check_unmeasured "a roster profile carries no measurements" m4;
  Alcotest.(check int) "Candle ledger 404 records its read failure" 1
    (Incidents.count m5.incidents);
  Alcotest.(check int) "unauthorized runtime metrics add no incident"
    (Incidents.count m5.incidents) (Incidents.count m6.incidents);
  let profile (m : Model.t) =
    match (Infra_store.sandbox_view ~fleet:m.fleet m.infra).selected with
    | Some (_, Infra_store.Declared { keeper; profile }) when String.equal keeper k_masc.name ->
        Some profile
    | Some _ | None -> None
  in
  Alcotest.(check bool) "404 exposes only a current profile" true
    (profile m4 = Some Wire_keepers_roster.Profile_microvm);
  Alcotest.(check bool) "a stale roster cannot supply an assignment" true
    (Option.is_none (profile (Model.mark_all_domains_stale m4)));
  let ssh_extras : Wire_keepers_roster.keeper_row_extras = {
    sandbox_profile = Some Wire_keepers_roster.Profile_remote_ssh; balance_milli = None;
    pulse = None; diagnostics = None;
  } in
  let refresh ~started_at m row =
    update m
      (Msg.Reply_keeper_row { keeper = k_masc.name; observer_instance_id = "roster-owner";
          started_at; result = Ok (Wire_keepers_roster.Listed (k_masc, row), extras.candle_summary) })
  in
  let rebuilt = refresh ~started_at:t1 m4 ssh_extras in
  check_unmeasured "a new profile cannot supply an SSH binding" rebuilt;
  Alcotest.(check bool) "the declaration follows the accepted named read" true
    (profile rebuilt = Some Wire_keepers_roster.Profile_remote_ssh);
  let cleared = refresh ~started_at:t2 rebuilt { ssh_extras with sandbox_profile = None } in
  Alcotest.(check bool) "a removed profile vanishes on the named read" true
    (Option.is_none (profile cleared));
  let full =
    update rebuilt
      (roster_reply ~started_at:t2 ~extras:{ extras with sandbox_profiles = [] }
         (Ok (roster_of [ k_masc ])))
  in
  Alcotest.(check bool) "the full page can remove a profile" true
    (Option.is_none (profile full));
  let series_seen, _ =
    Update.step ~now:t2 rebuilt
      (Msg.Sse_event { epoch = rebuilt.epoch; event = Msg.Sse_tool_series ts_summary })
  in
  check_unmeasured "a tool stream cannot supply SSH measurements" series_seen;
  Alcotest.(check bool) "tool updates leave the current declaration intact" true
    (profile series_seen = Some Wire_keepers_roster.Profile_remote_ssh);
  Alcotest.(check bool) "the Candle ledger stays failed after 404" true
    (Observed.is_failed m6.work.candle_ledger);
  let mm : Wire_model_metrics.models_metrics_snapshot =
    {
      window_minutes = 1440;
      bucket_minutes = 60;
      total_entries = 40;
      total_error_entries = 1;
      models = [];
      hourly_buckets =
        [
          {
            ts_start = 1795250000.0;
            entry_count = 40;
            success_count = 39;
            error_count = 1;
            total_cost_usd = Some 2.40;
            p95_latency_ms = Some 950.0;
            cache_hit_pct = Some 94.5;
            input_tokens = Some 50000;
            output_tokens = Some 4000;
            cache_read_tokens = Some 47250;
          };
        ];
      fleet_cache_hit_pct = Observed.known ~observed_at:t1 94.5;
      fleet_cost_usd = Observed.known ~observed_at:t1 2.40;
      fleet_input_tokens = 50000;
      fleet_output_tokens = 4000;
      fleet_cache_read_tokens = 47250;
      fleet_cache_creation_tokens = 0;
      fleet_tool_calls = 120;
      fleet_p95_latency_ms = Some 950.0;
    }
  in
  let m7, _ =
    Update.step ~now:t1 m6
      (Msg.Http_reply
         { epoch = m6.epoch; reply = Msg.Reply_models_metrics (Ok mm) })
  in
  let counts usage =
    let runtime = { m7.runtime with tool_usage = usage } in
    let hero = Pulse_scorecard.pulse_hero_metrics { m7 with runtime } in
    Observed.to_option hero.tool_calls_24h, Observed.to_option hero.p95_latency_ms
  in
  let idle : Wire_tool_series.summary =
    { ts_summary with total_calls = 0; total_failures = 0; p95_ms = None;
      failure_classes = { ts_summary.failure_classes with unclassified = 0 };
      series = { ts with buckets = [ { start_unix = 1795250000.; activity = Series_idle } ] } }
  in
  Alcotest.(check (pair (option int) (option (float 0.)))) "model entries do not measure tool calls"
    (None, None) (counts Tool_usage.empty);
  Alcotest.(check (pair (option int) (option (float 0.)))) "observed zero survives nonempty model metrics"
    (Some 0, None) (counts (Tool_usage.publish ~observed_at:t1 idle Tool_usage.empty));
  let hero = Pulse_scorecard.pulse_hero_metrics m7 in
  Alcotest.(check (option int)) "one hour of roster data cannot measure the full day" None
    (Observed.to_option hero.turns_24h);
  Alcotest.(check (option int)) "hero tool_calls_24h = 120" (Some 120)
    (Observed.to_option hero.tool_calls_24h);
  Alcotest.(check (option (float 0.1))) "hero cache_hit_pct = 94.5" (Some 94.5)
    (Observed.to_option hero.cache_hit_pct);
  Alcotest.(check (option (float 0.01))) "hero spend_24h_usd = 2.40" (Some 2.40)
    (Observed.to_option hero.spend_24h_usd);
  Alcotest.(check int) "hero microvm_count = 1" 1 hero.microvm_count;
  Alcotest.(check (option string)) "Pulse displays the roster Candle supply" (Some "7500")
    hero.candle_circulating_milli;
  Alcotest.(check int) "cache_hit_series_24h has 1 bucket" 1
    (List.length (Runtime_spend_store.cache_hit_series_24h m7.runtime));
  let at = (List.hd mm.hourly_buckets).ts_start in
  let actual : Wire_runtime_metrics.runtime_metrics_snapshot =
    { state = Runtime_metrics_ready; observed_at_unix = Some at; window_minutes = 1440
    ; attributed_entries = 1; unattributed_entries = 0; runtimes = []
    ; hourly_buckets = [ { (List.hd mm.hourly_buckets) with cache_hit_pct = Some 76. } ]
    ; fleet_cache_hit_pct = Observed.known ~observed_at:t1 76.
    ; fleet_cost_usd = Observed.unreported; fleet_input_tokens = 0; fleet_output_tokens = 0
    ; fleet_cache_read_tokens = 0; fleet_cache_creation_tokens = 0; fleet_tool_calls = 0 }
  in
  let verify_cache label runtime_metrics expected series =
    let runtime = { m7.runtime with runtime_metrics } in
    Alcotest.(check (option (float 0.001))) (label ^ " percentage") (Some expected)
      (Observed.to_option (Runtime_spend_store.effective_cache_hit_pct runtime));
    Alcotest.(check (list (pair (float 0.) (option (float 0.001))))) (label ^ " history")
      series (Runtime_spend_store.cache_hit_series_24h runtime)
  in
  let selected = Observed.known ~observed_at:t1 actual in
  verify_cache "use the same source for the badge and chart" selected 76. [at, Some 76.];
  verify_cache "do not splice in another history"
    (Observed.known ~observed_at:t1 { actual with hourly_buckets = [] }) 76. [];
  verify_cache "the fresh model reading beats stale runtime data"
    (Observed.invalidate selected) 94.5 [at, Some 94.5];
  verify_cache "a short snapshot cannot explain a day"
    (Observed.known ~observed_at:t1 { actual with window_minutes = 60 }) 94.5 [at, Some 94.5];
  let hours_only =
    { m7.runtime with
      runtime_metrics =
        Observed.invalidate
          (Observed.known ~observed_at:t1
             { actual with fleet_cache_hit_pct = Observed.unreported });
      models_metrics =
        Observed.known ~observed_at:t1
          { mm with fleet_cache_hit_pct = Observed.unreported } }
  in
  Alcotest.(check (list (pair (float 0.) (option (float 0.001)))))
    "without a daily rate the fresh hours still beat stale ones" [at, Some 94.5]
    (Runtime_spend_store.cache_hit_series_24h hours_only);
  let short =
    { m7.runtime with
      runtime_metrics = Observed.unreported;
      models_metrics = Observed.known ~observed_at:t1 { mm with window_minutes = 30 } }
  in
  Alcotest.(check bool) "no daily rate from a short observation" false
    (Observed.is_value (Runtime_spend_store.effective_cache_hit_pct short));
  Alcotest.(check bool) "no daily history from a short observation" true
    (Runtime_spend_store.cache_hit_series_24h short = []);
  Alcotest.(check bool) "velocity_series_24h uses Velocity_tokens" true
    (match Runtime_spend_store.velocity_series_24h m7.runtime with
    | Runtime_spend_store.Velocity_tokens [ _ ] -> true
    | Runtime_spend_store.Velocity_tokens _
    | Runtime_spend_store.Velocity_calls_and_spend _
    | Runtime_spend_store.Velocity_tool_calls_and_p95 _
    | Runtime_spend_store.Velocity_empty ->
        false);
  let unpriced_mm =
    { mm with
      hourly_buckets =
        [ { (List.hd mm.hourly_buckets) with
            total_cost_usd = None
          ; input_tokens = None
          ; output_tokens = None
          }
        ]
    }
  in
  let m8, _ =
    Update.step ~now:t1 m6
      (Msg.Http_reply
         { epoch = m6.epoch; reply = Msg.Reply_models_metrics (Ok unpriced_mm) })
  in
  Alcotest.(check bool) "unpriced cost keeps the call bucket and timestamp" true
    (match Runtime_spend_store.velocity_series_24h m8.runtime with
    | Runtime_spend_store.Velocity_calls_and_spend [ (ts, calls, None) ] ->
        ts = 1795250000.0 && calls = 40.0
    | Runtime_spend_store.Velocity_calls_and_spend _
    | Runtime_spend_store.Velocity_tokens _
    | Runtime_spend_store.Velocity_tool_calls_and_p95 _
    | Runtime_spend_store.Velocity_empty -> false);
  (* 5. Settings 2-Pane Tree -> Inspector + '/' search *)
  let mk_field table key value : Wire_config.schema_field =
    {
      table;
      key;
      full_key = table ^ "." ^ key;
      label = key;
      env = None;
      description = None;
      kind = Wire_config.Field_string;
      value;
      default_value = None;
      provenance = Wire_config.Prov_project;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let rt_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-rt";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields =
              [
                mk_field "turn" "max_output_tokens" (Wire_config.Val_int 8000);
                mk_field "turn" "temperature" (Wire_config.Val_float 0.2);
              ];
          };
          {
            id = "economy_connectors";
            category = Wire_config.Cat_voice_integrations;
            title = "Voice & Integrations";
            fields =
              [ mk_field "vision" "max_output_tokens" (Wire_config.Val_int 2000) ];
          };
        ];
    }
  in
  let cfg0 =
    Config_store.apply_schema ~observed_at:t1 rt_schema
      (Config_store.set_tab Nav.Settings_keepers_companies Config_store.empty)
  in
  let cfg_searched = Config_store.set_search_query "최대 출력 토큰" cfg0 in
  Alcotest.(check int) "'/' finds a Korean label in every tab" 2
    (List.length (Config_store.tree_sections cfg_searched));
  let m_set =
    {
      m7 with
      nav =
        {
          m7.nav with
          overlay = Some (Nav.Settings Nav.Settings_keepers_companies);
        };
      config = cfg0;
    }
  in
  Alcotest.(check bool) "default settings_pane = Pane_inspector" true
    (Config_store.equal_settings_pane m_set.config.settings_pane
       Config_store.Pane_inspector);
  let m_tree, _ =
    Update.step ~now:t2 m_set (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check bool) "Tab toggles Pane_inspector -> Pane_tree" true
    (Config_store.equal_settings_pane m_tree.config.settings_pane
       Config_store.Pane_tree);
  let m_back, _ =
    Update.step ~now:t2 m_tree (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter on tree section enters Pane_inspector" true
    (Config_store.equal_settings_pane m_back.config.settings_pane
       Config_store.Pane_inspector);
  (* #143 P1-1: non-retryable 401/403/404 failure does NOT loop in View_fetches when force=false *)
  let cmds_after_401 =
    View_fetches.fetches_for_current_view ~force:false m6
  in
  let has_runtime_metrics cmds =
    List.exists
      (function
        | Cmd.Http_get { req; _ } ->
            String.equal (Cmd.get_request_path req) Wire_runtime_metrics.runtime_metrics_path
        | Cmd.Http_post _ | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _ | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _ | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _ | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _ | Cmd.Start_local_server
        | Cmd.Restart_tui | Cmd.Quit _ ->
            false)
      cmds
  in
  Alcotest.(check bool) "non-retryable 401 skips runtime/metrics when force=false"
    false (has_runtime_metrics cmds_after_401);
  let cmds_forced =
    View_fetches.fetches_for_current_view ~force:true m6
  in
  Alcotest.(check bool) "explicit force=true still retries runtime/metrics"
    true (has_runtime_metrics cmds_forced);
  (* #143 P1-2: sync_effective_scorecard never latches stale derived cost over fresher models_metrics *)
  let empty_shell : Wire_dashboard_shell.dashboard_shell =
    {
      generated_at_unix = Some 1795250000.0;
      project = Some "masc";
      version = Some "0.1.0";
      scorecard_24h =
        {
          tasks_done_24h = Observed.unreported;
          tasks_done_total = Observed.unreported;
          tasks_in_progress = Observed.unreported;
          tasks_claimed = Observed.unreported;
          tasks_awaiting_verification = Observed.unreported;
          tasks_todo = Observed.unreported;
          tasks_cancelled = Observed.unreported;
          verifications_passed_24h = Observed.unreported;
          verifications_rejected_24h = Observed.unreported;
          board_posts_24h = Observed.unreported;
          turns_coverage = Observed.unreported;
          turns_24h = Observed.unreported;
          cost_24h_usd = Observed.unreported;
        };
      tasks_done_24h_by_assignee = None;
      groups = Some [];
    }
  in
  let kc_initial : Wire_keeper_costs.keeper_costs_window =
    {
      generated_at_unix = 1795250000.0;
      window_minutes = 1440;
      rows =
        [
          {
            keeper_name = "alpha-builder";
            sample_count = 5;
            total_tokens = Observed.known ~observed_at:t0 10000;
            total_cost_usd = Observed.known ~observed_at:t0 0.75;
            tokens_reported_samples = 5;
            tokens_missing_samples = 0;
            cost_reported_samples = 5;
            cost_missing_samples = 0;
            rows_unread = false;
          };
        ];
    }
  in
  let m_sh, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = Msg.Reply_dashboard_shell (Ok empty_shell) })
  in
  let m_kc, _ =
    Update.step ~now:t0 m_sh
      (Msg.Http_reply
         { epoch = m_sh.epoch; reply = Msg.Reply_keeper_costs (Ok kc_initial) })
  in
  Alcotest.(check (option (float 0.01))) "initial cost from keeper_costs = 0.75"
    (Some 0.75) (Observed.to_option (Pulse_scorecard.effective_scorecard m_kc).cost_24h_usd);
  let m_mm_fresh, _ =
    Update.step ~now:t1 m_kc
      (Msg.Http_reply
         { epoch = m_kc.epoch; reply = Msg.Reply_models_metrics (Ok mm) })
  in
  Alcotest.(check (option (float 0.01)))
    "fresher models_metrics updates cost to 2.40 (no stale latching)"
    (Some 2.40)
    (Observed.to_option (Pulse_scorecard.effective_scorecard m_mm_fresh).cost_24h_usd);
  (* #143 P2-5: per-keeper fallback never stamps fleet-wide cache_hit_pct onto individual keepers *)
  let rows_fb = Runtime_spend_store.keeper_spend_rows m_mm_fresh.runtime in
  Alcotest.(check int) "1 fallback keeper spend row" 1 (List.length rows_fb);
  Alcotest.(check (option (float 0.1)))
    "per-keeper fallback cache_hit_pct stays Unreported (not fleet 94.5%)"
    None (Observed.to_option (List.hd rows_fb).cache_hit_pct);
  (* #143 P1-3 & P3: names with a dot stay distinct + collapse_or_leave pulls tree_scroll_offset up *)
  let quoted_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-q";
      sections =
        [
          {
            id = "sandbox_infra";
            category = Wire_config.Cat_sandbox_ssh;
            title = "Sandbox";
            fields =
              [
                mk_field {|exec.ssh.endpoints."build.one"|} "host"
                  (Wire_config.Val_string "one.example");
                mk_field {|exec.ssh.endpoints."build.two"|} "host"
                  (Wire_config.Val_string "two.example");
              ];
          };
        ];
    }
  in
  let cfg_q =
    Config_store.apply_schema ~observed_at:t1 quoted_schema
      (Config_store.set_tab Nav.Settings_sandbox_ssh Config_store.empty)
  in
  Alcotest.(check (list string)) "each quoted name has a section of its own"
    [ "ssh_pool:build.one"; "ssh_pool:build.two" ]
    (List.map
       (fun (s : Config_store.settings_tree_section) -> s.section_id)
       (Config_store.tree_sections cfg_q));
  let cfg_scrolled =
    {
      cfg0 with
      settings_pane = Config_store.Pane_tree;
      tree_scroll_offset = 5;
    }
  in
  let cfg_collapsed = Config_store.collapse_or_leave cfg_scrolled in
  Alcotest.(check bool) "collapse_or_leave pulls tree_scroll_offset <= selected_section_idx"
    true (cfg_collapsed.tree_scroll_offset <= cfg_collapsed.selected_section_idx)

let suites =
  [ ( "review_rounds"
    , [ Alcotest.test_case "verifier P1-1..P1-6 & P2-1..P2-2" `Quick
            test_verifier_regressions
      ; Alcotest.test_case "round2 Settings tab reset, wall_unix init & Keepers chat autofetch"
            `Quick test_round2_store_regressions
      ; Alcotest.test_case "v2.5 data pipeline, 404 fallbacks, unreported toggle & 2-pane Settings"
            `Quick test_v25_data_pipeline_and_settings_2pane
      ] )
  ]
