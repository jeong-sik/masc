open Masc_tui_app
open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

(* Exercise the real POST, its decoder and the ordered update. The fixture
   replies locally and never contacts a Keeper. *)
let with_writes run =
  let responses = ref (`Null : Yojson.Safe.t) in
  let posts = ref [] in
  let exchange ~meth ~path ~request_body =
    posts := (meth, path, Yojson.Safe.from_string request_body) :: !posts;
    Some (200, !responses)
  in
  Test_app_fixture.with_loopback_exchange ~exchange @@ fun clock bus exec ->
  let rec receive () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; receive ()
    | [ Ui_bus.Stream_event (Msg.Http_reply { reply; _ } as message) ] -> reply, message
    | _ -> Alcotest.fail "expected one write reply on the ordered stream"
  in
  let post (m : Model.t) req body =
    responses := body;
    posts := [];
    Cmd_executor.execute exec (Cmd.Http_post { epoch = m.epoch; req });
    let reply, message = Eio.Time.with_timeout_exn clock 5. receive in
    Alcotest.(check bool) "only the submitted write" true
      (match !posts with
       | [ "POST", path, sent ] ->
           String.equal path (Cmd.post_request_path req) && Yojson.Safe.equal sent (Cmd.post_request_body req)
       | _ -> false);
    let after, cmds = Update.step ~now:Clock.Mono.zero m message in
    reply, after, cmds
  in
  run post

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
  List.iter (unknown approve Cmd.Get_gate_pending)
    [ `Null; `Assoc []; response ~target:"other" (); response ~decision:"reject" () ];
  let ask = Cmd.Post_ask_answer { keeper = "alpha"; ask_id = "q";
                                  answers = [ "part-1", Ask_wrote "ok"; "part-2", Ask_skipped ] } in
  let answer ?(recorded = true) ?(count = 2) ?(ask_id = "q") () =
    `Assoc [ "recorded", `Bool recorded; "ask_id", `String ask_id; "answer_count", `Int count;
             "actor", `String "operator"; "open_remaining", `Int 0 ]
  in
  List.iter (unknown ask (Cmd.Get_asks { keeper = None; include_resolved = false }))
    [ `String "queued"; `Assoc [ "ok", `Bool true ]; answer ~count:1 (); answer ~ask_id:"other" ();
      answer ~recorded:false () ];
  let _, answered, _ = post m ask (answer ()) in
  Alcotest.(check bool) "a complete recorded submission enters the activity log" true
    (match recorded answered with
     | [ d ] -> d.kind = Work_store.Decision_ask_answered && d.keeper = Some "alpha"
                && String.equal d.target_id "q" && toast Model.Toast_success answered
     | _ -> false)

let suites =
  [ "decision_receipts",
    [ Alcotest.test_case "Ask and Gate replies distinguish resolution from rule and audit" `Quick decisions ] ]
