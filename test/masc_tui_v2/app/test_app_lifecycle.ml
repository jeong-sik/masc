open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_keeper_lifecycle
open Test_app_writes

let keeper = "alpha"
let initial () = Model.initial ~auth_session:Rbac.admin_session ()
let request ?modal_submission_id op =
  Cmd.Post_keeper_lifecycle {
    keeper; op; modal_submission_id; req_seq = 1;
    expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" } }

let submit kind =
  let m, _ = Nav_forms.open_inline_modal (initial ()) kind in
  match m.inline_modal with
  | None -> Alcotest.fail "missing control form"
  | Some modal -> Model.modal_mark_submitting_with_id modal m

let level expected (m : Model.t) =
  match m.toast with Some toast -> toast.level = expected | None -> false

let refresh_only cmds =
  List.exists (function Cmd.Http_get { req = Cmd.Get_keepers_roster; _ } -> true | _ -> false) cmds
  && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)

let controls () =
  with_writes @@ fun post ->
  let modal_submission_id, m = submit (Nav.Keeper_control_confirm { keeper; action = Keeper_act_shutdown }) in
  let shutdown = request ~modal_submission_id Keeper_shutdown in
  let receipt status =
    `Assoc [ "ok", `Bool true; "action", `String "shutdown"; "name", `String keeper
           ; "shutdown_status", `String status; "operation_id", `String "op-4" ]
  in
  List.iter (fun (status, expected) ->
    let reply, after, cmds = post m shutdown (receipt status) in
    Alcotest.(check bool) "a shutdown operation closes its own form with an informational receipt"
      true (Option.is_none after.inline_modal && level Model.Toast_info after && refresh_only cmds
            && match reply with
               | Msg.Reply_keeper_lifecycle { result = Ok status; _ } -> status = expected
               | _ -> false))
    [ "submitted", Shutdown_submitted "op-4"; "already_pending", Shutdown_pending "op-4" ];
  let _, unchanged, _ = post m (request ~modal_submission_id Keeper_reset)
      (`Assoc [ "ok", `Bool true; "action", `String "reset"; "name", `String keeper ]) in
  Alcotest.(check bool) "same keeper and number do not settle a different operation" true
    (match unchanged.inline_modal with Some modal -> modal.submitting | None -> false);
  List.iter (fun malformed ->
    let _, after, cmds = post m shutdown malformed in
    Alcotest.(check bool) "a malformed receipt keeps the confirmation and never replays" true
      (level Model.Toast_warning after && refresh_only cmds
       && match after.inline_modal with
          | Some modal -> not modal.submitting && Option.is_some modal.error
          | None -> false))
    [ `Null; `Assoc ["ok", `Bool true]; receipt "completed" ];
  let modal_submission_id, clearing = submit (Nav.Keeper_clear_form keeper) in
  let clear = request ~modal_submission_id
      (Keeper_clear { reason = "reset history"; preserve_system_prompt = true }) in
  let payload = Cmd.post_request_body clear in
  Alcotest.(check bool) "clear retains its own endpoint and options" true
    (String.equal (Cmd.post_request_path clear) "/api/v1/keepers/alpha/clear"
     && Yojson.Safe.Util.member "preserve_system_prompt" payload = `Bool true
     && Yojson.Safe.Util.member "reason" payload = `String "reset history");
  let _, cleared, cmds = post clearing clear
      (`Assoc [ "ok", `Bool true; "action", `String "clear"; "name", `String keeper
              ; "detail", `Assoc [
                  "name", `String keeper; "reason", `String "reset history";
                  "official_client_session_cleared", `Bool true;
                  "preserve_system_prompt", `Bool true; "checkpoint_found", `Bool false;
                  "cleared_message_count", `Int 0; "writers_kept", `List [] ] ]) in
  Alcotest.(check bool) "a confirmed clear settles the conversation form" true
    (Option.is_none cleared.inline_modal && level Model.Toast_success cleared && refresh_only cmds)

let clear_failure status () =
  let modal_submission_id, m = submit (Nav.Keeper_clear_form keeper) in
  let clear = request ~modal_submission_id
      (Keeper_clear { reason = "reset history"; preserve_system_prompt = true }) in
  let failure disposition detail =
    `Assoc [ "ok", `Bool false; "action", `String "clear"; "name", `String keeper;
             "effect_disposition", `String disposition; "error", `String "clear failed";
             "detail", `Assoc detail ]
  in
  let detail = [ "name", `String keeper; "official_client_session_cleared", `Bool true ] in
  with_writes ~status @@ fun post ->
  let unconfirmed body =
    let _, after, cmds = post m clear body in
    Alcotest.(check bool) "unknown effects trigger a read without reissuing a clear" true
      (level Model.Toast_warning after && Option.is_none after.inline_modal
       && refresh_only cmds && Cmd.reads Cmd.Get_keeper_turns cmds)
  in
  unconfirmed (`Assoc [ "ok", `Bool false; "error", `String "ambiguous legacy response" ]);
  unconfirmed (failure "effect_outcome_unknown" [ "name", `String "other" ]);
  if Int.equal status 400 then (
    let _, after, cmds = post m clear
      (failure "proven_pre_effect" [ "name", `String keeper ]) in
    Alcotest.(check bool) "only a proven refusal returns to the editor" true
      (level Model.Toast_error after && Option.is_some after.inline_modal && refresh_only cmds))
  else
    List.iter (fun (disposition, extra, expected) ->
      let reply, after, cmds = post m clear (failure disposition (extra @ detail)) in
      if expected = Clear_session_record_unreadable then (
        let message = match after.toast with
          | Some toast -> Say.resolve after.lang toast.message
          | None -> Alcotest.fail "no recovery guidance" in
        Alcotest.(check bool) "restore backup before clearing again" true
          (List.exists (fun needle -> Test_app_fixture.contains_substring ~needle message)
             [ "백업"; "backup" ]));
      Alcotest.(check bool) "partial clear closes the owned confirmation and rereads context" true
        (level Model.Toast_warning after && Option.is_none after.inline_modal
         && refresh_only cmds && Cmd.reads Cmd.Get_keeper_turns cmds
         && match reply with
            | Msg.Reply_keeper_lifecycle { result = Ok got; _ } -> got = expected
            | _ -> false))
      [ "effect_outcome_unknown", [], Clear_history_unconfirmed;
        "proven_post_effect", [], Clear_followup_failed;
        "proven_post_effect", ["recovery", `String "check_paused_state"], Clear_pause_not_saved;
        "proven_post_effect", ["recovery", `String "restore_session_record"], Clear_session_record_unreadable ]

let accepted () =
  with_writes ~status:202 @@ fun post ->
  let operator_operation_id, pending = Resume_ops.get_or_create_resume_op_id ~keeper (initial ()) in
  let req = request (Keeper_resume { operator_operation_id }) in
  let payload = Cmd.post_request_body req in
  Alcotest.(check bool) "wire request sends the pinned operation" true
    (String.equal (Cmd.post_request_path req) "/api/v1/keepers/alpha/directive"
     && Yojson.Safe.Util.member "operator_operation_id" payload = `String operator_operation_id);
  let partial id =
    `Assoc [ "ok", `Bool false; "action", `String "resume"; "name", `String keeper
           ; "committed", `Bool true; "commit_status", `String "committed"
           ; "projection", `String "committed_followup_failed"; "error", `String "lane offline"
           ; "operation", `String "resume_owner"
           ; "receipt", `Assoc [ "operation", `String "resume_owner"; "keeper_name", `String keeper
                               ; "operator_operation_id", `String id; "expected_trace_id", `String "tr"
                               ; "requested_at", `Float 5. ] ]
  in
  let _, stale, cmds = post pending req (partial "unrelated") in
  Alcotest.(check bool) "a 202 for another operation leaves the retry id pinned" true
    (level Model.Toast_warning stale && refresh_only cmds
     && Resume_ops.resume_op_id_for ~keeper stale = Some operator_operation_id);
  let _, accepted, cmds = post pending req (partial operator_operation_id) in
  Alcotest.(check bool) "a committed 202 retires the id and warns without posting boot" true
    (level Model.Toast_warning accepted && refresh_only cmds
     && Option.is_none (Resume_ops.resume_op_id_for ~keeper accepted)
     && Incidents.count accepted.incidents = Incidents.count pending.incidents + 1)

let up_failure () =
  with_writes ~status:400 @@ fun post ->
  let refusal fields =
    `Assoc (["ok", `Bool false; "action", `String "up"; "name", `String keeper
            ; "error", `String "runtime refused"] @ fields)
  in
  let config applied =
    ["keeper_config_write", `Assoc [
         "applied", `Bool applied; "warnings", `List [];
         "revision", `Assoc [
             "manifest", `Assoc ["state", `String "missing"];
             "runtime_assignment", `Assoc ["state", `String "runtime_config_missing"]]]]
  in
  List.iter (fun (fields, expected) ->
      let _, after, cmds = post (initial ()) (request Keeper_up) (refusal fields) in
      Alcotest.(check bool) "a 400 after writing settings never looks like a clean rejection" true
        (level expected after && refresh_only cmds))
    [ config true, Model.Toast_warning; config false, Model.Toast_error; [], Model.Toast_warning ]

let interrupt () =
  with_writes @@ fun post ->
  let token = "840dae07-38d8-4abf-bf4c-36b3cd0cbd92" in
  let target = `Turn_token token in
  let before = initial () in
  let waiting, _ = Update_action_steps.request_keeper_interrupt
      ~now:Clock.Mono.zero ~keeper ~target before in
  let req = Cmd.Post_keeper_turn_interrupt { keeper; target; expected_control_token = None } in
  let answer ~who ~id result =
    `Assoc (["actor", `String "operator"; "keeper_name", `String who; "interrupt_token", `String id;
            "chat_control_token", `String "observed"] @ result) in
  let signal = ["signalled", `Bool true] in
  let pending m = Fleet_turn_interrupts.is_turn_interrupting ~keeper ~interrupt_token:token m.Model.fleet in
  let reread commands =
    Cmd.reads Cmd.Get_keeper_turns commands && Cmd.reads (Cmd.recent_chat_history ~keeper) commands
    && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands)
  in
  let _, after, commands = post waiting req (answer ~who:keeper ~id:token signal) in
  Alcotest.(check bool) "the signal waits for turn state without adopting the POST's token" true
    (level Model.Toast_info after && pending after && reread commands
     && Fleet_turns.chat_control_token_for ~keeper after.fleet = None);
  List.iter (fun response ->
    let reply, after, commands = post waiting req response in
    Alcotest.(check bool) "the wrong target or contradictory result is unconfirmed and never reposted" true
      (level Model.Toast_warning after && not (pending after) && reread commands
       && match reply with Msg.Reply_turn_interrupt { result = Error _; _ } -> true | _ -> false))
    [ answer ~who:"other" ~id:token signal; answer ~who:keeper ~id:"other" signal;
      answer ~who:keeper ~id:token (("paused", `Bool true) :: signal);
      answer ~who:keeper ~id:token [ "signalled", `Bool false; "paused", `Bool true;
                                   "reason", `String "paused_pending_admission" ] ];
  let _, after, commands = post waiting req (answer ~who:keeper ~id:token [
      "signalled", `Bool false; "reason", `String "observed_turn_changed" ]) in
  Alcotest.(check bool) "a changed turn releases the old marker and rereads" true
    (level Model.Toast_warning after && not (pending after) && reread commands)

let suites =
  [ "keeper_lifecycle",
    [ Alcotest.test_case "turn interruption binds the Keeper and the exact target" `Quick interrupt
    ; Alcotest.test_case "shutdown and clear own their forms" `Quick controls
    ; Alcotest.test_case "clear before effects and legacy 400" `Quick (clear_failure 400)
    ; Alcotest.test_case "partial clear reconciles without replay" `Quick (clear_failure 500)
    ; Alcotest.test_case "202 reconciles the original resume" `Quick accepted
    ; Alcotest.test_case "up refuses before or after writing" `Quick up_failure ] ]
