open Alcotest
open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let now = Clock.Mono.zero
let prompt ?(revision = "as opened") key : Wire_prompts.prompt_item =
  { node_id = "prompt-" ^ key; key; category = "keeper";
    operator_surface = "primary"; description = ""; effective = "text of " ^ key;
    source = Prompts_graphql_t.FILE; saved = None; revision; template_variables = [] }

let initial () =
  let m = Model.initial ~cols:120 ~rows:40 ~auth_session:Rbac.admin_session () in
  let runtime =
    Runtime_prompts_store.apply_prompts_catalog ~observed_at:now
      { prompts = [ prompt "alpha"; prompt "beta" ]; held_back = [] }
      m.runtime
  in
  { m with runtime }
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
  let opened, _ = Nav_forms.open_inline_modal m kind in
  let modal =
    match opened.inline_modal with
    | None -> fail "editor did not open"
    | Some modal -> Modal_form.modal_update_active_field (fun _ -> "42") modal
  in
  let pending, cmds =
    Update_nav_submit.submit_inline_modal ~now { opened with inline_modal = Some modal }
  in
  match pending.inline_modal, cmds with
  | Some modal, [Cmd.Http_post { req; _ }] when modal.submitting ->
      (match req with
       | Cmd.Post_prompt_override { modal_submission_id = Some id; _ } ->
           check int "command carries this submission" modal.submission_id id;
           pending, id
       | _ -> fail "missing editor submission")
  | _ -> fail "no pending write"

let check_reopened kind reply ~written () =
  let first, old_id = submit (initial ()) (kind "alpha") in
  let closed, _ =
    Update.execute_action ~now first Masc_tui_keymap.Keymap.Pop_back_or_close
  in
  let reopened, current_id = submit closed (kind "alpha") in
  List.iter (fun result ->
    check_preserved reopened (reply (Some old_id) "alpha" result);
    check_preserved reopened (reply (Some current_id) "beta" result);
    check_preserved reopened (reply None "alpha" result))
    [ Ok written; Error error ];
  check_failure reopened (reply (Some current_id) "alpha" (Error error));
  check_success reopened (reply (Some current_id) "alpha" (Ok written))

(* Somebody else saved this prompt while the form was open. *)
let test_prompt_changed_meanwhile () =
  let pending, id =
    submit (initial ()) (Nav.Prompt_override_form { key = "alpha" })
  in
  let answered now_there =
    receive pending
      (Msg.Reply_prompt_override
         { modal_submission_id = Some id;
           write = Wire_prompts.Save { prompt = prompt "alpha"; value = "42" };
           result = Ok (Wire_prompts.Moved now_there) })
  in
  let sent m =
    Update_nav_submit.submit_inline_modal ~now m
    |> snd
    |> List.filter_map (function
         | Cmd.Http_post
             { req = Cmd.Post_prompt_override { write = Wire_prompts.Save { prompt; value }; _ }; _ } ->
             Some (prompt.revision, value)
         | _ -> None)
  in
  let theirs = prompt ~revision:"as saved by another" "alpha" in
  let still_open, cmds = answered (Some theirs) in
  (match still_open.inline_modal with
   | Some modal ->
       check (pair string bool) "the form keeps the text and says why" ("42", true)
         (Modal_form.modal_active_field_value modal, Option.is_some modal.error)
   | None -> fail "lost the text");
  check bool "the list is read again" true
    (List.exists (function
       | Cmd.Http_get { req = Cmd.Get_prompts; _ } -> true
       | _ -> false) cmds);
  check (list (pair string string)) "the next save is over what is there now"
    [ ("as saved by another", "42") ] (sent still_open);
  check (list (pair string string)) "nothing is sent over a prompt that is gone" []
    (sent (fst (answered None)))

let test_prompt_refused () =
  let pending, id =
    submit (initial ()) (Nav.Prompt_override_form { key = "alpha" })
  in
  let reason = "the text names a variable the prompt does not have" in
  let next, _ =
    receive pending
      (Msg.Reply_prompt_override
         { modal_submission_id = Some id;
           write = Wire_prompts.Save { prompt = prompt "alpha"; value = "42" };
           result = Ok (Wire_prompts.Refused reason) })
  in
  let says_why = Text_util.contains_ci ~needle:reason in
  (match next.inline_modal with
   | Some modal ->
       check (pair string bool) "the text stays and can be sent again" ("42", false)
         (Modal_form.modal_active_field_value modal, modal.submitting);
       check bool "the form says why" true (Option.exists says_why modal.error)
   | None -> fail "lost the text");
  check bool "and so does the toast" true
    (Option.exists
       (fun (toast : Model.toast) -> says_why (Say.resolve Say.Lang_ko toast.message))
       next.toast)

(* {1 A wiki page} *)

let guide ?(revision = 3) ?(body = "# Guide\nThe page") () : Wire_wiki.wiki_page_detail =
  { page = "guide"; slug = "guide"; file = "guide.md";
    frontmatter =
      { title = "Guide"; summary = "Summary"; source = Wire_wiki.Source_research;
        author = "alpha"; created = "2026-11-20"; updated = "2026-11-22"; revision;
        tags = [ "ops" ] };
    sha256 = Printf.sprintf "sha-%d" revision; body_markdown = body;
    outgoing_links = []; embeds = []; backlinks = []; lint_findings = [] }

let version_of (page : Wire_wiki.wiki_page_detail) =
  { Wire_wiki.revision = page.frontmatter.revision; sha256 = page.sha256 }

let guide_slot (m : Model.t) =
  Knowledge_documents_store.wiki_page_for ~slug:"guide" m.knowledge

(* The Wiki tab on the page, which its slot holds. *)
let reading_guide page =
  let m = initial () in
  let knowledge =
    Knowledge_store.set_tab Nav.Knowledge_wiki m.knowledge
    |> Knowledge_documents_store.set_wiki_page ~slug:"guide"
         (Observed.known ~observed_at:now page)
  in
  { m with
    nav = { m.nav with workspace = Nav.Knowledge };
    knowledge = { knowledge with pending_wiki_jump_slug = Some "guide" } }

let typed = "# Guide\nWhat I wrote"

let write_over page m =
  let opened = Wiki_edit_modal.open_wiki_edit_modal_for_detail page m in
  let type_in (field : Model.modal_form_field) =
    if String.equal field.key "wiki_body" then { field with value = typed } else field
  in
  { opened with
    inline_modal =
      Option.map
        (fun (modal : Model.inline_modal_state) ->
          { modal with fields = List.map type_in modal.fields })
        opened.inline_modal }

(* Submits the open form: the model that waits, and what was sent. *)
let send_page m =
  let pending, cmds = Update_nav_submit.submit_inline_modal ~now m in
  match pending.inline_modal, cmds with
  | Some modal, [ Cmd.Http_post { req = Cmd.Post_wiki_page { save; modal_submission_id }; _ } ]
    when modal.submitting ->
      pending, save, modal_submission_id
  | _ -> fail "the page was not sent"

let answer_save (save, modal_submission_id) result =
  Msg.Reply_wiki_save { modal_submission_id; save; result }

let asks_for_guide cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "guide" }; _ } -> true
      | _ -> false)
    cmds

let test_wiki_page_not_saved () =
  let opened = guide () in
  let pending, save, id = send_page (write_over opened (reading_guide opened)) in
  check bool "the save is over the page the form opened on" true
    (save.replaces = Some (version_of opened) && String.equal save.body typed);
  List.iter
    (fun result -> check_failure pending (answer_save (save, id) result))
    [ Error error;
      Ok (Wire_wiki.Wiki_refused "summary must not be blank");
      Ok (Wire_wiki.Wiki_moved None);
      Ok (Wire_wiki.Wiki_moved (Some (guide ~revision:4 ()))) ]

let test_wiki_page_changed_meanwhile () =
  let opened = guide () in
  let pending, save, id = send_page (write_over opened (reading_guide opened)) in
  let next_save now_there =
    let answered, _ =
      receive pending (answer_save (save, id) (Ok (Wire_wiki.Wiki_moved now_there)))
    in
    let _, (next : Wire_wiki.wiki_save), _ = send_page answered in
    check string "the next save has the same text" typed next.body;
    check bool "and stays what the page was" true
      (next.source = opened.frontmatter.source && next.tags = opened.frontmatter.tags);
    answered, next.replaces
  in
  let theirs = guide ~revision:4 ~body:"# Guide\nWhat they wrote" () in
  let answered, replaces = next_save (Some theirs) in
  check bool "the next save is over what is there now" true
    (replaces = Some (version_of theirs));
  check bool "which is the page the tab shows" true
    (Observed.to_option (guide_slot answered) = Some theirs);
  let answered, replaces = next_save None in
  check bool "a page that is gone is made again" true (Option.is_none replaces);
  check bool "and the tab does not show the one that is gone" true
    (Option.is_none (Observed.to_option (guide_slot answered)))

let test_wiki_page_saved () =
  let opened = guide () in
  let written = guide ~revision:4 ~body:typed () in
  let saved : Wire_wiki.wiki_save_outcome =
    Wire_wiki.Wiki_saved
      { action = Wire_wiki.Wiki_page_updated; revision = 4; warnings = [];
        page = Some written }
  in
  let pending, save, id = send_page (write_over opened (reading_guide opened)) in
  let reply = answer_save (save, id) (Ok saved) in
  check_success pending reply;
  let next, cmds = receive pending reply in
  check bool "the tab shows the page as it was written" true
    (Observed.to_option (guide_slot next) = Some written);
  check bool "without asking for it" false (asks_for_guide cmds);
  (* The page was being read when the save went out: that read may still bring
     the older page. *)
  let read = Cmd.read_of_get ~epoch:pending.epoch ~now (Cmd.Get_wiki_page { page = "guide" }) in
  let being_read =
    { pending with
      knowledge =
        Knowledge_documents_store.set_wiki_page ~slug:"guide"
          (Observed.reserve read (guide_slot pending)) pending.knowledge }
  in
  let _, cmds = receive being_read reply in
  check bool "a page being read is asked for once more" true (asks_for_guide cmds)

(* Esc closed the first form while its save was out. *)
let test_wiki_form_reopened () =
  let opened = guide () in
  let pending, save, id = send_page (write_over opened (reading_guide opened)) in
  let closed, _ =
    Update.execute_action ~now pending Masc_tui_keymap.Keymap.Pop_back_or_close
  in
  let later = guide ~revision:5 () in
  let reopened = write_over later closed in
  let late = answer_save (save, id) (Ok (Wire_wiki.Wiki_moved (Some (guide ~revision:4 ())))) in
  check_preserved reopened late;
  let _, (next : Wire_wiki.wiki_save), _ = send_page (fst (receive reopened late)) in
  check bool "its save is still over the page it opened on" true
    (next.replaces = Some (version_of later))

let before_save name : Wire_skills.skill_history =
  { previous = { identity = { source_id = "workspace"; package_id = name; name };
                 content_revision = "before" };
    root = Workspace_root;
    path = ".masc/skill-history/before.md" }

let replacement name : Wire_skills.skill_replacement =
  { history = before_save name; written_revision = "after" }

let confirmed action name : Wire_skills.skill_editor_outcome =
  let status, recovery_id =
    match action with
    | `Create -> Wire_skills.Skill_created_published, None
    | `Save -> Wire_skills.Skill_saved_published (replacement name), None
    | `Delete -> Wire_skills.Skill_deleted_published, Some "recovery"
  in
  { status; snapshot_revision = Some "after"; reason = None;
    recovery_id; audit_status = Some "audit_call_returned" }

let check_skill action kind () =
  let m = initial () in
  let opened, _ = Nav_forms.open_inline_modal m kind in
  let form = match opened.inline_modal with
    | Some form -> form
    | None -> fail "skill form did not open"
  in
  let fields =
    List.map (fun (field : Model.modal_form_field) ->
      if String.equal field.key "package_id" then { field with value = " alpha " } else field)
      form.fields
  in
  let form = { form with fields } in
  let old_id, first = Model.modal_mark_submitting_with_id form opened in
  let id, current = Model.modal_mark_submitting_with_id form first in
  let outcome = confirmed action "alpha" in
  let reply modal_submission_id reference result =
    Msg.Reply_skill_editor_outcome { modal_submission_id; action; reference; result }
  in
  List.iter (fun result ->
    check_preserved current (reply old_id "alpha" result);
    check_preserved current (reply id "beta" result))
    [ Ok outcome; Error error ];
  check_failure current (reply id "alpha" (Error error));
  check_success current (reply id "alpha" (Ok outcome))

let with_preview checked (m : Model.t) =
  let preview : Wire_skills.skill_editor_preview = { checked } in
  { m with runtime = Runtime_skills_store.apply_skill_editor_preview ~observed_at:now preview m.runtime }

let inspecting name =
  let m = initial () in
  { m with nav = { m.nav with inspector = Some (Nav.Skill_inspector name) } }

let loaded_skill ~requested ~reference =
  let m = inspecting requested in
  let loaded : Wire_skills.skill_editor_loaded =
    { reference; reference_json = `Assoc []; snapshot_revision = "r2";
      source_text = "draft"; access = Wire_skills.Skill_read_write }
  in
  let runtime =
    Runtime_skills_store.apply_skill_editor_loaded ~observed_at:now ~reference:requested loaded m.runtime
  in
  { m with runtime }

let success ~action ~reference modal_submission_id =
  Msg.Reply_skill_editor_outcome
    { modal_submission_id; action; reference;
      result = Ok (confirmed action reference) }

let test_skill_decode_failure_keeps_the_draft () =
  let reference = "alpha" in
  let kind = Nav.Skill_edit_form { reference } in
  let opened, _ = Nav_forms.open_inline_modal (initial ()) kind in
  let form =
    match opened.inline_modal with
    | Some modal -> Modal_form.modal_update_active_field (fun _ -> "keep my edit") modal
    | None -> fail "skill editor missing"
  in
  let modal_submission_id, pending = Model.modal_mark_submitting_with_id form opened in
  let initial_ref =
    Yojson.Safe.from_string
      {|{"identity":{"source_id":"workspace","package_id":"alpha","name":"alpha"},"content_revision":"before"}|}
  in
  let preview = `Assoc [ "reference", initial_ref ] in
  let reject status =
    let receipt = `Assoc [ "status", `String status; "preview", preview; "snapshot_revision", `String "after" ] in
    let result =
      Wire_skills.decode_skill_editor_outcome ~request:(Save_skill initial_ref) receipt
      |> Result.map_error (fun detail -> Msg.Decode_error detail)
    in
    let reply = Msg.Reply_skill_editor_outcome { modal_submission_id; action = `Save; reference; result } in
    check_failure pending reply;
    let after, cmds = receive pending reply in
    check bool "unconfirmed writes do not refresh as success" false (Cmd.reads Get_skills cmds);
    check bool "no archive was confirmed" true (Option.is_none after.runtime.last_skill_write)
  in
  List.iter reject [ "saved"; "created_and_published"; "saved_and_published" ];
  let result =
    Wire_skills.decode_skill_save_failure ~requested:initial_ref
      (`Assoc [ "ok", `Bool false; "code", `String "write_failed";
                "previous_content_revision", `String "before";
                "previous_body_root", `String "workspace";
                "previous_body_path", `String ".masc/skill-history/before.md" ])
    |> Result.map_error (fun detail -> Msg.Decode_error detail)
  in
  let reply = Msg.Reply_skill_editor_outcome { modal_submission_id; action = `Save; reference; result } in
  check_failure pending reply;
  let after, cmds = receive pending reply in
  check bool "a failed replacement preserves the archive and rechecks the catalog" true
    (Cmd.reads Get_skills cmds &&
     match after.runtime.last_skill_write, after.toast with
     | Some { status = Skill_save_unconfirmed history; _ }, Some { level = Model.Toast_error; _ } ->
         history = before_save reference
     | _ -> false)

let last_history (m : Model.t) ~stale json =
  Option.bind m.runtime.last_skill_write (fun receipt ->
      Wire_skills.history_for_reference ~stale receipt.status json)

let reference_json reference source revision =
  `Assoc [ "identity", `Assoc [ "source_id", `String source; "package_id", `String reference;
                                "name", `String reference ]; "content_revision", `String revision ]

let test_skill_publication_feedback () =
  let reference = "alpha" in
  let model = loaded_skill ~requested:reference ~reference in
  let reply outcome =
    receive model (Msg.Reply_skill_editor_outcome {
      modal_submission_id = model.modal_submission_seq; action = `Save; reference; result = Ok outcome })
  in
  let saved = confirmed `Save reference in
  let unchanged, cmds = reply { saved with status = Skill_unchanged } in
  check bool "the unchanged document stays current" true
    (unchanged.runtime.skill_editor_loaded = model.runtime.skill_editor_loaded
     && Option.is_none unchanged.runtime.last_skill_write
     && not (Cmd.reads Get_skills cmds));
  check bool "no successful write claimed" true
    (match unchanged.toast with Some { level = Model.Toast_info; _ } -> true | _ -> false);
  let changed, commands = reply saved in
  let previous = before_save reference in
  let ref_json = reference_json reference in
  check bool "a replacement keeps a receipt and requests the current catalog" true
    (last_history changed ~stale:true (ref_json "workspace" "before") = Some previous
     && Cmd.reads Get_skills commands);
  let unpublished, _ =
    reply { saved with status = Skill_saved_unpublished (replacement reference); snapshot_revision = None;
                       reason = Some "catalog unavailable" }
  in
  check bool "the retained prior read is stale after an unpublished write" true
    (Observed.is_stale unpublished.runtime.skill_editor_loaded
     && last_history unpublished ~stale:true (ref_json "workspace" "before") = Some previous);
  check bool "an unpublished write warns" true
    (match unpublished.toast with Some { level = Model.Toast_warning; _ } -> true | _ -> false);
  check bool "the new revision can find its source's history" true
    (last_history changed ~stale:false (ref_json "workspace" "after") = Some previous);
  List.iter (fun current ->
      check bool "another source or revision cannot claim the receipt" true
        (Option.is_none (last_history changed ~stale:false current)))
    [ ref_json "elsewhere" "after"; ref_json "workspace" "later"; ref_json "workspace" "before" ]

let test_skill_history_ownership () =
  let reference = "alpha" in
  let model = loaded_skill ~requested:reference ~reference in
  let a, model = Model.next_modal_submission_id model in
  let b, model = Model.next_modal_submission_id model in
  let receive_ok m action id = fst (receive m (success ~action ~reference id)) in
  let changed = receive_ok model `Save b in
  let later = receive_ok changed `Delete a in
  let archive m =
    last_history m ~stale:false (reference_json reference "workspace" "after")
  in
  check bool "an earlier deletion cannot clear the later archive" true
    (archive later = Some (before_save reference));
  let c, changed = Model.next_modal_submission_id changed in
  let removed = receive_ok changed `Delete c in
  check bool "deleting a Skill clears its archive" true (Option.is_none (archive removed));
  let d, removed = Model.next_modal_submission_id removed in
  let recreated = receive_ok removed `Create d in
  let received_late = receive_ok recreated `Save a in
  check bool "a late confirmation cannot revive the archive after recreation" true
    (Option.is_none (archive received_late));
  let other =
    Rbac.Signed_in
      { principal = { kind = Rbac.Human; id = "another-admin" };
        role = Rbac.Admin; binding = { kind = Rbac.Session; id = "other-session" };
        auth_methods = Rbac.default_auth_methods }
  in
  let recheck next_session =
    fst (Update_session.apply_auth_session_transition ~now ~next_session changed)
  in
  check bool "rechecking the same admin preserves the receipt" true
    (archive (recheck Rbac.admin_session) = Some (before_save reference));
  List.iter (fun session ->
      let next = recheck session in
      check bool "another identity or grant starts without source or receipt" true
        (Option.is_none next.runtime.last_skill_write &&
         Option.is_none (Observed.to_option next.runtime.skill_editor_loaded)))
    [ other; Rbac.worker_session ]

let test_unrelated_skill_write () =
  let m = loaded_skill ~requested:"alpha" ~reference:"beta" |> with_preview "beta" in
  let next, cmds = receive m (success ~action:`Delete ~reference:"alpha" m.modal_submission_seq) in
  check bool "a request alias does not own the resolved source" true
    (next.runtime.skill_editor_loaded = m.runtime.skill_editor_loaded);
  check bool "deleting alpha keeps the beta preview" true
    (next.runtime.skill_editor_preview = m.runtime.skill_editor_preview);
  check bool "the inspector still shows beta" true
    (Option.equal Nav.equal_inspector m.nav.inspector next.nav.inspector);
  check bool "a completed write still refreshes the catalog" true
    (List.exists (function
       | Cmd.Http_get { epoch; req = Cmd.Get_skills } -> Epoch.equal epoch m.epoch
       | _ -> false) cmds)

let test_saved_after_escape () =
  let m = loaded_skill ~requested:"a" ~reference:"alpha" |> with_preview "alpha" in
  let kind = Nav.Skill_edit_form { reference = "alpha" } in
  let opened, _ = Nav_forms.open_inline_modal m kind in
  let id, pending = Model.modal_mark_submitting_with_id (Modal_form.inline_modal_for kind) opened in
  let closed, _ =
    Update.execute_action ~now pending Masc_tui_keymap.Keymap.Pop_back_or_close
  in
  check bool "the inspector had a preview before the write completed" true
    (Observed.is_value closed.runtime.skill_editor_preview);
  let next, _ = receive closed (success ~action:`Save ~reference:"alpha" id) in
  check bool "the saved skill has no pre-save preview" true
    (next.runtime.skill_editor_preview = Observed.absent)

let catalog ~reference ~reference_json =
  let surface : Wire_skills.skill_surface_entry =
    { reference; reference_json = Some reference_json; kind = Skill_instruction;
      summary = None; error = None }
  in
  Msg.Reply_skills (Ok { state = "ready"; snapshot_revision = Some "revision";
                         surfaces = [surface]; shadows = []; rejections = [] })

let test_failed_other_source () =
  let reference = "beta" and reference_json = `Assoc [] in
  let snapshot = catalog ~reference ~reference_json in
  let m, _ = receive (inspecting reference) snapshot in
  let m, _ =
    receive m (Msg.Reply_skill_editor_loaded
      { reference; reference_json;
        result = Error (Msg.Http_error { status = 403; body = ""; api_error = None }) })
  in
  check bool "beta has a failed read" true (Observed.is_failed m.runtime.skill_editor_loaded);
  List.iter (fun action ->
    let next, _ = receive m (success ~action ~reference:"alpha" m.modal_submission_seq) in
    check bool "alpha cannot clear or retry beta's failed read" true
      (next.runtime.skill_editor_loaded = m.runtime.skill_editor_loaded);
    let refreshed, cmds = receive next snapshot in
    check bool "the catalog keeps beta's 403" true
      (refreshed.runtime.skill_editor_loaded = m.runtime.skill_editor_loaded
       && not (List.exists (function
          | Cmd.Http_post { req = Cmd.Post_skill_editor_read _; _ } -> true
          | _ -> false) cmds)))
    [`Save; `Delete; `Create]

let test_created_source_takes_precedence () =
  let reference = "trailing" in
  let ref_json source =
    `Assoc [ "identity", `Assoc [ "source_id", `String source; "package_id", `String reference;
                                "name", `String reference ];
             "content_revision", `String "same" ]
  in
  let surface source : Wire_skills.skill_surface_entry =
    { reference; reference_json = Some (ref_json source); kind = Skill_instruction;
      summary = None; error = None }
  in
  let m = inspecting reference in
  let loaded : Wire_skills.skill_editor_loaded =
    { reference; reference_json = ref_json "late"; snapshot_revision = "r2";
      source_text = "original"; access = Skill_read_only }
  in
  let m = { m with runtime =
      Runtime_skills_store.apply_skill_editor_loaded ~observed_at:now ~reference loaded m.runtime }
          |> with_preview reference
  in
  let check_source ~status ~first ~second expected =
    let next, _ =
      receive m (Msg.Reply_skill_editor_outcome {
        action = `Create; reference; modal_submission_id = 31;
        result = Ok { status; snapshot_revision = Some "r3"; reason = None;
                      recovery_id = None; audit_status = None } })
    in
    let seen, cmds =
      receive next (Msg.Reply_skills (Ok { state = "ready"; snapshot_revision = Some "r3";
           surfaces = [surface first; surface second]; shadows = []; rejections = [] }))
    in
    let reads = cmds |> List.filter_map (function
      | Cmd.Http_post { req = Cmd.Post_skill_editor_read read; _ } ->
          Some (read.reference, read.reference_json)
      | _ -> None)
    in
    check bool "re-read only a changed source" true (reads = expected);
    check bool "a duplicate display name cannot authorize a write" true
      (Option.is_none (Runtime_skills_store.skill_mutation_target ~reference seen.runtime));
    let fresh = { loaded with reference_json = ref_json first; access = Skill_read_write;
                              source_text = "new" } in
    let final =
      if expected = [] then seen
      else fst (receive seen (Msg.Reply_skill_editor_loaded { reference; reference_json = fresh.reference_json; result = Ok fresh }))
    in
    check bool "an earlier source cannot validate the new one" (expected = [])
      (Observed.is_value final.runtime.skill_editor_preview);
    check bool "inspector keeps the winning source" true
      (Runtime_skills_store.skill_editor_loaded_for ~reference final.runtime =
         Some (if expected = [] then loaded else fresh))
  in
  check_source ~status:Wire_skills.Skill_created_published ~first:"workspace" ~second:"late"
    [ reference, ref_json "workspace" ];
  check_source ~status:Wire_skills.Skill_created_shadowed ~first:"late" ~second:"workspace" []

let reference = "alpha"
let later_revision = `Assoc ["content_revision", `String "later"]

let update_catalog m =
  fst (receive m (catalog ~reference ~reference_json:later_revision))

let read_later_revision m =
  let loaded : Wire_skills.skill_editor_loaded =
    { reference; reference_json = later_revision; snapshot_revision = "r4";
      source_text = "different"; access = Skill_read_write }
  in
  fst (receive m (Msg.Reply_skill_editor_loaded { reference; reference_json = later_revision; result = Ok loaded }))

let draft m kind text =
  let opened, _ = Nav_forms.open_inline_modal m kind in
  match opened.inline_modal with
  | None -> fail "expected an open draft"
  | Some modal ->
      { opened with inline_modal = Some (Modal_form.modal_update_active_field (fun _ -> text) modal) }

let expect_no_write (m : Model.t) =
  let next, cmds = Update_nav_submit.submit_inline_modal ~now m in
  check bool "a changed or unresolved target cannot authorize a write" true
    (cmds = [] &&
     Option.exists (fun (modal : Model.inline_modal_state) -> Option.is_some modal.error)
       next.inline_modal)

let test_open_draft_does_not_follow_a_new_revision () =
  let m = loaded_skill ~requested:reference ~reference in
  let check_draft (kind, text) =
    let opened = draft m kind text in
    let changed = update_catalog opened in
    expect_no_write changed;
    expect_no_write (read_later_revision changed);
    (* The catalog changed and a read is already in flight at open time. *)
    let unresolved = draft (update_catalog m) kind text in
    expect_no_write (read_later_revision unresolved)
  in
  List.iter check_draft [Nav.Skill_edit_form { reference }, "local edit";
                         Nav.Skill_delete_confirm { reference }, "DELETE"]

let test_reopened_delete_keeps_source () =
  let m = loaded_skill ~requested:reference ~reference in
  let confirm m = draft m (Nav.Skill_delete_confirm { reference }) "DELETE" in
  let first, cmds = Update_nav_submit.submit_inline_modal ~now (confirm m) in
  let id = match cmds with
    | [ Cmd.Http_delete { req = Cmd.Delete_skill_editor { modal_submission_id; _ }; _ } ] ->
        modal_submission_id
    | _ -> fail "first delete was not sent"
  in
  let closed, _ = Update.execute_action ~now first Masc_tui_keymap.Keymap.Pop_back_or_close in
  let reopened = confirm closed in
  let seen, _ = receive reopened (success ~action:`Delete ~reference id) in
  check bool "the newer confirmation remains open" true (seen.inline_modal = reopened.inline_modal);
  expect_no_write (update_catalog seen)

let test_new_skill_preview () =
  let m = loaded_skill ~requested:"alpha" ~reference:"alpha" in
  let m, _ = Nav_forms.open_inline_modal m Nav.Skill_create_form in
  let m = with_preview "alpha" m in
  let next, _ = receive m (success ~action:`Save ~reference:"alpha" m.modal_submission_seq) in
  check bool "a previous save cannot clear a new skill's preview" true
    (next.runtime.skill_editor_preview = m.runtime.skill_editor_preview);
  let after = read_later_revision (update_catalog m) in
  check bool "the inspector received the new revision" true
    (Option.exists (fun (loaded : Wire_skills.skill_editor_loaded) ->
        Yojson.Safe.equal loaded.reference_json later_revision)
      (Runtime_skills_store.skill_editor_loaded_for ~reference after.runtime));
  check bool "an inspector reload cannot clear a create preview" true
    (after.runtime.skill_editor_preview = m.runtime.skill_editor_preview)

let preview : Wire_skills.skill_editor_preview = { checked = reference }

let check_ignored m reply =
  let next, cmds = receive m reply in
  check bool "superseded reply cannot mutate this view or emit commands" true
    (m = next && cmds = [])

let test_superseded_read () =
  let m = inspecting reference |> update_catalog |> read_later_revision in
  let reference_json = `Assoc ["content_revision", `String "old"] in
  let old : Wire_skills.skill_editor_loaded =
    { reference; reference_json; snapshot_revision = "old"; source_text = "old";
      access = Skill_read_write }
  in
  let denied = Msg.Http_error { status = 403; body = ""; api_error = None } in
  List.iter (fun result ->
    check_ignored m (Msg.Reply_skill_editor_loaded { reference; reference_json; result }))
    [ Ok old; Error denied ];
  let invalid, _ = receive m (Msg.Reply_skill_editor_loaded
      { reference; reference_json = later_revision; result = Ok old }) in
  check bool "an inconsistent payload cannot replace the selected revision" true
    (Option.exists (fun (loaded : Wire_skills.skill_editor_loaded) ->
         Yojson.Safe.equal loaded.reference_json later_revision)
       (Runtime_skills_store.skill_editor_loaded_for ~reference invalid.runtime));
  let m, _ = receive m (Msg.Reply_skill_editor_preview
    { reference; reference_json = later_revision; result = Ok preview }) in
  check bool "the current preview applies" true
    (Observed.to_option m.runtime.skill_editor_preview = Some preview);
  let creating, _ = Nav_forms.open_inline_modal m Nav.Skill_create_form in
  List.iter (fun result ->
    check_ignored m (Msg.Reply_skill_editor_preview { reference; reference_json; result });
    check_ignored creating (Msg.Reply_skill_editor_preview
        { reference; reference_json = later_revision; result }))
    [Ok { Wire_skills.checked = "older" }; Error error];
  let mismatch = Msg.Workspace_mismatch { expected_instance = Some "old";
      observed_instance = Some "new"; observed_workspace_sha256 = None; message = "changed" } in
  let recovered, _ = receive m (Msg.Reply_skill_editor_loaded
      { reference; reference_json; result = Error mismatch }) in
  check bool "a superseded read still triggers workspace recovery" false
    (Epoch.equal recovered.epoch m.epoch)

let create_form m =
  let opened, _ = Nav_forms.open_inline_modal m Nav.Skill_create_form in
  let set (field : Model.modal_form_field) =
    if String.equal field.key "package_id" then { field with value = "alpha" }
    else if String.equal field.key "source_id" then { field with value = "workspace" }
    else field
  in
  { opened with inline_modal = Option.map (fun (modal : Model.inline_modal_state) ->
       { modal with fields = List.map set modal.fields }) opened.inline_modal }

let press ~ctrl text m =
  Update.step ~now m (Msg.Key_event { key = Masc_tui_keymap.Keymap.Input.Char text;
                                     mods = { ctrl; alt = false; shift = false } })

let request_preview m =
  let next, cmds = press ~ctrl:true "p" m in
  match cmds with
  | [ Cmd.Http_post { req = Cmd.Post_skill_editor_preview_new { preview_id; _ }; _ } ] ->
      next, preview_id
  | _ -> fail "missing preview command"

let test_create_preview () =
  let first, earlier = request_preview (create_form (initial ())) in
  let edited, _ = press ~ctrl:false "z" first in
  let second, current = request_preview edited in
  let closed, _ = Update.execute_action ~now first Masc_tui_keymap.Keymap.Pop_back_or_close in
  let reopened = create_form closed in
  List.iter (fun m ->
    List.iter (fun result ->
      check_ignored m (Msg.Reply_skill_editor_preview_new { preview_id = earlier; result }))
      [ Ok preview; Error error ])
    [edited; second; reopened];
  let reply = Msg.Reply_skill_editor_preview_new { preview_id = current; result = Ok preview } in
  let seen, _ = receive second reply in
  check bool "matching preview applies" true
    (Observed.to_option seen.runtime.skill_editor_preview = Some preview);
  check_ignored seen (Msg.Reply_skill_editor_preview_new { preview_id = current; result = Error error });
  let pasted, _ = Update.step ~now seen (Msg.Paste_text "changed") in
  check bool "a paste clears previous diagnostics" true
    (pasted.inline_modal <> seen.inline_modal
     && pasted.runtime.skill_editor_preview = Observed.absent);
  let pending, latest = request_preview pasted in
  let next, _ = Update.step ~now pending (Msg.Paste_text "again") in
  check_ignored next (Msg.Reply_skill_editor_preview_new { preview_id = latest; result = Ok preview })

let test_current_preview_request () =
  let next = inspecting reference |> update_catalog |> read_later_revision in
  let _, cmds = press ~ctrl:false "p" next in
  let previews cmds = cmds |> List.filter_map (function
      | Cmd.Http_post { req = Cmd.Post_skill_editor_preview { reference_json; _ }; _ } ->
          Some reference_json
      | _ -> None)
  in
  check bool "preview uses the current revision" true (previews cmds = [later_revision]);
  let changed, _ = receive next (catalog ~reference ~reference_json:(`String "new")) in
  let _, stale_cmds = press ~ctrl:false "p" changed in
  check bool "a stale source cannot start a preview" true (previews stale_cmds = [])

let test_superseded_preview_auth () =
  let health : Wire_common.server_health =
    { ok = true; live = None; ready = None; phase = None; status = "ok";
      version = "test"; binary_commit = None; uptime_display = None;
      uptime_sec = None; scope = Public_health; gc = None; active_keepers = None;
      auth_methods = Rbac.default_auth_methods }
  in
  let m, _ = request_preview (create_form (initial ())) in
  let m = { m with server_identity = { m.server_identity with health = Some health };
                  last_auth_recheck_mono = None } |> with_preview reference in
  let replies =
    [ (fun err -> Msg.Reply_skill_editor_preview_new { preview_id = -1; result = Error err });
      (fun err -> Msg.Reply_skill_editor_preview
           { reference; reference_json = later_revision; result = Error err }) ]
  in
  let error status = Msg.Http_error { status; body = ""; api_error = None } in
  let rechecks cmds =
    cmds |> List.filter (function
      | Cmd.Http_get { req = Cmd.Get_auth_whoami; _ } -> true
      | _ -> false)
  in
  List.iter (fun reply ->
    let denied, cmds = receive m (reply (error 403)) in
    check bool "preserve the current preview and form on a stale denial" true
      (denied.inline_modal = m.inline_modal
       && denied.runtime.skill_editor_preview = m.runtime.skill_editor_preview);
    check int "a denied preview rechecks permissions" 1 (List.length (rechecks cmds));
    let _, repeated = receive denied (reply (error 403)) in
    check bool "respect the existing recheck cooldown" true (rechecks repeated = []);
    let expired, cmds = receive m (reply (error 401)) in
    check bool "an expired session still exits the current workspace" true
      (not (Rbac.is_authenticated expired.auth_session)
       && not (Epoch.equal expired.epoch m.epoch)
       && Option.equal Nav.equal_overlay expired.nav.overlay (Some (Nav.System_gate Nav.Auth_gate))
       && List.exists (function
            | Cmd.Sync_streams { epoch; streams = [] } -> Epoch.equal epoch expired.epoch
            | _ -> false) cmds)) replies

let () =
  run "editor replies" [ "submission", [
    test_case "prompt" `Quick
      (check_reopened (fun key -> Nav.Prompt_override_form { key })
        (fun modal_submission_id key result ->
          Msg.Reply_prompt_override
            { modal_submission_id;
              write = Wire_prompts.Save { prompt = prompt key; value = "42" };
              result })
        ~written:Wire_prompts.Written);
    test_case "prompt changed meanwhile" `Quick test_prompt_changed_meanwhile;
    test_case "prompt refused" `Quick test_prompt_refused;
    test_case "wiki page not saved" `Quick test_wiki_page_not_saved;
    test_case "wiki page changed meanwhile" `Quick test_wiki_page_changed_meanwhile;
    test_case "wiki page saved" `Quick test_wiki_page_saved;
    test_case "wiki form reopened" `Quick test_wiki_form_reopened;
    test_case "unrelated skill write" `Quick test_unrelated_skill_write;
    test_case "saved after closing the editor" `Quick test_saved_after_escape;
    test_case "failed read of a different skill" `Quick test_failed_other_source;
    test_case "higher-priority skill source" `Quick test_created_source_takes_precedence;
    test_case "retain draft target on a catalog change" `Quick test_open_draft_does_not_follow_a_new_revision;
    test_case "late delete cannot retarget the next confirmation" `Quick test_reopened_delete_keeps_source;
    test_case "superseded source and preview" `Quick test_superseded_read;
    test_case "preview follows one draft request" `Quick test_create_preview;
    test_case "superseded preview preserves session recovery" `Quick test_superseded_preview_auth;
    test_case "current revision for preview requests" `Quick test_current_preview_request;
    test_case "preview for a new skill" `Quick test_new_skill_preview;
    test_case "unconfirmed Skill replies retain the submitted draft" `Quick test_skill_decode_failure_keeps_the_draft;
    test_case "only a changed Skill invalidates the loaded source" `Quick test_skill_publication_feedback;
    test_case "later writes and session changes supersede Skill archives" `Quick test_skill_history_ownership;
    test_case "skill create" `Quick (check_skill `Create Nav.Skill_create_form);
    test_case "skill save" `Quick (check_skill `Save (Nav.Skill_edit_form { reference = "alpha" }));
    test_case "skill delete" `Quick (check_skill `Delete (Nav.Skill_delete_confirm { reference = "alpha" }));
  ]]
