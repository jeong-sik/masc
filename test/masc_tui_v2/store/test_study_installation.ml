open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_study_fixture

let package = "operator-quiz"

let create carried =
  let base = session Nav.Runtime in
  let manifest_path = "/addons/quiz/lane.toml" in
  let title = "Quiz" and revision = "0.8.0" in
  let catalog : Wire_lane_addon_packages.addon_package_catalog = {
    root = "/addons";
    entries = [Catalog_package { id = package; manifest_path; title; revision; carried;
                                  description = None; ui_category = None }];
  } in
  let preview : Wire_lane_addon_packages.addon_package_preview = {
    id = package; manifest_path; title; revision; ui_category = None;
    execution = Host_process; execution_revision = String.make 64 'a';
    command = []; directory = None; impact = { items = []; complete = true };
  } in
  let runtime = Runtime_state.set_tab Nav.Runtime_addons_browser base.runtime
    |> Runtime_addons_store.set_view Catalog
    |> Runtime_addons_store.apply_addon_package_catalog ~observed_at:now catalog
    |> Runtime_addons_store.apply_addon_package_preview ~observed_at:now ~manifest_path preview in
  let opened, cmds = key { base with runtime; lang = Say.Lang_ko;
    nav = { base.nav with sidebar_focused = false; pane_index = 0 } } (Keymap.Input.Char "e") in
  Alcotest.(check bool) "opening does not save" false (posted cmds);
  opened

let modal (m : Model.t) =
  match m.inline_modal with Some draft -> draft | None -> Alcotest.fail "no declaration form"

let focus field m =
  let rec next remaining current =
    let draft = modal current in
    match List.nth_opt draft.fields draft.active_field with
    | Some input when String.equal input.key field -> current
    | Some _ when remaining > 0 ->
        let moved, commands = key current Keymap.Input.Tab in
        Alcotest.(check bool) "Tab never submits a declaration" false (posted commands);
        next (remaining - 1) moved
    | Some _ | None -> Alcotest.failf "unreachable input %s" field
  in
  next (List.length (modal m).fields) m

let change field value m =
  let focused = focus field m in
  { focused with inline_modal =
      Some (Modal_form.modal_update_active_field (Fun.const value) (modal focused)) }

let toggle field m = fst (key (focus field m) Keymap.Input.Right)

let saved m =
  let _, commands = Update_nav_submit.submit_inline_modal ~now m in
  match commands with
  | [ Cmd.Http_post { req = Post_lane_addon_declaration_save
          { mode = `Create; source_text; _ }; _ } ] ->
      (match Otoml.Parser.from_string_result source_text with
       | Ok doc -> doc
       | Error reason -> Alcotest.fail reason)
  | _ -> Alcotest.fail "expected one declaration save and no other commands"

let test_register () =
  let draft = create (Some { name = package;
      registration = Some {run_id = "lessons"; arguments = ["--option"; "a b"]} }) in
  let refuses m =
    let refused, commands = Update_nav_submit.submit_inline_modal ~now m in
    Alcotest.(check bool) "no post and the draft is still editable" true
      (commands = [] && Option.is_some (modal refused).error && not (modal refused).submitting)
  in
  refuses draft;
  refuses (change "study_wiki" "maybe" draft);
  let armed = draft |> toggle "study_wiki" |> toggle "study_board"
    |> toggle "study_artifacts" |> toggle "study_board"
    |> toggle "study_world_memory" |> change "study_timezone" "Asia/Seoul" in
  refuses (change "source_text" {|package = "other"|} armed);
  let identity : Wire_common.auth_whoami =
    { principal = {kind = Human; id = "next-operator"}; role = Admin;
      binding = {kind = Session; id = "next-session"} } in
  let switched, commands = receive armed (Msg.Reply_auth_whoami (Ok identity)) in
  let _, submit_after_switch = Update_nav_submit.submit_inline_modal ~now switched in
  Alcotest.(check bool) "the next operator cannot submit the previous operator's grants" true
    (Option.is_none switched.nav.overlay && Option.is_none switched.inline_modal
     && not (posted commands) && submit_after_switch = []);
  let _, forbidden = Update_nav_submit.submit_inline_modal ~now
      {armed with auth_session = Rbac.worker_session} in
  Alcotest.(check bool) "demotion cancels the grant" false (posted forbidden);
  let invalid = change "study_timezone" "Seoul" armed in
  let sending, posts = Update_nav_submit.submit_inline_modal ~now invalid in
  let file_name, submission_id = match posts with
    | [ Cmd.Http_post { req = Post_lane_addon_declaration_save { file_name; submission_id; _ }; _ } ] -> file_name, submission_id
    | _ -> Alcotest.fail "expected one registration request" in
  let rejected, commands = receive sending (Msg.Reply_lane_addon_declaration_saved {
      file_name; submission_id; result = Error (Msg.Http_error { status = 400; body = "Unknown zone"; api_error = None }) }) in
  Alcotest.(check bool) "a bad time zone leaves the selections editable without another save" true
    (Option.is_some (modal rejected).error && not (modal rejected).submitting && not (posted commands));
  let doc = saved (change "study_timezone" "Asia/Seoul" rejected) in
  let get path = Otoml.find_opt doc Fun.id path in
  Alcotest.(check bool) "keep the server's address, arguments and the operator's choices" true
    (get ["package"] = Some (Otoml.TomlString package)
     && get ["run_id"] = Some (Otoml.TomlString "lessons")
     && get ["arguments"] = Some (Otoml.TomlArray [TomlString "--option"; TomlString "a b"])
     && get ["operator_authority"] = Some (Otoml.TomlBoolean true)
     && get ["binding"; "language"] = Some (Otoml.TomlString "ko")
     && get ["binding"; "timezone"] = Some (Otoml.TomlString "Asia/Seoul"));
  let grants =
    match get ["binding"; "records"] with
    | Some (Otoml.TomlTableArray rows) ->
        List.map (fun row ->
          Otoml.find_opt row Otoml.get_string ["kind"],
          Otoml.find_opt row Fun.id ["visibilities"]) rows
    | _ -> Alcotest.fail "expected record grants"
  in
  Alcotest.(check bool) "only selected records, with shared published text" true
    (List.sort compare grants = [
       Some "artifacts", Some (Otoml.TomlArray [TomlString "shared"]);
       Some "wiki", None; Some "world_memory", None ]);
  let external_doc = saved (create None) in
  Alcotest.(check bool) "a manifest with the same id gets no study grants" true
    (Otoml.find_opt external_doc Fun.id ["binding"; "records"] = None
     && Option.is_some (Otoml.find_opt external_doc Fun.id ["manifest_path"]))
