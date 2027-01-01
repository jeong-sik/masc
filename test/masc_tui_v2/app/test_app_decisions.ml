open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_app_writes

let decisions () =
  with_writes @@ fun post ->
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let recorded (model : Model.t) = model.work.recent_decisions_24h in
  let toast level (model : Model.t) =
    match model.toast with Some t -> t.level = level | None -> false
  in
  let id = "gate-id" in
  let approve = Cmd.Post_gate_resolution_policy
      { id; approved = true; reason = None; remember_rule = true; rule_expires_at = Some 45.;
        expected_workspace = None } in
  let response ?(target = id) ?(decision = "approve") ?(rule = `String "rule-1")
      ?(expiry = `Float 45.) ?(receipts = `List []) () =
    `Assoc [ "ok", `Bool true; "id", `String target; "decision", `String decision;
             "rule_id", rule; "rule_expires_at", expiry; "audit_receipts", receipts ]
  in
  let check_gate body level expected_rule expected_audit =
    let reply, after, cmds = post m approve body in
    Alcotest.(check bool) "the decision and its side effects have separate evidence" true
      (match reply, recorded after with
       | Msg.Reply_gate_resolution { result = Ok { rule; audit }; _ }, [ d ] ->
           rule = expected_rule && audit = expected_audit && String.equal d.target_id id
           && d.kind = Work_store.Decision_gate_approved && toast level after
           && cmds = [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_gate_pending } ]
       | _ -> false)
  in
  check_gate (response ()) Model.Toast_success (Wire_gate.Rule_confirmed "rule-1") No_audit_issue;
  check_gate (response ~rule:`Null ~expiry:`Null ()) Model.Toast_warning Rule_unconfirmed No_audit_issue;
  check_gate (response ~expiry:(`Float 60.) ()) Model.Toast_warning Rule_unconfirmed No_audit_issue;
  check_gate (response ~receipts:(`List [
      `Assoc [ "event", `String "resolved"; "recorded", `Bool false; "stage", `String "append";
               "detail", `String "disk full" ] ]) ())
    Model.Toast_warning (Rule_confirmed "rule-1") Audit_write_failed;
  check_gate (response ~receipts:`Null ()) Model.Toast_warning (Rule_confirmed "rule-1") Audit_unconfirmed;
  check_gate (response ~receipts:(`List [
      `Assoc [ "event", `String "resolved"; "recorded", `Bool true;
               "cleanup_failure", `Assoc [ "stage", `String "append_cleanup"; "detail", `String "I/O" ] ] ]) ())
    Model.Toast_warning (Rule_confirmed "rule-1") Audit_cleanup_failed;
  let reject = Cmd.Post_gate_resolution { id; approved = false; via = Keeper_review; reason = Some "wrong inputs" } in
  let _, rejected, _ = post m reject (response ~decision:"reject" ~rule:`Null ~expiry:`Null ()) in
  Alcotest.(check bool) "the review route acknowledges only its own decision" true
    (match recorded rejected with [ d ] -> d.kind = Work_store.Decision_gate_rejected | _ -> false);
  let unknown req refresh body =
    let _, after, cmds = post m req body in
    Alcotest.(check bool) "no invented decision or replay, reread only" true
      (recorded after = [] && toast Model.Toast_error after
       && cmds = [ Cmd.Http_get { epoch = m.epoch; req = refresh } ])
  in
  let conflicting =
    let fields = Yojson.Safe.Util.to_assoc (response ()) in
    `Assoc (fields @ [ "decision", `String "reject" ])
  in
  List.iter (unknown approve Cmd.Get_gate_pending)
    [ conflicting; `Null; `Assoc []; response ~target:"other" (); response ~decision:"reject" () ];
  let workspace : Wire_common.expected_workspace =
    { base_path = "/project"; masc_root = "/project/.masc" }
  in
  let expected_workspace = Some workspace in
  let expected_actor = "operator-admin" in
  let scope = Wire_common.encode_expected_workspace workspace in
  let other = Wire_common.encode_expected_workspace { workspace with masc_root = "/another" } in
  let ask = Cmd.Post_ask_answer { keeper = "alpha"; expected_actor; expected_workspace; ask_id = "q";
                                  answers = [ "part-1", Ask_wrote "ok"; "part-2", Ask_skipped ] } in
  let fields = Yojson.Safe.Util.to_assoc (Cmd.post_request_body ask) in
  Alcotest.(check bool) "the server derives identity while the client names its workspace" true
    (not (List.mem_assoc "actor" fields || List.mem_assoc "expected_actor" fields)
     && List.assoc_opt "expected_workspace" fields = Some scope);
  let answer ?(recorded = true) ?(count = 2) ?(ask_id = "q") ?(remaining = `Int 0)
      ?(keeper = "alpha") ?(actor = expected_actor) ?(workspace = scope)
      ?(ids = ["part-2"; "part-1"]) () =
    `Assoc [ "recorded", `Bool recorded; "ask_id", `String ask_id; "answer_count", `Int count;
             "keeper", `String keeper; "actor", `String actor; "workspace", workspace;
             "answered_question_ids", `List (List.map (fun id -> `String id) ids);
             "open_remaining", remaining ]
  in
  List.iter (unknown ask (Cmd.Get_asks 1))
    [ `String "queued"; `Assoc [ "ok", `Bool true ]; answer ~count:1 (); answer ~ask_id:"other" ();
      answer ~recorded:false (); answer ~remaining:(`Int (-1)) (); answer ~remaining:(`String "0") ();
      answer ~ids:["part-1"; "part-1"] (); answer ~ids:["part-1"; "part-3"] ();
      answer ~keeper:"other" (); answer ~actor:"other" (); answer ~workspace:other ();
      `Assoc (List.remove_assoc "open_remaining" (Yojson.Safe.Util.to_assoc (answer ()))) ];
  let approval = Cmd.Post_tool_approval {
    keeper = "alpha"; tool_call_id = "call-a"; approval_id = "approval-a";
    expected_actor; expected_workspace; decision = Tool_deny;
  } in
  let decided ?(keeper = "alpha") ?(call = "call-a") ?(approval_id = "approval-a")
      ?(actor = expected_actor) ?(workspace = scope) ?(decision = "deny")
      ?(settled = true) ?(remembered = false) () =
    `Assoc [ "keeper", `String keeper; "tool_call_id", `String call;
             "approval_id", `String approval_id; "decision", `String decision;
             "actor", `String actor; "workspace", workspace;
             "settled", `Bool settled; "remembered", `Bool remembered ]
  in
  List.iter (unknown approval (Cmd.Get_tool_approvals 1))
    [ decided ~keeper:"other" (); decided ~decision:"approve" (); decided ~actor:"other" ();
      decided ~workspace:other (); decided ~call:"other" (); decided ~approval_id:"other" ();
      decided ~remembered:true (); `Assoc [ "settled", `Bool true; "remembered", `Bool false ];
      `Assoc (("ok", `Bool false) :: Yojson.Safe.Util.to_assoc (decided ())) ];
  let check_refresh before expected commands =
    match commands with
    | [ Cmd.Http_get { epoch; req } ] ->
        let keys req =
          Masc_tui_app.Executor_bus.get_request_keys ~epoch ~path:(Cmd.get_request_path req)
            ~requested_at:Clock.Mono.zero req
        in
        let a, one = keys before and b, two = keys req in
        Alcotest.(check bool) "post-decision reads and replies cannot join the old read" true
          (req = expected && String.equal (Cmd.get_request_path before) (Cmd.get_request_path req)
           && not (Option.equal String.equal a b)
           && not (Masc_tui_app.Executor_bus.equal_bus_key one two))
    | _ -> Alcotest.fail "expected one fresh read after a decision"
  in
  let _, applied, reads = post m approval (decided ()) in
  check_refresh (Cmd.Get_tool_approvals 0) (Cmd.Get_tool_approvals 1) reads;
  let _, later, _ = post m approval (decided ~settled:false ~remembered:true ()) in
  let _, gone, reread = post m approval (decided ~settled:false ()) in
  let denied model =
    match recorded model with
    | [ d ] -> d.kind = Work_store.Decision_tool_denied && d.keeper = Some "alpha"
               && String.equal d.target_id "approval-a"
    | _ -> false
  in
  Alcotest.(check bool) "settlement, later retry and no decision stay distinct" true
    (denied applied && toast Model.Toast_success applied && denied later && toast Model.Toast_info later
     && recorded gone = [] && toast Model.Toast_warning gone
     && reread = [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_tool_approvals 1 } ]);
  let _, known, checks = post m ask (answer ()) in
  check_refresh (Cmd.Get_asks 0) (Cmd.Get_asks 1) checks;
  Alcotest.(check bool) "a measured zero is accepted" true (toast Model.Toast_success known);
  let _, answered, _ = post m ask (answer ~remaining:`Null ()) in
  Alcotest.(check bool) "a complete recorded submission enters the activity log" true
    (match recorded answered with
     | [ d ] -> d.kind = Work_store.Decision_ask_answered && d.keeper = Some "alpha"
                && String.equal d.target_id "q" && toast Model.Toast_success answered
     | _ -> false)

let deferred_decisions () =
  with_writes ~status:202 @@ fun post ->
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let keeper = "alpha" and expected_workspace = None and expected_actor = "operator-admin" in
  let check req fields refresh =
    let body = `Assoc (("keeper", `String keeper) :: ("actor", `String expected_actor) :: fields) in
    let _, after, cmds = post m req body in
    Alcotest.(check bool) "202 never resolves a question or repeats a write" true
      (after.work.recent_decisions_24h = [] && cmds = [ Cmd.Http_get { epoch = m.epoch; req = refresh } ])
  in
  check (Cmd.Post_tool_approval { keeper; expected_actor; expected_workspace;
           approval_id = "a"; tool_call_id = "t"; decision = Tool_approve })
    [ "tool_call_id", `String "t"; "approval_id", `String "a"; "decision", `String "approve";
      "settled", `Bool true; "remembered", `Bool false ] (Cmd.Get_tool_approvals 1);
  check (Cmd.Post_ask_answer { keeper; expected_actor; expected_workspace;
           ask_id = "q"; answers = ["part", Ask_skipped] })
    [ "ask_id", `String "q"; "answer_count", `Int 1; "recorded", `Bool true;
      "answered_question_ids", `List [`String "part"]; "open_remaining", `Int 0 ]
    (Cmd.Get_asks 1)

let gate_writes () =
  with_writes @@ fun post ->
  let open Wire_gate_mutation in
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let check request refresh body expected level =
    let reply, after, cmds = post m request body in
    Alcotest.(check bool) "the result determines the toast and the read, never a replay" true
      (match reply, after.toast with
       | Msg.Reply_gate_mutation { result; _ }, Some notice ->
           Result.to_option result = expected && notice.level = level
           && List.mem (Cmd.Http_get { epoch = m.epoch; req = refresh }) cmds
           && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       | _ -> false)
  in
  let change = Cmd.Post_gate_mode { external_lane = true; mode = Gate_auto_judge } in
  let gate = check change Cmd.Get_gate_pending in
  let mode ?(requested = "auto_judge") ?(failures = []) ?(count = 0) ?(queued = 0)
      ?(error = `Null) status =
    `Assoc [ "ok", `Bool true; "mode", `String requested; "actor", `String "operator";
             "changed_at", `String "2026-10-07T02:15:46Z"; "previous_mode", `String "manual";
             "recovery_status", `String status; "recovery_error", error;
             "started", `Int 0; "queued", `Int queued; "recovery_blockers", `List [];
             "recovery_failure_count", `Int count; "recovery_failures", `List failures ]
  in
  let changed recovery = Some (Mode_changed { recovery; replaced_unreadable = false }) in
  let progress queued failed = changed (Recovery_progress { started = 0; queued; failed; blockers = 0 }) in
  gate (mode "completed") (progress 0 0) Model.Toast_success;
  gate (mode ~requested:"manual" "not_requested") None Toast_warning;
  gate (mode ~queued:4 "completed") (progress 4 0) Toast_warning;
  let failure = `Assoc [ "keeper_name", `String "alpha"; "approval_id", `Null;
                         "operator_detail", `String "no capacity" ] in
  gate (mode ~count:1 ~failures:[ failure ] "partial") (progress 0 1) Toast_warning;
  gate (mode ~count:1 "partial") (changed Recovery_unconfirmed) Toast_warning;
  gate (mode ~error:(`String "offline") "failed") (changed Recovery_failed) Toast_warning;
  let rule = check (Cmd.Post_gate_rule_delete { id = "r" }) Cmd.Get_gate_pending in
  let removed event recorded =
    `Assoc [ "ok", `Bool true; "id", `String "r";
             "audit", `Assoc [ "event", `String event; "recorded", `Bool recorded ] ]
  in
  rule (removed "rule_deleted" true) (Some (Audited_change No_audit_issue)) Toast_success;
  rule (removed "rule_deleted" false) (Some (Audited_change Audit_write_failed)) Toast_warning;
  rule (removed "rule_added" true) (Some (Audited_change Audit_unconfirmed)) Toast_warning;
  let meta : Wire_gate.gate_retry_meta =
    { id = "gate-2"; input_hash = String.make 64 'a'; sequence = 1; exact_attempt = `Null;
      summary_attempt_disposition = `String "identity_unbound"; summary = Summary_pending }
  in
  let retry = check (Cmd.Post_gate_retry { meta; expected_workspace = None }) Cmd.Get_gate_pending in
  retry (`Assoc [ "ok", `Bool true; "id", `String "gate-2" ]) (Some Retry_requested) Toast_success;
  retry (`Assoc [ "ok", `Bool true; "id", `String "gate-3" ]) None Toast_warning;
  let keeper = check (Cmd.Post_keeper_tool_approval_mode { keeper = "alpha"; mode = Approval_yolo })
      Cmd.Get_tool_approval_modes in
  let saved extras = `Assoc ([ "keeper", `String "alpha"; "mode", `String "yolo" ] @ extras) in
  keeper (saved []) (Some (Audited_change No_audit_issue)) Toast_success;
  keeper (saved [ "audit_error", `String "disk full" ])
    (Some (Audited_change Audit_write_failed)) Toast_warning;
  keeper (saved [ "ok", `Bool false ]) None Toast_warning;
  keeper (`Assoc [ "keeper", `String "beta"; "mode", `String "yolo" ]) None Toast_warning;
  let ack = check (Cmd.Post_hitl_ack_uncertain { keeper = "alpha"; consume_id = "c" })
      Cmd.Get_late_approval_attempts in
  let acknowledged name id =
    `Assoc [ "ok", `Bool true; "keeper_name", `String name; "approval_id", `String "c";
             "consume_id", `String id; "action", `String "ack_uncertain"; "acked", `Bool true;
             "late_uncertain", `Int 2 ] in
  ack (acknowledged "alpha" "c") (Some (Late_uncertain_remaining 2)) Toast_warning;
  ack (acknowledged "alpha" "wrong") None Toast_warning;
  ack (acknowledged "beta" "c") None Toast_warning;
  let restore = check Cmd.Post_hitl_late_approval_restore Cmd.Get_late_approval_attempts in
  let restored skipped =
    `Assoc [ "ok", `Bool true; "restored", `Bool true; "late_uncertain", `Int 0;
             "skipped_rows", `Int skipped ] in
  restore (`Assoc [ "ok", `Bool true ]) None Toast_warning;
  restore (restored 0) (Some (Journal_restored { uncertain = 0; skipped = 0 })) Toast_success;
  restore (restored 1) (Some (Journal_restored { uncertain = 0; skipped = 1 })) Toast_warning

let goal_drop () =
  with_writes @@ fun post ->
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let expected_workspace = { Wire_common.base_path = "/tmp/a"; masc_root = "/tmp/a/.masc" } in
  let request = match Wire_goal_transition.drop ~expected_workspace ~goal_id:"ship" ~note:"no buyers" with
    | Ok req -> req | Error reason -> Alcotest.fail reason
  in
  let m, _ = Nav_forms.open_inline_modal m (Nav.Goal_drop "ship") in
  let modal = match m.inline_modal with
    | Some modal -> Modal_form.modal_update_active_field (fun _ -> "no buyers") modal
    | None -> Alcotest.fail "missing goal drop form"
  in
  let id, pending = Model.modal_mark_submitting_with_id modal m in
  let req = Cmd.Post_goal_transition { request; modal_submission_id = Some id } in
  let receipt ?(target = "ship") ?(phase = "dropped") ?(reason = "no buyers") ?(noop = false)
      ?(delivery = `Assoc ["status", `String "delivered"]) () =
    let goal = `Assoc ["id", `String target; "phase", `String phase; "last_review_note", `String reason] in
    let data = `Assoc ["status", `String "ok"; "goal_id", `String "ship"; "action", `String "drop";
                       "goal", goal; "noop", `Bool noop; "effect_delivery", delivery] in
    `Assoc ["ok", `Bool true; "result", `Assoc ["tool_name", `String "masc_goal_transition";
             "disposition", `String "completed"; "data", data]]
  in
  let confirm reply level keep =
    let _, after, cmds = post pending req reply in
    Alcotest.(check bool) "only the submitted change can close the form" true
      ((match after.inline_modal with
        | None -> not keep
        | Some form ->
            keep && not form.submitting && Option.is_some form.error
            && Modal_form.modal_field_value ~key:"note" form = "no buyers")
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       && match after.toast with Some t -> t.level = level | None -> false)
  in
  List.iter (fun reply -> confirm reply Model.Toast_warning true)
    [ `Assoc ["ok", `Bool true]; receipt ~phase:"executing" (); receipt ~target:"another" ();
      receipt ~reason:"old" (); receipt ~noop:true ~reason:"old" (); receipt ~delivery:`Null () ];
  confirm (receipt ~delivery:(`Assoc ["status", `String "deferred"; "durable_retry", `Bool true;
                                      "detail", `String "outbox busy"]) ()) Model.Toast_warning false;
  confirm (receipt ()) Model.Toast_success false

let harness_corrections () =
  let notes_hash = String.make 64 'a' in
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let m = { base with nav = { base.nav with workspace = Nav.Work };
                      work = Work_store.set_tab Nav.Work_harness base.work } in
  let current, _ = Nav_forms.open_inline_modal m (Nav.Harness_overrule notes_hash) in
  let modal = Modal_form.modal_update_active_field (fun _ -> "private") (Option.get current.inline_modal) in
  let id, pending = Model.modal_mark_submitting_with_id modal current in
  let request = Cmd.Post_harness_overrule { notes_hash; verdict = Wire_verification.Harness_reject;
      reason = "private"; modal_submission_id = id } in
  let receipt ?(hash = notes_hash) ?(decision = "reject") ?(shared = false)
      ?(follow_up = "completed") ?(extra = []) () =
    `Assoc ([ "ok", `Bool true; "state", `String "recorded"; "notes_hash", `String hash;
              "verdict", `String decision; "shares_submitted_note", `Bool shared;
              "follow_up", `String follow_up ] @ extra)
  in
  with_writes @@ fun post ->
  let check body level keep =
    let _, after, cmds = post pending request body in
    let has_read =
      if keep then List.mem (Cmd.Http_get { epoch = pending.epoch;
        req = Cmd.Get_harness_correction { notes_hash; submission_id = id } }) cmds
      else List.exists (function Cmd.Http_get { req = Cmd.Get_harness_health; _ } -> true | _ -> false) cmds
    in
    let no_replay = not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds) in
    Alcotest.(check bool) "confirmation, draft ownership and one-way reread" true
      (has_read && no_replay && (match after.toast with Some toast -> toast.level = level | None -> false)
       && match after.inline_modal with
          | None -> not keep
          | Some md -> keep && md.submitting && md.fields = modal.fields && Option.is_some md.error)
  in
  check (receipt ()) Model.Toast_success false;
  check (receipt ~follow_up:"unconfirmed" ()) Model.Toast_warning false;
  List.iter (fun body -> check body Model.Toast_warning true)
    [ `Assoc [ "ok", `Bool true ]; receipt ~hash:(String.make 64 'b') ();
      receipt ~decision:"approve" (); receipt ~shared:true (); receipt ~follow_up:"unknown" ();
      receipt ~extra:[ "error", `String "failed" ] () ];
  let _, unconfirmed, reads = post pending request `Null in
  Alcotest.(check bool) "lost response reads the operator judgment for this submission" true
    (List.mem (Cmd.Http_get { epoch = pending.epoch;
      req = Cmd.Get_harness_correction { notes_hash; submission_id = id } }) reads);
  let response ?(unreadable = 0) hash decision =
    let latest = match decision with
      | None -> `Null
      | Some value -> `Assoc [ "decision", `String value; "timestamp", `Float 1710000010.;
                               "sharesSubmittedNote", `Bool true ] in
    `Assoc [ "data", `Assoc [
      "harnessCorrections", `Assoc [
        "unreadableRecordCount", `Int unreadable;
        "recent", `List [ `Assoc [
          "verdict", `Assoc [ "notesHash", `String hash ];
          "latestReadableLabel", latest ] ] ] ] ]
  in
  let read body =
    let result = Wire_verification.decode_latest_harness_judgment ~notes_hash body
      |> Result.map_error (fun reason -> Msg.Decode_error reason) in
    Msg.Http_reply { epoch = pending.epoch; reply =
      Msg.Reply_harness_correction { notes_hash; submission_id = id; result } }
  in
  let check_read body expected =
    let updated, cmds = Update.step ~now:Clock.Mono.zero unconfirmed (read body) in
    let md = Option.get updated.inline_modal in
    Alcotest.(check bool) "the read keeps the draft, the attempted decision and its uncertainty" true
      (not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       && not md.submitting && md.fields = modal.fields && Option.is_some md.error
       && match md.correction_recovery with
          | Some (Model.Reviewed_label { submitted; observed }) ->
              submitted = Wire_verification.Harness_reject && observed = expected
          | Some (Model.Checking_label _) | None -> false);
    let press m key mods =
      Update.step ~now:Clock.Mono.zero m (Msg.Key_event { key; mods })
    in
    let enter m = press m Keymap.Input.Enter Keymap.Input.no_mods in
    let after_enter, first = enter updated in
    let after_repeat, second = enter after_enter in
    Alcotest.(check bool) "repeated Enter never appends another judgment" true
      (first = [] && second = [] && after_repeat.inline_modal = updated.inline_modal);
    let append m = press m (Keymap.Input.Char "p") { Keymap.Input.no_mods with ctrl = true } in
    let submitting, commands = append after_repeat in
    Alcotest.(check bool) "Ctrl+P submits exactly one new judgment" true
      (match commands with
       | [ Cmd.Http_post { req = Cmd.Post_harness_overrule { notes_hash = hash; modal_submission_id; _ }; _ } ] ->
           hash = notes_hash && modal_submission_id <> id
       | _ -> false);
    let _, repeated = append submitting in
    Alcotest.(check bool) "the pending append cannot be sent again" true (repeated = [])
  in
  let open Wire_verification in
  let label decision = Operator_label { decision; shares_note = true; at = 1710000010. } in
  check_read (response notes_hash (Some "REJECT")) (Some { latest = label Harness_reject; unreadable = 0 });
  check_read (response ~unreadable:2 notes_hash (Some "APPROVE"))
    (Some { latest = label Harness_approve; unreadable = 2 });
  check_read (response (String.make 64 'b') (Some "APPROVE"))
    (Some { latest = Submission_outside_window; unreadable = 0 });
  check_read (response notes_hash None) (Some { latest = No_readable_label; unreadable = 0 });
  check_read (response notes_hash (Some "OTHER")) None;
  check_read `Null None;
  let _, newer = Model.modal_mark_submitting_with_id modal pending in
  let delayed, _ = Update.step ~now:Clock.Mono.zero newer (read (response notes_hash (Some "REJECT"))) in
  Alcotest.(check bool) "a later correction cannot inherit the previous lookup" true
    (delayed.inline_modal = newer.inline_modal);
  let _, late, _ = post newer request (receipt ()) in
  Alcotest.(check bool) "earlier response does not close the new correction" true
    (late.inline_modal = newer.inline_modal)

(* The peer keeps the submitted judgment, then closes the socket before
   answering. Only the separate administrator read is still available. *)
let lost_correction_response () =
  let module Bus = Masc_tui_net.Ui_bus in
  let notes_hash = String.make 64 'a' in
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let current, _ = Nav_forms.open_inline_modal base (Nav.Harness_overrule notes_hash) in
  let modal = Modal_form.modal_update_active_field (fun _ -> "my reason") (Option.get current.inline_modal) in
  let now = Clock.Mono.zero in
  let waiting, submit = Update_nav_submit.submit_inline_modal ~now { current with inline_modal = Some modal } in
  let writes = ref [] in
  let exchange ~meth ~path ~request_body =
    match meth with
    | "POST" ->
        let body = Yojson.Safe.from_string request_body in
        let field key = Yojson.Safe.Util.(body |> member key |> to_string) in
        writes := (field "notes_hash", field "verdict") :: !writes;
        None
    | "GET" when String.equal path Wire_verification.harness_correction_path ->
        let hash, verdict = List.hd !writes in
        let label = `Assoc [ "decision", `String (String.uppercase_ascii verdict);
                             "timestamp", `Float 1700000000.; "sharesSubmittedNote", `Bool false ] in
        let row = `Assoc [ "verdict", `Assoc [ "notesHash", `String hash ]; "latestReadableLabel", label ] in
        Some (200, `Assoc [ "data", `Assoc [ "harnessCorrections", `Assoc
          [ "unreadableRecordCount", `Int 0; "recent", `List [ row ] ] ] ])
    | _ -> Alcotest.fail "unexpected recovery request"
  in
  Test_app_fixture.with_loopback_exchange ~exchange @@ fun clock bus exec ->
  let step model = function
    | [ command ] ->
        Masc_tui_app.Cmd_executor.execute exec command;
        let rec drain () =
          match Bus.drain bus with
          | [] -> Eio.Time.sleep clock 0.001; drain ()
          | [ Bus.Stream_event (Msg.Http_reply _ as message) ]
          | [ Bus.Snapshot (_, (Msg.Http_reply _ as message)) ] -> Update.step ~now model message
          | _ -> Alcotest.fail "one ordered reply was expected"
        in
        drain ()
    | _ -> Alcotest.fail "expected a single request"
  in
  let checking, reads = step waiting submit in
  let _, blocked = Update_nav_submit.submit_inline_modal ~now checking in
  Alcotest.(check bool) "the pending lookup blocks another submit" true (blocked = []);
  let recovered, done_ = step checking reads in
  let md = Option.get recovered.inline_modal in
  Alcotest.(check bool) "one append, an independent label and a draft, still unconfirmed" true
    (done_ = [] && !writes = [ notes_hash, "approve" ] && not md.submitting && md.fields = modal.fields
     && match md.correction_recovery with
        | Some (Model.Reviewed_label { observed = Some { latest; unreadable }; _ }) ->
            unreadable = 0
            && (match latest with
                | Wire_verification.Operator_label current ->
                    current.decision = Wire_verification.Harness_approve && not current.shares_note
                | Submission_outside_window | No_readable_label -> false)
        | Some (Model.Reviewed_label { observed = None; _ } | Model.Checking_label _) | None -> false)

let suites =
  [ "decision_receipts",
    [ Alcotest.test_case "Dropped reply reads the committed judgment without a second POST" `Quick
        lost_correction_response;
      Alcotest.test_case "A correction confirms its target, verdict and sharing choice" `Quick harness_corrections;
      Alcotest.test_case "Goal drops require the intended reason, phase and outbox disposition" `Quick goal_drop;
      Alcotest.test_case "Deferred decisions remain unconfirmed" `Quick deferred_decisions;
      Alcotest.test_case "Ask and Gate replies distinguish resolution from rule and audit" `Quick decisions;
      Alcotest.test_case "Gate and recovery writes distinguish commitment, audit and skipped rows" `Quick gate_writes ] ]
