open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* The tool that an MCP call of the TUI asks the server to run. *)
let called_mcp_tool req =
  let open Yojson.Safe.Util in
  Cmd.post_request_body req |> member "params" |> member "name" |> to_string

let test_selected_task_uses_filtered_row_order () =
  let row id title status goal_link : Wire_tasks.task =
    { id; title; status; goal_link; description = None; priority = 1;
      contract = None; created_at = None; updated_at = None;
      unanswered_rejection = None } in
  let rows = Wire_tasks.[
    row "FIRST" "작업 011" Todo Unlinked;
    row "other" "Task" (InProgress {assignee = "worker"; started_at = ""}) (Linked "g");
    row "job-01" "작업 012" (AwaitingVerification
      {assignee = "worker"; started_at = ""; submitted_at = ""; verification_id = "v"}) Unlinked;
    row "last" "작업 013" (Done {assignee = "worker"; completed_at = ""; notes = None}) (Linked "g")
  ] in
  let base = Work_store.apply_planning ~observed_at:t0 (Tui_planning_fixture.snapshot ~goals:[] ~tasks:rows) Work_store.empty in
  List.iter (fun status ->
    List.iter (fun query ->
      let work = {base with task_status_filter = status; filter_query = query} in
      let matching = Work_store.filtered_tasks work in
      List.iter (fun i ->
        let expected = if i < 0 then None else List.nth_opt matching i in
        let seen = Work_store.selected_task {work with selected_index = i} in
        Alcotest.(check bool) "selection returns the same stored row or absence" true
          (Option.equal (==) expected seen)) [-1; 0; 1; 2; 3; 4])
      [""; " 작업 01 "; "first"; "JOB-01"; "unmatched"])
    Work_store.[Status_all; Status_active; Status_awaiting_verification; Status_todo; Status_unlinked; Status_done]

let test_nav_fix6_work_inbox_filter_and_split_pane_clamping () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  (* 1. Work_inbox with 3 Attention items moves attention.triage_index *)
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
  Alcotest.(check int) "Inbox attention count = 3" 3
    (Attention.count m_inbox.attention);
  let m_i1, _ =
    Update.step ~now:t0 m_inbox (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Work_inbox Down advances triage_index 0 -> 1" 1
    m_i1.attention.triage_index;
  let m_i2, _ =
    Update.step ~now:t0 m_i1 (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Work_inbox second Down advances triage_index 1 -> 2" 2
    m_i2.attention.triage_index;
  let m_iu, _ =
    Update.step ~now:t0 m_i2 (Msg.Key_event (key Keymap.Input.Up))
  in
  Alcotest.(check int) "Work_inbox Up moves triage_index 2 -> 1" 1
    m_iu.attention.triage_index;

  (* 2. Work_store.filtered_tasks unified active/done/sched filters *)
  let mk_task id status : Wire_tasks.task =
    {
      id;
      title = "Task " ^ id;
      description = None;
      priority = 1;
      status;
      goal_link = Wire_tasks.Unlinked;
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let tasks =
    [
      mk_task "t-todo" Wire_tasks.Todo;
      mk_task "t-prog"
        (Wire_tasks.InProgress { assignee = "alpha-1"; started_at = "now" });
      mk_task "t-done"
        (Wire_tasks.Done
           { assignee = "alpha-1"; completed_at = "now"; notes = None });
    ]
  in
  let mk_sched id : Wire_schedules.schedule_row =
    {
      schedule_instance_id = "si-" ^ id;
      schedule_id = id;
      status = Wire_schedules.Sched_scheduled;
      source = "keeper.toml";
      due_at_unix = 1_800_000_000.0;
      next_due_at_unix = None;
      recurrence_kind = "cron";
      recurrence_summary = "0 * * * *";
      payload_kind = None;
      payload_support = "prompt";
      payload_target = None;
      payload_keeper_name = Some "alpha-1";
      payload_summary = None;
      last_wake_unix = None;
      last_disposition = Wire_schedules.Wake_never;
      observation = None;
    }
  in
  let w_ts =
    Work_store.empty
    |> Work_store.set_tab Nav.Work_tasks
    |> Work_store.apply_planning ~observed_at:t0 (Tui_planning_fixture.snapshot ~goals:[] ~tasks)
    |> Work_store.apply_schedules ~observed_at:t0
         ([ mk_sched "s-1"; mk_sched "s-2" ], None)
  in
  let with_status st = Work_store.set_task_status_filter st w_ts in
  Alcotest.(check int) "Active chip returns 1 claimed/in-progress task" 1
    (List.length (Work_store.filtered_tasks (with_status Work_store.Status_active)));
  Alcotest.(check int) "Todo chip returns 1 todo task" 1
    (List.length (Work_store.filtered_tasks (with_status Work_store.Status_todo)));
  Alcotest.(check int) "Done chip returns 1 done task" 1
    (List.length (Work_store.filtered_tasks (with_status Work_store.Status_done)));
  Alcotest.(check int) "text 'active' is a plain search, not a status chip" 0
    (List.length (Work_store.filtered_tasks (Work_store.set_filter "active" w_ts)));
  let w_sched = Work_store.set_tab Nav.Work_schedules w_ts in
  Alcotest.(check int) "Schedules 1st-class tab has 2 schedules" 2
    (List.length (Work_store.filtered_schedules w_sched));
  let w_cycled =
    List.fold_left
      (fun w _ -> Work_store.cycle_task_status_filter w)
      w_ts Work_store.all_task_status_filters
  in
  Alcotest.(check bool) "cycling every chip wraps back to All" true
    (Work_store.equal_task_status_filter Work_store.Status_all
       w_cycled.task_status_filter);
  let m_tasks =
    let m = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    { m with nav = { m.nav with workspace = Nav.Work }; work = w_ts }
  in
  let m_space, _ =
    Update.step ~now:t0 m_tasks (Msg.Key_event (char_key " "))
  in
  Alcotest.(check bool) "Space on Work_tasks selects the Active chip" true
    (Work_store.equal_task_status_filter Work_store.Status_active
       m_space.work.task_status_filter);
  let m_chip_esc, _ =
    Update.step ~now:t0 m_space (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc on a non-All chip returns it to All" true
    (Work_store.equal_task_status_filter Work_store.Status_all
       m_chip_esc.work.task_status_filter);
  let w_sched_clamped = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:99 w_sched in
  Alcotest.(check int) "Schedules tab clamps cleanly at 1 (no dead zone)" 1
    w_sched_clamped.selected_index;

  (* 3. Split-pane dead-zone clamping on Tab (Work_pipeline, Runtime_tools_connectors, Knowledge_memory) *)
  let goals5 = List.init 5 (fun i -> sample_goal ~id:(Printf.sprintf "g-%d" i) ()) in
  let verifs2 =
    List.init 2 (fun i : Wire_verification.verification_request ->
        {
          request_id = Printf.sprintf "v-%d" i;
          task_id = Printf.sprintf "t-%d" i;
          task_title = "Verify";
          submitted_by = "alpha-1";
          created_at_unix = None;
          completion_contract = [];
          required_artifacts = Ok [];
          submitted_evidence = Wire_verification.Submitted [];
          evidence_projection_error = None;
          review_observation = None;
        })
  in
  let m_pipe =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work; pane_index = 0 };
      work =
        Work_store.empty
        |> Work_store.set_tab Nav.Work_pipeline
        |> Work_store.apply_planning ~observed_at:t0 (Tui_planning_fixture.snapshot ~goals:goals5 ~tasks:[])
        |> Work_store.apply_verifications ~observed_at:t0 verifs2;
    }
  in
  let m_pipe_end, _ =
    Update.step ~now:t0 m_pipe (Msg.Key_event (key Keymap.Input.End))
  in
  Alcotest.(check int) "Work_pipeline pane 0 End lands on goal index 4" 4
    m_pipe_end.work.selected_index;
  let m_pipe_tab, _ =
    Update.step ~now:t0 m_pipe_end (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check int) "Tab switches pane_index 0 -> 1" 1
    m_pipe_tab.nav.pane_index;
  Alcotest.(check int) "Tab preserves Goals selected_index (4)" 4
    m_pipe_tab.work.selected_index;
  Alcotest.(check int) "Tab keeps verif_selected_index clamped (0)" 0
    m_pipe_tab.work.verif_selected_index;
  let m_pipe_dn, _ =
    Update.step ~now:t0 m_pipe_tab (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Down on pane 1 moves verif_selected_index to 1" 1
    m_pipe_dn.work.verif_selected_index;
  Alcotest.(check int) "Down on pane 1 preserves Goals selected_index (4)" 4
    m_pipe_dn.work.selected_index;

  (* Runtime_connectors: 6 connectors on pane 0, their bindings on pane 1, 2
     MCP clients on pane 2 *)
  let conns6 =
    List.init 6 (fun i : Wire_connectors.connector_row ->
        {
          connector_id = Printf.sprintf "conn-%d" i;
          display_name = Printf.sprintf "Conn %d" i;
          connection = Wire_connectors.Connector_connected;
          enabled = true;
          config_state = Wire_connectors.Config_enabled;
          error = None;
          configured_bindings = Some (Wire_connectors.Bindings_read []);
          gateway = None;
        })
  in
  let mcps2 =
    List.init 2 (fun i : Wire_mcp_clients.mcp_client_row ->
        {
          name = Printf.sprintf "mcp-%d" i;
          agent_type = "mcp";
          keeper_name = None;
          keeper_id = None;
          status = "active";
          current_task = None;
          session_bound_at_unix = Some 90.0;
          last_seen_unix = Some 100.0;
          capabilities = [];
        })
  in
  let m_tc =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; pane_index = 0 };
      runtime =
        Runtime_state.empty
        |> Runtime_state.set_tab Nav.Runtime_connectors
        |> Runtime_connectors_store.apply_connectors ~observed_at:t0 conns6
        |> Runtime_mcp_store.apply_mcp_clients ~observed_at:t0
             { Wire_mcp_clients.clients = mcps2; read_failures = [] };
    }
  in
  (* A refresh that shrinks the selected connector's bindings keeps the stored
     index on a binding that exists. *)
  let with_bindings count =
    let bindings =
      List.init count (fun i : Wire_connectors.connector_binding ->
          {
            target = Wire_connectors.Channel_target (string_of_int i);
            keeper_name = "haneul";
            stance = None;
          })
    in
    [ { (List.hd conns6) with configured_bindings = Some (Wire_connectors.Bindings_read bindings) } ]
  in
  let shrunk =
    { (Runtime_connectors_store.apply_connectors ~observed_at:t0 (with_bindings 3) Runtime_state.empty) with
      connector_binding_selected_index = 2
    }
    |> Runtime_connectors_store.apply_connectors ~observed_at:t0 (with_bindings 2)
  in
  Alcotest.(check int) "the binding selection follows a shorter list" 1
    shrunk.connector_binding_selected_index;
  let m_tc_end, _ =
    Update.step ~now:t0 m_tc (Msg.Key_event (key Keymap.Input.End))
  in
  Alcotest.(check int) "Runtime connectors pane 0 End lands on index 5" 5
    m_tc_end.runtime.connector_selected_index;
  let m_tc_bindings, _ =
    Update.step ~now:t0 m_tc_end (Msg.Key_event (key Keymap.Input.Tab))
  in
  let m_tc_tab, _ =
    Update.step ~now:t0 m_tc_bindings (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check int) "Tab preserves Connectors selected_index (5)" 5
    m_tc_tab.runtime.connector_selected_index;
  Alcotest.(check int) "Tab keeps MCP Clients index clamped (0)" 0
    m_tc_tab.runtime.mcp_client_selected_index;
  let m_tc_dn, _ =
    Update.step ~now:t0 m_tc_tab (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Down on pane 2 moves mcp_client_selected_index to 1" 1
    m_tc_dn.runtime.mcp_client_selected_index;
  Alcotest.(check int) "Down on pane 2 preserves Connectors index (5)" 5
    m_tc_dn.runtime.connector_selected_index;

  (* Knowledge_memory: 4 conflicts on pane 0, 1 diff entry on pane 1 *)
  let conflicts4 =
    let claim side i : Wire_world_memory.world_claim =
      {
        claim_id = Printf.sprintf "%s-%d" side i;
        claim = "Claim";
        stage = "working";
        supporting_keepers = [ "alpha" ];
        support_count = 1;
        category = "fact";
        scope = "workspace";
      }
    in
    List.init 4 (fun i : Wire_world_memory.memory_conflict ->
        { from_claim = claim "from" i; to_claim = claim "to" i; reason = "Conflict" })
  in
  let world_mem : Wire_world_memory.world_memory =
    {
      ledger_state = Wire_world_memory.World_ledger_available;
      claims = [];
      edges = [];
      conflicts = conflicts4;
      briefing =
        {
          status = Wire_world_memory.Briefing_current;
          text = None;
          source_ids_count = 0;
        };
      librarian_writers = Wire_world_memory.Writers_none_in_process;
    }
  in
  let diff1 =
    Tui_memory_diff_fixture.(
      world_diff
        [ Claim_changed (claim_change ~seq:1 ~kind:Claim_added ~id:"mem-1" "One diff entry") ])
  in
  let m_km =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.apply_world_memory ~observed_at:t0 world_mem
        |> Knowledge_memory_store.set_memory_diff ~keeper:None
             ~window:Knowledge_state.Window_24h
             (Observed.known ~observed_at:t0 diff1);
    }
  in
  let m_km_end, _ =
    Update.step ~now:t0 m_km (Msg.Key_event (key Keymap.Input.End))
  in
  Alcotest.(check int) "Knowledge_memory pane 0 End lands on conflict index 3" 3
    m_km_end.knowledge.selected_index;
  let m_km_tab, _ =
    Update.step ~now:t0 m_km_end (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check int) "Tab preserves Knowledge_memory conflict selected_index (3)"
    3 m_km_tab.knowledge.selected_index;
  Alcotest.(check int) "Tab keeps Knowledge_memory diff_scroll_offset clamped (0)"
    0 m_km_tab.knowledge.diff_scroll_offset

let check_task_creation ~workspace m_tasks =
  let edit event m = fst (Update.step ~now:t0 m event) in
  let paste text = edit (Msg.Paste_text text) in
  let tab = edit (Msg.Key_event (key Keymap.Input.Tab)) in
  let backspace = edit (Msg.Key_event (key Keymap.Input.Backspace)) in
  let submit m = Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Enter)) in
  let refused m =
    let next, posts = submit m in
    match next.inline_modal, posts with
    | Some { submitting = false; error = Some _; _ }, [] -> next
    | _ -> Alcotest.fail "Invalid task input must stay editable without a write"
  in
  let title = "로그인 확인" in
  let json =
    Alcotest.testable (fun fmt value -> Yojson.Safe.pretty_print fmt value) Yojson.Safe.equal
  in
  let check_creation ~priority extra m =
    let open Yojson.Safe.Util in
    match submit m with
    | _, [ Cmd.Http_post { req = (Cmd.Post_task_create { creation_request_id; _ } as req); _ } ] ->
        let body = Cmd.post_request_body req in
        Alcotest.(check bool) "a creation has an identity" true (String.trim creation_request_id <> "");
        Alcotest.(check string) "same submission on the wire" creation_request_id (member "id" body |> to_string);
        let params = member "params" body in
        Alcotest.(check string) "Task creation tool" "masc_add_task"
          (member "name" params |> to_string);
        let expected =
          `Assoc
            ([ "creation_request_id", `String creation_request_id;
               "title", `String title; "priority", `Int priority ] @ extra
             @ [ "expected_workspace", Wire_common.encode_expected_workspace workspace ])
        in
        Alcotest.check json "Task creation arguments" expected (member "arguments" params)
    | _ -> Alcotest.fail "Submitting a task must issue exactly one write"
  in
  let opened = edit (Msg.Key_event (char_key "n")) m_tasks in
  (match opened.nav.overlay with
  | Some (Nav.Inline_action Nav.Task_create_form) -> ()
  | _ -> Alcotest.fail "[n] on Work_tasks must open Task_create_form");
  let titled = opened |> paste "   " |> refused |> paste title in
  check_creation ~priority:3 [] titled;
  let unidentified = { titled with server_identity = { titled.server_identity with workspace = None } } in
  Alcotest.(check bool) "no task write without an observed workspace" true
    (snd (submit unidentified) = []);
  let criteria =
    titled |> tab |> backspace |> paste "9" |> refused |> backspace |> paste "1"
    |> tab |> paste "g-1" |> tab |> paste "로그인 흐름 점검" |> tab
  in
  let detailed extra =
    check_creation ~priority:1
      ([ "description", `String "로그인 흐름 점검"; "goal_id", `String "g-1" ] @ extra)
  in
  detailed [] (criteria |> paste "  \n\u{3000} \u{a0}" |> tab |> paste "\n \u{feff}");
  let conditions =
    criteria |> paste "\u{3000} 로그인, 로그아웃 성공 \u{a0}"
    |> edit (Msg.Key_event (key ~shift:true Keymap.Input.Enter))
    |> paste "  다시 로그인 성공  " |> tab
  in
  let evidence m =
    m |> paste "  성공, 실패 기록"
    |> edit (Msg.Key_event (char_key ~ctrl:true "j"))
    |> paste "  화면 캡처 \n  \n  요청 ID  "
  in
  let completion =
    "completion_contract", `List [ `String "로그인, 로그아웃 성공"; `String "다시 로그인 성공" ]
  in
  let proof =
    "required_evidence", `List [ `String "성공, 실패 기록"; `String "화면 캡처"; `String "요청 ID" ]
  in
  detailed [ "contract", `Assoc [ completion ] ] conditions;
  detailed [ "contract", `Assoc [ proof ] ] (evidence (tab criteria));
  detailed [ "contract", `Assoc [ completion; proof ] ] (evidence conditions);

  (* Esc can dismiss a pending form. Deliver both answers in the epoch in
     which they were sent, with a second creation already in flight. *)
  let send m =
    match submit m with
    | next, [ Cmd.Http_post { req = Cmd.Post_task_create { modal_submission_id; creation_request_id; _ }; _ } ] ->
        next, modal_submission_id, creation_request_id
    | _ -> Alcotest.fail "expected one numbered task POST"
  in
  let first, first_id, first_creation = send titled in
  let second, second_id, second_creation =
    first |> edit (Msg.Key_event (key Keymap.Input.Escape))
    |> edit (Msg.Key_event (char_key "n")) |> paste title
    |> tab |> tab |> tab |> tab |> tab |> evidence |> send
  in
  Alcotest.(check bool) "two independent submissions" true (first_id <> second_id);
  Alcotest.(check bool) "creation IDs are independent" false (String.equal first_creation second_creation);
  let reply modal_submission_id result m =
    let reply = Msg.Reply_task_create { modal_submission_id; result } in
    edit (Msg.Http_reply { epoch = first.epoch; reply }) m
  in
  let uncertain = Ok (Wire_mcp_write.Unconfirmed
      {|{"message":"backlog locked","access_token":{"value":"hidden-value"}}|}) in
  let pending = reply second_id uncertain second in
  Alcotest.(check bool) "an uncertain draft explains why without the credential" true
    (match pending.inline_modal with
     | Some { submitting = false; error = Some detail; _ } ->
         Text_util.contains_ci ~needle:"backlog locked" detail
         && not (Text_util.contains_ci ~needle:"hidden-value" detail)
     | _ -> false);
  let accepted = Ok (Wire_mcp_write.Recorded "task-001") in
  let declined = Ok (Wire_mcp_write.Refused "goal closed") in
  let unavailable = Error (Msg.Http_error { status = 503; body = "busy"; api_error = None }) in
  List.iter (fun result ->
    let late = reply first_id result second in
    match late.inline_modal with
    | Some { submitting = true; submission_id; error = None; _ } ->
        Alcotest.(check int) "late answer leaves the next submission pending" second_id submission_id
    | _ -> Alcotest.fail "an earlier request changed the new form")
    [ accepted; declined; unavailable; uncertain ];
  List.iter (fun result ->
    let rejected = second |> reply first_id accepted |> reply second_id result in
    match rejected.inline_modal with
    | Some { submitting = false; error = Some _; _ } ->
        check_creation ~priority:3 [ "contract", `Assoc [ proof ] ] rejected
    | _ -> Alcotest.fail "the current failure must leave the same evidence ready to retry")
    [ declined; unavailable; uncertain ];
  let saved = second |> reply first_id declined |> reply second_id accepted in
  Alcotest.(check bool) "the matching success closes the draft" true
    (Option.is_none saved.inline_modal)

let test_goal_edit_due_date () =
  let workspace : Wire_common.workspace_identity =
    { instance_id = Some "work"; base_path = "/repo"; masc_root = "/repo/.masc"; workspace_sha256 = None }
  in
  let type_date value (m : Model.t) =
    match m.inline_modal with
    | Some ({ submitting = false; _ } as modal) ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "goal_due_date" then { f with value } else f)
            modal.fields
        in
        { m with inline_modal = Some { modal with fields } }
    | _ -> Alcotest.fail "the Goal form is not open for editing"
  in
  let edit ?typed stored =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    let goal = { (sample_goal ~phase:Wire_goals.Executing ()) with due_date = stored } in
    let m =
      { base with
        nav = { base.nav with workspace = Nav.Work; sidebar_focused = false };
        server_identity = { base.server_identity with workspace = Some workspace };
        work =
          Work_store.empty
          |> Work_store.apply_planning ~observed_at:t0
               (Tui_planning_fixture.snapshot ~goals:[ goal ] ~tasks:[])
          |> Work_store.set_tab Nav.Work_pipeline }
    in
    let opened, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "e")) in
    match typed with
    | None -> opened
    | Some value -> type_date value opened
  in
  let send m =
    match Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Enter)) with
    | next, [ Cmd.Http_post { req = (Cmd.Post_goal_upsert { modal_submission_id; _ } as req); _ } ] ->
        let arguments =
          Yojson.Safe.Util.(Cmd.post_request_body req |> member "params" |> member "arguments" |> to_assoc)
        in
        next, modal_submission_id, List.assoc_opt "due_date" arguments
    | _ -> Alcotest.fail "expected one Goal save"
  in
  let check name expected m =
    let _, _, sent = send m in
    Alcotest.(check (option string)) name expected (Option.map Yojson.Safe.to_string sent)
  in
  let stored = Some "2027-01-31" in
  check "an untouched date is left out" None (edit stored);
  check "an untouched blank is left out" None (edit None);
  check "a blanked date is cleared" (Some "null") (edit ~typed:"" stored);
  check "spaces count as blank" (Some "null") (edit ~typed:"  " stored);
  check "a new date is sent" (Some {|"2027-02-28"|}) (edit ~typed:"2027-02-28" stored);
  let unanswered m =
    let pending, modal_submission_id, _ = send m in
    let reply =
      Msg.Reply_goal_upsert
        { modal_submission_id; id = Some "g-1"; result = Ok (Wire_mcp_write.Unconfirmed "no receipt") }
    in
    fst (Update.step ~now:t0 pending (Msg.Http_reply { epoch = pending.epoch; reply }))
  in
  let cleared = unanswered (edit ~typed:"" stored) in
  check "retrying an unconfirmed clear sends it again" (Some "null") cleared;
  check "putting the date back after an unconfirmed clear sends it" (Some {|"2027-01-31"|})
    (type_date "2027-01-31" cleared);
  check "a retry leaves out a date no save carried" None (unanswered (edit stored));
  check "a retry leaves out a blank no save carried" None (unanswered (edit None))

let test_work_and_board_crud_requests_and_guards () =
  (* 2. MCP 2026-07-28 envelope, goal measure parsing, and strict allowlist encoders *)
  (match Wire_goals.parse_goal_measure_input ~kind:"done_when" ~spec:"All CRUD wired" with
  | Ok (Goal_measure.Done_when { condition })
    when String.equal (condition :> string) "All CRUD wired" -> ()
  | _ -> Alcotest.fail "done_when measure parse failed");
  (match Wire_goals.parse_goal_measure_input ~kind:"count" ~spec:"14 files" with
  | Ok (Goal_measure.Count { noun; total })
    when String.equal (noun :> string) "files" && (total :> int) = 14 -> ()
  | _ -> Alcotest.fail "count measure parse failed");
  (match Wire_goals.parse_goal_measure_input ~kind:"quantity" ~spec:"<= 100 ms" with
  | Ok (Goal_measure.Quantity { unit; direction = Goal_measure.At_most; target })
    when String.equal (unit :> string) "ms" && Float.equal (target :> float) 100.0 -> ()
  | _ -> Alcotest.fail "quantity measure parse failed");
  Alcotest.(check bool) "invalid count measure refused" true
    (Result.is_error (Wire_goals.parse_goal_measure_input ~kind:"count" ~spec:"0 files"));
  let ws : Wire_common.expected_workspace =
    { base_path = "/repo"; masc_root = "/repo/.masc" }
  in
  let link_req =
    Cmd.Post_task_link_goal
      { task_id = "task-001"; goal_id = "goal-1"; expected_workspace = ws }
  in
  Alcotest.(check string) "task link-goal REST path"
    "/api/v1/tasks/task-001/link-goal"
    (Cmd.post_request_path link_req);
  Alcotest.(check string) "task link-goal strict 2-field body"
    {|{"goal_id":"goal-1","expected_workspace":{"base_path":"/repo","masc_root":"/repo/.masc"}}|}
    (Yojson.Safe.to_string (Cmd.post_request_body link_req));
  let upsert_req =
    Cmd.Post_goal_upsert
      {
        modal_submission_id = 1;
        id = None;
        title = "Ship TUI CRUD";
        measure =
          Some
            (Result.get_ok
               (Wire_goals.parse_goal_measure_input ~kind:"done_when"
                  ~spec:"All routes tested"));
        procedure = "Check board:post-1 and test suite";
        priority = Some 2;
        due_date = Wire_goals.Keep_due_date;
        expected_workspace = ws;
      }
  in
  Alcotest.(check string) "goal upsert MCP path" "/mcp"
    (Cmd.post_request_path upsert_req);
  Alcotest.(check string) "goal upsert MCP tool name" "masc_goal_upsert"
    (called_mcp_tool upsert_req);
  let upsert_json_str = Yojson.Safe.to_string (Cmd.post_request_body upsert_req) in
  Alcotest.(check bool) "goal upsert body contains protocol version 2026-07-28 and no legacy status"
    true
    (let has sub =
       let n = String.length upsert_json_str and m = String.length sub in
       let rec loop i =
         if i + m > n then false
         else if String.equal (String.sub upsert_json_str i m) sub then true
         else loop (i + 1)
       in
       loop 0
     in
     has "2026-07-28" && has "masc_goal_upsert" && not (has {|"status":|}) && not (has {|"phase":|}));
  let pin_req =
    Cmd.Post_board_pin
      { post_id = "p-1"; node_id = "node-p-1"; pinned = true }
  in
  Alcotest.(check string) "board pin path" "/graphql"
    (Cmd.post_request_path pin_req);
  let pin_body = Cmd.post_request_body pin_req in
  Alcotest.(check bool) "board pin GraphQL body" true
    (let open Yojson.Safe.Util in
     member "operationName" pin_body
     = `String "TuiSetBoardPostPinnedMutation"
     && (pin_body |> member "variables" |> member "input")
        = `Assoc [ ("pinned", `Bool true); ("postId", `String "node-p-1") ]);
  let del_req =
    Cmd.Post_board_delete
      { post_id = "p-1"; node_id = "node-p-1"; modal_submission_id = 7 }
  in
  Alcotest.(check string) "board delete path" "/graphql"
    (Cmd.post_request_path del_req);
  let del_body = Cmd.post_request_body del_req in
  Alcotest.(check bool) "board delete GraphQL body" true
    (let open Yojson.Safe.Util in
     member "operationName" del_body = `String "TuiDeleteBoardPostMutation"
     && (del_body |> member "variables" |> member "input")
        = `Assoc [ ("postId", `String "node-p-1") ]);
  (* 3. Store setup with workspace identity, tasks (1 goalless, 1 linked), and goals *)
  let ws_id : Wire_common.workspace_identity =
    {
      instance_id = Some "inst-2";
      base_path = "/repo";
      masc_root = "/repo/.masc";
      workspace_sha256 = Some "sha-ws";
    }
  in
  let task_goalless : Wire_tasks.task =
    {
      id = "task-unlinked";
      title = "Unlinked work";
      description = None;
      priority = 2;
      status = Wire_tasks.Todo;
      goal_link = Wire_tasks.Unlinked;
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let task_linked : Wire_tasks.task =
    {
      id = "task-linked";
      title = "Linked work";
      description = None;
      priority = 2;
      status = Wire_tasks.Claimed { assignee = "alpha"; claimed_at = "2026-11-24T00:00:00Z" };
      goal_link = Wire_tasks.Linked "g-1";
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m_base =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work; sidebar_focused = false };
      server_identity = { m0.server_identity with workspace = Some ws_id };
      work =
        Work_store.empty
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[ sample_goal ~id:"g-1" ~phase:Wire_goals.Executing () ] ~tasks:[ task_goalless; task_linked ]);
    }
  in
  let set_fields pairs (m : Model.t) =
    match m.inline_modal with
    | None -> Alcotest.fail "expected inline_modal open"
    | Some st ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              match List.assoc_opt f.key pairs with
              | Some v -> { f with value = v }
              | None -> f)
            st.fields
        in
        { m with inline_modal = Some { st with fields } }
  in
  (* 4. Tasks tab: [n] Create Task, [c] Transition, [g] Link Goalless Task *)
  let m_tasks = { m_base with work = Work_store.set_tab Nav.Work_tasks m_base.work } in
  check_task_creation ~workspace:ws m_tasks;
  (* [c] opens Task_transition_form seeded with 'claim' for Todo; Right cycles to 'start' *)
  let m_tr_open, _ = Update.step ~now:t0 m_tasks (Msg.Key_event (char_key "c")) in
  (match m_tr_open.inline_modal with
  | Some ({ kind = Nav.Task_transition_form { task_id = "task-unlinked" }; _ } as st) ->
      Alcotest.(check string) "Todo task defaults to claim" "claim"
        (Modal_form.modal_field_value ~key:"task_action" st)
  | _ -> Alcotest.fail "[c] on Work_tasks must open Task_transition_form");
  let m_tr_cycled, _ =
    Update.step ~now:t0 m_tr_open (Msg.Key_event (key Keymap.Input.Right))
  in
  let submitting, tr_cmds =
    Update.step ~now:t0 m_tr_cycled (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Task_transition_form emits Post_task_transition(Task_start)" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_task_transition
                   {
                     task_id = "task-unlinked";
                     action = Wire_tasks.Task_start;
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       tr_cmds);
  let reason = "task is already claimed" in
  let current = (Option.get submitting.inline_modal).submission_id in
  let refuse ?(modal_submission_id = current) task_id =
    let reply = Msg.Reply_task_transition
        { task_id; modal_submission_id; result = Ok (Wire_mcp_write.Refused reason) } in
    fst (Update.step ~now:t0 submitting (Msg.Http_reply { epoch = submitting.epoch; reply }))
  in
  let late = refuse ~modal_submission_id:(current - 1) "task-unlinked" in
  Alcotest.(check bool) "a previous submission of this task cannot unlock it" true
    (match late.inline_modal with Some { submitting = true; error = None; _ } -> true | _ -> false);
  let other = refuse "task-other" in
  Alcotest.(check bool) "refusal for another task preserves the submitting form" true
    (match other.inline_modal with
     | Some { kind = Nav.Task_transition_form { task_id = "task-unlinked" }; submitting = true; error = None; _ } -> true
     | _ -> false);
  let refused = refuse "task-unlinked" in
  Alcotest.(check (option string)) "the refused task form stays open and editable with its reason"
    (Some reason)
    (match refused.inline_modal with
     | Some { kind = Nav.Task_transition_form { task_id = "task-unlinked" }; submitting = false; error; _ } -> error
     | _ -> None);
  Alcotest.(check bool) "the refusal toast carries the server reason" true
    (match refused.toast with
     | Some { level = Model.Toast_error; message; _ } ->
         Text_util.contains_ci ~needle:reason (Say.resolve Say.Lang_en message)
     | _ -> false);
  Alcotest.(check (option string)) "the incident records the refusal" (Some reason)
    (match refused.incidents.entries with
     | { source = Health.Source_client_http; detail; _ } :: _ -> Some detail
     | _ -> None);
  (* [g] on goalless task opens Task_link_goal and emits Post_task_link_goal *)
  let m_link_open, _ = Update.step ~now:t0 m_tasks (Msg.Key_event (char_key "g")) in
  (match m_link_open.nav.overlay with
  | Some (Nav.Inline_action (Nav.Task_link_goal { task_id = "task-unlinked" })) -> ()
  | _ -> Alcotest.fail "[g] on goalless task must open Task_link_goal");
  let m_link_filled = set_fields [ ("link_goal_id", "g-1") ] m_link_open in
  let _, link_cmds =
    Update.step ~now:t0 m_link_filled (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Task_link_goal emits Post_task_link_goal" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_task_link_goal
                   { task_id = "task-unlinked"; goal_id = "g-1"; _ };
               _;
             } ->
             true
         | _ -> false)
       link_cmds);
  (* [g] on already-linked task refuses locally (constitution goalless-only rule) *)
  let m_tasks_linked, _ =
    Update.step ~now:t0 m_tasks (Msg.Key_event (key Keymap.Input.Down))
  in
  let m_link_refused, link_refused_cmds =
    Update.step ~now:t0 m_tasks_linked (Msg.Key_event (char_key "g"))
  in
  Alcotest.(check bool) "[g] on already-linked task refuses without modal or POST" true
    (Option.is_none m_link_refused.nav.overlay && link_refused_cmds = []);
  (* 5. Goals tab: [n] Create Goal requiring measure+procedure, [e] Edit Goal *)
  let m_goals = { m_base with work = Work_store.set_tab Nav.Work_pipeline m_base.work } in
  let m_gc_open, _ = Update.step ~now:t0 m_goals (Msg.Key_event (char_key "n")) in
  let m_gc_no_proc =
    set_fields
      [
        ("goal_title", "New Goal");
        ("goal_measure_kind", "done_when");
        ("goal_measure_spec", "Tests pass");
        ("goal_procedure", "   ");
      ]
      m_gc_open
  in
  let _, gc_bad_cmds =
    Update.step ~now:t0 m_gc_no_proc (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "blank procedure blocks Goal_upsert_form submit" 0
    (List.length gc_bad_cmds);
  let m_gc_ok =
    set_fields
      [
        ("goal_title", "New Goal");
        ("goal_measure_kind", "count");
        ("goal_measure_spec", "3 PRs");
        ("goal_procedure", "Verify Stack C PRs");
        ("goal_priority", "1");
      ]
      m_gc_open
  in
  let _, gc_cmds =
    Update.step ~now:t0 m_gc_ok (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Goal_upsert_form create emits Post_goal_upsert(id=None)" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_goal_upsert
                   {
                     id = None;
                     title = "New Goal";
                     measure = Some (Goal_measure.Count { noun; total });
                     procedure = "Verify Stack C PRs";
                     priority = Some 1;
                     _;
                   };
               _;
             } ->
             String.equal (noun :> string) "PRs" && (total :> int) = 3
         | _ -> false)
       gc_cmds);
  let m_ge_open, _ = Update.step ~now:t0 m_goals (Msg.Key_event (char_key "e")) in
  (match m_ge_open.nav.overlay with
  | Some (Nav.Inline_action (Nav.Goal_upsert_form (Some "g-1"))) -> ()
  | _ -> Alcotest.fail "[e] on Work_pipeline must open Goal_upsert_form (Some id)");
  let _, ge_cmds =
    Update.step ~now:t0 m_ge_open (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool)
    "Goal_upsert_form edit without touching measure preserves stored measure (measure=None)"
    true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_goal_upsert { id = Some "g-1"; measure = None; _ }; _ } ->
             true
         | _ -> false)
       ge_cmds);
  (* submit_for_verification requires non-empty task_notes *)
  let m_tr_open, _ = Update.step ~now:t0 m_tasks (Msg.Key_event (char_key "c")) in
  let m_tr_blank_verif =
    set_fields
      [ ("task_action", "submit_for_verification"); ("task_notes", "   ") ]
      m_tr_open
  in
  let _, tr_blank_cmds =
    Update.step ~now:t0 m_tr_blank_verif (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int)
    "submit_for_verification with blank notes blocked locally (0 POSTs)" 0
    (List.length tr_blank_cmds);
  let m_tr_ok_verif =
    set_fields
      [
        ("task_action", "submit_for_verification");
        ("task_notes", "CI green and evidence attached");
      ]
      m_tr_open
  in
  let _, tr_ok_cmds =
    Update.step ~now:t0 m_tr_ok_verif (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool)
    "submit_for_verification with notes emits Post_task_transition" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_task_transition
                   {
                     task_id = "task-unlinked";
                     action = Wire_tasks.Task_submit_for_verification;
                     notes = Some "CI green and evidence attached";
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       tr_ok_cmds);
  (* 6. Board & Thread_dive: [R]/[a] Reply, [u] Upvote, [p] Pin toggle, [d] Delete + dive pop *)
  let sample_post : Wire_board.board_post =
    {
      id = "post-42";
      node_id = "node-post-42";
      title = "CRUD Audit";
      body = "Details";
      author = "alpha";
      hearth = Some "general";
      post_kind = Some Wire_board.Human_post;
      visibility = Some Wire_board.Vis_public;
      created_at_unix = 1_700_000_000.0;
      updated_at_unix = None;
      score = 3;
      comment_count = 0;
      author_karma = Observed.known ~observed_at:t0 10;
      line = None;
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let m_board0 =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; sidebar_focused = false };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_board m0.knowledge;
    }
  in
  let m_board, _ =
    Update.step ~now:t0 m_board0
      (Msg.Http_reply
         {
           epoch = m_board0.epoch;
           reply =
             Msg.Reply_board_feed
               {
                 filter = Knowledge_board_store.board_filter m_board0.knowledge;
                 result =
                   Ok
                    {
                      Wire_board.posts = [ sample_post ];
                      has_more = false;
                      unreadable_sources = [];
                    };
               };
         })
  in
  let m_reply_r, _ =
    Update.step ~now:t0 m_board (Msg.Key_event (char_key ~shift:true "R"))
  in
  (match m_reply_r.nav.overlay with
  | Some (Nav.Inline_action (Nav.Board_comment { post_id = "post-42"; _ })) -> ()
  | _ -> Alcotest.fail "[R] on Knowledge_board must open Board_comment");
  let m_reply_a, _ = Update.step ~now:t0 m_board (Msg.Key_event (char_key "a")) in
  (match m_reply_a.nav.overlay with
  | Some (Nav.Inline_action (Nav.Board_comment { post_id = "post-42"; _ })) -> ()
  | _ -> Alcotest.fail "[a] on Knowledge_board must open Board_comment");
  let _, upvote_cmds = Update.step ~now:t0 m_board (Msg.Key_event (char_key "u")) in
  Alcotest.(check bool) "[u] on Knowledge_board emits Post_board_vote Up" true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_board_vote { post_id = "post-42"; direction = `Up }; _ } ->
             true
         | _ -> false)
       upvote_cmds);
  let _, pin_cmds = Update.step ~now:t0 m_board (Msg.Key_event (char_key "p")) in
  Alcotest.(check bool) "[p] on unpinned post emits Post_board_pin(pinned=true)" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_board_pin
                   { post_id = "post-42"; node_id = "node-post-42"; pinned = true };
               _;
             } ->
             true
         | _ -> false)
       pin_cmds);
  let m_board_zoomed =
    { m_board with nav = { m_board.nav with zoomed = true } }
  in
  let m_bdel_open, _ =
    Update.step ~now:t0 m_board_zoomed (Msg.Key_event (char_key "d"))
  in
  (match m_bdel_open.nav.overlay with
  | Some
      (Nav.Inline_action
         (Nav.Board_delete_post
            { post_id = "post-42"; node_id = "node-post-42"; _ })) ->
      ()
  | _ -> Alcotest.fail "[d] on zoomed Board must open Board_delete_post");
  let m_bdel_wrong =
    set_fields [ ("confirm_post_delete", "nope") ] m_bdel_open
  in
  let _, bdel_wrong_cmds =
    Update.step ~now:t0 m_bdel_wrong (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "wrong board delete confirmation emits no POST" 0
    (List.length bdel_wrong_cmds);
  let m_bdel_ok =
    set_fields [ ("confirm_post_delete", "delete") ] m_bdel_open
  in
  let m_bdel_submitting, bdel_cmds =
    Update.step ~now:t0 m_bdel_ok (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "confirmed delete emits Post_board_delete" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_board_delete
                   { post_id = "post-42"; node_id = "node-post-42"; _ };
               _;
             } ->
             true
         | _ -> false)
       bdel_cmds);
  check_replaced_board_form ~now:t1
    ~kind:
      (Nav.Board_delete_post
         {
           post_id = "post-42";
           node_id = "node-post-42";
           title = sample_post.title;
         })
    ~input:"delete" m_bdel_submitting bdel_cmds;
  let _, uncertain_cmds =
    Update.step ~now:t1 m_bdel_submitting
      (Msg.Http_reply { epoch = m_bdel_submitting.epoch;
          reply = board_form_reply bdel_cmds (Error (Msg.Decode_error "missing deletion receipt")) })
  in
  Alcotest.(check bool) "an unconfirmed deletion checks the feed without repeating the write" true
    (List.exists (function Cmd.Http_get { req = Cmd.Get_board_feed _; _ } -> true | _ -> false)
       uncertain_cmds
     && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) uncertain_cmds));
  let m_bdeleted, bdeleted_cmds =
    Update.step ~now:t1 m_bdel_submitting
      (Msg.Http_reply
         {
           epoch = m_bdel_submitting.epoch;
           reply = board_form_reply bdel_cmds (Ok ());
         })
  in
  Alcotest.(check bool) "Reply_board_delete Ok closes modal and unzooms Board" true
    (Option.is_none m_bdeleted.inline_modal
    && Option.is_none m_bdeleted.nav.overlay
    && not m_bdeleted.nav.zoomed);
  Alcotest.(check bool) "Reply_board_delete Ok refreshes Get_board_feed" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_board_feed _; _ } -> true
         | _ -> false)
       bdeleted_cmds)

let goal_selection () =
  let base = Model.initial ~auth_session:Rbac.worker_session ~cols:150 ~rows:42 () in
  let workspace : Wire_common.workspace_identity =
    { instance_id = Some "work"; base_path = "/work"; masc_root = "/work/.masc";
      workspace_sha256 = None }
  in
  let selected ?(zoomed = false) phase =
    let goals =
      [ sample_goal ~id:"another" ~phase:Wire_goals.Executing ();
        sample_goal ~id:"picked" ~phase () ]
    in
    let work = Work_store.apply_planning_goals ~observed_at:t0 goals base.work in
    let server_identity = { base.server_identity with workspace = Some workspace } in
    fst (Nav_jump.jump_to_goal ~zoomed { base with work; server_identity } "picked")
  in
  workspace, selected

let test_goal_measurement () =
  let workspace, selected = goal_selection () in
  let live = selected Wire_goals.Executing in
  let edit event m = fst (Update.step ~now:t1 m event) in
  let press event = edit (Msg.Key_event event) in
  let open_form = press (char_key "T") in
  let enter m = Update.step ~now:t1 m (Msg.Key_event (key Keymap.Input.Enter)) in
  let tab = press (key Keymap.Input.Tab) in
  let paste value = edit (Msg.Paste_text value) in
  let zoomed = selected ~zoomed:true Wire_goals.Verifying in
  Alcotest.(check bool) "mouse capture does not open a measurement" true
    (Option.is_none (press (char_key "m") live).inline_modal);
  let cannot_open label m =
    Alcotest.(check bool) label true (Option.is_none (open_form m).inline_modal)
  in
  cannot_open "focus is on a verification" (tab zoomed);
  cannot_open "linked card" { live with nav = { live.nav with pane_index = 1 } };
  cannot_open "read only" { live with auth_session = Rbac.player_session };
  cannot_open "unknown workspace"
    { live with server_identity = { live.server_identity with workspace = None } };
  cannot_open "stale list" { live with work = Work_store.invalidate_planning live.work };
  let replace (m : Model.t) (goal : Wire_goals.goal) =
    { m with work = Work_store.apply_planning_goals ~observed_at:t1 [ goal ] m.work }
  in
  let picked = sample_goal ~id:"picked" () in
  cannot_open "missing criterion" (replace live { picked with criterion_revision = None });
  let evidence = "note:warehouse" in
  let fill m = m |> open_form |> paste "3" |> tab |> paste evidence in
  let draft = fill live in
  let retained (m : Model.t) =
    match m.inline_modal with
    | Some ({ submitting = false; error = Some _; _ } as modal) ->
        Alcotest.(check string) "retain value" "3"
          (Modal_form.modal_field_value ~key:"goal_observed_value" modal);
        Alcotest.(check string) "retain evidence" evidence
          (Modal_form.modal_field_value ~key:"goal_evidence" modal)
    | _ -> Alcotest.fail "expected the editable draft and an explanation"
  in
  let not_sent m =
    let next, commands = enter m in
    Alcotest.(check bool) "a changed target cannot receive the draft" true (commands = []);
    retained next
  in
  not_sent (replace draft { picked with criterion_revision = Some "rev-2" });
  not_sent (replace draft (sample_goal ~id:"another" ()));
  not_sent { draft with work = Work_store.invalidate_planning draft.work };
  not_sent { draft with server_identity = { draft.server_identity with
    workspace = Some { workspace with masc_root = "/other/.masc" } } };
  let send m =
    match enter m with
    | next, [ Cmd.Http_post { req = (Cmd.Post_goal_measure { request; modal_submission_id } as req); _ } ] ->
        Alcotest.(check string) "MCP path" Wire_mcp_tools.mcp_rpc_path (Cmd.post_request_path req);
        Alcotest.(check string) "MCP name" "masc_goal_measure" (called_mcp_tool req);
        Alcotest.(check string) "selected goal" picked.id request.goal_id;
        Alcotest.(check (option string)) "criterion" picked.criterion_revision (Some request.criterion_revision);
        Alcotest.(check string) "base" workspace.base_path request.expected_workspace.base_path;
        Alcotest.(check string) "root" workspace.masc_root request.expected_workspace.masc_root;
        Alcotest.(check string) "value" "3" request.observed_value;
        Alcotest.(check string) "source" evidence request.evidence;
        next, modal_submission_id
    | _ -> Alcotest.fail "expected exactly one observation"
  in
  let first, first_id = send (replace draft { picked with phase = Wire_goals.Completed }) in
  Alcotest.(check bool) "no duplicate while submitting" true (snd (enter first) = []);
  let second, second_id = first |> press (key Keymap.Input.Escape) |> fill |> send in
  let target = match (press (char_key ~shift:true "t") zoomed).inline_modal with
    | Some { kind = Nav.Goal_measure_form target; _ } -> target
    | _ -> Alcotest.fail "the zoomed goal needs the same form"
  in
  let answer modal_submission_id result =
    let reply = Msg.Reply_goal_measure { modal_submission_id; target; result } in
    Update.step ~now:t1 second (Msg.Http_reply { epoch = second.epoch; reply })
  in
  let accepted = Ok (Wire_mcp_write.Recorded ()) in
  let failures = [ Ok (Wire_mcp_write.Refused "criterion changed");
                   Error (Msg.Decode_error "receipt missing") ] in
  List.iter (fun result ->
    let late, _ = answer first_id result in
    match late.inline_modal with
    | Some { submitting = true; submission_id; error = None; _ } ->
        Alcotest.(check int) "older result leaves this write in flight" second_id submission_id
    | _ -> Alcotest.fail "older result changed the next form") (accepted :: failures);
  List.iter (fun result -> retained (fst (answer second_id result))) failures;
  let saved, commands = answer second_id accepted in
  Alcotest.(check bool) "confirmed form closes" true (Option.is_none saved.inline_modal);
  Alcotest.(check bool) "reread planning from server" true
    (List.exists (function Cmd.Http_get { req = Cmd.Get_planning; _ } -> true | _ -> false) commands)

let test_goal_block () =
  let workspace, selected = goal_selection () in
  let posts m event =
    let _, cmds = Update.step ~now:t1 m (Msg.Key_event event) in
    cmds
    |> List.filter_map (function Cmd.Http_post { req; _ } -> Some req | _ -> None)
  in
  let check m event expected =
    match posts m event with
    | [ (Cmd.Post_goal_transition { request = { goal_id; action; note; _ }; _ } as req) ] ->
        Alcotest.(check string) "only the selected Goal changes" "picked" goal_id;
        Alcotest.(check bool) "the key selects the right transition" true
          (action = expected && Option.is_none note);
        let open Yojson.Safe.Util in
        let body = Cmd.post_request_body req in
        Alcotest.(check string) "the server receives the public action"
          (if expected = Wire_goals.Block then "block" else "unblock")
          (body |> member "action" |> to_string);
        let ws = member "expected_workspace" body in
        Alcotest.(check string) "the selected workspace travels with the change"
          workspace.base_path (ws |> member "base_path" |> to_string);
        Alcotest.(check string) "the selected MASC root travels with the change"
          workspace.masc_root (ws |> member "masc_root" |> to_string)
    | _ -> Alcotest.fail "expected exactly one Goal transition"
  in
  let block = char_key ~shift:true "b" in
  let ignores label m = Alcotest.(check bool) label true (posts m block = []) in
  let live = selected Wire_goals.Executing in
  check live block Wire_goals.Block;
  let zoomed = selected ~zoomed:true Wire_goals.Verifying in
  check zoomed (char_key "B") Wire_goals.Block;
  let tab ?shift m = fst (Update.step ~now:t1 m (Msg.Key_event (key ?shift Keymap.Input.Tab))) in
  let runs = tab zoomed in
  (match Pane_layout.focused_dive_pane runs with
   | Some (Work_dive_panes.Goal_verifications _) -> ()
   | _ -> Alcotest.fail "Tab should focus the expanded Goal's verification list");
  ignores "focus on a verification run cannot block the parent Goal" runs;
  check (tab ~shift:true runs) block Wire_goals.Block;
  let with_json = fst (Update.step ~now:t1 runs (Msg.Key_event (char_key " "))) in
  let json = tab with_json in
  (match Pane_layout.focused_dive_pane json with
   | Some (Work_dive_panes.Raw_json _) -> ()
   | _ -> Alcotest.fail "the last pane should hold the raw Goal");
  ignores "reading raw data cannot block the Goal" json;
  check (selected Wire_goals.Awaiting_confirmation) block Wire_goals.Block;
  check (selected (Wire_goals.Paused Wire_goals.Resume_verifying)) block Wire_goals.Block;
  let blocked = selected (Wire_goals.Blocked Wire_goals.Resume_verifying) in
  check blocked (char_key "a") Wire_goals.Unblock;
  ignores "a blocked Goal is not blocked twice" blocked;
  ignores "a completed Goal stays closed" (selected Wire_goals.Completed);
  ignores "a dropped Goal stays closed" (selected Wire_goals.Dropped);
  ignores "the key needs a workspace"
    { live with server_identity = { live.server_identity with workspace = None } };
  ignores "a player cannot change Goals" { live with auth_session = Rbac.player_session };
  ignores "an invalidated list cannot change a Goal"
    { live with work = Work_store.invalidate_planning live.work };
  ignores "an empty list cannot change a Goal"
    { live with work = Work_store.apply_planning_goals ~observed_at:t1 [] live.work };
  ignores "filter text cannot change a Goal"
    { live with nav = { live.nav with filter_focused = true } };
  ignores "a verification inspector hides the Goal"
    { live with nav = { live.nav with inspector = Some (Nav.Verification_inspector "request") } };
  Alcotest.(check bool) "fixture has a separate linked card" true
    (Pane_layout.work_pipeline_has_linked_card live);
  ignores "focus on the linked card leaves the Goal alone"
    { live with nav = { live.nav with pane_index = 1 } };
  ignores "the Tasks tab leaves the selected Goal alone"
    { live with work = Work_store.set_tab Nav.Work_tasks live.work };
  Alcotest.(check bool) "lowercase b sends no change" true (posts live (char_key "b") = [])

let suites =
  [ ( "work_and_board_crud"
    , [ Alcotest.test_case "tasks/goals MCP + link-goal + board reply/upvote/pin/delete"
            `Quick test_work_and_board_crud_requests_and_guards
      ] )
  ; ( "goals_and_verification"
    , [ Alcotest.test_case "block and unblock the selected Goal in the observed workspace"
            `Quick test_goal_block
      ; Alcotest.test_case "a Goal edit keeps, clears or replaces the due date"
          `Quick test_goal_edit_due_date
      ; Alcotest.test_case "record only for the measured goal, criterion and workspace"
            `Quick test_goal_measurement
      ; Alcotest.test_case "Task selection preserves filtered row identity"
            `Quick test_selected_task_uses_filtered_row_order
      ; Alcotest.test_case "Fix 6: Work Inbox triage, unified task filters & split-pane Tab clamping"
            `Quick test_nav_fix6_work_inbox_filter_and_split_pane_clamping
      ; Alcotest.test_case "Goal and Execution receipts retain their source"
            `Quick (fun () ->
              let initial = Model.initial () in
              let probing, _ =
                Update.step ~now:t0 initial
                  (Msg.Server_health_result
                     { epoch = initial.epoch; result = Ok (sample_health ()) })
              in
              let admin_whoami : Wire_common.auth_whoami =
                {
                  principal = { kind = Rbac.Human; id = "operator-admin" };
                  role = Rbac.Admin;
                  binding = { kind = Rbac.Session; id = "ses-admin" };
                }
              in
              let loading, _ =
                Update.step ~now:t0 probing
                  (Msg.Http_reply
                     {
                       epoch = probing.epoch;
                       reply = Msg.Reply_auth_whoami (Ok admin_whoami);
                     })
              in
              Alcotest.(check bool) "Inbox reads are pending after bootstrap"
                true
                (List.for_all
                   (fun (_, read) -> Observed.is_loading read)
                   (Work_store.inbox_queue_reads loading.work));
              let reply model reply =
                Update.step ~now:t0 model
                  (Msg.Http_reply { epoch = loading.epoch; reply })
                |> fst
              in
              let goals =
                [ sample_goal (); sample_goal ~id:"executing" ~phase:Wire_goals.Executing () ]
              in
              let check_goals model =
                Alcotest.(check (list string)) "current Goal identities" ["g-1"; "executing"]
                  (List.map (fun (goal : Wire_goals.goal) -> goal.id)
                     (Work_store.goals model.Model.work));
                Alcotest.(check bool) "Goals remain fresh" false
                  (Observed.is_stale (Work_store.goals_read model.work));
                Alcotest.(check int) "Attention includes just the awaiting goal"
                  1 (Attention.count model.attention)
              in
              let ready = reply loading (Msg.Reply_planning_goals goals) in
              check_goals ready;
              Alcotest.(check bool) "Task read still in progress" true
                (Observed.is_loading ready.work.planning);
              let unavailable =
                Msg.Http_error { status = 503; body = "read unavailable"; api_error = None }
              in
              let failed =
                reply ready
                  (Msg.Reply_planning (Error (Msg.Planning_tasks_failed unavailable)))
              in
              check_goals failed;
              Alcotest.(check bool) "terminal Execution failure is visible" true
                (Observed.is_failed failed.work.planning);
              let failed_before_execution =
                reply loading (Msg.Reply_planning (Error (Msg.Planning_goals_failed unavailable)))
              in
              Alcotest.(check bool) "Goal failure retains its provenance" true
                (Observed.is_failed (Work_store.goals_read failed_before_execution.work));
              Alcotest.(check bool) "unissued Execution read returns to unreported" true
                (match failed_before_execution.work.planning with
                 | Observed.Unreported -> true
                 | Observed.Value _ | Observed.Failed _ | Observed.Loading _ | Observed.Absent ->
                     false))
      ; Alcotest.test_case "Planning refresh preserves the selected Goal"
            `Quick (fun () ->
              let goal id priority =
                { (sample_goal ~id ~phase:Wire_goals.Executing ()) with priority }
              in
              let a, b = goal "a" 1, goal "b" 2 in
              let task id goal_link status : Wire_tasks.task =
                { id; title = id; description = None; priority = 1; status;
                  goal_link = Wire_tasks.Linked goal_link;
                  contract = None;
                  created_at = None; updated_at = None;
                  unanswered_rejection = None }
              in
              let done_status =
                Wire_tasks.Done { assignee = "alpha"; completed_at = ""; notes = None }
              in
              let a_task = task "ta" a.id Wire_tasks.Todo in
              let b_task = task "tb" b.id done_status in
              let initial = Model.initial ~auth_session:Rbac.admin_session () in
              let initial =
                { initial.work with goal_sort_mode = Work_store.Goal_sort_progress }
              in
              let fresh =
                Work_store.apply_planning ~observed_at:t0
                  (Tui_planning_fixture.snapshot ~goals:[a; b] ~tasks:[a_task; b_task]) initial
              in
              let selected work =
                Option.map (fun (goal : Wire_goals.goal) -> goal.id)
                  (Work_store.selected_goal work)
              in
              Alcotest.(check (option string)) "selection follows observed completion"
                (Some b.id) (selected fresh);
              let stale = Work_store.mark_stale_all fresh in
              Alcotest.(check (option string)) "refresh keeps selected goal stable"
                (Some b.id) (selected stale);
              let ratio work =
                match Work_store.goal_task_counts ~goal_id:b.id work with
                | Some (Ok counts) -> Work_store.completion_ratio counts
                | Some (Error _) | None -> None
              in
              Alcotest.(check (option (float 0.))) "a fresh read has the count" (Some 1.)
                (ratio fresh);
              Alcotest.(check (option (float 0.))) "a stale read has no current count" None
                (ratio stale);
              let changed =
                Work_store.apply_planning ~observed_at:t0
                  (Tui_planning_fixture.snapshot ~goals:[a; b] ~tasks:[ { a_task with status = done_status };
                                            { b_task with status = Wire_tasks.Todo } ])
                  stale
              in
              Alcotest.(check (option string)) "a new rank preserves the selected identity"
                (Some b.id) (selected changed);
              (* The row of [a] is done, that of [b] is open and [a] has the better
                 priority. Only the Tasks that the list leaves out put [b] first. *)
              let counted =
                Work_store.apply_planning ~observed_at:t0
                  { goals = [a; b];
                    tasks = [ { a_task with status = done_status };
                              { b_task with status = Wire_tasks.Todo } ];
                    linked_counts =
                      Ok
                        (Wire_tasks.String_map.of_list
                           [ a.id, Ok { Wire_tasks.total = 10; done_count = 1 };
                             b.id, Ok { Wire_tasks.total = 10; done_count = 9 } ]) }
                  initial
              in
              let order work =
                List.map (fun (goal : Wire_goals.goal) -> goal.id)
                  (Work_store.filtered_goals work)
              in
              Alcotest.(check (list string)) "the counts order the Goals, not the rows"
                [b.id; a.id] (order counted);
              let read linked_counts =
                Work_store.apply_planning ~observed_at:t0
                  { goals = [a; b]; tasks = [a_task; b_task]; linked_counts } initial
              in
              let why_not work (goal : Wire_goals.goal) =
                match Work_store.goal_task_counts ~goal_id:goal.id work with
                | Some (Error reason) -> Some reason
                | Some (Ok _) | None -> None
              in
              let uncounted = read (Error "links unread") in
              Alcotest.(check (list (option string))) "the rows stand in for no count"
                [ Some "links unread"; Some "links unread" ]
                (List.map (why_not uncounted) [ a; b ]);
              Alcotest.(check int) "they are still listed" 1
                (List.length (Work_store.goal_linked_tasks ~goal_id:b.id uncounted));
              let one_unread =
                read
                  (Ok
                     (Wire_tasks.String_map.of_list
                        [ a.id, Ok { Wire_tasks.total = 10; done_count = 1 };
                          b.id, Error "a row is unread" ]))
              in
              Alcotest.(check (list (option string))) "one Goal's failure is its own"
                [ None; Some "a row is unread" ] (List.map (why_not one_unread) [ a; b ]);
              Alcotest.(check (list string)) "and it ranks below the counted one"
                [ a.id; b.id ] (order one_unread))
      ; Alcotest.test_case "Verification replies belong to the current filter and request"
            `Quick (fun () ->
              let base = Model.initial ~auth_session:Rbac.admin_session ~cols:150 ~rows:44 () in
              let initial =
                { base with nav = { base.nav with workspace = Nav.Work };
                  work = Work_store.set_tab Nav.Work_pipeline base.work }
              in
              let request_from (next, commands) =
                let receipt =
                  List.find_map (function
                    | Cmd.Http_get { req = Cmd.Get_verifications { view; generation; _ }; _ } ->
                        Some (view, generation)
                    | _ -> None) commands
                in
                match receipt with
                | Some receipt -> next, receipt
                | None -> Alcotest.fail "expected verification GET"
              in
              let toggle model =
                request_from (Update.step ~now:t0 model (Msg.Key_event (char_key "v")))
              in
              let receive model (view, generation) result =
                Update.step ~now:t0 model
                  (Msg.Http_reply { epoch = initial.epoch;
                                    reply = Msg.Reply_verifications { view; generation; result } })
                |> fst
              in
              let first_pending, pending_before = toggle initial in
              let all, all_read = toggle first_pending in
              let awaiting, pending_now = toggle all in
              let snapshot =
                match Wire_verification.decode_verification_snapshot ~view:`Pending ~offset:0
                        (empty_verification_page ~awaiting_unresolved_total:1) with
                | Ok data -> data
                | Error message -> Alcotest.fail message
              in
              let still_waiting = receive awaiting pending_before (Ok snapshot) in
              Alcotest.(check bool) "old success cannot settle a newly reopened filter"
                true (Observed.is_loading still_waiting.work.verifications);
              let current = receive still_waiting pending_now (Ok snapshot) in
              let late = receive current all_read (Error (Msg.Decode_error "old filter response")) in
              let late = receive late pending_before (Error (Msg.Decode_error "superseded request")) in
              let invalidated, next_read =
                let dataset_changed =
                  Wire_observer.Event
                    (Wire_observer.Dataset_changed
                       { dataset = `Backlog; keeper = None })
                in
                request_from (Update.step ~now:t0 late
                  (Msg.Sse_event { epoch = late.epoch; event = Msg.Sse_observer_delivery
                      { cursor = None; decoded = dataset_changed } }))
              in
              Alcotest.(check bool) "late errors keep the current coverage"
                true
                (match late.work.verifications with
                 | Observed.Value { data = { requests = []; coverage; _ }; freshness = Observed.Fresh; _ } ->
                     coverage.awaiting_unresolved_total = Some 1
                 | Observed.Value _ | Observed.Loading _ | Observed.Failed _
                 | Observed.Absent | Observed.Unreported -> false);
              let result_after_invalidation = receive invalidated pending_now (Ok snapshot) in
              Alcotest.(check bool) "an invalidation keeps the previous result stale"
                true (Observed.is_stale result_after_invalidation.work.verifications);
              let failure =
                { snapshot with coverage = { snapshot.coverage with
                    backlog_issue = Some (Wire_verification.Backlog_unreadable "current backlog unavailable");
                    unreadable_total = Some 11 } }
              in
              let failed = receive result_after_invalidation next_read (Ok failure) in
              Alcotest.(check bool) "a newer failure remains visible beside the previous read"
                true (Observed.is_stale failed.work.verifications
                      && (match failed.work.verification_failure with
                         | Some { failure; coverage = Some coverage } ->
                             String.equal failure.reason "current backlog unavailable"
                             && Option.is_none failure.server_refusal
                             && coverage.unreadable_total = Some 11
                         | Some { coverage = None; _ } | None -> false)))
      ; Alcotest.test_case
            "Wave 3 Layer 2: Work Goals/Tasks zoom replaces Goal_dive/Task_dive (Get_verifications, Space JSON, [e] zoomed guard, Esc cascade)"
            `Quick
            (fun () ->
              let step_k m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
              let g1 = sample_goal ~id:"w3-g1" ~phase:Wire_goals.Executing () in
              let tk1 : Wire_tasks.task =
                {
                  id = "w3-tk1";
                  title = "W3 Task 1";
                  description = Some "Task description line";
                  priority = 1;
                  status =
                    Wire_tasks.InProgress
                      { assignee = "alpha"; started_at = "2026-11-25T10:00:00Z" };
                  goal_link = Wire_tasks.Linked "w3-g1";
                  contract = None;
                  created_at = Some "2026-11-25T09:00:00Z";
                  updated_at = Some "2026-11-25T10:00:00Z";
                  unanswered_rejection = None;
                }
              in
              let g2 : Wire_goals.goal =
                { g1 with id = "w3-g2"; title = "Wave 3 Second Goal" }
              in
              let tk2 : Wire_tasks.task =
                { tk1 with id = "w3-t2"; title = "Wave 3 Task 2"; goal_link = Wire_tasks.Linked "w3-g2" }
              in
              let v1 : Wire_verification.verification_request =
                {
                  request_id = "w3-v1";
                  task_id = "w3-t1";
                  task_title = "Wave 3 Task";
                  submitted_by = "alpha";
                  created_at_unix = Some 1700000000.0;
                  completion_contract = [];
                  required_artifacts = Ok [];
                  submitted_evidence = Wire_verification.Submitted [];
                  evidence_projection_error = None;
                  review_observation = None;
                }
              in
              let m0 =
                let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 ~lang:Say.Lang_en () in
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work; pane_index = 0 };
                  work =
                    base.work
                    |> Work_store.set_tab Nav.Work_tasks
                    |> Work_store.apply_planning ~observed_at:t0
                         (Tui_planning_fixture.snapshot ~goals:[ g1; g2 ] ~tasks:[ tk1; tk2 ])
                    |> Work_store.apply_verifications ~observed_at:t0 [ v1 ];
                }
              in
              (* 1. Work_tasks fetches Get_verifications alongside Get_planning *)
              let task_fetches =
                View_fetches.fetches_for_current_view ~force:true m0
              in
              Alcotest.(check bool)
                "Work_tasks fetches Get_verifications for Task detail checklist/diff"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_verifications _; _ } -> true
                     | _ -> false)
                   task_fetches);
              (* 2. Work_tasks pane 0 Space cycles filter, pane 1 Space toggles inline JSON & 1st Esc clears *)
              let m_t_sp0, _ = step_k m0 (char_key " ") in
              Alcotest.(check bool) "Work_tasks pane 0 Space cycles task_status_filter"
                true
                (not
                   (Work_store.equal_task_status_filter
                      m_t_sp0.work.task_status_filter m0.work.task_status_filter));
              let m_t_p1 = { m0 with nav = { m0.nav with pane_index = 1 } } in
              let m_t_json, _ = step_k m_t_p1 (char_key " ") in
              Alcotest.(check bool) "Work_tasks pane 1 Space toggles show_raw_json"
                true m_t_json.infra.show_raw_json;
              let m_t_esc, _ = step_k m_t_json (key Keymap.Input.Escape) in
              Alcotest.(check bool) "Work_tasks Esc clears show_raw_json first"
                false m_t_esc.infra.show_raw_json;
              (* 3. Work_pipeline zoomed pane 1 (Linked Verifs) [e] opens Goal edit modal (never blocked by unzoomed verif guard) *)
              let m_gz, _ = Nav_jump.jump_to_goal ~zoomed:true m0 "w3-g1" in
              let m_gz_p1, _ = step_k m_gz (key Keymap.Input.Tab) in
              Alcotest.(check int) "Zoomed Goal Tab moves to pane 1 (Verifier Runs)"
                1 m_gz_p1.nav.pane_index;
              let m_gz_e, _ = step_k m_gz_p1 (char_key "e") in
              Alcotest.(check bool)
                "Zoomed Goal pane 1 [e] opens Goal_upsert_form modal" true
                (Option.equal Nav.equal_overlay m_gz_e.nav.overlay
                   (Some (Nav.Inline_action (Nav.Goal_upsert_form (Some "w3-g1")))));
              (* 4. Zoomed Goal Esc cascade: Space JSON -> 1st Esc clears JSON -> 2nd Esc unzooms *)
              let m_gz_json, _ = step_k m_gz (char_key " ") in
              Alcotest.(check bool) "Zoomed Goal Space enables show_raw_json" true
                m_gz_json.infra.show_raw_json;
              let m_gz_e1, _ = step_k m_gz_json (key Keymap.Input.Escape) in
              Alcotest.(check bool) "Zoomed Goal 1st Esc clears show_raw_json while staying zoomed"
                true ((not m_gz_e1.infra.show_raw_json) && m_gz_e1.nav.zoomed);
              let m_gz_e2, _ = step_k m_gz_e1 (key Keymap.Input.Escape) in
              Alcotest.(check bool) "Zoomed Goal 2nd Esc unzooms to Work > Goals"
                false m_gz_e2.nav.zoomed;
              (* 5. Zoomed Goal #2 -> Linked Task #2 -> Esc unzooms -> Esc restores Goal #2 (not Goal #1) *)
              let m_g2z, _ = Nav_jump.jump_to_goal ~zoomed:true m0 "w3-g2" in
              (* Pane 0 of a zoomed goal is Linked Tasks; Enter there drills. *)
              let m_g2_tk, _ = step_k m_g2z (key Keymap.Input.Enter) in
              Alcotest.(check bool)
                "Drill from Zoomed Goal #2 opens Tasks on linked Task #2"
                true
                (Nav.equal_work_tab m_g2_tk.work.active_tab Nav.Work_tasks
                 && Option.equal String.equal
                      (Option.map (fun (t : Wire_tasks.task) -> t.id)
                         (Work_store.selected_task m_g2_tk.work))
                      (Some "w3-t2"));
              let m_g2_back1, _ = step_k m_g2_tk (key Keymap.Input.Escape) in
              let m_g2_back2, _ = step_k m_g2_back1 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc from Task returns to Zoomed Goal #2 with exact goal ID preserved"
                true
                (Nav.equal_work_tab m_g2_back2.work.active_tab Nav.Work_pipeline
                 && m_g2_back2.nav.zoomed
                 && Option.equal String.equal
                      (Option.map (fun (g : Wire_goals.goal) -> g.id)
                         (Work_store.selected_goal m_g2_back2.work))
                      (Some "w3-g2"));
              (* #54821 review: an unlisted goal or task ID never zooms whatever
                 stays selected. *)
              let m_missing, missing_cmds = Nav_jump.jump_to_goal ~zoomed:true m0 "w3-gone" in
              Alcotest.(check bool)
                "A jump to an unlisted goal stays put and pushes no return frame"
                true
                (Nav.equal_workspace m_missing.nav.workspace m0.nav.workspace
                 && Nav.equal_work_tab m_missing.work.active_tab Nav.Work_tasks
                 && (not m_missing.nav.zoomed)
                 && List.is_empty m_missing.nav.workspace_return_stack
                 && List.is_empty missing_cmds
                 && Option.is_some m_missing.toast);
              let m_task_missing, _ = Nav_jump.jump_to_task ~zoomed:true m0 "w3-gone" in
              Alcotest.(check bool) "A jump to an unlisted task stays put" true
                ((not m_task_missing.nav.zoomed)
                 && List.is_empty m_task_missing.nav.workspace_return_stack);
              (* A return frame whose goal is gone restores the tab, unzoomed. *)
              let gone =
                {
                  m_g2_tk with
                  work =
                    Work_store.apply_planning ~observed_at:t0
                      (Tui_planning_fixture.snapshot ~goals:[ g1 ] ~tasks:[ tk1; tk2 ]) m_g2_tk.work;
                }
              in
              let gone_back1, _ = step_k gone (key Keymap.Input.Escape) in
              let gone_back2, _ = step_k gone_back1 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc to a goal that is no longer listed does not zoom another goal"
                true
                (Nav.equal_work_tab gone_back2.work.active_tab Nav.Work_pipeline
                 && not gone_back2.nav.zoomed);
              (* #54821 review: one pane rect per focusable pane when the zoomed
                 goal has a single pane (narrow raw JSON). *)
              let narrow =
                let base = Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:36 ~lang:Say.Lang_en () in
                { m0 with breakpoint = base.breakpoint; viewport = base.viewport }
              in
              let with_json (m : Model.t) =
                { m with infra = { m.infra with show_raw_json = true } }
              in
              let zoomed_views =
                [
                  ("goal", fst (Nav_jump.jump_to_goal ~zoomed:true m0 "w3-g1"));
                  ("goal, narrow JSON",
                    with_json (fst (Nav_jump.jump_to_goal ~zoomed:true narrow "w3-g1")));
                  ("task without verifier runs",
                    fst (Nav_jump.jump_to_task ~zoomed:true m0 "w3-t2"));
                  ("task, narrow JSON",
                    with_json (fst (Nav_jump.jump_to_task ~zoomed:true narrow "w3-t2")));
                ]
              in
              List.iter
                (fun (label, (m : Model.t)) ->
                  Alcotest.(check int)
                    ("pane_rects matches focusable_pane_count: " ^ label)
                    (Pane_layout.focusable_pane_count m)
                    (List.length (Pane_layout.pane_rects m)))
                zoomed_views)
      ; Alcotest.test_case
            "verification_evidence ignores stale replies after closing inspector"
            `Quick
            (fun () ->
              let mk_verif request_id task_id : Wire_verification.verification_request =
                {
                  request_id;
                  task_id;
                  task_title = "Verify " ^ task_id;
                  submitted_by = "alpha";
                  created_at_unix = None;
                  completion_contract = [];
                  required_artifacts = Ok [];
                  submitted_evidence = Wire_verification.Submitted [];
                  evidence_projection_error = None;
                  review_observation = None;
                }
              in
              let mk_bundle task_id verification_id :
                  Wire_verification.verification_evidence_bundle =
                {
                  task_id;
                  verification_id;
                  producer = Some "alpha";
                  authority_kind = "verifier";
                  authority_actor = "judge";
                  available = true;
                  unavailable_reason = None;
                  items = [];
                }
              in
              let base =
                Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
              in
              let m0 =
                {
                  base with
                  work =
                    Work_store.apply_verifications ~observed_at:t0
                      [ mk_verif "verif-A" "task-A"; mk_verif "verif-B" "task-B" ]
                      base.work;
                }
              in
              let m_a, cmds_a =
                Nav_open.open_inspector m0 (Nav.Verification_inspector "verif-A")
              in
              Alcotest.(check bool) "opening verif-A requests evidence for verif-A" true
                (List.exists
                   (function
                     | Cmd.Http_get
                         {
                           req =
                             Cmd.Get_verification_evidence
                               { verification_id = "verif-A"; _ };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_a);
              let m_b, _ =
                Nav_open.open_inspector m_a (Nav.Verification_inspector "verif-B")
              in
              let bundle_b = mk_bundle "task-B" "verif-B" in
              let m_b_loaded, _ =
                Update.step ~now:t1 m_b
                  (Msg.Http_reply
                     {
                       epoch = m_b.epoch;
                       reply =
                         Msg.Reply_verification_evidence
                           { verification_id = "verif-B"; result = Ok bundle_b };
                     })
              in
              let stored_vid (m : Model.t) =
                Option.map fst (Observed.to_option m.work.verification_evidence)
              in
              Alcotest.(check (option string)) "in-inspector verif-B loads normally"
                (Some "verif-B") (stored_vid m_b_loaded);
              Alcotest.(check bool) "verif-B load keeps auth_denied false" false
                m_b_loaded.work.verification_evidence_auth_denied;
              let m_closed, _ =
                Update.step ~now:t1 m_b_loaded
                  (Msg.Key_event (key Keymap.Input.Escape))
              in
              Alcotest.(check bool) "Esc closes verification inspector" true
                (Option.is_none (Model.active_inspector m_closed));
              let m_after_stale_ok, _ =
                Update.step ~now:t2 m_closed
                  (Msg.Http_reply
                     {
                       epoch = m_closed.epoch;
                       reply =
                         Msg.Reply_verification_evidence
                           {
                             verification_id = "verif-A";
                             result = Ok (mk_bundle "task-A" "verif-A");
                           };
                     })
              in
              Alcotest.(check (option string))
                "stale verif-A Ok does not overwrite verif-B when inspector is closed"
                (Some "verif-B") (stored_vid m_after_stale_ok);
              let err_403 =
                Msg.Http_error { status = 403; body = "forbidden"; api_error = None }
              in
              let m_after_stale_403, _ =
                Update.step ~now:t2 m_closed
                  (Msg.Http_reply
                     {
                       epoch = m_closed.epoch;
                       reply =
                         Msg.Reply_verification_evidence
                           { verification_id = "verif-A"; result = Error err_403 };
                     })
              in
              Alcotest.(check (option string))
                "stale verif-A 403 does not overwrite verif-B when inspector is closed"
                (Some "verif-B") (stored_vid m_after_stale_403);
              Alcotest.(check bool)
                "stale verif-A 403 keeps verification_evidence_auth_denied false"
                false m_after_stale_403.work.verification_evidence_auth_denied)
      ] )
  ]
