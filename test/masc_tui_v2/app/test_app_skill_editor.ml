open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_app

let now = Clock.Mono.zero
let reference = "daily-check"
let draft = "---\nname: daily-check\ndescription: Morning\n---\n\n  Check tasks first.\n"
let archive = ".masc/skill-history/before.md"

let document revision =
  `Assoc [ "identity", `Assoc [ "source_id", `String "workspace";
                              "package_id", `String reference; "name", `String reference ];
           "content_revision", `String revision ]

let submit () =
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let loaded : Wire_skills.skill_editor_loaded =
    { reference; reference_json = document "before"; snapshot_revision = "catalog-1";
      source_text = "before editing"; access = Skill_read_write }
  in
  let runtime =
    Runtime_skills_store.apply_skill_editor_loaded ~observed_at:now ~reference loaded initial.runtime
  in
  let opened, _ =
    Nav_forms.open_inline_modal { initial with runtime } (Nav.Skill_edit_form { reference })
  in
  let modal = match opened.inline_modal with
    | None -> Alcotest.fail "missing Skill editor"
    | Some modal -> Modal_form.modal_update_active_field (fun _ -> draft) modal
  in
  let pending, commands =
    Update_nav_submit.submit_inline_modal ~now { opened with inline_modal = Some modal }
  in
  match commands with
  | [ (Cmd.Http_post { req = Post_skill_editor_save _; _ } as save) ] -> pending, save
  | _ -> Alcotest.fail "the editor did not send a single save"

type answer = Published | Replacement_failed | Reply_lost

let exercise answer () =
  let attempts = ref [] in
  let previous =
    [ "previous_content_revision", `String "before"; "previous_body_root", `String "workspace";
      "previous_body_path", `String archive ]
  in
  let exchange ~meth ~path ~request_body =
    let body = Yojson.Safe.from_string request_body in
    attempts := (meth, path, body) :: !attempts;
    match answer with
    | Published ->
        Some (200, `Assoc ([ "status", `String "saved_and_published";
                             "snapshot_revision", `String "catalog-2";
                             "preview", `Assoc [ "reference", document "after" ] ] @ previous))
    | Replacement_failed ->
        Some (500, `Assoc ([ "ok", `Bool false; "code", `String "write_failed";
                             "error", `String "replacement failed" ] @ previous))
    | Reply_lost -> None
  in
  Test_app_fixture.with_loopback_exchange ~exchange @@ fun clock bus exec ->
  let pending, save = submit () in
  Cmd_executor.execute exec save;
  let rec receive () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; receive ()
    | [ Ui_bus.Stream_event
          (Msg.Http_reply { reply = Reply_skill_editor_outcome { result; _ }; _ } as message) ] ->
        result, message
    | _ -> Alcotest.fail "expected the Skill write reply on the ordered stream"
  in
  let result, message = receive () in
  let after, commands = Update.step ~now pending message in
  Alcotest.(check bool) "one POST with the opened revision and the untrimmed edit" true
    (match !attempts with
     | [ "POST", "/api/v1/skills/editor/save", body ] ->
         Yojson.Safe.equal body
           (`Assoc [ "reference", document "before"; "source_text", `String draft ])
     | _ -> false);
  let retained () =
    Alcotest.(check bool) "keep an editable draft and report the failure" true
      (match after.inline_modal with
       | Some modal ->
           not modal.submitting && Option.is_some modal.error
           && String.equal draft (Modal_form.modal_field_raw_value ~key:"source_text" modal)
       | None -> false)
  in
  match answer with
  | Published ->
      Alcotest.(check bool) "the confirmed replacement closes the editor and keeps its archive" true
        (Option.is_none after.inline_modal && Cmd.reads Get_skills commands &&
         match after.runtime.last_skill_write with
         | Some { status = Skill_saved_published { history; written_revision }; _ } ->
             String.equal history.path archive && String.equal written_revision "after"
         | _ -> false)
  | Replacement_failed ->
      retained ();
      Alcotest.(check bool) "only the archive is confirmed after the failed write" true
        (Cmd.reads Get_skills commands && Observed.is_stale after.runtime.skill_editor_loaded &&
         match after.runtime.last_skill_write with
         | Some { status = Skill_save_unconfirmed history; _ } -> String.equal history.path archive
         | _ -> false)
  | Reply_lost ->
      retained ();
      Alcotest.(check bool) "disconnect cannot confirm a replacement or an archive" true
        (Option.is_none after.runtime.last_skill_write && not (Cmd.reads Get_skills commands) &&
         match result with Error (Msg.Transport _) -> true | _ -> false)

let suites =
  [ "Skill editor HTTP",
    [ Alcotest.test_case "published replacement" `Quick (exercise Published);
      Alcotest.test_case "HTTP 500 with a confirmed archive" `Quick (exercise Replacement_failed);
      Alcotest.test_case "connection lost after the server reads the edit" `Quick (exercise Reply_lost) ] ]
