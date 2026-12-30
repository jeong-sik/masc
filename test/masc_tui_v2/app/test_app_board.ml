open Masc_tui_core
open Masc_tui_store

let modal_submission_id = 71

let sending kind key =
  let initial = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_ko () in
  let opened, _ = Nav_forms.open_inline_modal initial kind in
  match opened.inline_modal with
  | None -> Alcotest.fail "expected a Board form"
  | Some modal ->
      let fields = List.map (fun (field : Model.modal_form_field) ->
        if String.equal field.key key then { field with value = "draft" } else field) modal.fields in
      let modal = { modal with fields; submitting = true; submission_id = modal_submission_id } in
      { opened with inline_modal = Some modal }

let assert_unsent key level (m : Model.t) commands =
  Alcotest.(check bool) "the user can inspect the original draft and the warning" true
    (match m.inline_modal, m.toast with
     | Some modal, Some toast ->
         not modal.submitting && toast.level = level
         && String.equal (Modal_form.modal_field_value ~key modal) "draft"
         && (if level = Model.Toast_warning then
               modal.error = Some (Say.resolve m.lang toast.message)
             else Option.is_some modal.error)
     | _ -> false);
  Alcotest.(check bool) "no automatic resubmission" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands)

let failed_post () =
  Test_app_writes.with_writes ~status:400 @@ fun send ->
  let m = sending Nav.Board_new_post "body" in
  let req = Cmd.Post_board_create
      { modal_submission_id; title = "Title"; body = "draft"; hearth = None; attachment_ids = [] } in
  let response disposition data =
    `Assoc [ "ok", `Bool false; "result", `Assoc [
      "tool_name", `String "masc_board_post"; "disposition", `String "failed";
      "effect_disposition", `String disposition; "data", data ] ] in
  List.iter (fun (disposition, level) ->
    let _, after, cmds = send m req (response disposition `Null) in
    assert_unsent "body" level after cmds)
    [ "proven_pre_effect", Model.Toast_error; "effect_outcome_unknown", Model.Toast_warning ];
  let _, after, _ = send m req
      (response "proven_post_effect" (`Assoc [ "committed_post_id", `String "stored" ])) in
  Alcotest.(check bool) "a committed post closes the submission with a warning" true
    (Option.is_none after.inline_modal
     && Option.exists (fun (t : Model.toast) -> t.level = Model.Toast_warning) after.toast)

let missing_receipt () =
  Test_app_writes.with_writes @@ fun send ->
  let post_id = "post" and parent_id = None in
  let m = sending (Nav.Board_comment { post_id; parent_id }) "content" in
  let req = Cmd.Post_board_comment { modal_submission_id; post_id; content = "draft"; parent_id } in
  let _, after, cmds = send m req (`Assoc [ "ok", `Bool true ]) in
  assert_unsent "content" Model.Toast_warning after cmds

let suites =
  [ "board_publication",
    [ Alcotest.test_case "400 before, during and after publication" `Quick failed_post
    ; Alcotest.test_case "unreadable comment confirmation" `Quick missing_receipt ] ]
