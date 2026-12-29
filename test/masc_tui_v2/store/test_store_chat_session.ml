open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let keeper = "alpha"

let operator : Wire_common.auth_whoami =
  { principal = { kind = Rbac.Human; id = "one" };
    role = Rbac.Admin;
    binding = { kind = Rbac.Session; id = "one-session" } }

let colleague : Wire_common.auth_whoami =
  { operator with principal = { kind = Rbac.Human; id = "two" };
                  binding = { kind = Rbac.Session; id = "two-session" } }

let image : Wire_attachment.t =
  { id = "image-1"; attachment_id = "image-1"; sha256 = None;
    url = "/api/v1/attachments/image-1"; mime_type = "image/png";
    kind = Kind_image; bytes = 12; width = None; height = None;
    filename = Some "page.png"; origin = None; retention = None }

let health reply (m : Model.t) =
  fst (Update.step ~now:t1 m (Msg.Server_health_result { epoch = m.epoch; result = Ok reply }))

let identify who (m : Model.t) =
  Update.step ~now:t2 m
    (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_auth_whoami (Ok who) })

let enqueue text drafts =
  let drafts = drafts |> Drafts.set_active_keeper keeper |> Drafts.insert_text text in
  match Drafts.enqueue_submission ~now:t0 ~keeper ~mode:Drafts.Mode_follow_up drafts with
  | Some (drafts, tx) -> drafts, tx.request_id
  | None -> Alcotest.fail "the written message was not ready to send"

let prepared () =
  let m, _ = Model.initial () |> health (sample_health ()) |> identify operator in
  let drafts, refused =
    enqueue "unsent" (Drafts.add_attachment ~keeper image m.drafts)
  in
  let drafts = Drafts.mark_failed_retryable ~now:t1 ~request_id:refused ~reason:"offline" drafts in
  let drafts, waiting = enqueue "unconfirmed" drafts in
  let drafts =
    drafts
    |> Drafts.mark_confirming ~now:t1 ~request_id:waiting
    |> Drafts.insert_text "unfinished"
    |> Drafts.add_attachment ~keeper image
  in
  { m with drafts }, refused, waiting

let asks_about operation_id = Cmd.reads (Cmd.Get_chat_status { keeper; operation_id })

let check_empty (m : Model.t) =
  let draft = Drafts.draft_for ~keeper m.drafts in
  Alcotest.(check string) "no unfinished text" "" draft.text;
  Alcotest.(check int) "no private attachments" 0 (List.length draft.attachments);
  Alcotest.(check int) "no previous transmissions" 0 (List.length m.drafts.pending_txs);
  Alcotest.(check bool) "no previous picture" true (Option.is_none m.image_inspector);
  let viewer = Some (Nav.System_gate Nav.Media_viewer) in
  Alcotest.(check bool) "no way back to the previous picture" false
    (m.nav.overlay = viewer || m.nav.return_overlay = viewer)

let with_viewer (m : Model.t) =
  let images = [ Wire_chat_history.retained_image_of_attachment image ] in
  let m = Image_inspector_model.open_image_inspector
      ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now:t1) ~images m in
  fst (Nav_open.open_overlay m (Nav.System_gate Nav.Media_viewer))

let test_identity_switch () =
  let m, first, waiting = prepared () in
  let kept, _ = identify operator m in
  Alcotest.(check string) "the same person keeps the draft" "unfinished"
    (Drafts.draft_for ~keeper kept.drafts).text;
  let next, _ = identify colleague (with_viewer kept) in
  check_empty next;
  let _, fresh = enqueue "a new message" next.drafts in
  Alcotest.(check bool) "the process never reuses a request number" false
    (String.equal fresh first || String.equal fresh waiting)

let test_identity_after_health () =
  let m, _, waiting = prepared () in
  let retry = health (sample_health ~instance:"another-process" ()) m in
  let resumed, commands = identify operator retry in
  Alcotest.(check bool) "the original sender checks delivery after a restart" true
    (asks_about waiting commands);
  Alcotest.(check int) "the original sender keeps the attachment" 1
    (List.length (Drafts.draft_for ~keeper resumed.drafts).attachments);
  let other, commands = identify colleague retry in
  Alcotest.(check bool) "a new login never asks for the old receipt" false
    (asks_about waiting commands);
  check_empty other;
  let rebound = { operator with binding = { operator.binding with id = "new-binding" } } in
  check_empty (fst (identify rebound retry))

let test_workspace_change () =
  let m, _, waiting = prepared () in
  let former = sample_health () in
  let scope =
    match former.scope with
    | Wire_common.Public_health -> Alcotest.fail "a workspace is required"
    | Wire_common.Full_health ws ->
        Wire_common.Full_health { ws with workspace_sha256 = Some "other-workspace" }
  in
  let next, commands = identify operator (health { former with scope } m) in
  Alcotest.(check bool) "no delivery lookups in a different workspace" false
    (asks_about waiting commands);
  check_empty next

let test_credentials () =
  let m, _, waiting = prepared () in
  let check_swap (signed_out, _) =
    check_empty signed_out;
    let fresh, commands = identify colleague (health (sample_health ()) signed_out) in
    Alcotest.(check bool) "the next token cannot read the old receipt" false
      (asks_about waiting commands);
    check_empty fresh
  in
  check_swap (Update_session.apply_runtime_token_swap ~now:t1 ~token:None m);
  check_swap (Update_session.revert_runtime_token_to_default ~now:t1 m);
  let next_session = Rbac.Signed_out
      { auth_methods = Rbac.default_auth_methods; reason = Rbac.Token_required } in
  check_swap (Update_session.apply_auth_session_transition ~now:t1 ~next_session m)

let test_expired_login_during_upload () =
  let m, _, waiting = prepared () in
  let old = { m with drafts = Drafts.inc_uploading ~keeper m.drafts } in
  let probe = health (sample_health ()) old in
  let refused status =
    let error = Msg.Http_error { status; body = "rejected"; api_error = None } in
    let reply = Msg.Reply_auth_whoami (Error (Msg.startup_probe_error error)) in
    fst (Update.step ~now:t2 probe (Msg.Http_reply { epoch = probe.epoch; reply }))
  in
  let late (m : Model.t) =
    fst (Update.step ~now:t2 m
           (Msg.Attachment_uploaded
              { epoch = old.epoch; target = Cmd.Upload_for_keeper keeper;
                filename = image.filename; result = Ok image }))
  in
  List.iter
    (fun status ->
      let signed_out = refused status in
      check_empty (late signed_out);
      let next, commands = identify colleague (health (sample_health ()) signed_out) in
      Alcotest.(check bool) "no receipt request from the expired login" false
        (asks_about waiting commands);
      check_empty (late next))
    [ 401; 403 ];
  let same, commands = identify operator (health (sample_health ()) (refused 503)) in
  Alcotest.(check bool) "a temporary outage preserves the sender's receipt" true
    (asks_about waiting commands);
  Alcotest.(check string) "a temporary outage preserves the draft" "unfinished"
    (Drafts.draft_for ~keeper same.drafts).text

let test_dictation_switch () =
  let m, _, _ = prepared () in
  let recording = Drafts.voice_start_recording ~now:t0 m.drafts in
  let next, cmds = identify colleague { m with drafts = recording } in
  Alcotest.(check bool) "end the old recording" true
    (List.mem (Cmd.Voice_cmd Cmd.Cancel_ptt) cmds);
  let event m message = fst (Update.step ~now:t2 m (Msg.Voice_event message)) in
  let late = event next (Msg.Voice_transcript "old recording") in
  Alcotest.(check string) "the old recording cannot fill the new composer's draft" ""
    (Drafts.current_draft late.drafts).text;
  let stopped = event late Msg.Voice_idle in
  let fresh = { stopped with drafts = Drafts.voice_start_recording ~now:t2 stopped.drafts } in
  let written = event fresh (Msg.Voice_transcript "new recording") in
  Alcotest.(check string) "new dictation still works" "new recording"
    (Drafts.current_draft written.drafts).text

let test_interrupted_upload () =
  let m, _, _ = prepared () in
  let uploading = { m with drafts = Drafts.inc_uploading ~keeper m.drafts } in
  let restarted, _ = Update.step ~now:t1 uploading (Msg.Server_start_result (Ok ())) in
  let resumed, _ = identify operator (health (sample_health ()) restarted) in
  match Drafts.enqueue_submission ~now:t2 ~keeper ~mode:Drafts.Mode_follow_up resumed.drafts with
  | None -> Alcotest.fail "an upload from the previous connection still prevents sending"
  | Some (_, tx) ->
      Alcotest.(check string) "the same sender can send the saved text" "unfinished" tx.body;
      Alcotest.(check int) "only the completed upload is sent" 1 (List.length tx.attachments)

let test_action_owner () =
  let module Slash = Masc_tui_keymap.Slash in
  let command = match Slash.parse {|/addon act worker-1 {"kind":"increment"}|} with
    | Ok parsed -> parsed | Error _ -> Alcotest.fail "valid Add-on action" in
  let send m = Update.execute_slash ~now:t2 m command in
  let first, _ = Model.initial () |> health (sample_health ()) |> identify operator in
  let posting, requests = send first in
  let request_id, submission_id = match requests with
    | [Cmd.Http_post {req=Cmd.Post_lane_addon_action {request_id;submission_id;_};_}] -> request_id, submission_id
    | _ -> Alcotest.fail "expected an initial action request" in
  let reply = Msg.Reply_lane_addon_action_receipt {instance_id="worker-1";request_id;submission_id;
    operation=`Post;result=Error (Msg.Transport (Health.Other_io "connection lost"))} in
  let lost, _ = Update.step ~now:t2 posting (Msg.Http_reply {epoch=posting.epoch;reply}) in
  let restarted, _ = Update.step ~now:t2 lost (Msg.Server_start_result (Ok ())) in
  let probing = health (sample_health ()) restarted in
  let resumed, _ = identify operator probing in
  let _, commands = send resumed in
  Alcotest.(check bool) "same owner on reconnect checks the original request" true
    (match commands with
     | [Cmd.Http_get {req=Cmd.Get_lane_addon_action_status {request_id=id;_};_}] -> String.equal id request_id
     | _ -> false);
  let different (m, _) =
    Alcotest.(check int) "the previous owner's receipts were cleared" 0
      (List.length m.Model.runtime.addon_pending_actions);
    let _, commands = send m in
    Alcotest.(check bool) "a separate owner gets a separate action" true
      (match commands with
       | [Cmd.Http_post {req=Cmd.Post_lane_addon_action {request_id=id;_};_}] -> not (String.equal id request_id)
       | _ -> false) in
  different (identify colleague probing);
  let health0 = sample_health () in
  let scope = match health0.scope with
    | Wire_common.Public_health -> Alcotest.fail "this test needs a workspace"
    | Wire_common.Full_health ws -> Wire_common.Full_health {ws with workspace_sha256=Some "another-workspace"} in
  different (identify operator (health {health0 with scope} restarted))

let suites =
  [ "chat owner",
    [ Alcotest.test_case "an unresolved Add-on action follows its owner through a reconnect" `Quick test_action_owner;
      Alcotest.test_case "a second administrator" `Quick test_identity_switch;
      Alcotest.test_case "a new identity after a health probe" `Quick test_identity_after_health;
      Alcotest.test_case "a different workspace" `Quick test_workspace_change;
      Alcotest.test_case "changing credentials and signing out" `Quick test_credentials;
      Alcotest.test_case "an upload outlives a refused login" `Quick test_expired_login_during_upload;
      Alcotest.test_case "switching accounts during dictation" `Quick test_dictation_switch;
      Alcotest.test_case "reconnecting during an upload" `Quick test_interrupted_upload ] ]
