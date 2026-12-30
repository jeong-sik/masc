open Masc_tui_core
open Masc_tui_store

let url = "https://example.com/repo.git"

let submit (m : Model.t) =
  let m, _ = Nav_forms.open_inline_modal m Nav.Repo_add_form in
  let modal = Option.get m.inline_modal in
  let fields = List.map (fun (field : Model.modal_form_field) ->
      match field.key with
      | "url" -> { field with value = url }
      | "branch" -> { field with value = "release" }
      | _ -> field) modal.fields in
  let waiting, cmds = Update_nav_submit.submit_inline_modal ~now:Clock.Mono.zero
      { m with inline_modal = Some { modal with fields } } in
  match cmds with
  | [ Cmd.Http_post { req = (Cmd.Post_repo_add _ as req); _ } ] -> waiting, req
  | _ -> Alcotest.fail "a completed registration form submits once"

let registration () =
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let m = { m with nav = { m.nav with workspace = Nav.Infra };
                   infra = Infra_store.set_tab Nav.Infra_repos_changes m.infra } in
  let waiting, request = submit m in
  let fields = [ "id", `String "repo"; "name", `String "repo"; "url", `String url
               ; "default_branch", `String "release"; "status", `String "active"
               ; "auto_sync", `Bool false; "resolved_local_path", `String "/srv/repo" ] in
  let replace key value = `Assoc ((key, value) :: List.remove_assoc key fields) in
  let rereads cmds =
    List.exists (function Cmd.Http_get { req = Cmd.Get_repositories; _ } -> true | _ -> false) cmds
    && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
  in
  let module Wire = Masc_tui_protocol.Wire_infra in
  let fallback = Wire.encode_repo_add ~url ~branch:None in
  Alcotest.(check bool) "without a branch the server chooses it" true
    (not (List.mem_assoc "default_branch" (Yojson.Safe.Util.to_assoc fallback))
     && Result.is_ok (Wire.decode_repo_add ~url ~branch:None (`Assoc fields))
     && Result.is_error (Wire.decode_repo_add ~url ~branch:None (replace "default_branch" (`String ""))));
  Test_app_writes.with_writes @@ fun post ->
  let _, after, cmds = post waiting request (`Assoc fields) in
  Alcotest.(check bool) "a confirmed registration closes the submitted form and refreshes" true
    (after.inline_modal = None && rereads cmds);
  List.iter (fun body ->
    let _, after, cmds = post waiting request body in
    Alcotest.(check bool) "keep the uncertain draft and read the list without resubmitting" true
      (rereads cmds &&
       match after.inline_modal, after.toast with
       | Some modal, Some { level = Model.Toast_warning; _ } ->
           not modal.submitting && Option.is_some modal.error
           && String.equal (Modal_form.modal_field_value ~key:"url" modal) url
       | _ -> false))
    [ `Null; `Assoc [ "ok", `Bool true ]; replace "ok" (`Bool false)
    ; replace "id" (`String " "); replace "url" (`String "/other")
    ; replace "default_branch" (`String "main"); replace "status" (`String "error")
    ; replace "auto_sync" (`Bool true); replace "error" (`String "failed") ];
  let newer, _ = submit { waiting with inline_modal = None;
                                      nav = { waiting.nav with overlay = None } } in
  let _, late, _ = post newer request (`Assoc fields) in
  Alcotest.(check bool) "older success cannot close a newer submission of the same URL" true
    (late.inline_modal = newer.inline_modal);
  let _, late, _ = post newer request `Null in
  Alcotest.(check bool) "older failure cannot reopen a newer submission for editing" true
    (late.inline_modal = newer.inline_modal)

let suites =
  [ "repositories", [ Alcotest.test_case "register the submitted URL and branch" `Quick registration ] ]
