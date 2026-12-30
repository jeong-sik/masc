open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Test_app_writes

let draft () =
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let m = { m with nav = { m.nav with workspace = Nav.Work };
                   work = Work_store.set_tab Nav.Work_schedules m.work } in
  let m, _ = Nav_forms.open_inline_modal m Nav.Schedule_form in
  match m.inline_modal with
  | Some ({ schedule_draft_id = Some id; _ } as modal) ->
      let number, waiting = Model.modal_mark_submitting_with_id modal m in
      id, number, waiting
  | Some _ | None -> Alcotest.fail "the schedule form needs an id before sending"

let post_for schedule_id modal_submission_id first_run repeat =
  match Wire_schedules.make_schedule_create ~schedule_id ~keeper_name:"alpha"
          ~message:" Check the queue " ~first_run ~repeat with
  | Ok request -> Cmd.Post_schedule_create { request; modal_submission_id }
  | Error reason -> Alcotest.fail (Say.resolve Say.Lang_en reason)

let answer ~schedule_id ~rule ~due =
  let body = `Assoc [ "keeper_name", `String "alpha"; "message", `String "Check the queue" ] in
  `Assoc [
    "ok", `Bool true;
    "data", `Assoc [
      "schedule_id", `String schedule_id; "schedule_instance_id", `String "version-1";
      "status", `String "scheduled"; "cancellation", `Null;
      "created_at", `Float 1000.5; "edited_at", `Null; "prior_instance_ids", `List [];
      "payload", `Assoc [ "kind", `String "masc.keeper_wake"; "body", body ];
      "requested_at", `Float 1000.125; "due_at", `Float due; "next_due_at", `Float due;
      "recurrence", rule ] ]

let rec replace path value json =
  match path, json with
  | [], _ -> value
  | key :: rest, `Assoc fields ->
      let current = List.assoc key fields in
      `Assoc ((key, replace rest value current) :: List.remove_assoc key fields)
  | _ :: _, _ -> Alcotest.fail "missing test field"

let reports level (m : Model.t) =
  match m.toast with Some toast -> toast.level = level | None -> false

let refreshes commands =
  List.exists (function Cmd.Http_get { req = Cmd.Get_schedule_page _; _ } -> true | _ -> false) commands
  && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands)

let create () =
  with_writes ~status:201 @@ fun post ->
  let schedule_id, id, m = draft () in
  let req = post_for schedule_id id (After_seconds 60) (Interval { interval_sec = 900 }) in
  let rule = `Assoc [ "kind", `String "interval"; "interval_sec", `Int 900 ] in
  let saved = answer ~schedule_id ~rule ~due:1060.125 in
  let data path value = replace ("data" :: path) value saved in
  List.iter (fun response ->
    let _, after, commands = post m req response in
    Alcotest.(check bool) "unconfirmed creation keeps the draft and rereads without resending" true
      (reports Model.Toast_warning after && refreshes commands
       && match after.inline_modal with
          | Some modal ->
              not modal.submitting && Option.is_some modal.error
              && modal.schedule_draft_id = Some schedule_id
          | None -> false))
    [ `Assoc [ "ok", `Bool true ];
      `Assoc [ "ok", `Bool false; "data", Yojson.Safe.Util.member "data" saved ];
      data ["schedule_id"] (`String "other"); data ["schedule_instance_id"] (`String " ");
      data ["status"] (`String "cancelled"); data ["prior_instance_ids"] (`List [`String "old"]);
      data ["edited_at"] (`Int 1001); data ["cancellation"] (`Assoc []);
      data ["payload"; "kind"] (`String "masc.lane_act");
      data ["payload"; "body"; "keeper_name"] (`String "beta");
      data ["payload"; "body"; "message"] (`String "Different message");
      data ["recurrence"; "interval_sec"] (`Int 901); data ["next_due_at"] (`Float 1061.125);
      answer ~schedule_id ~rule ~due:1061.125 ];
  let _, after, commands = post m req saved in
  Alcotest.(check bool) "confirmed registration closes its own form and rereads" true
    (reports Model.Toast_success after && after.inline_modal = None && refreshes commands);
  let other, _, next = draft () in
  let _, after, _ = post next req saved in
  Alcotest.(check bool) "a different form with the same submission number stays open" true
    (not (String.equal other schedule_id) && after.inline_modal = next.inline_modal);
  let _, after, _ = post m (post_for schedule_id (id + 1) (After_seconds 60)
      (Interval { interval_sec = 900 })) saved in
  Alcotest.(check bool) "another submission of this draft stays open" true
    (after.inline_modal = m.inline_modal);
  let timezone = "Missing/Zone" in
  let daily = Wire_schedules.Daily { hour = 9; minute = 0; second = 0; timezone } in
  let rule = `Assoc [ "kind", `String "daily"; "hour", `Int 9; "minute", `Int 0;
                      "second", `Int 0; "timezone", `String timezone ] in
  let _, after, _ = post m (post_for schedule_id id Next_occurrence daily)
      (answer ~schedule_id ~rule ~due:32400.) in
  Alcotest.(check bool) "a server-only zone warns without inviting a duplicate creation" true
    (reports Model.Toast_warning after && after.inline_modal = None)

let clocks () =
  let id, number, waiting = draft () in
  let post_at timezone =
    let rule = `Assoc [ "kind", `String "daily"; "hour", `Int 9; "minute", `Int 0;
                        "second", `Int 0; "timezone", `String timezone ] in
    let req = post_for id number Next_occurrence
        (Daily { hour = 9; minute = 0; second = 0; timezone }) in
    req, answer ~schedule_id:id ~rule ~due:36000.
  in
  let regional, saved = post_at "America/New_York" in
  with_writes ~status:201 (fun post ->
    let _, result, _ = post waiting regional saved in
    Alcotest.(check bool) "server and client regional clocks can differ. Show a warning" true
      (reports Model.Toast_warning result && result.inline_modal = None);
    let fixed, different = post_at "UTC" in
    let _, result, _ = post waiting fixed different in
    Alcotest.(check bool) "a fixed clock disagreement cannot confirm the request" true
      (reports Model.Toast_warning result && Option.is_some result.inline_modal));
  with_writes ~status:400 (fun post ->
    let existing = Yojson.Safe.Util.member "data" saved in
    let response = `Assoc [ "ok", `Bool false; "data", `Assoc [
      "status", `String "error"; "error_kind", `String "schedule_already_exists";
      "existing_instance_id", `String "version-1"; "schedule_id", `String id; "existing", existing ]] in
    let _, result, _ = post waiting regional response in
    Alcotest.(check bool) "a duplicate cannot prove a draft with a different first day" true
      (reports Model.Toast_warning result && Option.is_some result.inline_modal))

let recover () =
  let schedule_id, id, m = draft () in
  let make number delay = post_for schedule_id number (After_seconds delay) One_shot in
  let original = answer ~schedule_id ~rule:(`Assoc ["kind", `String "one_shot"]) ~due:1060.125 in
  let unresolved = with_writes ~status:201 @@ fun post ->
    let _, after, _ = post m (make id 60) `Null in
    after
  in
  let next, waiting = match unresolved.inline_modal with
    | Some modal when not modal.submitting && modal.schedule_draft_id = Some schedule_id ->
        Model.modal_mark_submitting_with_id modal unresolved
    | Some _ | None -> Alcotest.fail "lost reply lost the schedule draft" in
  with_writes ~status:400 @@ fun post ->
  let conflict fields = `Assoc [
    "ok", `Bool false;
    "data", `Assoc (["status", `String "error"; "error_kind", `String "schedule_already_exists";
                     "schedule_id", `String schedule_id] @ fields) ] in
  let duplicate = conflict [ "existing_instance_id", `String "version-1";
                             "existing", Yojson.Safe.Util.member "data" original ] in
  let _, found, reads = post waiting (make next 60) duplicate in
  Alcotest.(check bool) "a confirmed earlier registration closes without announcing a new creation" true
    (found.inline_modal = None && reports Model.Toast_info found && refreshes reads);
  List.iter (fun (delay, response, expected) ->
    let reply, after, commands = post waiting (make next delay) response in
    Alcotest.(check bool) "editing an existing draft or losing access cannot confirm its contents" true
      (reports Model.Toast_warning after && refreshes commands
       && match after.inline_modal, reply with
          | Some modal, Msg.Reply_schedule_create { result = Ok outcome; _ } ->
              not modal.submitting && Option.is_some modal.error
              && modal.schedule_draft_id = Some schedule_id && outcome = expected
          | _ -> false))
    [ 61, duplicate, Wire_schedules.Review_existing;
      60, conflict [ "existing_instance_id", `String "version-1" ], Review_existing;
      60, conflict [], Id_reserved ]

let refused () =
  with_writes ~status:409 @@ fun post ->
  let schedule_id, id, m = draft () in
  let req = post_for schedule_id id (After_seconds 60) One_shot in
  let _, after, commands = post m req (`Assoc [ "ok", `Bool false; "message", `String "duplicate" ]) in
  Alcotest.(check bool) "an untyped refusal cannot confirm the registration" true
    (reports Model.Toast_error after && refreshes commands &&
     match after.inline_modal with
     | Some modal -> not modal.submitting && modal.schedule_draft_id = Some schedule_id
     | None -> false)

let suites =
  [ "schedule_receipts",
    [ Alcotest.test_case "only the saved draft, recipient and first run confirm a schedule" `Quick create;
      Alcotest.test_case "regional clocks and a new first day on retry" `Quick clocks;
      Alcotest.test_case "recover only the earlier draft after losing the response" `Quick recover;
      Alcotest.test_case "an untyped error stays refused" `Quick refused ] ]
