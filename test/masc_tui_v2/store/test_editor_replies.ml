open Alcotest
open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let now = Clock.Mono.zero
let initial () = Model.initial ~cols:120 ~rows:40 ~auth_session:Rbac.admin_session ()
let error = Msg.Decode_error "write failed"

let receive (m : Model.t) reply =
  Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })

let check_preserved (m : Model.t) reply =
  let next, _ = receive m reply in
  check bool "a different submission owns this draft" true
    (m.inline_modal = next.inline_modal && Option.equal Nav.equal_overlay m.nav.overlay next.nav.overlay)

let check_failure (m : Model.t) reply =
  let next, _ = receive m reply in
  match next.inline_modal, m.inline_modal with
  | Some after, Some before ->
      check bool "the failed edit can be retried" true
        (not after.submitting && Option.is_some after.error && after.fields = before.fields)
  | Some _, None | None, _ -> fail "lost the failed edit"

let check_success (m : Model.t) reply =
  let next, _ = receive m reply in
  check bool "the submitted edit closes" true
    (Option.is_none next.inline_modal && Option.is_none next.nav.overlay)

let submit m kind =
  let opened, _ = Update_nav.open_inline_modal m kind in
  let modal =
    match opened.inline_modal with
    | None -> fail "editor did not open"
    | Some modal -> Model.modal_update_active_field (fun _ -> "42") modal
  in
  let pending, cmds =
    Update_nav_submit.submit_inline_modal ~now { opened with inline_modal = Some modal }
  in
  match pending.inline_modal, Cmd.flatten cmds with
  | Some modal, [Cmd.Http_post { req; _ }] when modal.submitting ->
      (match req with
       | Cmd.Post_prompt_override { modal_submission_id = Some id; _ }
       | Cmd.Post_runtime_param_set { modal_submission_id = Some id; _ } ->
           check int "command carries this submission" modal.submission_id id;
           pending, id
       | _ -> fail "missing editor submission")
  | _ -> fail "no pending write"

let check_reopened kind reply () =
  let first, old_id = submit (initial ()) (kind "alpha") in
  let closed, _ =
    Update.execute_action ~now first Masc_tui_keymap.Keymap.Pop_back_or_close
  in
  let reopened, current_id = submit closed (kind "alpha") in
  List.iter (fun result ->
    check_preserved reopened (reply (Some old_id) "alpha" result);
    check_preserved reopened (reply (Some current_id) "beta" result);
    check_preserved reopened (reply None "alpha" result))
    [ Ok (); Error error ];
  check_failure reopened (reply (Some current_id) "alpha" (Error error));
  check_success reopened (reply (Some current_id) "alpha" (Ok ()))

let check_skill action kind () =
  let m = initial () in
  let opened, _ = Update_nav.open_inline_modal m kind in
  let form = match opened.inline_modal with
    | Some form -> form
    | None -> fail "skill form did not open"
  in
  let old_id, first = Model.modal_mark_submitting_with_id form opened in
  let id, current = Model.modal_mark_submitting_with_id form first in
  let outcome : Wire_runtime.skill_editor_outcome =
    { status = "saved"; snapshot_revision = None; reason = None;
      recovery_id = None; audit_status = None; preview = None }
  in
  let reply modal_submission_id reference result =
    Msg.Reply_skill_editor_outcome { modal_submission_id; action; reference; result }
  in
  List.iter (fun result ->
    check_preserved current (reply old_id "alpha" result);
    match action with
    | `Save | `Delete -> check_preserved current (reply id "beta" result)
    | `Create -> ())
    [ Ok outcome; Error error ];
  check_failure current (reply id "alpha" (Error error));
  check_success current (reply id "alpha" (Ok outcome))

let test_unrelated_skill_write () =
  let m = initial () in
  let loaded : Wire_runtime.skill_editor_loaded =
    { reference = "beta"; reference_json = `Assoc []; snapshot_revision = "r2";
      source_text = "draft"; access = Wire_runtime.Skill_read_write }
  in
  let preview : Wire_runtime.skill_editor_preview =
    { reference = Some "beta"; kind = None; activation_tool = None; execution = None;
      body_bytes = None; diagnostics = [] }
  in
  let runtime =
    m.runtime
    |> Runtime_store.apply_skill_editor_loaded ~observed_at:now ~reference:"beta" loaded
    |> Runtime_store.apply_skill_editor_preview ~observed_at:now preview
  in
  let submitted = m.modal_submission_seq in
  let reply =
    Msg.Reply_skill_editor_outcome
      { modal_submission_id = submitted; action = `Delete; reference = "alpha";
        result = Ok { status = "deleted"; snapshot_revision = None; reason = None;
                      recovery_id = None; audit_status = None; preview = None } }
  in
  let next, cmds = receive { m with runtime } reply in
  check bool "deleting alpha leaves beta loaded" true
    (next.runtime.skill_editor_loaded = runtime.skill_editor_loaded);
  check bool "deleting alpha keeps the beta preview" true
    (next.runtime.skill_editor_preview = runtime.skill_editor_preview);
  check bool "a completed write still refreshes the catalog" true
    (List.exists (function
       | Cmd.Http_get { epoch; req = Cmd.Get_skills } -> Epoch.equal epoch m.epoch
       | _ -> false) (Cmd.flatten cmds))

let () =
  run "editor replies" [ "submission", [
    test_case "prompt" `Quick
      (check_reopened (fun key -> Nav.Prompt_override_form { key })
        (fun modal_submission_id key result ->
          Msg.Reply_prompt_override { modal_submission_id; key; cleared = false; result }));
    test_case "runtime parameter" `Quick
      (check_reopened (fun param_key -> Nav.Runtime_param_set_form { param_key })
        (fun modal_submission_id param_key result ->
          Msg.Reply_runtime_param_mutation { modal_submission_id; param_key; cleared = false; result }));
    test_case "unrelated skill write" `Quick test_unrelated_skill_write;
    test_case "skill create" `Quick (check_skill `Create Nav.Skill_create_form);
    test_case "skill save" `Quick (check_skill `Save (Nav.Skill_edit_form { reference = "alpha" }));
    test_case "skill delete" `Quick (check_skill `Delete (Nav.Skill_delete_confirm { reference = "alpha" }));
  ]]
