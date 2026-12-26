open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_p1_work_inbox_ask_approval_sync () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let work_inbox =
    m0.work
    |> Work_store.set_tab Nav.Work_inbox
    |> Work_store.apply_asks ~observed_at:t0
         [
           sample_ask ~id:"ask-1" ~keeper:"alpha-1" ();
           sample_ask ~id:"ask-2" ~keeper:"alpha-2" ();
         ]
    |> Work_store.apply_tool_approvals ~observed_at:t0
         [ sample_tool_approval ~id:"ap-1" ~keeper:"alpha-1" () ]
  in
  let m_inbox =
    { m0 with nav = { m0.nav with workspace = Nav.Work }; work = work_inbox }
    |> Model.rebuild_attention
  in
  (* Index 0 is Held_tool_approval (urgency 400): MUST NOT focus Ask_choice_focused *)
  Alcotest.(check bool)
    "triage_index=0 (tool approval) is Workspace_focused, not Ask_choice_focused"
    true
    (Nav.equal_focus_scope
       (Pane_focus.active_focus_scope m_inbox)
       (Nav.Workspace_focused Nav.Work));
  let m_press1_on_ap, cmds_press1_ap =
    Update.step ~now:t0 m_inbox (Msg.Key_event (char_key "1"))
  in
  Alcotest.(check bool)
    "pressing '1' on tool approval switches workspace to Pulse (not answering ask-1)"
    true
    (Nav.equal_workspace m_press1_on_ap.nav.workspace Nav.Pulse);
  let has_ask_post cmds =
    List.find_map
      (function
        | Cmd.Http_post { req = Cmd.Post_ask_answer { ask_id; _ }; _ } ->
            Some ask_id
        | Cmd.Batch _
        | Cmd.Http_get _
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
            None)
      (Cmd.flatten cmds)
  in
  Alcotest.(check (option string))
    "pressing '1' on tool approval emits 0 Post_ask_answer" None
    (has_ask_post cmds_press1_ap);

  (* Step Down -> index 1 (ask-1) -> Down -> index 2 (ask-2).
     Pane 0 (Inbox list) keeps Workspace_focused so [b] still opens sidebar
     instead of accidentally submitting Ask choice #2. *)
  let m_i1, _ =
    Update.step ~now:t0 m_inbox (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check bool)
    "triage_index=1 on pane 0 stays Workspace_focused Work" true
    (Nav.equal_focus_scope
       (Pane_focus.active_focus_scope m_i1)
       (Nav.Workspace_focused Nav.Work));
  let m_i2, _ =
    Update.step ~now:t0 m_i1 (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check bool)
    "triage_index=2 on pane 0 stays Workspace_focused Work" true
    (Nav.equal_focus_scope
       (Pane_focus.active_focus_scope m_i2)
       (Nav.Workspace_focused Nav.Work));
  let m_b_pane0, cmds_b_pane0 =
    Update.step ~now:t0 m_i2 (Msg.Key_event (char_key "b"))
  in
  Alcotest.(check bool) "Work_inbox pane 0 'b' focuses sidebar instead of Ask"
    true (Sidebar_layout.sidebar_has_focus m_b_pane0);
  Alcotest.(check (option string))
    "Work_inbox pane 0 'b' emits 0 Post_ask_answer" None
    (has_ask_post cmds_b_pane0);
  (* Copy_selected ('y') copies ask-2, NOT ask-1 *)
  let _, cmds_copy = Update.step ~now:t0 m_i2 (Msg.Key_event (char_key "y")) in
  let copied =
    List.find_map
      (function
        | Cmd.Copy_clipboard s -> Some s
        | Cmd.Batch _
        | Cmd.Http_get _
        | Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            None)
      (Cmd.flatten cmds_copy)
  in
  Alcotest.(check (option string))
    "Work_inbox 'y' on triage_index=2 copies ask-2" (Some "ask-2") copied;
  (* Tab to pane 1 (Ask detail pane) activates Ask_choice_focused *)
  let m_i2_pane1, _ =
    Update.step ~now:t0 m_i2 (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check int) "Tab from Inbox list enters detail pane 1" 1
    m_i2_pane1.nav.pane_index;
  Alcotest.(check bool)
    "triage_index=2 on pane 1 enters Ask_choice_focused" true
    (Nav.equal_focus_scope
       (Pane_focus.active_focus_scope m_i2_pane1)
       Nav.Ask_choice_focused);
  (* Pressing 'a' on pane 1 answers ask-2, NOT ask-1; bare '1' stays workspace switch! *)
  let _, cmds_ans =
    Update.step ~now:t0 m_i2_pane1 (Msg.Key_event (char_key "a"))
  in
  Alcotest.(check (option string))
    "Work_inbox pane 1 'a' on triage_index=2 submits Post_ask_answer for ask-2"
    (Some "ask-2") (has_ask_post cmds_ans);
  let local model = { model with Model.auth_session = Rbac.admin_session } in
  let ask_modal, _ =
    Update.step ~now:t0 (local m_i2) (Msg.Key_event (char_key ~shift:true "Y"))
  in
  Alcotest.(check bool) "local Admin opens the selected Ask" true
    (Option.equal Nav.equal_overlay ask_modal.nav.overlay (Some Nav.Ask_answer));
  let _, local_answer =
    Update.step ~now:t0 (local m_i2_pane1) (Msg.Key_event (char_key "a"))
  in
  Alcotest.(check (option string)) "local Admin answers the selected Ask"
    (Some "ask-2") (has_ask_post local_answer);
  let press model key =
    Update.step ~now:t0 model (Msg.Key_event (char_key ~shift:true key))
  in
  let decision model key =
    let _, cmds = press model key in
    List.filter_map
      (function
        | Cmd.Http_post
            { req = Cmd.Post_tool_approval { approval_id; decision; _ }; _ }
          when String.equal approval_id "ap-1" ->
            Some decision
        | _ -> None)
      (Cmd.flatten cmds)
  in
  let m_local_inbox = local m_inbox in
  Alcotest.(check bool) "local Admin can approve or deny the held tool call" true
    (decision m_local_inbox "Y" = [ Wire_approvals.Tool_approve ]
     && decision m_local_inbox "N" = [ Wire_approvals.Tool_deny ]);
  let m_local_keepers =
    { m_local_inbox with nav = { m_local_inbox.nav with workspace = Nav.Keepers } }
  in
  Alcotest.(check bool) "local Admin can act on the held tool in the approval strip"
    true
    (decision m_local_keepers "Y" = [ Wire_approvals.Tool_approve ]
     && decision m_local_keepers "N" = [ Wire_approvals.Tool_deny ]);
  let two_tools =
    Attention.rebuild ~asks:[] ~gate_pending:[] ~goals:[] Attention.empty
      ~tool_approvals:[ sample_tool_approval ~id:"ap-1" ~keeper:"alpha-1" ();
                        sample_tool_approval ~id:"ap-2" ~keeper:"alpha-2" () ]
  in
  let selected = { m_local_inbox with attention = Attention.select_triage_index 1 two_tools } in
  let shown_id =
    Option.map (fun (entry : Attention.entry) -> entry.id)
      (Fast_approval_strip.fast_approval_strip_item selected)
  in
  Alcotest.(check (option string)) "Inbox strip shows the selected second tool"
    (Some "tool:ap-2") shown_id;
  let jumped, _ = press selected "J" in
  Alcotest.(check (option string)) "J opens the tool shown in the Inbox strip"
    shown_id jumped.attention.selected_id;
  List.iter
    (fun subview ->
      let off_queue =
        { selected with work = Work_store.set_inbox_subview subview selected.work }
      in
      Alcotest.(check bool) "Inbox strip is hidden outside Queue" true
        (Option.is_none (Fast_approval_strip.fast_approval_strip_item off_queue));
      let keepers =
        { m_local_keepers with
          work = Work_store.set_inbox_subview subview m_local_keepers.work }
      in
      let jumped, _ = press keepers "J" in
      Alcotest.(check bool) "J reopens the Inbox Queue from Keepers" true
        (Nav.equal_workspace jumped.nav.workspace Nav.Work
         && Nav.equal_work_tab jumped.work.active_tab Nav.Work_inbox
         && Work_store.equal_inbox_subview jumped.work.inbox_subview
              Work_store.Inbox_queue);
      Alcotest.(check (option string)) "J selects the held tool in the Queue"
        (Some "tool:ap-1") jumped.attention.selected_id)
    [ Work_store.Inbox_rules; Work_store.Inbox_history ]

(* A step that holds another tool's call reads as a step of that tool, not of
   the operation the approval is stored under. *)
let test_a_step_reads_as_the_tool_it_holds () =
  let step ~tool_name ~held_tool : Wire_chat_history.approval_step =
    { tool_name = Some tool_name
    ; held_tool
    ; phase = Keeper_approval_lifecycle.Approval_resolved_approved
    ; decided_by = Some Keeper_approval_lifecycle.Auto_judge
    ; call_summary = None
    }
  in
  let held =
    Approval_step_words.line
      (step ~tool_name:"outside_text_auto" ~held_tool:(Some "WebSearch"))
  in
  Alcotest.(check bool) "as the held tool" true
    (Say.equal held
       (Approval_step_words.line (step ~tool_name:"WebSearch" ~held_tool:None)));
  Alcotest.(check bool) "not as the operation" false
    (Say.equal held
       (Approval_step_words.line (step ~tool_name:"outside_text_auto" ~held_tool:None)))
;;

let suites =
  [ ( "approvals"
    , [ Alcotest.test_case "a step reads as the tool it holds" `Quick
            test_a_step_reads_as_the_tool_it_holds
      ; Alcotest.test_case "P1 #2: Work_inbox Ask/Approval focus, choice & copy sync"
            `Quick test_p1_work_inbox_ask_approval_sync
      ; Alcotest.test_case
            "Wave 4 Layer 2: HITL Gate CRUD/modes/retry, Tools quality & MCP executor"
            `Quick (fun () ->
              let t0 = Clock.Mono.of_ns 1_000_000L in
              let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
              let ws : Wire_common.workspace_identity =
                {
                  instance_id = Some "inst-1";
                  base_path = "/tmp/ws";
                  masc_root = "/tmp/ws/.masc";
                  workspace_sha256 = Some "abc";
                }
              in
              let m_ws =
                {
                  m0 with
                  server_identity = { m0.server_identity with workspace = Some ws };
                }
              in
              let gate_snap : Wire_gate.gate_snapshot =
                {
                  generated_at = Some "2026-11-24T09:00:00Z";
                  pending_error = None;
                  pending =
                    [
                      {
                        id = "appr-1";
                        keeper = "alpha";
                        tool_name = "Bash";
                        input_json = "{}";
                        waiting_s = Some 4.0;
                        phase = "blocked";
                      };
                    ];
                  retry_meta =
                    [
                      {
                        id = "appr-1";
                        input_hash =
                          "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
                        sequence = 2;
                        exact_attempt = `Assoc [ ("state", `String "unbound") ];
                        summary_attempt_disposition =
                          `Assoc
                            [
                              ("code", `String "identity_unbound");
                              ("operator_detail", `String "No prior attempt");
                            ];
                        summary = Wire_gate.Summary_not_requested;
                      };
                    ];
                  rules =
                    [
                      {
                        id = "rule-1";
                        keeper_name = "alpha";
                        tool_name = "Bash";
                        request_fingerprint = "fp-1";
                        created_at = 1795240000.0;
                        created_by = Some "admin";
                        source_approval_id = None;
                        expires_at = None;
                      };
                    ];
                  rules_error = None;
                  recent_resolved = [];
                  recent_resolved_error = None;
                  recent_resolved_partial = false;
                  hitl = None;
                }
              in
              let m1, _ =
                Update.step ~now:t0 m_ws
                  (Msg.Http_reply
                     { epoch = m_ws.epoch; reply = Msg.Reply_gate_snapshot (Ok gate_snap) })
              in
              Alcotest.(check int) "gate_snapshot populates rules" 1
                (List.length (Work_store.gate_rules_list m1.work));
              Alcotest.(check int) "gate_snapshot populates pending" 1
                (List.length (Work_store.gate_pending_list m1.work));
              (* /gate mode + del-rule + approve-always + retry + keeper-mode *)
              let run_slash (m : Model.t) cmd_str =
                match Slash.parse cmd_str with
                | Ok p ->
                    let m_next, cmds = Update.execute_slash ~now:t0 m p in
                    (m_next, Cmd.flatten cmds)
                | Error _ -> Alcotest.fail ("slash parse failed: " ^ cmd_str)
              in
              let _, cmds_mode = run_slash m1 "/gate mode manual" in
              Alcotest.(check bool) "/gate mode manual emits Post_gate_mode" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_gate_mode
                               {
                                 external_lane = false;
                                 mode = Wire_gate.Gate_manual;
                               };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_mode);
              let _, cmds_del = run_slash m1 "/gate del-rule rule-1" in
              Alcotest.(check bool) "/gate del-rule emits Post_gate_rule_delete"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_gate_rule_delete { id = "rule-1" }; _ }
                       ->
                         true
                     | _ -> false)
                   cmds_del);
              let _, cmds_always = run_slash m1 "/gate approve-always appr-1" in
              Alcotest.(check bool)
                "/gate approve-always emits Post_gate_resolution_policy remember_rule=true"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_gate_resolution_policy
                               { id = "appr-1"; approved = true; remember_rule = true; _ };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_always);
              let _, cmds_retry = run_slash m1 "/gate retry appr-1" in
              Alcotest.(check bool) "/gate retry emits Post_gate_retry" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_gate_retry { meta; _ }; _ }
                       when String.equal meta.id "appr-1" ->
                         true
                     | _ -> false)
                   cmds_retry);
              let _, cmds_km = run_slash m1 "/gate keeper-mode alpha yolo" in
              Alcotest.(check bool)
                "/gate keeper-mode emits Post_keeper_tool_approval_mode" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_keeper_tool_approval_mode
                               {
                                 keeper = "alpha";
                                 mode = Wire_gate.Approval_yolo;
                               };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_km);
              (* /exec valid JSON -> Post_mcp_tools_call + Tool_dive; invalid JSON -> 0 POSTs *)
              let m_exec, cmds_exec =
                run_slash m1 "/exec masc_status {\"brief\":true}"
              in
              Alcotest.(check bool) "/exec emits Post_mcp_tools_call" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_mcp_tools_call
                               { tool_name = "masc_status"; _ };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_exec);
              Alcotest.(check bool) "/exec opens Tool_dive" true
                (Model.active_inspector m_exec
                 = Some (Nav.Tool_inspector "masc_status"));
              let m_picker, _ =
                Nav_forms.open_inline_modal m1
                  (Nav.Tool_execute_form { tool_name = None; args_json = "{}" })
              in
              let m_picker, _ =
                Update.step ~now:t0 m_picker
                  (Msg.Key_event (key ~ctrl:true (Keymap.Input.Char "u")))
              in
              let m_picker, _ =
                Update.step ~now:t0 m_picker (Msg.Paste_text "masc_who")
              in
              let _, picker_cmds =
                Update.step ~now:t0 m_picker (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check bool) "a general execute form uses the entered tool"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_mcp_tools_call { tool_name = "masc_who"; _ }; _ } ->
                         true
                     | _ -> false)
                   (Cmd.flatten picker_cmds));
              let rpc_id cmds =
                match
                  List.find_map
                    (function
                      | Cmd.Http_post
                          { req = Cmd.Post_mcp_tools_call { rpc_id; _ }; _ } ->
                          Some rpc_id
                      | _ -> None)
                    (Cmd.flatten cmds)
                with
                | Some id -> id
                | None -> Alcotest.fail "expected MCP tool call"
              in
              let m_form, _ =
                Nav_forms.open_inline_modal m_exec
                  (Nav.Tool_execute_form
                     { tool_name = Some "masc_who"; args_json = "" })
              in
              let m_pending, form_cmds =
                Update.step ~now:t0 m_form
                  (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check bool)
                "blank arguments submit an empty object for the selected tool" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_mcp_tools_call
                             { tool_name = "masc_who"; arguments = `Assoc []; _ }; _ } ->
                         true
                     | _ -> false)
                   (Cmd.flatten form_cmds));
              let m_stale, _ =
                Update.step ~now:t0 m_pending
                  (Msg.Http_reply
                     {
                       epoch = m_pending.epoch;
                       reply =
                         Msg.Reply_mcp_tools_call
                           {
                             rpc_id = rpc_id cmds_exec;
                             tool_name = "masc_status";
                             result = Error (Msg.Decode_error "older invocation");
                           };
                     })
              in
              Alcotest.(check bool)
                "an older slash response leaves the pending form alone" true
                (match m_stale.inline_modal with
                 | Some { submitting = true; error = None; _ } -> true
                 | Some _ | None -> false);
              let tool_reply =
                Wire_mcp_tools.decode_mcp_tools_call_result ~tool_name:"masc_who"
                  (`Assoc [ ("result", `Assoc [ ("isError", `Bool false) ]) ])
                |> Result.map_error (fun s -> Msg.Decode_error s)
              in
              let m_done, _ =
                Update.step ~now:t0 m_stale
                  (Msg.Http_reply
                     {
                       epoch = m_stale.epoch;
                       reply =
                         Msg.Reply_mcp_tools_call
                           {
                             rpc_id = rpc_id form_cmds;
                             tool_name = "masc_who";
                             result = tool_reply;
                           };
                     })
              in
              Alcotest.(check bool) "owned reply closes the form" true
                (Option.is_none m_done.inline_modal);
              Alcotest.(check bool) "owned reply opens the tool with its return state"
                true
                (Option.equal Nav.equal_inspector (Model.active_inspector m_done)
                   (Some (Nav.Tool_inspector "masc_who"))
                 && Option.is_some m_done.nav.inspector_return);
              let _, cmds_bad = run_slash m1 "/exec masc_status [1,2,3]" in
              Alcotest.(check bool) "/exec rejects non-object JSON" false
                (List.exists
                   (function
                     | Cmd.Http_post { req = Cmd.Post_mcp_tools_call _; _ } ->
                         true
                     | _ -> false)
                   cmds_bad);
              (* Reply_gate_mutation refreshes gate *)
              let _, cmds_ref =
                Update.step ~now:t0 m1
                  (Msg.Http_reply
                     {
                       epoch = m1.epoch;
                       reply =
                         Msg.Reply_gate_mutation
                           {
                             label = Say.make ~ko:"ok" ~en:"ok";
                             reread = Msg.Gate_requests;
                             result = Ok ();
                           };
                     })
              in
              Alcotest.(check bool) "Reply_gate_mutation refreshes Get_gate_pending"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_gate_pending; _ } -> true
                     | _ -> false)
                   cmds_ref);
              (* Runtime_tools_usage Tools_quality_gate fetches quality + gate events + MCP tools/list *)
              let m_rt =
                {
                  m1 with
                  nav = { m1.nav with workspace = Nav.Runtime };
                  runtime =
                    m1.runtime
                    |> Runtime_state.set_tab Nav.Runtime_tools_usage
                    |> Runtime_state.set_tools_subview
                         Runtime_state.Tools_quality_gate;
                }
              in
              let vf = View_fetches.fetches_for_current_view m_rt in
              Alcotest.(check bool) "Tools_quality_gate fetches tool-quality"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_tool_quality _; _ } -> true
                     | _ -> false)
                   vf);
              Alcotest.(check bool) "Tools_quality_gate fetches gate tool events"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_gate_tool_events _; _ } ->
                         true
                     | _ -> false)
                   vf);
              Alcotest.(check bool) "Tools_quality_gate fetches MCP tools/list"
                true
                (List.exists
                   (function
                     | Cmd.Http_post { req = Cmd.Post_mcp_tools_list _; _ } ->
                         true
                     | _ -> false)
                   vf);
              (* 404 latch prevents refetch loop on tool-quality *)
              let m_404, _ =
                Update.step ~now:t0 m_rt
                  (Msg.Http_reply
                     {
                       epoch = m_rt.epoch;
                       reply =
                         Msg.Reply_tool_quality
                           (Error
                              (Msg.Http_error
                                 { status = 404; body = "not found"; api_error = None }));
                     })
              in
              Alcotest.(check bool) "tool_quality_absent latched on 404" true
                m_404.runtime.tool_quality_absent;
              let vf_404 = View_fetches.fetches_for_current_view m_404 in
              Alcotest.(check bool) "404 latched tool-quality not refetched"
                false
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_tool_quality _; _ } -> true
                     | _ -> false)
                   vf_404);
              (* 403 silent auth latch on late-approval-attempts (no incident storm) *)
              let m_inbox =
                {
                  m1 with
                  nav = { m1.nav with workspace = Nav.Work };
                  work =
                    m1.work
                    |> Work_store.set_tab Nav.Work_inbox
                    |> Work_store.set_inbox_subview Work_store.Inbox_rules;
                }
              in
              let m_403, _ =
                Update.step ~now:t0 m_inbox
                  (Msg.Http_reply
                     {
                       epoch = m_inbox.epoch;
                       reply =
                         Msg.Reply_late_approval_attempts
                           (Error
                              (Msg.Http_error
                                 { status = 403; body = "forbidden"; api_error = None }));
                     })
              in
              Alcotest.(check bool) "late_approval_auth_denied latched silently"
                true m_403.work.late_approval_auth_denied;
              let vf_403 = View_fetches.fetches_for_current_view m_403 in
              Alcotest.(check bool) "403 late-approval-attempts not refetched"
                false
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_late_approval_attempts; _ }
                       ->
                         true
                     | _ -> false)
                   vf_403);
              (* [x] Entity_reject_or_cancel deletes selected rule on Inbox_rules *)
              let _, cmds_del_x =
                Update_actions.execute_action ~now:t0 m_inbox
                  Keymap.Entity_reject_or_cancel
              in
              Alcotest.(check bool) "x on Inbox_rules deletes selected gate rule"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_gate_rule_delete { id = "rule-1" }; _ }
                       ->
                         true
                     | _ -> false)
                   cmds_del_x);
              (* Reply_work_mutation for gate decision refreshes Get_gate_pending *)
              let _, cmds_gate_ref =
                Update.step ~now:t0 m1
                  (Msg.Http_reply
                     {
                       epoch = m1.epoch;
                       reply =
                         Msg.Reply_work_mutation
                           {
                             label = Say.make ~ko:"승인" ~en:"Approved";
                             attention_id = Some "gate:appr-1";
                             decision_kind = Some Work_store.Decision_gate_approved;
                             target_id = Some "appr-1";
                             keeper = Some "alpha";
                             result = Ok ();
                           };
                     })
              in
              Alcotest.(check bool)
                "Reply_work_mutation gate decision refreshes Get_gate_pending"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_gate_pending; _ } -> true
                     | _ -> false)
                   cmds_gate_ref))
      ; Alcotest.test_case
            "Round 3 PR7: async_requests SSE and approval events"
            `Quick
            (fun () ->
              let m0 =
                Model.initial ~auth_session:Rbac.admin_session
                  ~cols:140 ~rows:36 ()
              in
              let m_async =
                {
                  m0 with
                  nav = { m0.nav with workspace = Nav.Runtime };
                  runtime =
                    {
                      (m0.runtime
                      |> Runtime_state.set_tab Nav.Runtime_tools_usage
                      |> Runtime_state.set_tools_subview
                           Runtime_state.Tools_prompts_presets)
                      with
                      pp_section = Runtime_state.Sec_async_requests;
                      async_requests =
                        Observed.known ~observed_at:t0
                          {
                            Wire_async_requests.state =
                              Wire_async_requests.Async_ready
                                {
                                  active = 0;
                                  runtime_owned = 0;
                                  ownership_unknown = 0;
                                  record_errors_count = 0;
                                };
                            requests = [];
                          };
                    };
                }
              in
              let detail_lines async_requests =
                Runtime_detail_lines.runtime_pp_detail_lines ~width:80
                  { m_async with runtime = { m_async.runtime with async_requests } }
              in
              Alcotest.(check (list bool))
                "the detail pane speaks about the requests only once they were read"
                [ true; false; false ]
                (List.map
                   (fun async_requests -> detail_lines async_requests <> [])
                   [
                     m_async.runtime.async_requests;
                     Observed.unreported;
                     Observed.failed ~reason:"offline" ~retryable:true ~at:t0;
                   ]);
              let ev_async =
                Msg.Sse_observer_delivery
                  {
                    cursor = None;
                    decoded =
                      Wire_observer.Event
                        (Wire_observer.Observation_changed
                           { topic = `Async_requests; scope = `Workspace });
                  }
              in
              let m_async', cmds_async =
                Update.step ~now:t1 m_async
                  (Msg.Sse_event { epoch = m_async.epoch; event = ev_async })
              in
              Alcotest.(check bool) "`Async_requests marks async_requests stale"
                true
                (Observed.is_stale m_async'.runtime.async_requests);
              Alcotest.(check bool) "`Async_requests dispatches Get_async_requests"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_async_requests; _ } -> true
                     | _ -> false)
                   (Cmd.flatten cmds_async));
              let step_chunk m chunk =
                Update.step ~now:t1 m
                  (Msg.Chat_stream_chunk
                     {
                       epoch = m.epoch;
                       keeper = "alpha";
                       request_id = "req-apr";
                       is_btw = false;
                       position = None;
                       chunk;
                     })
              in
              let m_s1, _ =
                step_chunk m0
                  (Wire_chat_stream.Chunk_tool_start
                     {
                       operation_id = Some "op-apr";
                       tool_use_id = "scope-1-block-0";
                       provider_tool_call_id = Some "toolu_a";
                       stream_scope = Some 1;
                       tool_name = "tool_a";
                       args_preview = None;
                     })
              in
              let m_s2, _ =
                step_chunk m_s1
                  (Wire_chat_stream.Chunk_tool_start
                     {
                       operation_id = Some "op-apr";
                       tool_use_id = "scope-1-block-1";
                       provider_tool_call_id = Some "toolu_b";
                       stream_scope = Some 1;
                       tool_name = "tool_b";
                       args_preview = None;
                     })
              in
              let m_s3, cmds_apr1 =
                step_chunk m_s2
                  (Wire_chat_stream.Chunk_tool_approval_event
                     {
                       operation_id = Some "op-apr";
                       tool_use_id = "toolu_b";
                       tool_name = Some "tool_b";
                       status_label = "awaiting approval";
                       refresh_approvals = true;
                     })
              in
              Alcotest.(check bool)
                "approval requested dispatches Get_tool_approvals" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_tool_approvals; _ } -> true
                     | _ -> false)
                   (Cmd.flatten cmds_apr1));
              let m_s4, _ =
                step_chunk m_s3
                  (Wire_chat_stream.Chunk_tool_approval_event
                     {
                       operation_id = Some "op-apr";
                       tool_use_id = "toolu_b";
                       tool_name = None;
                       status_label = "approval: approved";
                       refresh_approvals = true;
                     })
              in
              let tools =
                match Fleet_state.String_map.find_opt "alpha" m_s4.fleet.chat_streams with
                | Some buf -> buf.tools
                | None -> Alcotest.fail "missing alpha chat stream"
              in
              let find_label name =
                match
                  List.find_opt
                    (fun (tc : Fleet_state.active_tool_call) ->
                      String.equal tc.tool_name name)
                    tools
                with
                | Some tc -> tc.progress_label
                | None -> Alcotest.fail ("missing tool " ^ name)
              in
              Alcotest.(check (option string))
                "sibling running tool_a untouched by tool_b approval settlement"
                None (find_label "tool_a");
              Alcotest.(check (option string))
                "awaiting tool_b receives approval settled label"
                (Some "approval: approved") (find_label "tool_b");
              let m_s5, _ =
                step_chunk m_s4
                  (Wire_chat_stream.Chunk_tool_approval_event
                     {
                       operation_id = Some "op-apr";
                       tool_use_id = "toolu_unknown";
                       tool_name = None;
                       status_label = "approval: rejected";
                       refresh_approvals = true;
                     })
              in
              let tools_after =
                match Fleet_state.String_map.find_opt "alpha" m_s5.fleet.chat_streams with
                | Some buf -> buf.tools
                | None -> Alcotest.fail "missing alpha chat stream after unmatched settle"
              in
              let find_label_after name =
                match
                  List.find_opt
                    (fun (tc : Fleet_state.active_tool_call) ->
                      String.equal tc.tool_name name)
                    tools_after
                with
                | Some tc -> tc.progress_label
                | None -> Alcotest.fail ("missing tool " ^ name)
              in
              Alcotest.(check (option string))
                "unmatched tool_name=None approval event does not hijack running sibling tool_a"
                None (find_label_after "tool_a");
              Alcotest.(check (option string))
                "unmatched tool_name=None approval event leaves settled tool_b unchanged"
                (Some "approval: approved") (find_label_after "tool_b"))
      ; Alcotest.test_case
            "Round 5 PR5: parallel tool approvals, handoff reopen, 7d KPI isolation, per-keeper waiting 404, approval modes SSE"
            `Quick
            (fun () ->
              let t0 = Clock.Mono.of_ns 100_000_000_000L in
              let t1 = Clock.Mono.of_ns 101_000_000_000L in
              let m0 =
                Model.initial ~auth_session:Rbac.admin_session
                  ~cols:120 ~rows:30 ()
              in
              (* 1. Parallel same-tool-name calls disambiguated via provider_tool_call_id *)
              let keeper = "alpha" in
              let step_chunk m chunk =
                Update.step ~now:t0 m
                  (Msg.Chat_stream_chunk
                     {
                       epoch = m.epoch;
                       keeper;
                       request_id = "req-par";
                       is_btw = false;
                       position = None;
                       chunk;
                     })
              in
              let m1, _ =
                step_chunk m0
                  (Wire_chat_stream.Chunk_tool_start
                     {
                       operation_id = Some "op-par";
                       tool_use_id = "scope-1-block-0";
                       provider_tool_call_id = Some "call_first";
                       stream_scope = Some 1;
                       tool_name = "bash";
                       args_preview = Some "ls";
                     })
              in
              let m2, _ =
                step_chunk m1
                  (Wire_chat_stream.Chunk_tool_start
                     {
                       operation_id = Some "op-par";
                       tool_use_id = "scope-1-block-1";
                       provider_tool_call_id = Some "call_second";
                       stream_scope = Some 1;
                       tool_name = "bash";
                       args_preview = Some "rm";
                     })
              in
              let m3, _ =
                step_chunk m2
                  (Wire_chat_stream.Chunk_tool_approval_event
                     {
                       operation_id = Some "op-par";
                       tool_use_id = "call_second";
                       tool_name = Some "bash";
                       status_label = "awaiting approval";
                       refresh_approvals = true;
                     })
              in
              let par_tools =
                (Fleet_state.String_map.find keeper m3.fleet.chat_streams).tools
              in
              let label_of id =
                (List.find
                   (fun (c : Fleet_state.active_tool_call) ->
                     String.equal c.tool_use_id id)
                   par_tools)
                  .progress_label
              in
              Alcotest.(check (option string))
                "first parallel call stays untouched" None
                (label_of "scope-1-block-0");
              Alcotest.(check (option string))
                "second parallel call matches via provider_tool_call_id"
                (Some "awaiting approval")
                (label_of "scope-1-block-1");
              (* 2. Direct-to-Observer handoff reopens transport-suspended tool but not quarantined tool *)
              let m_q, _ =
                step_chunk m2
                  (Wire_chat_stream.Chunk_tool_quarantined
                     {
                       operation_id = Some "op-par";
                       tool_use_id = "scope-1-block-0";
                       kind = "invalid_args";
                       reason = Some "bad json";
                     })
              in
              let m_eof, _ =
                Update.step ~now:t0 m_q
                  (Msg.Chat_stream_done
                     {
                       epoch = m_q.epoch;
                       keeper;
                       request_id = "req-par";
                       is_btw = false;
                       result = Error (Msg.Transport Health.Stream_eof);
                     })
              in
              let m_resumed, _ =
                Update.step ~now:t1 m_eof
                  (Msg.Sse_event
                     {
                       epoch = m_eof.epoch;
                       event =
                         Msg.Sse_observer_delivery
                           {
                             cursor = None;
                             decoded =
                               Wire_observer.Event
                                 (Wire_observer.Keeper_chat_stream_frame
                                    {
                                      keeper;
                                      operation_id = "op-par";
                                      position = Some (Chat_frame_position.first ~seq:99);
                                      frame = None;
                                      chunk =
                                        Some
                                          (Wire_chat_stream.Chunk_tool_end
                                             {
                                               operation_id = Some "op-par";
                                               tool_use_id = "scope-1-block-1";
                                               tool_name = Some "bash";
                                               execution_id = None;
                                               ok = Some true;
                                               output_preview = Some "done";
                                             });
                                      at_unix = 0.0;
                                    });
                           };
                     })
              in
              let resumed_tools =
                (Fleet_state.String_map.find keeper m_resumed.fleet.chat_streams)
                  .tools
              in
              let state_of id =
                (List.find
                   (fun (c : Fleet_state.active_tool_call) ->
                     String.equal c.tool_use_id id)
                   resumed_tools)
                  .tool_state
              in
              Alcotest.(check bool)
                "quarantined tool stays Tool_unfinished after observer handoff"
                true
                (state_of "scope-1-block-0" = Fleet_state.Tool_unfinished);
              Alcotest.(check bool)
                "transport-suspended tool reopens and settles on observer handoff"
                true
                (state_of "scope-1-block-1" = Fleet_state.Tool_settled);
              (* 4. Tool_approval_mode_changed dispatches Get_tool_approval_modes *)
              let m_modes, cmds_modes =
                Update.step ~now:t1 m0
                  (Msg.Sse_event
                     {
                       epoch = m0.epoch;
                       event =
                         Msg.Sse_observer_delivery
                           {
                             cursor = None;
                             decoded =
                               Wire_observer.Event
                                 (Wire_observer.Approval_changed
                                    (Wire_observer.Tool_approval_mode_changed
                                       { keeper = "alpha" }));
                           };
                     })
              in
              Alcotest.(check bool)
                "Tool_approval_mode_changed marks tool_approval_modes stale"
                true
                (not m_modes.work.tool_approval_modes_absent);
              Alcotest.(check bool)
                "Tool_approval_mode_changed refetches Get_tool_approval_modes"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_tool_approval_modes; _ } -> true
                     | _ -> false)
                   (Cmd.flatten cmds_modes));
              (* 5. Per-keeper waiting inventory 404 does not poison other keepers *)
              let rt_404 =
                Runtime_tools_store.mark_keeper_waiting_inventory_absent ~keeper:"gone"
                  m0.runtime
              in
              Alcotest.(check bool) "404 keeper marked absent" true
                (Runtime_tools_store.is_keeper_waiting_inventory_absent ~keeper:"gone"
                   rt_404);
              Alcotest.(check bool) "other keeper not marked absent" false
                (Runtime_tools_store.is_keeper_waiting_inventory_absent ~keeper:"alpha"
                   rt_404))
      ] )
  ]
