open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* 2. 3-channel state separation & Attention urgency/fast-path *)
let test_three_channel_separation () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply =
             roster_reply
               (Ok (roster_of [ sample_keeper ~health:Wire_keepers_roster.Keeper_healthy "alpha" ]));
         })
  in
  (* Inject HTTP timeout, HTTP 500, Stream_gap, and historical Agent_failed *)
  let m2, _ =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = m1.epoch;
           reply =
             Msg.Reply_chat_history
               { keeper = "alpha"; result = Error (Msg.Transport Health.Timeout) };
         })
  in
  let m3, _ =
    Update.step ~now:t1 m2
      (Msg.Http_reply
         {
           epoch = m2.epoch;
           reply =
             Msg.Reply_dashboard_shell
               (Error
                  (Msg.Http_error
                     { status = 500; body = "boom"; api_error = None }));
         })
  in
  let m4, _ = Update.step ~now:t1 m3 (Msg.Stream_gap 5) in
  let m5, _ =
    Update.step ~now:t1 m4
      (Msg.Sse_event
         {
           epoch = m4.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 10;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Agent_core
                        {
                          kind =
                            Wire_observer.Agent_failed
                              {
                                elapsed_s = 1.2;
                                error_code = "rate_limit";
                                error = "429 retryable";
                              };
                          agent = Some "alpha";
                          tool = None;
                          task = None;
                          turn = Some 3;
                          tool_use_id = None;
                          at_unix = 100.0;
                          run_id = None;
                          execution_id = None;
                        });
               };
         })
  in
  (* Channel 3 captured all 4 historical incidents *)
  Alcotest.(check int) "4 incidents logged" 4 (Incidents.count m5.incidents);
  Alcotest.(check int) "stream gap counted in infra" 5 m5.infra.stream_gap_count;
  (* What went wrong before says nothing about how the Keeper is doing now. *)
  let alpha =
    match Fleet_state.find_keeper ~name:"alpha" m5.fleet with
    | Some k -> k
    | None -> Alcotest.fail "alpha missing"
  in
  Alcotest.(check bool) "live keeper stays Healthy" true
    (alpha.health = Wire_keepers_roster.Keeper_healthy);
  (* Bounded cap 200 on Channel 3 incidents *)
  let inc_capped =
    let rec push_n n st =
      if n <= 0 then st
      else
        let st', _ =
          Incidents.push ~occurred_at_unix:(float_of_int n)
            ~source:Health.Source_client_http
            ~summary:(Say.literal "err") ~detail:"d" ~status:Health.Resolved st
        in
        push_n (n - 1) st'
    in
    push_n 250 m5.incidents
  in
  Alcotest.(check int) "incidents bounded to 200" Incidents.max_entries
    (Incidents.count inc_capped);
  (* Channel 1 Attention urgency ordering & fast-path strip *)
  let m7, _ =
    Update.step ~now:t1 m5
      (Msg.Http_reply
         {
           epoch = m5.epoch;
           reply = Msg.Reply_planning_goals [ sample_goal () ];
         })
  in
  let m8, _ =
    Update.step ~now:t1 m7
      (Msg.Http_reply
         { epoch = m7.epoch; reply = Msg.Reply_asks (0, Ok [ sample_ask () ]) })
  in
  let m9, _ =
    Update.step ~now:t1 m8
      (Msg.Http_reply
         {
           epoch = m8.epoch;
           reply = Msg.Reply_tool_approvals (0, Ok [ sample_tool_approval () ]);
         })
  in
  Alcotest.(check int) "3 attention items" 3 (Attention.count m9.attention);
  let workspace : Wire_common.workspace_identity =
    { base_path = "/active"; masc_root = "/storage"; workspace_sha256 = None; instance_id = None }
  in
  let signed_in = Rbac.Signed_in {
    principal = { kind = Human; id = "review-operator" };
    binding = { kind = Session; id = "review-session" }; role = Admin;
    auth_methods = Rbac.default_auth_methods }
  in
  let scoped =
    { m9 with auth_session = signed_in;
      server_identity = { m9.server_identity with workspace = Some workspace } }
  in
  let next, tool = Update.execute_action ~now:t2 scoped Keymap.Fast_approve_top in
  let _, question = Update.execute_action ~now:t2 next (Keymap.Ask_select_choice 1) in
  let bound = function
    | Cmd.Http_post { req =
        (Cmd.Post_tool_approval { expected_actor; expected_workspace; _ }
        | Cmd.Post_ask_answer { expected_actor; expected_workspace; _ }); _ } ->
        String.equal expected_actor "review-operator"
        && expected_workspace = Some { Wire_common.base_path = "/active"; masc_root = "/storage" }
    | _ -> false
  in
  Alcotest.(check bool) "both decisions capture the signed-in actor and workspace" true
    (List.exists bound tool && List.exists bound question);
  let top =
    match Fast_approval_strip.fast_approval_strip_item m9 with
    | Some e -> e
    | None -> Alcotest.fail "expected top fast-path item"
  in
  Alcotest.(check string) "tool approval has highest urgency" (Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:"ap-1") top.id;
  (* Fast-approve emits Post_tool_approval and advances strip to Ask *)
  let m10, cmds10 = Update.execute_action ~now:t2 m9 Keymap.Fast_approve_top in
  let approved_sent =
    List.exists
      (function
        | Cmd.Http_post { req; _ } ->
            String.equal (Cmd.post_request_path req)
              Wire_approvals.keeper_tool_approval_path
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
            false)
      cmds10
  in
  Alcotest.(check bool) "fast approve sent Post_tool_approval" true approved_sent;
  let next_top =
    match Fast_approval_strip.fast_approval_strip_item m10 with
    | Some e -> e.id
    | None -> ""
  in
  Alcotest.(check string) "next fast-path item is ask:ask-1" (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-1") next_top;
  (* Rapid 1-key Ask triage choice 1 *)
  let m11, cmds11 =
    Update.execute_action ~now:t2 m10 (Keymap.Ask_select_choice 1)
  in
  let ask_answered =
    List.exists
      (function
        | Cmd.Http_post { req; _ } ->
            String.equal (Cmd.post_request_path req)
              Wire_approvals.keeper_ask_answer_path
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
            false)
      cmds11
  in
  Alcotest.(check bool) "1-key ask triage emits Post_ask_answer" true ask_answered;
  (* Honest in-flight: item remains in queue until server ack, while strip skips it *)
  Alcotest.(check bool) "ask marked in-flight before ack" true
    (Attention.is_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-1") m11.attention);
  Alcotest.(check int) "ask not optimistically dropped" 3
    (Attention.count m11.attention);
  (* Failure restores actionable state without dropping item *)
  let m11_fail, _ =
    Update.step ~now:t2 m11
      (Msg.Http_reply
         {
           epoch = m11.epoch;
           reply =
             Msg.Reply_work_mutation
               {
                 label = Say.literal "Ask answer";
                 attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-1");
                 decision_kind = Some Work_store.Decision_ask_answered;
                 target_id = Some "ask-1";
                 keeper = Some "alpha";
                 result = Error (Msg.Transport Health.Timeout);
               };
         })
  in
  Alcotest.(check bool) "failed ask answer clears in-flight" false
    (Attention.is_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-1") m11_fail.attention);
  (* Server ack removes item and records recent 24h decision *)
  let m12, _ =
    Update.step ~now:t2 m11
      (Msg.Http_reply
         {
           epoch = m11.epoch;
           reply =
             Msg.Reply_work_mutation
               {
                 label = Say.literal "Ask answered";
                 attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-1");
                 decision_kind = Some Work_store.Decision_ask_answered;
                 target_id = Some "ask-1";
                 keeper = Some "alpha";
                 result = Ok ();
               };
         })
  in
  Alcotest.(check int) "ask removed on server ack" 2
    (Attention.count m12.attention);
  Alcotest.(check int) "rebuilding attention keeps the accepted answer off the queue" 2
    (Attention.count (Model.rebuild_attention m12).attention);
  Alcotest.(check int) "recent 24h decision recorded" 1
    (List.length m12.work.recent_decisions_24h);
  let delayed m reply =
    fst (Update.step ~now:t2 m (Msg.Http_reply { epoch = m12.epoch; reply }))
  in
  let old_asks = Msg.Reply_asks (0, Ok [ sample_ask () ]) in
  let delayed_asks = delayed m12 old_asks in
  Alcotest.(check int) "a list started before the answer cannot restore it" 2
    (Attention.count delayed_asks.attention);
  Alcotest.(check bool) "the old list cannot settle the answer's read" true
    (Observed.is_stale delayed_asks.work.asks);
  (* The fast approval of tool:ap-1 is still in flight. Its answer decides
     whether the item is resolved. *)
  let tool_result result =
    Msg.Http_reply
      {
        epoch = m12.epoch;
        reply =
          Msg.Reply_tool_approval
            {
              keeper = "alpha";
              approval_id = "ap-1";
              attention_id = (Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:"ap-1");
              decision = Wire_approvals.Tool_approve;
              result;
            };
      }
  in
  let tool_reply outcome = tool_result (Ok outcome) in
  let review_refused status code =
    let json = `Assoc [ "error", `String "refused"; "code", `String code ] in
    let api_error =
      match Wire_common.decode_api_error json with
      | Ok error -> error
      | Error message -> Alcotest.fail message
    in
    let err = Msg.Http_error { status; body = Yojson.Safe.to_string json; api_error = Some api_error } in
    let refused, _ = Update.step ~now:t2 m12 (tool_result (Error err)) in
    Alcotest.(check bool) "review refusal releases the submission" false
      (Attention.is_in_flight ~id:(Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:"ap-1") refused.attention);
    Alcotest.(check int) "review refusal keeps the question" 2 (Attention.count refused.attention);
    Alcotest.(check int) "review refusal records no decision" 1
      (List.length refused.work.recent_decisions_24h);
    match refused.toast with
    | Some { level = Model.Toast_error; message; _ } ->
        let ko = Say.resolve Say.Lang_ko message in
        Alcotest.(check bool) "the refusal is localized" false
          (String.equal ko (Say.resolve Say.Lang_en message));
        ko
    | _ -> Alcotest.fail "review refusal must produce an error"
  in
  let denied = review_refused 403 "tool_approval_reviewer_unauthorized" in
  let pending = review_refused 503 "tool_approval_review_pending" in
  Alcotest.(check bool) "unverified and unauthorized are distinct" false (String.equal denied pending);
  let m_unclaimed, cmds_unclaimed =
    Update.step ~now:t2 m12 (tool_reply Wire_approvals.Tool_approval_no_waiting_call)
  in
  Alcotest.(check bool) "an approval no call took is no longer in flight" false
    (Attention.is_in_flight ~id:(Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:"ap-1") m_unclaimed.attention);
  Alcotest.(check int) "an approval no call took keeps the item" 2
    (Attention.count m_unclaimed.attention);
  Alcotest.(check int) "an approval no call took records no decision" 1
    (List.length m_unclaimed.work.recent_decisions_24h);
  Alcotest.(check bool) "an approval no call took reads the held approvals again"
    true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_tool_approvals 1; _ } -> true
         | _ -> false)
       cmds_unclaimed);
  let m_settled, _ =
    Update.step ~now:t2 m12 (tool_reply Wire_approvals.Tool_approval_settled)
  in
  let old_tools = Msg.Reply_tool_approvals (0, Ok [ sample_tool_approval () ]) in
  let delayed_tools = delayed (delayed m_settled old_tools) old_asks in
  Alcotest.(check int) "old reads cannot restore either of two confirmed decisions" 1
    (Attention.count delayed_tools.attention);
  let current = delayed m_settled (Msg.Reply_tool_approvals (1, Ok [])) in
  let late_error =
    delayed current (Msg.Reply_tool_approvals (0, Error (Msg.Transport Health.Timeout)))
  in
  Alcotest.(check bool) "an old failure cannot spoil the newer list" true
    (not (Observed.is_stale late_error.work.tool_approvals)
     && Option.is_none (Observed.read_failure late_error.work.tool_approvals));
  Alcotest.(check int) "a settled approval resolves the item" 1
    (Attention.count m_settled.attention);
  Alcotest.(check int) "a settled call stays settled when the queue is rebuilt" 1
    (Attention.count (Model.rebuild_attention m_settled).attention);
  let shared = [ sample_tool_approval (); sample_tool_approval ~keeper:"beta" () ] in
  let both = Model.rebuild_attention
    { m12 with work = Work_store.apply_tool_approvals ~observed_at:t2 shared m12.work } in
  Alcotest.(check int) "overlapping approval IDs are both listed" 3 (Attention.count both.attention);
  let only_beta, _ = Update.step ~now:t2 both (tool_reply Wire_approvals.Tool_approval_settled) in
  let left = Work_store.tool_approvals_list only_beta.work in
  Alcotest.(check (list string)) "only the matching call was removed" [ "beta" ]
    (List.map (fun (a : Wire_approvals.held_tool_approval) -> a.keeper) left);
  Alcotest.(check int) "a settled approval records the decision" 2
    (List.length m_settled.work.recent_decisions_24h);
  let m_remembered, _ =
    Update.step ~now:t2 m12 (tool_reply Wire_approvals.Tool_approval_remembered)
  in
  Alcotest.(check int) "a remembered approval resolves the item" 1
    (Attention.count m_remembered.attention);
  Alcotest.(check int) "a remembered approval records the decision" 2
    (List.length m_remembered.work.recent_decisions_24h)

(* #38608: a cancelled run is not a failure. The row the server writes for it
   decodes as Agent_cancelled and raises no incident, where the same
   cancellation used to arrive as agent_failed and raise one. *)
let test_cancelled_run_raises_no_incident () =
  let row =
    Yojson.Safe.from_string
      {|{"type":"agent_core:agent_cancelled","event_type":"agent_cancelled","ts_unix":1795252090.0,"agent_name":"alpha","task_id":"run-1","payload":{"agent_name":"alpha","task_id":"run-1","reason":"Stdlib.Exit","elapsed_s":1.5}}|}
  in
  let event =
    match Wire_observer.event_of_json row with
    | Ok (Wire_observer.Agent_core { kind = Wire_observer.Agent_cancelled { reason; _ }; _ } as event) ->
        Alcotest.(check string) "reason decoded" "Stdlib.Exit" reason;
        event
    | Ok _ -> Alcotest.fail "agent_cancelled decoded to another event"
    | Error detail -> Alcotest.fail ("agent_cancelled did not decode: " ^ detail)
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m1, cmds =
    Update.step ~now:t1 m0
      (Msg.Sse_event
         {
           epoch = m0.epoch;
           event =
             Msg.Sse_observer_delivery
               { cursor = Some 1; decoded = Wire_observer.Event event };
         })
  in
  Alcotest.(check int) "no incident" 0 (Incidents.count m1.incidents);
  Alcotest.(check int) "no request" 0 (List.length cmds)

(* A checkpoint delete or purge can answer ok and still leave something behind.
   The toast goes away, so the incident list has to hold what it was. *)
let test_checkpoint_problems_are_incidents () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let incidents reply =
    let m, _ =
      Update.step ~now:t1 m0 (Msg.Http_reply { epoch = m0.epoch; reply })
    in
    m.incidents.entries
  in
  let decoded decode body =
    decode (Yojson.Safe.from_string body)
    |> Result.map_error (fun detail -> Msg.Decode_error detail)
  in
  let deleted body =
    incidents
      (Msg.Reply_keeper_checkpoint_delete
         {
           keeper = "alpha";
           result =
             decoded Wire_keeper_checkpoints.decode_checkpoint_delete_result body;
         })
  in
  let purged body =
    incidents
      (Msg.Reply_keeper_checkpoint_purge
         {
           keeper = "alpha";
           result =
             decoded Wire_keeper_checkpoints.decode_checkpoint_purge_result body;
         })
  in
  let held words (entries : Health.incident list) =
    match entries with
    | [ { source = Health.Source_keeper "alpha"; detail; _ } ] ->
        List.filter (fun needle -> Text_util.contains_ci ~needle detail) words
    | _ ->
        Alcotest.failf "expected one incident of alpha, got %d"
          (List.length entries)
  in
  Alcotest.(check (list string)) "a delete holds the names it left"
    [ "snap-2"; "snap-3" ]
    (held [ "snap-1"; "snap-2"; "snap-3" ]
       (deleted
          {|{"deleted_snapshot_ids":["snap-1"],"failed_snapshot_ids":["snap-2"],"refused_snapshot_ids":["snap-3"]}|}));
  Alcotest.(check (list string)) "a purge holds every warning of the server"
    [ "lock kept"; "snap-4 kept" ]
    (held [ "lock kept"; "snap-4 kept" ]
       (purged
          {|{"keeper":"alpha","applied":true,"report":{},"warnings":["lock kept","snap-4 kept"]}|}));
  Alcotest.(check int) "a complete delete raises no incident" 0
    (List.length (deleted {|{"deleted_snapshot_ids":["snap-1"]}|}));
  Alcotest.(check int) "a complete purge raises no incident" 0
    (List.length (purged {|{"keeper":"alpha","applied":true,"report":{}}|}))

let test_exact_settlement_releases_last_attention_selection () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let inbox = { m with nav = { m.nav with workspace = Nav.Work; sidebar_focused = false };
                       work = Work_store.set_tab Nav.Work_inbox m.work } in
  let reply (m : Model.t) response =
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply = response })) in
  let inventory ids (m : Model.t) =
    let rows = List.map (fun id -> sample_tool_approval ~id ()) ids in
    reply m (Msg.Reply_tool_approvals (m.attention.tool_reads.generation, Ok rows)) in
  let settle m =
    reply m (Msg.Reply_tool_approval { keeper = "alpha"; approval_id = "A";
      attention_id = (Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:"A"); decision = Wire_approvals.Tool_approve;
      result = Ok Wire_approvals.Tool_approval_settled }) in
  let approve m =
    let next, cmds = Update.execute_action ~now:t2 m Keymap.Fast_approve_top in
    let ids = List.filter_map (function
      | Cmd.Http_post { req = Cmd.Post_tool_approval { approval_id; _ }; _ } -> Some approval_id
      | _ -> None) cmds in
    next, ids in
  let select index (m : Model.t) =
    { m with attention = Attention.select_triage_index index m.attention } in
  let selected = select 0 (inventory ["A"] inbox) in
  let pending, sent = approve selected in
  Alcotest.(check (list string)) "submit the explicitly selected last approval" ["A"] sent;
  let returned = inventory ["A"] (inventory [] pending) in
  Alcotest.(check (list string)) "absence and reappearance cannot release an outstanding POST"
    [] (snd (approve returned));
  let updated = inventory ["B"] (settle pending) in
  Alcotest.(check (list string)) "after its exact receipt the next arrival can be approved"
    ["B"] (snd (approve updated));
  let absent = inventory ["B"] pending in
  Alcotest.(check (list string)) "inventory removal alone leaves the new approval disarmed"
    [] (snd (approve absent));
  Alcotest.(check (list string)) "a receipt after inventory replacement also releases the resolved pin"
    ["B"] (snd (approve (settle absent)));
  let chosen = select 1 (inventory ["B"; "C"] pending) in
  let settled = settle chosen in
  Alcotest.(check (list string)) "a late receipt preserves a newer manual selection"
    ["C"] (snd (approve settled));
  let unseen id (m : Model.t) =
    reply m (Msg.Reply_tool_approval {
      keeper = "alpha"; approval_id = id;
      attention_id = Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:id;
      decision = Wire_approvals.Tool_approve;
      result = Ok Wire_approvals.Tool_approval_no_waiting_call })
  in
  let first = select 0 (inventory ["A"; "B"] inbox) |> approve |> fst |> unseen "A" in
  let next, sent = approve (select 1 first) in
  Alcotest.(check (list string)) "an unclaimed call does not block another call" ["B"] sent;
  let both = unseen "B" next in
  let held = List.map (fun id -> sample_tool_approval ~id ()) ["A"; "B"] in
  let late = reply both (Msg.Reply_tool_approvals (1, Ok held)) in
  List.iter (fun index ->
    Alcotest.(check (list string)) "a read between two decisions releases neither" []
      (snd (approve (select index late)))) [0; 1];
  let latest = inventory ["B"] late in
  Alcotest.(check (list string)) "the new list reports which call still waits" ["B"]
    (snd (approve (select 0 latest)));
  let manual = { selected with attention = Attention.set_auto_advance false selected.attention } in
  let still_manual = inventory ["B"] (settle (fst (approve manual))) in
  Alcotest.(check (list string)) "manual advance never arms another approval after settlement"
    [] (snd (approve still_manual))

(* A new epoch may face another server process, whose log seqs start from
   zero again; the next log stream must open without the old cursor. *)
let test_new_epoch_forgets_log_cursor () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m1 =
    { m0 with infra = { m0.infra with Infra_store.last_log_seq = Some 50 } }
  in
  let m2, _ = Update.step ~now:t1 m1 (Msg.Tick { wall_unix = 2.0 }) in
  Alcotest.(check (option int)) "a step that keeps the epoch keeps the cursor"
    (Some 50) m2.infra.Infra_store.last_log_seq;
  let m3, _ = Update.step ~now:t2 m2 (Msg.Server_start_result (Ok ())) in
  Alcotest.(check bool) "starting the server moved the epoch" false
    (Epoch.equal m2.epoch m3.epoch);
  Alcotest.(check (option int)) "the new epoch drops the cursor" None
    m3.infra.Infra_store.last_log_seq

(* Chat stream frames carry the epoch they were sent in, so a new epoch drops
   them. Each open request then waits for the history, the way a stream that
   closed without a terminal does, and an unanswered /btw fails. *)
let test_new_epoch_detaches_chat_streams () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let typed =
    m0.drafts |> Drafts.set_active_keeper "alpha" |> Drafts.insert_text "hello"
  in
  let drafts, request_id =
    match
      Drafts.enqueue_submission ~now:t0 ~keeper:"alpha"
        ~mode:Drafts.Mode_follow_up typed
    with
    | Some (d, tx) ->
        ( d
          |> Drafts.mark_sending ~now:t0 ~request_id:tx.request_id
          |> Drafts.mark_accepted ~now:t0 ~request_id:tx.request_id
               ~operation_id:(Some "op-1")
        , tx.request_id )
    | None -> Alcotest.fail "expected a pending transmission"
  in
  let drafts, _btw_request =
    Drafts.start_btw ~now:t0 ~keeper:"alpha" ~prompt:"side question" drafts
  in
  let fleet = Fleet_chat_stream.start_chat_stream ~keeper:"alpha" ~request_id m0.fleet in
  let m1 = { m0 with drafts; fleet } in
  let m2, _ = Update.step ~now:t1 m1 (Msg.Tick { wall_unix = 2.0 }) in
  Alcotest.(check bool) "a step that keeps the epoch keeps the stream" true
    (Fleet_turns.has_active_chat_stream ~keeper:"alpha" m2.fleet);
  let m3, _ = Update.step ~now:t2 m2 (Msg.Server_start_result (Ok ())) in
  Alcotest.(check bool) "the buffer stops streaming" false
    (Fleet_turns.has_active_chat_stream ~keeper:"alpha" m3.fleet);
  Alcotest.(check bool) "the request waits for the history" true
    (match m3.drafts.Drafts.pending_txs with
    | [ { Drafts.state = Drafts.Confirming_delivery; _ } ] -> true
    | _ -> false);
  Alcotest.(check bool) "the unanswered /btw fails" true
    (match m3.drafts.Drafts.btw with Drafts.Btw_failed _ -> true | _ -> false)

(* A reattach POST that reaches a restarted server comes back 409. The old
   instance had accepted the request, so it waits for the history; a request
   refused on its first POST was never accepted and fails. *)
let test_chat_stream_409_from_another_instance () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let mismatch =
    Msg.Workspace_mismatch
      {
        expected_instance = Some "inst-1";
        observed_instance = Some "inst-2";
        observed_workspace_sha256 = Some "ws-sha";
        message = "server restarted";
      }
  in
  let submitted ~accepted =
    let typed =
      m0.drafts |> Drafts.set_active_keeper "alpha" |> Drafts.insert_text "hello"
    in
    match
      Drafts.enqueue_submission ~now:t0 ~keeper:"alpha"
        ~mode:Drafts.Mode_follow_up typed
    with
    | Some (d, tx) ->
        let sent = Drafts.mark_sending ~now:t0 ~request_id:tx.request_id d in
        let drafts =
          if accepted then
            Drafts.mark_accepted ~now:t0 ~request_id:tx.request_id
              ~operation_id:(Some "op-1") sent
          else sent
        in
        let fleet =
          Fleet_chat_stream.start_chat_stream ~keeper:"alpha"
            ~request_id:tx.request_id m0.fleet
        in
        let m, _ =
          Update.step ~now:t1
            { m0 with drafts; fleet }
            (Msg.Chat_stream_done
               {
                 epoch = m0.epoch;
                 keeper = "alpha";
                 request_id = tx.request_id;
                 is_btw = false;
                 result = Error mismatch;
               })
        in
        m
    | None -> Alcotest.fail "expected a pending transmission"
  in
  let m1 = submitted ~accepted:true in
  Alcotest.(check bool) "the 409 moves the epoch" false
    (Epoch.equal m0.epoch m1.epoch);
  Alcotest.(check bool) "the buffer stops streaming" false
    (Fleet_turns.has_active_chat_stream ~keeper:"alpha" m1.fleet);
  Alcotest.(check bool) "the accepted request waits for the history" true
    (match m1.drafts.Drafts.pending_txs with
    | [ { Drafts.state = Drafts.Confirming_delivery; _ } ] -> true
    | _ -> false);
  let m2 = submitted ~accepted:false in
  Alcotest.(check bool) "a request refused on its first POST fails" true
    (match m2.drafts.Drafts.pending_txs with
    | [ { Drafts.state = Drafts.Failed_retryable _; _ } ] -> true
    | _ -> false)

let test_identity_check_waits_for_a_starting_server () =
  let probing =
    Model.initial
      ~auth_session:
        (Rbac.Probing_identity { auth_methods = Rbac.default_auth_methods })
      ()
  in
  let starting_refusal ?step () =
    let json =
      `Assoc
        ([ "error", `String "the server is still starting"
         ; "code", `String "server_booting" ]
         @ (match step with Some word -> [ "step", `String word ] | None -> []))
    in
    match Wire_common.decode_api_error json with
    | Ok api_error ->
        Msg.Http_error
          { status = 503; body = Yojson.Safe.to_string json; api_error = Some api_error }
    | Error detail -> Alcotest.fail detail
  in
  let at n = Clock.Mono.after_ms t0 n in
  let identity ~ms ?retry_after_s (m : Model.t) result =
    let result = Result.map_error (fun err -> Msg.startup_probe_error ?retry_after_s err) result in
    Update.step ~now:(at ms) m
      (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_auth_whoami result })
  in
  let health ~ms ?retry_after_s (m : Model.t) result =
    let result = Result.map_error (fun err -> Msg.startup_probe_error ?retry_after_s err) result in
    Update.step ~now:(at ms) m
      (Msg.Server_health_result { epoch = m.epoch; result })
  in
  let tick ~ms m = Update.step ~now:(at ms) m (Msg.Tick { wall_unix = 1.0 }) in
  let step (m : Model.t) = Option.bind m.server_starting (fun state -> state.step) in
  let check_health ~ms model expected label =
    let next, cmds = tick ~ms model in
    Alcotest.(check bool) label expected (has_get_health cmds);
    next
  in
  let check_identity cmds =
    Alcotest.(check bool) "health success checks identity" true
      (List.exists
         (function Cmd.Http_get { req = Cmd.Get_auth_whoami; _ } -> true | _ -> false)
         cmds)
  in
  let refusal = starting_refusal ~step:"starting_executors" () in
  let waiting, _ = identity ~ms:0 probing (Error refusal) in
  let expected_step = Some Server_boot.Starting_executors in
  Alcotest.(check bool) "records the reported startup phase" true (step waiting = expected_step);
  Alcotest.(check bool) "startup does not record a connection incident" true
    (waiting.incidents = probing.incidents);
  let initial_wait, _ = health ~ms:0 (Model.initial ()) (Error (starting_refusal ())) in
  ignore (check_health ~ms:1_000 initial_wait true "health can first report startup" : Model.t);
  let advertised, _ = identity ~ms:0 ~retry_after_s:5.0 probing (Error refusal) in
  let advertised = check_health ~ms:4_999 advertised false "waits for advertised startup delay" in
  let advertised = check_health ~ms:5_000 advertised true "starts probe at advertised deadline" in
  let limited = Msg.Http_error { status = 429; body = ""; api_error = None } in
  let rate_limited, _ = health ~ms:5_010 ~retry_after_s:8.0 advertised (Error limited) in
  let rate_limited = check_health ~ms:13_009 rate_limited false "waits for advertised 429 delay" in
  ignore (check_health ~ms:13_010 rate_limited true "checks once the 429 delay elapses" : Model.t);
  let zero_wait, _ = identity ~ms:0 ~retry_after_s:0.0 probing (Error refusal) in
  let zero_wait = check_health ~ms:999 zero_wait false "zero boot hint respects minimum cadence" in
  let polled = check_health ~ms:1_000 zero_wait true "zero boot hint retries after one second" in
  let expired_wait, _ = health ~ms:1_000 ~retry_after_s:0.0 polled (Error limited) in
  let expired_wait =
    check_health ~ms:1_999 expired_wait false "expired 429 hint respects minimum cadence"
  in
  let polled =
    check_health ~ms:2_000 expired_wait true "expired 429 hint retries after one second"
  in
  let short_wait, _ = health ~ms:2_000 ~retry_after_s:0.25 polled (Error limited) in
  let short_wait =
    check_health ~ms:2_999 short_wait false "subsecond 429 hint respects minimum cadence"
  in
  ignore (check_health ~ms:3_000 short_wait true "short 429 hint retries after one second" : Model.t);
  let manual, manual_cmds = Update.step ~now:(at 500) waiting (Msg.Key_event (char_key "r")) in
  Alcotest.(check bool) "manual refresh owns a new health request" true
    (has_get_health manual_cmds && not (Epoch.equal manual.epoch waiting.epoch));
  let in_flight = check_health ~ms:1_000 manual false "manual refresh consumes the previous timer" in
  let manual_wait, _ = health ~ms:1_100 in_flight (Error refusal) in
  ignore
    (check_health ~ms:2_100 manual_wait true "startup refusal after manual refresh retries"
      : Model.t);
  let unavailable = Msg.Http_error { status = 500; body = ""; api_error = None } in
  let unrelated_failure, _ = identity ~ms:0 probing (Error unavailable) in
  Alcotest.(check bool) "failure before startup was observed records an incident" true
    (unrelated_failure.incidents <> probing.incidents);
  ignore (check_health ~ms:1_000 unrelated_failure false "no unscoped background retry" : Model.t);
  let early = check_health ~ms:500 waiting false "retry does not run early" in
  let due = check_health ~ms:1_000 early true "startup schedules the first health retry" in
  ignore (check_health ~ms:2_000 due false "in-flight health check is sent once" : Model.t);
  let offline, recovery = health ~ms:2_100 due (Error (Msg.Transport Health.Connect_refused)) in
  Alcotest.(check bool) "a stopped listener returns to offline recovery" true
    (offline.freshness.server_offline && Option.is_none (step offline)
     && List.exists (function Cmd.Start_local_server -> true | _ -> false) recovery);
  let timed_out, _ = health ~ms:2_100 due (Error (Msg.Transport Health.Timeout)) in
  let health_again = check_health ~ms:3_100 timed_out true "health timeout schedules another check" in
  let public_health =
    match Wire_common.decode_server_health
            (`Assoc [ "server", `String "masc"; "version", `String "fixture"
                    ; "account_mode", `String "multi_account"; "ready", `Bool true ]) with
    | Ok value -> value
    | Error detail -> Alcotest.fail detail
  in
  let reprobe, health_cmds = health ~ms:3_105 health_again (Ok public_health) in
  check_identity health_cmds;
  Alcotest.(check bool) "boot phase survives health and timeout" true (step reprobe = expected_step);
  (* #56957: a protocol failure answers the same way on the next try, so it
     leaves the startup wait through the ordinary error path. *)
  let body_limit =
    Msg.Transport (Health.Protocol_error "response body exceeded 65536 byte limit")
  in
  let ended ~before (after : Model.t) =
    Option.is_none after.server_starting
    && Option.is_none (Update_session.server_starting_retry_deadline after)
    && after.incidents <> before.Model.incidents
  in
  let broken_health, _ = health ~ms:2_100 due (Error body_limit) in
  Alcotest.(check bool) "a health protocol failure ends the startup wait with an incident" true
    (ended ~before:due broken_health);
  ignore (check_health ~ms:3_100 broken_health false "a health protocol failure is not retried"
          : Model.t);
  let broken_identity, _ = identity ~ms:3_110 reprobe (Error body_limit) in
  Alcotest.(check bool) "an identity protocol failure ends the startup wait with an incident" true
    (ended ~before:reprobe broken_identity);
  ignore (check_health ~ms:4_110 broken_identity false "an identity protocol failure is not retried"
          : Model.t);
  let accounts_failure =
    let body = {|{"code":"authorization_zone_uncertain","error":"The server cannot read its accounts right now. Try again later."}|} in
    match Wire_common.decode_api_error (Yojson.Safe.from_string body) with
    | Ok api_error -> Msg.Http_error { status = 503; body; api_error = Some api_error }
    | Error detail -> Alcotest.fail detail
  in
  let account_failure_visible (m : Model.t) =
    match m.auth_session with
    | Rbac.Auth_unavailable { reason } ->
        String.equal reason (Msg.http_error_detail accounts_failure)
    | Rbac.Probing_health | Rbac.Probing_identity _ | Rbac.Signed_in _ | Rbac.Signed_out _ -> false
  in
  let fresh = Model.initial () in
  let generic_health_failure, _ = health ~ms:0 fresh (Error unavailable) in
  Alcotest.(check bool) "an initial generic 5xx records an incident while probing" true
    (generic_health_failure.auth_session = Rbac.Probing_health
     && generic_health_failure.incidents <> fresh.incidents);
  let fresh_unavailable, _ = health ~ms:0 fresh (Error accounts_failure) in
  Alcotest.(check bool) "first health reports the typed account failure in the auth gate" true
    (ended ~before:fresh fresh_unavailable
     && account_failure_visible fresh_unavailable
     && fresh_unavailable.nav.overlay = Some (Nav.System_gate Nav.Auth_gate));
  let account_unavailable, _ = identity ~ms:3_110 reprobe (Error accounts_failure) in
  Alcotest.(check bool) "account store refusal ends the startup wait and keeps its reason" true
    (ended ~before:reprobe account_unavailable && account_failure_visible account_unavailable);
  ignore (check_health ~ms:4_110 account_unavailable false "account store refusal has no startup retry"
          : Model.t);
  let transient_identity, _ = identity ~ms:3_110 reprobe (Error unavailable) in
  let retried = check_health ~ms:4_110 transient_identity true "identity 5xx schedules another check" in
  let before_sign_in, health_cmds = health ~ms:4_115 retried (Ok public_health) in
  check_identity health_cmds;
  let signin : Wire_common.auth_whoami =
    { principal = { kind = Rbac.Human; id = "operator" }
    ; role = Rbac.Admin
    ; binding = { kind = Rbac.Session; id = "session" } }
  in
  let settled, _ = identity ~ms:4_120 before_sign_in (Ok signin) in
  Alcotest.(check bool) "identity success signs in and settles startup" true
    (Rbac.is_authenticated settled.auth_session && Option.is_none settled.server_starting);
  ignore (check_health ~ms:5_120 settled false "signed-in session stops retrying" : Model.t);
  let denied = Msg.Http_error { status = 401; body = ""; api_error = None } in
  let refused, _ = identity ~ms:4_120 before_sign_in (Error denied) in
  Alcotest.(check bool) "sign-in refusal settles startup" true
    (Option.is_none refused.server_starting);
  ignore (check_health ~ms:5_120 refused false "sign-in refusal stops retrying" : Model.t);
  let reset, _ = Update_session.revert_runtime_token_to_default ~now:(at 500) waiting in
  Alcotest.(check bool) "credential reset clears startup evidence for the prior epoch" true
    (Option.is_none reset.server_starting);
  (* While offline it is the server this TUI starts: known until that start
     ends, and not taken for the startup a server that answers reports. *)
  let under_way (m : Model.t) = Option.is_some m.server_starting in
  let starts = List.exists (function Cmd.Start_local_server -> true | _ -> false) in
  let nothing_listens = Error (Msg.Transport Health.Connect_refused) in
  Alcotest.(check bool) "the TUI's own start is under way" true (under_way offline);
  let retried, _ = Update.step ~now:(at 2_200) offline (Msg.Key_event (char_key "r")) in
  let retried, cmds = health ~ms:2_300 retried nothing_listens in
  Alcotest.(check bool) "a retry before that server listens leaves the start alone" true
    (under_way retried && not (starts cmds));
  let ended, _ =
    Update.step ~now:(at 2_400) retried (Msg.Server_start_result (Error "it ended"))
  in
  Alcotest.(check bool) "a start that ended is not under way" false (under_way ended);
  let again, cmds = Update.step ~now:(at 2_500) ended (Msg.Key_event (char_key "s")) in
  Alcotest.(check bool) "[s] starts another" true (under_way again && starts cmds);
  let answered, _ = health ~ms:2_600 again (Ok public_health) in
  let gated, _ = identity ~ms:2_700 answered (Error refusal) in
  Alcotest.(check bool) "a starting server that answers opens the auth gate" true
    (step gated = expected_step
     && gated.nav.overlay = Some (Nav.System_gate Nav.Auth_gate))

(* 4. 409 workspace_mismatch recovery without loop *)
let test_workspace_mismatch_recovery () =
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let fleet = Tui_sandbox_fixture.fleet [ "alpha" ] in
  let infra = Infra_store.apply_sandboxes ~observed_at:t0 fleet initial.infra in
  let prior : Wire_infra.keeper_sandbox_response =
    { keeper = "alpha";
      probe_state = None;
      sandbox = Wire_infra.Sandbox_docker (List.hd fleet.docker_keepers) }
  in
  let m0 =
    { initial with
      fleet =
        { initial.fleet with
          sandbox_profiles =
            Fleet_state.String_map.singleton "alpha" Wire_keepers_roster.Profile_docker };
      infra =
        Infra_store.set_keeper_sandbox ~keeper:"alpha"
          (Observed.known ~observed_at:t0 prior) infra }
  in
  let e1 = m0.epoch in
  let check_source_refusal ?step ~status ~code ~retryable expected_refusal =
    let refused_json =
      `Assoc
        ([ "error", `String "read not admitted"; "code", `String code ]
         @ (match step with Some word -> [ "step", `String word ] | None -> []))
    in
    let refusal =
      match Wire_common.decode_api_error refused_json with
      | Ok api_error ->
        Msg.Http_error
          { status; body = Yojson.Safe.to_string refused_json; api_error = Some api_error }
      | Error detail -> Alcotest.fail detail
    in
    let reply = Msg.Http_reply { epoch = e1; reply = turns_reply (Error refusal) } in
    let refused, refused_cmds = Update.step ~now:t0 m0 reply in
    Alcotest.(check bool) "source refusal preserves the workspace epoch" true
      (Epoch.equal refused.epoch e1);
    Alcotest.(check bool) "source refusal emits no global re-handshake" false
      (has_get_health refused_cmds);
    Alcotest.(check bool) "source refusal retains sibling sandbox observation" true
      (Option.is_some (Infra_store.sandbox_snapshot refused.infra));
    let check_failure (failure : Observed.failure) =
      Alcotest.(check bool) "source failure keeps the status retry policy"
        retryable failure.retryable;
      match expected_refusal, failure.server_refusal with
      | Some expected, Some (actual, request) ->
        Alcotest.(check bool) "keeps the typed reason and the affected read"
          true
          (actual = expected
           && not (String.equal (String.trim request.ko) "")
           && not (String.equal (String.trim request.en) ""))
      | None, None -> ()
      | Some _, None | None, Some _ ->
        Alcotest.fail "recognized and ordinary HTTP failures must stay distinct"
    in
    (match refused.fleet.turns with
     | Observed.Failed failure -> check_failure failure
     | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
       Alcotest.fail "expected the refusal on the affected slot");
    let existing =
      { m0 with fleet = { m0.fleet with turns = Observed.known ~observed_at:t0 [] } }
    in
    let retained, _ = Update.step ~now:t1 existing reply in
    (match retained.fleet.turns with
     | Observed.Value { data; freshness; reading; _ } ->
       Alcotest.(check bool) "the previous turns stay visible as stale" true
         (data = [] && freshness = Observed.Stale);
       (match reading with
        | Observed.Read_failed failure -> check_failure failure
        | Observed.Idle | Observed.Reading _ -> Alcotest.fail "expected the retained refusal")
     | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
       Alcotest.fail "existing turns and their refusal must both survive");
    let recovered, _ =
      Update.step ~now:t1 retained
        (Msg.Http_reply { epoch = e1; reply = turns_reply (Ok []) })
    in
    Alcotest.(check bool) "a successful read replaces the refusal" true
      (match recovered.fleet.turns with
       | Observed.Value { reading; _ } -> reading = Observed.Idle
       | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ -> false)
  in
  check_source_refusal ~status:409 ~code:"workspace_precondition_failed" ~retryable:false
    (Some Observed.Workspace_precondition);
  check_source_refusal ~status:503 ~code:"server_booting" ~retryable:true
    (Some (Observed.Server_starting None));
  check_source_refusal ~status:503 ~code:"server_booting" ~step:"starting_executors"
    ~retryable:true
    (Some (Observed.Server_starting (Some Server_boot.Starting_executors)));
  check_source_refusal ~status:503 ~code:"server_booting" ~step:"a_step_added_later"
    ~retryable:true
    (Some (Observed.Server_starting None));
  check_source_refusal ~status:503 ~code:"store_unavailable" ~retryable:true None;
  let mismatch =
    Msg.Workspace_mismatch
      {
        expected_instance = Some "inst-1";
        observed_instance = Some "inst-2";
        observed_workspace_sha256 = Some "sha-2";
        message = "server restarted on another workspace";
      }
  in
  let m1, cmds1 =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = e1; reply = Msg.Reply_dashboard_shell (Error mismatch) })
  in
  let e2 = m1.epoch in
  Alcotest.(check bool) "epoch bumped on 409" true (not (Epoch.equal e1 e2));
  Alcotest.(check bool) "mismatch_state is Mismatch_recovering" true
    (Model.equal_mismatch_state m1.server_identity.mismatch_state
       Model.Mismatch_recovering);
  Alcotest.(check bool) "re-handshake Get_health emitted" true
    (has_get_health cmds1);
  Alcotest.(check bool) "workspace mismatch clears previous Sandbox observations"
    true
    (Option.is_none (Infra_store.sandbox_snapshot m1.infra)
     && m1.infra.sandboxes = Observed.unreported
     && Option.is_none (Fleet_roster.sandbox_profile_of ~keeper:"alpha" m1.fleet)
     && Option.is_none
          (Infra_store.keeper_sandbox_read_for ~keeper:"alpha" m1.infra
           |> Infra_store.keeper_sandbox_detail));
  (* Parallel stale 409 from old epoch e1 is ignored cleanly *)
  let m2, cmds2 =
    Update.step ~now:t0 m1
      (Msg.Http_reply
         { epoch = e1; reply = roster_reply (Error mismatch) })
  in
  Alcotest.(check bool) "stale parallel 409 did not bump epoch" true
    (Epoch.equal m2.epoch e2);
  Alcotest.(check int) "stale parallel 409 emitted 0 cmds" 0 (List.length cmds2);
  (* Repeated 409 on the re-handshake itself must halt cleanly with 0 streams *)
  let m_loop, cmds_loop =
    Update.step ~now:t1 m2
      (Msg.Server_health_result { epoch = e2; result = Error (Msg.startup_probe_error mismatch) })
  in
  Alcotest.(check bool) "anti-loop stops further Get_health" false
    (has_get_health cmds_loop);
  Alcotest.(check bool) "anti-loop does not reconnect streams" false
    (has_sync_streams cmds_loop);
  Alcotest.(check int) "halted mismatch plan is empty" 0
    (List.length (Subscriptions.plan m_loop));
  Alcotest.(check bool) "mismatch_state is Mismatch_halted" true
    (Model.equal_mismatch_state m_loop.server_identity.mismatch_state
       Model.Mismatch_halted);
  (* Operator Refresh (r) from Mismatch_halted bumps epoch and retries Get_health *)
  let m_retry, cmds_retry =
    Update.execute_action ~now:t2 m_loop Keymap.Refresh
  in
  Alcotest.(check bool) "Refresh while halted bumps epoch" true
    (not (Epoch.equal m_loop.epoch m_retry.epoch));
  Alcotest.(check bool) "Refresh while halted emits Get_health" true
    (has_get_health cmds_retry);
  Alcotest.(check bool) "Refresh while halted enters Mismatch_recovering" true
    (Model.equal_mismatch_state m_retry.server_identity.mismatch_state
       Model.Mismatch_recovering);
  (* Normal recovery from m2 via healthy /health reply *)
  let m3, cmds3 =
    Update.step ~now:t1 m2
      (Msg.Server_health_result { epoch = e2; result = Ok (sample_health ()) })
  in
  Alcotest.(check bool) "mismatch_state cleared to Mismatch_none" true
    (Model.equal_mismatch_state m3.server_identity.mismatch_state
       Model.Mismatch_none);
  Alcotest.(check bool) "Sync_streams emitted on recovery" true
    (has_sync_streams cmds3);
  let guard_updated =
    List.exists
      (function
        | Cmd.Update_workspace_guard { instance_id = Some "inst-2"; _ } -> true
        | Cmd.Update_workspace_guard { instance_id = Some _ | None; _ }
        | Cmd.Http_get _
        | Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _
        | Cmd.Reset_bearer_token_to_default
        | Cmd.Quit _ ->
            false)
      cmds3
  in
  Alcotest.(check bool) "workspace guard updated" true guard_updated;
  let reply =
    Msg.Reply_keeper_sandbox
      { keeper = "alpha";
        result = Error (Msg.Http_error { status = 503; body = ""; api_error = None }) }
  in
  let after_failure, _ =
    Update.step ~now:t2 m3 (Msg.Http_reply { epoch = m3.epoch; reply })
  in
  Alcotest.(check bool) "transient failure in the new workspace keeps no old detail"
    true
    (Option.is_none
       (Infra_store.keeper_sandbox_read_for ~keeper:"alpha" after_failure.infra
        |> Infra_store.keeper_sandbox_detail));
  let unavailable =
    Msg.Reply_sandboxes
      (Error (Msg.Http_error { status = 404; body = ""; api_error = None }))
  in
  let fallback, _ =
    Update.step ~now:t2 after_failure
      (Msg.Http_reply { epoch = after_failure.epoch; reply = unavailable })
  in
  Alcotest.(check (option string)) "roster fallback cannot reconstruct a previous workspace's Keeper"
    None (Model.selected_sandbox_keeper fallback)

(* 5. Subscriptions.plan bounded across all 6 workspaces + zero idle polling *)
let test_subscriptions_bounded_and_zero_polling () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let check_plan label m ~expected_view =
    let plan = Subscriptions.plan m in
    let persistent = List.filter Subscriptions.is_persistent plan in
    let view_scoped =
      List.filter (fun s -> not (Subscriptions.is_persistent s)) plan
    in
    Alcotest.(check bool) (label ^ ": total <= 3") true
      (List.length plan <= Subscriptions.max_streams);
    Alcotest.(check int) (label ^ ": 2 persistent") 2 (List.length persistent);
    Alcotest.(check int) (label ^ ": expected view-scoped count") expected_view
      (List.length view_scoped)
  in
  check_plan "Pulse" base ~expected_view:0;
  List.iter
    (fun tab ->
      let m =
        {
          base with
          nav = { base.nav with workspace = Nav.Work };
          work = Work_store.set_tab tab base.work;
        }
      in
      check_plan "Work" m ~expected_view:0)
    Nav.all_work_tabs;
  List.iter
    (fun tab ->
      let m =
        {
          base with
          nav = { base.nav with workspace = Nav.Knowledge };
          knowledge = Knowledge_store.set_tab tab base.knowledge;
        }
      in
      check_plan "Knowledge" m ~expected_view:0)
    Nav.all_knowledge_tabs;
  List.iter
    (fun mode ->
      let m =
        {
          base with
          nav = { base.nav with workspace = Nav.Keepers };
          fleet = Fleet_roster.set_fleet_mode mode base.fleet;
        }
      in
      check_plan "Keepers" m ~expected_view:0)
    Nav.all_keepers_fleet_modes;
  List.iter
    (fun tab ->
      let m =
        {
          base with
          nav = { base.nav with workspace = Nav.Runtime };
          runtime = Runtime_state.set_tab tab base.runtime;
        }
      in
      let expected_view =
        match tab with
        | Nav.Runtime_models
        | Nav.Runtime_job_runs
        | Nav.Runtime_connectors
        | Nav.Runtime_addons_browser ->
            0
        | Nav.Runtime_efficiency_spend | Nav.Runtime_tools_usage -> 1
      in
      check_plan "Runtime" m ~expected_view)
    Nav.all_runtime_tabs;
  List.iter
    (fun tab ->
      let m =
        {
          base with
          nav = { base.nav with workspace = Nav.Infra };
          infra = Infra_store.set_tab tab base.infra;
        }
      in
      let expected_view =
        match tab with
        | Nav.Infra_sandboxes | Nav.Infra_repos_changes | Nav.Infra_code -> 0
        | Nav.Infra_activity_logs -> 1
      in
      check_plan "Infra" m ~expected_view)
    Nav.all_infra_tabs;
  (* Tick emits ZERO commands (no idle polling) *)
  let _, tick_cmds = Update.step ~now:t2 base (Msg.Tick { wall_unix = 200.0 }) in
  Alcotest.(check int) "Tick emits 0 commands" 0 (List.length tick_cmds);
  (* A log frame on Infra_activity_logs emits 0 commands (no reconnect storm) *)
  let m_logs =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_activity_logs base.infra;
    }
  in
  let log_entry : Wire_infra.system_log_entry =
    {
      seq = 42;
      ts = "2026-11-22T04:00:00Z";
      level = Wire_infra.Log_info;
      source = "server";
      module_name = "keeper";
      message = "heartbeat ok";
      keeper = Some "alpha";
      turn_id = Some 1;
      category = None;
      details = `Null;
    }
  in
  let m_logs2, log_cmds =
    Update.step ~now:t2 m_logs
      (Msg.Sse_event
         {
           epoch = m_logs.epoch;
           event = Msg.Sse_log_frame { reset = false; entries = [ log_entry ] };
         })
  in
  Alcotest.(check (option int)) "last_log_seq advanced" (Some 42)
    m_logs2.infra.last_log_seq;
  Alcotest.(check int) "log frame emits 0 commands (no Sync_streams storm)" 0
    (List.length log_cmds);
  (* After a server restart the ring numbers from zero again. The stream's
     reset frame replaces the list and the cursor; a new line whose seq an
     old line had is kept. *)
  let restarted_entry = { log_entry with seq = 1; message = "server started" } in
  let m_logs3, _ =
    Update.step ~now:t2 m_logs2
      (Msg.Sse_event
         {
           epoch = m_logs2.epoch;
           event = Msg.Sse_log_frame { reset = true; entries = [ restarted_entry ] };
         })
  in
  Alcotest.(check (option int)) "reset frame replaces the cursor" (Some 1)
    m_logs3.infra.last_log_seq;
  Alcotest.(check (list int)) "reset frame replaces the list" [ 1 ]
    (List.map (fun (e : Wire_infra.system_log_entry) -> e.seq) m_logs3.infra.logs);
  let m_logs4, _ =
    Update.step ~now:t2 m_logs3
      (Msg.Sse_event
         {
           epoch = m_logs3.epoch;
           event =
             Msg.Sse_log_frame
               { reset = false; entries = [ { log_entry with seq = 2 } ] };
         })
  in
  Alcotest.(check (list int)) "next frame appends after the reset" [ 2; 1 ]
    (List.map (fun (e : Wire_infra.system_log_entry) -> e.seq) m_logs4.infra.logs)

let test_freeze_fixes_epoch_locks_micro_inline_and_cut_reply () =
  let t0 = Clock.Mono.of_ns 50_000_000_000L in
  let key k =
    Msg.Key_event
      {
        Keymap.Input.key = k;
        mods = { ctrl = false; alt = false; shift = false };
      }
  in
  let char_key ?(ctrl = false) s =
    Msg.Key_event
      {
        Keymap.Input.key = Keymap.Input.Char s;
        mods = { ctrl; alt = false; shift = false };
      }
  in
  let sample_tool_approval : Wire_approvals.held_tool_approval =
    {
      approval_id = "ta-lock-1";
      tool_call_id = "tc-1";
      keeper = "alpha";
      tool = "bash";
      args_preview = "ls";
      question = "Allow bash?";
      because = None;
      asked_at = 1795250000.0;
      timeout_sec = Some 60.0;
      viewer_can_answer = true;
    }
  in
  let sample_ask : Wire_approvals.ask_row =
    {
      ask_id = "ask-lock-1";
      keeper = "alpha";
      asked_at = 1795250001.0;
      context = Some "Need decision";
      questions =
        [
          {
            question_id = "q1";
            header = "Confirm";
            prompt = "Proceed?";
            mode = Wire_approvals.Ask_single;
            allow_free_text = true;
            free_text_hint = None;
            choices =
              [ { choice_id = "yes"; label = "Yes"; description = None } ];
          };
        ];
      resolution = Wire_approvals.Ask_open;
      viewer_can_answer = true;
    }
  in
  let base_attention =
    Attention.empty
    |> Attention.rebuild ~asks:[ sample_ask ]
         ~tool_approvals:[ sample_tool_approval ] ~gate_pending:[] ~goals:[]
    |> Attention.mark_in_flight ~id:(Attention.tool_id ~keeper:"alpha" ~tool_call_id:"tc-1" ~approval_id:"ta-lock-1")
    |> Attention.mark_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-lock-1")
  in
  let locked_inline_modal =
    {
      (Modal_form.inline_modal_for (Nav.Board_comment { post_id = "p1"; parent_id = None })) with
      submitting = true;
    }
  in
  let locked_ask_modal =
    { (Ask_modal_draft.ask_modal_for sample_ask) with submitting = true }
  in
  let locked_config =
    Config_store.empty
    |> Config_store.mark_dry_run_loading
    |> Config_store.mark_save_in_flight
  in
  let locked_kc =
    Keeper_context_store.empty
    |> Keeper_context_store.start_github_login ~keeper:"alpha"
  in
  let locked_knowledge =
    let diag : Knowledge_state.memory_diagram_state =
      {
        request_id = 1;
        keeper = "alpha";
        event_identity = "ev-1";
        source = Knowledge_state.Diagram_source_event "ev-1";
        revision = 1;
        kind = Knowledge_state.Diagram_pele_card;
        mode = Knowledge_state.Diagram_mode_auto;
        render =
          Knowledge_state.Diagram_rendering
            { phase = Preparing_diagram; started_at = Clock.Mono.zero };
        scroll = 0;
        copy_source = "";
      }
    in
    Knowledge_state.empty
    |> Knowledge_memory_store.open_memory_diagram diag
    |> Knowledge_documents_store.request_wiki_edit ~slug:"guide"
    |> Knowledge_documents_store.set_pending_artifact_revision (Some ("art-1", Some 2))
  in
  let m_locked =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
    {
      m0 with
      attention = base_attention;
      inline_modal = Some locked_inline_modal;
      ask_modal = Some locked_ask_modal;
      nav =
        {
          m0.nav with
          overlay =
            Some
              (Nav.Inline_action
                 (Nav.Board_comment { post_id = "p1"; parent_id = None }));
        };
      config = locked_config;
      knowledge = locked_knowledge;
      keeper_context = locked_kc;
    }
  in
  let check_locks_cleared ~label ~expect_modals_closed (m : Model.t) cmds =
    Alcotest.(check bool) (label ^ ": epoch bumped") true
      (not (Epoch.equal m.epoch m_locked.epoch));
    Alcotest.(check int) (label ^ ": attention in_flight_ids cleared") 0
      (List.length m.attention.in_flight_ids);
    Alcotest.(check bool) (label ^ ": a lost POST reply is not permission to resend") true
      (Option.is_none (Attention.top_fast_path m.attention));
    (if expect_modals_closed then begin
       Alcotest.(check bool) (label ^ ": inline_modal closed") true
         (Option.is_none m.inline_modal);
       Alcotest.(check bool) (label ^ ": ask_modal closed") true
         (Option.is_none m.ask_modal);
       Alcotest.(check bool) (label ^ ": Inline_action overlay cleared") true
         (Option.is_none m.nav.overlay)
     end
     else begin
       Alcotest.(check bool) (label ^ ": inline_modal.submitting reset") true
         (match m.inline_modal with
          | Some modal -> not modal.submitting
          | None -> false);
       Alcotest.(check bool) (label ^ ": ask_modal.submitting reset") true
         (match m.ask_modal with
          | Some modal -> not modal.submitting
          | None -> false)
     end);
    Alcotest.(check bool) (label ^ ": config dry_run reset to idle") true
      (match m.config.dry_run_preview with
       | Config_store.Dry_run_idle -> true
       | _ -> false);
    Alcotest.(check bool) (label ^ ": config save_state reset to idle") true
      (match m.config.save_state with
       | Config_store.Save_idle -> true
       | _ -> false);
    Alcotest.(check bool) (label ^ ": github_login.running reset") false
      (Keeper_context_store.get_keeper ~keeper:"alpha" m.keeper_context)
        .github_login.running;
    Alcotest.(check bool) (label ^ ": loading memory_diagram cleared") true
      (Option.is_none m.knowledge.memory_diagram);
    Alcotest.(check bool) (label ^ ": Cancel_memory_diagram emitted") true
      (List.exists
         (function Cmd.Cancel_memory_diagram -> true | _ -> false)
         cmds);
    Alcotest.(check bool) (label ^ ": pending_wiki_edit_slug cleared") true
      (Option.is_none m.knowledge.pending_wiki_edit_slug);
    Alcotest.(check bool) (label ^ ": pending_artifact_revision cleared") true
      (Option.is_none m.knowledge.pending_artifact_revision)
  in
  (* P0-3 Path A: 409 Workspace_mismatch *)
  let m_wm, cmds_wm =
    Update.step ~now:t0 m_locked
      (Msg.Http_reply
         {
           epoch = m_locked.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "test";
                 ack_scope = Msg.Ack_toast_only;
                 for_modal = None;
                 result =
                   Error
                     (Msg.Workspace_mismatch
                        {
                          expected_instance = Some "i1";
                          observed_instance = Some "i2";
                          observed_workspace_sha256 = None;
                          message = "changed";
                        });
               };
         })
  in
  check_locks_cleared ~label:"Workspace_mismatch" ~expect_modals_closed:true
    m_wm cmds_wm;
  (* P0-3 Path B: Server_start_result (Ok ()) *)
  let m_srv, cmds_srv =
    Update.step ~now:t0 m_locked (Msg.Server_start_result (Ok ()))
  in
  check_locks_cleared ~label:"Server_start_result" ~expect_modals_closed:false
    m_srv cmds_srv;
  (* P0-3 Path C: Offline 'r' refresh *)
  let m_offline =
    {
      m_locked with
      freshness = { m_locked.freshness with server_offline = true };
      nav = { m_locked.nav with overlay = None };
    }
  in
  let m_ref, cmds_ref = Update.step ~now:t0 m_offline (char_key "r") in
  check_locks_cleared ~label:"Offline refresh" ~expect_modals_closed:false
    m_ref cmds_ref;

  let reconnected, _ =
    Update.step ~now:(Clock.Mono.after_s t0 1.) m_ref
      (Msg.Http_reply { epoch = m_ref.epoch; reply =
         Msg.Reply_tool_approvals (m_ref.attention.tool_reads.generation, Ok [ sample_tool_approval ]) })
  in
  Alcotest.(check bool) "a current list can release a still-waiting approval" true
    (Option.is_some (Attention.top_fast_path reconnected.attention));
  (* P1-7: Micro teleport_blocked opens visible overlay without mutating hidden workspace *)
  let m_micro_tool =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 () in
    let attention =
      Attention.empty
      |> Attention.rebuild ~asks:[] ~tool_approvals:[ sample_tool_approval ]
           ~gate_pending:[] ~goals:[]
    in
    { m0 with attention; nav = { m0.nav with workspace = Nav.Pulse } }
  in
  Alcotest.(check bool) "100x20 is Micro breakpoint" true
    (Model.equal_breakpoint m_micro_tool.breakpoint Model.Micro);
  let m_micro_after_j, _ = Update.step ~now:t0 m_micro_tool (char_key "J") in
  Alcotest.(check bool) "Micro J on tool approval opens Drawer_queue overlay"
    true
    (Option.equal Nav.equal_overlay m_micro_after_j.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue)));
  Alcotest.(check bool) "Micro J preserves hidden workspace" true
    (Nav.equal_workspace m_micro_after_j.nav.workspace Nav.Pulse);
  let m_micro_ask =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 () in
    let attention =
      Attention.empty
      |> Attention.rebuild ~asks:[ sample_ask ] ~tool_approvals:[]
           ~gate_pending:[] ~goals:[]
    in
    { m0 with attention; nav = { m0.nav with workspace = Nav.Pulse } }
  in
  let m_micro_after_j_ask, _ = Update.step ~now:t0 m_micro_ask (char_key "J") in
  Alcotest.(check bool) "Micro J on Pending_ask opens Ask_answer overlay" true
    (Option.equal Nav.equal_overlay m_micro_after_j_ask.nav.overlay
       (Some Nav.Ask_answer));
  Alcotest.(check bool) "Micro J on Ask preserves hidden workspace" true
    (Nav.equal_workspace m_micro_after_j_ask.nav.workspace Nav.Pulse);
  (* P1-7: Enlarging terminal defensively clears System_gate Micro_viewport *)
  let m_gated =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:70 ~rows:20 () in
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.System_gate Nav.Micro_viewport) };
    }
  in
  let m_enlarged, _ =
    Update.step ~now:t0 m_gated (Msg.Resize { cols = 100; rows = 30 })
  in
  Alcotest.(check bool) "Resize >= 80x24 clears Micro_viewport overlay" true
    (Option.is_none m_enlarged.nav.overlay);

  (* P2-9: open_overlay initializes inline_modal & orphaned overlay does not trap Esc/Ctrl+Q *)
  let m_open_inl, _ =
    Nav_open.open_overlay (Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 ())
      (Nav.Inline_action (Nav.Task_cancel "t-9"))
  in
  Alcotest.(check bool) "open_overlay (Inline_action _) populates inline_modal"
    true (Option.is_some m_open_inl.inline_modal);
  let m_orphan =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.Inline_action (Nav.Task_cancel "t-9"));
        };
      inline_modal = None;
    }
  in
  let m_orphan_esc, _ =
    Update.step ~now:t0 m_orphan (key Keymap.Input.Escape)
  in
  Alcotest.(check bool) "Esc clears orphaned Inline_action overlay" true
    (Option.is_none m_orphan_esc.nav.overlay);
  let quit_emitted cmds =
    List.exists (function Cmd.Quit _ -> true | _ -> false) cmds
  in
  let m_orphan_quit, cmds_orphan_quit =
    Update.step ~now:t0 m_orphan (char_key ~ctrl:true "q")
  in
  Alcotest.(check bool)
    "1st Ctrl+Q clears the orphan overlay and arms quit without exiting" true
    (Option.is_none m_orphan_quit.nav.overlay
     && Option.is_some m_orphan_quit.quit_armed_at
     && not (quit_emitted cmds_orphan_quit));
  let _, cmds_orphan_quit2 =
    Update.step ~now:t0 m_orphan_quit (char_key ~ctrl:true "q")
  in
  Alcotest.(check bool)
    "2nd Ctrl+Q after the orphan overlay was cleared emits Quit" true
    (quit_emitted cmds_orphan_quit2);
  (* P2-9 in Micro breakpoint: the first Ctrl+Q clears the orphaned
     Inline_action and arms quit, the second one quits *)
  let m_micro_orphan =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 () in
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.Inline_action (Nav.Task_cancel "t-9"));
        };
      inline_modal = None;
    }
  in
  let m_micro_orphan_quit, cmds_micro_orphan_quit =
    Update.step ~now:t0 m_micro_orphan (char_key ~ctrl:true "q")
  in
  Alcotest.(check bool)
    "Micro orphaned Inline_action: 1st Ctrl+Q clears it and arms quit" true
    (Option.is_none m_micro_orphan_quit.nav.overlay
     && Option.is_some m_micro_orphan_quit.quit_armed_at
     && not (quit_emitted cmds_micro_orphan_quit));
  let _, cmds_micro_orphan_quit2 =
    Update.step ~now:t0 m_micro_orphan_quit (char_key ~ctrl:true "q")
  in
  Alcotest.(check bool)
    "Micro orphaned Inline_action: 2nd Ctrl+Q emits Quit" true
    (quit_emitted cmds_micro_orphan_quit2);

  (* P2-10: Duplicate Enter on submitting inline modal + scoped Reply_action_ack *)
  let m_comment, _ =
    Nav_forms.open_inline_modal (Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 ())
      (Nav.Board_comment { post_id = "p-10"; parent_id = None })
  in
  let m_comment, _ = Update.step ~now:t0 m_comment (char_key "h") in
  let m_comment, _ = Update.step ~now:t0 m_comment (char_key "i") in
  (* Background Reply_action_ack while user is typing (submitting = false) must NOT close modal *)
  let m_comment_after_bg, _ =
    Update.step ~now:t0 m_comment
      (Msg.Http_reply
         {
           epoch = m_comment.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "copied";
                 ack_scope = Msg.Ack_toast_only;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool) "background ack preserves open non-submitting inline_modal"
    true
    (Option.is_some m_comment_after_bg.inline_modal
     && Option.is_some m_comment_after_bg.nav.overlay);
  let m_comment_after_bg_err, _ =
    Update.step ~now:t0 m_comment_after_bg
      (Msg.Http_reply
         {
           epoch = m_comment_after_bg.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "bg err";
                 ack_scope = Msg.Ack_toast_only;
                 for_modal = None;
                 result = Error (Msg.Transport (Health.Other_io "unrelated"));
               };
         })
  in
  Alcotest.(check bool)
    "background error ack does not overwrite non-submitting modal.error" true
    (match m_comment_after_bg_err.inline_modal with
     | Some modal -> Option.is_none modal.error
     | None -> false);
  (* Submit once -> emits Post_board_comment & marks submitting = true *)
  let m_sub1, cmds_sub1 =
    Update.step ~now:t0 m_comment_after_bg (key Keymap.Input.Enter)
  in
  Alcotest.(check int) "first Enter emits 1 Post_board_comment" 1
    (List.length
       (List.filter
          (function
            | Cmd.Http_post { req = Cmd.Post_board_comment _; _ } -> true
            | _ -> false)
          cmds_sub1));
  (* Second Enter while submitting -> NO duplicate POST *)
  let m_sub2, cmds_sub2 =
    Update.step ~now:t0 m_sub1 (key Keymap.Input.Enter)
  in
  Alcotest.(check int) "second Enter while submitting emits 0 commands" 0
    (List.length cmds_sub2);
  (* Background Reply_action_ack (Ok & Error, for_modal=None or mismatched) while
     Board_comment is submitting MUST NOT close or unlock it! *)
  let m_sub_bg_ok, _ =
    Update.step ~now:t0 m_sub2
      (Msg.Http_reply
         {
           epoch = m_sub2.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "copied";
                 ack_scope = Msg.Ack_toast_only;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool)
    "background Ok ack (for_modal=None) does NOT close submitting Board_comment"
    true
    (match m_sub_bg_ok.inline_modal with
     | Some modal -> modal.submitting && Option.is_some m_sub_bg_ok.nav.overlay
     | None -> false);
  let m_sub_bg_err, _ =
    Update.step ~now:t0 m_sub_bg_ok
      (Msg.Http_reply
         {
           epoch = m_sub_bg_ok.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "bg err";
                 ack_scope = Msg.Ack_toast_only;
                 for_modal = None;
                 result = Error (Msg.Transport (Health.Other_io "unrelated"));
               };
         })
  in
  Alcotest.(check bool)
    "background Error ack (for_modal=None) does NOT unlock submitting Board_comment"
    true
    (match m_sub_bg_err.inline_modal with
     | Some modal -> modal.submitting && Option.is_none modal.error
     | None -> false);
  let m_sub_other_modal, _ =
    Update.step ~now:t0 m_sub_bg_err
      (Msg.Http_reply
         {
           epoch = m_sub_bg_err.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "sched";
                 ack_scope = Msg.Ack_close_modal_and_refresh;
                 for_modal = Some Nav.Schedule_form;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool)
    "mismatched for_modal ack does NOT close submitting Board_comment" true
    (match m_sub_other_modal.inline_modal with
     | Some modal -> modal.submitting
     | None -> false);
  check_replaced_board_form ~now:t0
    ~kind:(Nav.Board_comment { post_id = "p-10"; parent_id = Some "other-parent" })
    ~input:"replacement comment" m_sub_other_modal cmds_sub1;
  (* Matching Reply_board_comment closes Board_comment cleanly *)
  let m_comment_closed, _ =
    Update.step ~now:t0 m_sub_other_modal
      (Msg.Http_reply
         {
           epoch = m_sub_other_modal.epoch;
           reply = board_form_reply cmds_sub1 (Ok ());
         })
  in
  Alcotest.(check bool)
    "matching Reply_board_comment closes submitting Board_comment" true
    (Option.is_none m_comment_closed.inline_modal
     && Option.is_none m_comment_closed.nav.overlay);
  (* Reply_action_ack-backed modal (Task_cancel "t-10"): only matching for_modal
     unlocks on Error or closes on Ok! *)
  let m_tc0 =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
    let m_open, _ = Nav_forms.open_inline_modal m0 (Nav.Task_cancel "t-10") in
    {
      m_open with
      inline_modal =
        Option.map
          (fun (md : Model.inline_modal_state) -> { md with submitting = true })
          m_open.inline_modal;
    }
  in
  let m_tc_bg_ok, _ =
    Update.step ~now:t0 m_tc0
      (Msg.Http_reply
         {
           epoch = m_tc0.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "bg";
                 ack_scope = Msg.Ack_close_modal_and_refresh;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool)
    "for_modal=None Ok does NOT close submitting Task_cancel" true
    (match m_tc_bg_ok.inline_modal with Some md -> md.submitting | None -> false);
  let m_tc_wrong_id, _ =
    Update.step ~now:t0 m_tc_bg_ok
      (Msg.Http_reply
         {
           epoch = m_tc_bg_ok.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "other";
                 ack_scope = Msg.Ack_close_modal_and_refresh;
                 for_modal = Some (Nav.Task_cancel "t-other");
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool)
    "mismatched Task_cancel id does NOT close submitting Task_cancel" true
    (match m_tc_wrong_id.inline_modal with
     | Some md -> md.submitting
     | None -> false);
  let m_tc_err, _ =
    Update.step ~now:t0 m_tc_wrong_id
      (Msg.Http_reply
         {
           epoch = m_tc_wrong_id.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "cancel failed";
                 ack_scope = Msg.Ack_close_modal_and_refresh;
                 for_modal = Some (Nav.Task_cancel "t-10");
                 result = Error (Msg.Transport (Health.Other_io "boom"));
               };
         })
  in
  Alcotest.(check bool)
    "matching Task_cancel Error unlocks submitting and sets error" true
    (match m_tc_err.inline_modal with
     | Some md -> (not md.submitting) && Option.is_some md.error
     | None -> false);
  let m_tc_resub =
    {
      m_tc_err with
      inline_modal =
        Option.map
          (fun (md : Model.inline_modal_state) -> { md with submitting = true })
          m_tc_err.inline_modal;
    }
  in
  let m_tc_closed, _ =
    Update.step ~now:t0 m_tc_resub
      (Msg.Http_reply
         {
           epoch = m_tc_resub.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "cancelled";
                 ack_scope = Msg.Ack_close_modal_and_refresh;
                 for_modal = Some (Nav.Task_cancel "t-10");
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool)
    "matching Task_cancel Ok closes inline_modal & overlay" true
    (Option.is_none m_tc_closed.inline_modal
     && Option.is_none m_tc_closed.nav.overlay);

  (* P2-11: Cut_reply cursor-progress guard & max-page cap *)
  let c1 : Wire_chat_journal.cursor = { last_seq = 5; next_offset = 100 } in
  let page1 : Wire_chat_journal.page =
    {
      events =
        [
          Wire_chat_journal.Text_delta
            { text = "hi"; owner = Wire_chat_journal.Server_text };
        ];
      next = Some c1;
    }
  in
  let cut1 =
    match Cut_reply.apply_page_checked page1 Cut_reply.start with
    | Ok c -> c
    | Error err -> Alcotest.fail (Cut_reply.page_error_to_string err)
  in
  (match Cut_reply.apply_page_checked { events = []; next = Some c1 } cut1 with
   | Error (Cut_reply.Cursor_did_not_advance _) -> ()
   | Ok _ -> Alcotest.fail "repeated cursor must be rejected"
   | Error err -> Alcotest.fail (Cut_reply.page_error_to_string err));
  (* Through Update.step: repeated cursor stops emitting Get_chat_operation_events
     and marks slot as non-retryable Observed.Failed *)
  let m_cut0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
  let m_cut1, cmds_cut1 =
    Update.step ~now:t0 m_cut0
      (Msg.Http_reply
         {
           epoch = m_cut0.epoch;
           reply =
             Msg.Reply_chat_operation_events
               {
                 keeper = "alpha";
                 operation_id = "op-loop";
                 from = Wire_chat_journal.From_start;
                 result = Ok page1;
               };
         })
  in
  Alcotest.(check bool) "advancing page 1 requests After c1" true
    (List.exists
       (function
         | Cmd.Http_get
             {
               req =
                 Cmd.Get_chat_operation_events
                   { from = Wire_chat_journal.After c; _ };
               _;
             } ->
             c.last_seq = 5 && c.next_offset = 100
         | _ -> false)
       cmds_cut1);
  let m_cut2, cmds_cut2 =
    Update.step ~now:t0 m_cut1
      (Msg.Http_reply
         {
           epoch = m_cut1.epoch;
           reply =
             Msg.Reply_chat_operation_events
               {
                 keeper = "alpha";
                 operation_id = "op-loop";
                 from = Wire_chat_journal.After c1;
                 result = Ok { events = []; next = Some c1 };
               };
         })
  in
  Alcotest.(check int) "repeated cursor stops HTTP loop (0 cmds)" 0
    (List.length cmds_cut2);
  Alcotest.(check bool) "repeated cursor marks slot Failed non-retryable" true
    (match
       Fleet_transcript_view.cut_reply_for ~keeper:"alpha" ~operation_id:"op-loop"
         m_cut2.fleet
     with
     | Observed.Failed { retryable = false; _ } -> true
     | _ -> false);
  (* Page cap (max_pages = 100) *)
  let rec feed_pages n cut =
    let page : Wire_chat_journal.page =
      {
        events = [];
        next = Some { last_seq = n; next_offset = n * 10 };
      }
    in
    match Cut_reply.apply_page_checked page cut with
    | Ok next ->
        if n > Cut_reply.max_pages + 5 then
          Alcotest.fail "expected Page_limit_exceeded"
        else feed_pages (n + 1) next
    | Error (Cut_reply.Page_limit_exceeded { max_pages }) ->
        Alcotest.(check int) "capped at Cut_reply.max_pages" Cut_reply.max_pages
          max_pages;
        Alcotest.(check int) "stopped on page 100" Cut_reply.max_pages n
    | Error err -> Alcotest.fail (Cut_reply.page_error_to_string err)
  in
  feed_pages 1 Cut_reply.start

(* The hub leaves a stream alone once the server refuses it, so the refresh key
   is what opens it again. *)
let test_refresh_reopens_a_refused_stream () =
  let now = Clock.Mono.zero in
  let live = Health.Live { last_event_ns = now; revision = 1 } in
  let refused =
    Health.Disconnected { since_ns = now; reason = Health.Http_status 404 }
  in
  let press ~observer ~fleet =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    let m = { base with freshness = { base.freshness with observer; fleet } } in
    Alcotest.(check int) "observer and fleet are planned" 2
      (List.length (Subscriptions.plan m));
    let next, cmds = Update.step ~now m (Msg.Key_event (char_key "r")) in
    (m, next, cmds)
  in
  List.iter
    (fun (label, observer, fleet) ->
      let m, next, cmds = press ~observer ~fleet in
      Alcotest.(check bool) (label ^ ": a new epoch starts") false
        (Epoch.equal m.epoch next.epoch);
      Alcotest.(check bool) (label ^ ": the server is asked again") true
        (has_get_health cmds);
      Alcotest.(check bool) (label ^ ": the hub lets go of the old streams") true
        (has_sync_streams cmds && Subscriptions.plan next = []))
    [ ("observer refused", refused, live); ("fleet refused", live, refused) ];
  let m, next, cmds = press ~observer:live ~fleet:live in
  Alcotest.(check bool) "live streams stay as they are" true
    (Epoch.equal m.epoch next.epoch
     && (not (has_get_health cmds))
     && not (has_sync_streams cmds))

let suites =
  [ ( "three_channel"
    , [ Alcotest.test_case "health/attention/incident isolation" `Quick
            test_three_channel_separation
      ; Alcotest.test_case "a cancelled run raises no incident" `Quick
            test_cancelled_run_raises_no_incident
      ; Alcotest.test_case "what a checkpoint delete or purge left is an incident"
            `Quick test_checkpoint_problems_are_incidents
      ; Alcotest.test_case "exact settlement releases the last selected approval" `Quick
            test_exact_settlement_releases_last_attention_selection
      ] )
  ; ( "workspace_mismatch"
    , [ Alcotest.test_case "409 epoch bump and anti-loop recovery" `Quick
            test_workspace_mismatch_recovery
      ; Alcotest.test_case "the identity check waits for a starting server" `Quick
            test_identity_check_waits_for_a_starting_server
      ; Alcotest.test_case "a new epoch drops the log cursor" `Quick
            test_new_epoch_forgets_log_cursor
      ; Alcotest.test_case "a new epoch detaches open chat streams" `Quick
            test_new_epoch_detaches_chat_streams
      ; Alcotest.test_case "a chat stream 409 from another instance" `Quick
            test_chat_stream_409_from_another_instance
      ] )
  ; ( "subscriptions"
    , [ Alcotest.test_case "bounded streams & zero idle polling" `Quick
            test_subscriptions_bounded_and_zero_polling
      ] )
  ; ( "connection_changes"
    , [ Alcotest.test_case "refresh reopens a refused stream" `Quick
            test_refresh_reopens_a_refused_stream
      ; Alcotest.test_case
            "Epoch transition clears stuck MCP form/result, pending addon decl, and interrupting turn tokens"
            `Quick
            (fun () ->
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let m1, _ =
                Update.step ~now:t0 m0
                  (Msg.Server_health_result
                     {
                       epoch = m0.epoch;
                       result = Ok (sample_health ~instance:"inst-old" ());
                     })
              in
              let m_busy =
                {
                  m1 with
                  fleet =
                    {
                      m1.fleet with
                      interrupting_turn_tokens =
                        Fleet_state.String_map.singleton "alpha" "itok-stale";
                    };
                  runtime =
                    {
                      m1.runtime with
                      mcp_call_form = Some (1, Nav.Schedule_form);
                      mcp_call_result = Observed.reserve (Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0) Observed.unreported;
                      pending_addon_decl_path = Some ("addons/test.toml", 1);
                    };
                }
              in
              let m_next, _ =
                Update.step ~now:t1 m_busy
                  (Msg.Server_health_result
                     {
                       epoch = m_busy.epoch;
                       result =
                         Error
                           (Msg.startup_probe_error
                              (Msg.Workspace_mismatch
                                 {
                                   expected_instance = Some "inst-old";
                                   observed_instance = Some "inst-new";
                                   observed_workspace_sha256 = None;
                                   message = "server restarted with new instance";
                                 }));
                     })
              in
              Alcotest.(check bool) "epoch incremented on new instance_id" true
                (not (Epoch.equal m_busy.epoch m_next.epoch));
              Alcotest.(check bool) "interrupting_turn_tokens cleared" true
                (Fleet_state.String_map.is_empty m_next.fleet.interrupting_turn_tokens);
              Alcotest.(check bool) "mcp_call_form cleared" true
                (Option.is_none m_next.runtime.mcp_call_form);
              Alcotest.(check bool) "loading mcp_call_result cleared to Absent" true
                (not (Observed.is_loading m_next.runtime.mcp_call_result));
              Alcotest.(check bool) "pending_addon_decl_path cleared" true
                (Option.is_none m_next.runtime.pending_addon_decl_path))
      ; Alcotest.test_case
            "Freeze fixes: epoch lock resets, Micro J/resize, orphan/dup Inline_action & Cut_reply loop guard"
            `Quick test_freeze_fixes_epoch_locks_micro_inline_and_cut_reply
      ] )
  ]
