open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_declaration_submissions () =
  let now = Clock.Mono.zero in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let file_name = "observer.toml" in
  let source_path = "/config/lane-addons/observer.toml" in
  let document : Wire_lane_addons.addon_declaration_document =
    { file_name; source_path; source_text = "id = \"observer\"";
      source_revision = String.make 64 'd'; desired_revision = Some "desired";
      valid = true; messages = [] }
  in
  let receive (m : Model.t) reply =
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let read m =
    let m, cmds = Update.execute_slash ~now m (Slash.Addon (Slash.Addon_decl_read source_path)) in
    match m.runtime.pending_addon_decl_path with
    | Some (path, read_id) ->
        Alcotest.(check bool) "request identifies the active read" true
          (cmds = [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_declaration
                      { source_path = path; read_id } } ]);
        m, read_id
    | None -> Alcotest.fail "no pending declaration"
  in
  let answer m read_id result =
    fst (receive m (Msg.Reply_lane_addon_declaration { source_path; read_id; result }))
  in
  let first, previous = read initial in
  let second, current = read first in
  let stale = answer second previous (Ok document) in
  let stale = answer stale previous (Error (Msg.Decode_error "old read")) in
  Alcotest.(check bool) "overlapping reads of the same file" true
    (Option.is_none stale.inline_modal && stale.runtime.pending_addon_decl_path = Some (source_path, current));
  let wrong = answer stale current (Ok { document with source_path = "/other/observer.toml" }) in
  Alcotest.(check bool) "another directory cannot supply this form" true
    (Option.is_none wrong.inline_modal && Option.is_none wrong.runtime.pending_addon_decl_path);
  let modal (m : Model.t) =
    match m.inline_modal with Some modal -> modal | None -> Alcotest.fail "no declaration form"
  in
  let broken = answer stale current (Ok { document with valid = false; messages = [ "invalid TOML" ] }) in
  Alcotest.(check bool) "existing invalid files open with their validation error" true
    (Option.is_some (modal broken).error && not (modal broken).submitting);
  let send m =
    let sending, posts = Update_nav_submit.submit_inline_modal ~now m in
    let submission_id = (modal sending).submission_id in
    let req = Cmd.Post_lane_addon_declaration_save
        { mode = `Save; file_name; source_text = document.source_text;
          expected_source_revision = Some document.source_revision; submission_id } in
    Alcotest.(check bool) "send exactly the current file once" true
      ((modal sending).submitting && posts = [ Cmd.Http_post { epoch = sending.epoch; req } ]);
    sending, submission_id
  in
  let sending, first_id = send (answer stale current (Ok document)) in
  let saved m submission_id result =
    receive m (Msg.Reply_lane_addon_declaration_saved { file_name; submission_id; result })
  in
  let warning m =
    match m.Model.toast with Some t -> t.level = Model.Toast_warning | None -> false
  in
  let retry, _ = saved sending first_id (Error (Msg.Decode_error "malformed receipt")) in
  Alcotest.(check bool) "an unverified receipt leaves a warning on the editable draft" true
    (warning retry && Option.is_some (modal retry).error && not (modal retry).submitting);
  let next, next_id = send retry in
  let confirmed = Ok (Wire_lane_addons.Declaration_published
      { state = Declaration_unchanged; document; durability = Declaration_durable; owner_recheck_required = false }) in
  let refresh_only (m : Model.t) commands =
    commands = [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ]
  in
  let late, commands = saved { next with toast = None } first_id confirmed in
  Alcotest.(check bool) "an earlier success is informational and leaves the next submission alone" true
    (refresh_only late commands && (modal late).submitting
     && (match late.toast with Some t -> t.level = Model.Toast_info | None -> false));
  let pending, pending_id = read initial in
  let ambiguous =
    [ Error (Msg.Decode_error "late error"); Error (Msg.Transport Health.Timeout);
      Error (Msg.Http_error { status = 502; body = ""; api_error = None });
      Ok Wire_lane_addons.Declaration_withheld;
      Ok (Wire_lane_addons.Declaration_published
           { state = Declaration_unchanged; document; durability = Declaration_unconfirmed "fsync";
             owner_recheck_required = false });
      Ok (Wire_lane_addons.Declaration_published
           { state = Declaration_unchanged; document; durability = Declaration_durable;
             owner_recheck_required = true }) ]
  in
  List.iter (fun outcome ->
    let free, reads = saved { pending with toast = None } first_id outcome in
    Alcotest.(check bool) "a late warning refreshes only the list and preserves a pending read" true
      (warning free && refresh_only free reads && Option.is_none free.inline_modal
       && free.runtime.pending_addon_decl_path = Some (source_path, pending_id));
    let active, reads = saved { next with toast = None } first_id outcome in
    Alcotest.(check bool) "a late warning leaves the other draft and its report intact" true
      (warning active && refresh_only active reads && (modal active).submitting
       && (modal active).submission_id = next_id && Option.is_none (modal active).error
       && Observed.to_option active.runtime.addon_declaration_doc =
          Observed.to_option next.runtime.addon_declaration_doc)) ambiguous;
  let late, _ = saved late first_id (Error (Msg.Decode_error "late error")) in
  Alcotest.(check bool) "earlier receipts cannot settle a later submission of the same text" true
    (first_id <> next_id && (modal late).submitting && (modal late).submission_id = next_id
     && Option.is_none (modal late).error);
  let withheld, _ = saved late next_id (Ok Wire_lane_addons.Declaration_withheld) in
  Alcotest.(check bool) "missing evidence leaves the draft and warns" true
    (warning withheld && Option.is_some (modal withheld).error);
  let uncertain, _ = saved late next_id (Ok (Wire_lane_addons.Declaration_published
      { state = Declaration_unchanged; document; durability = Declaration_unconfirmed "sync";
        owner_recheck_required = false })) in
  Alcotest.(check bool) "publication does not guarantee disk durability" true (warning uncertain);
  let done_, commands = saved late next_id confirmed in
  Alcotest.(check bool) "current receipt closes the form and refreshes without posting" true
    (Option.is_none done_.inline_modal
     && commands = [ Cmd.Http_get { epoch = done_.epoch; req = Cmd.Get_lane_addons } ]
     && (match done_.toast with Some t -> t.level = Model.Toast_success | None -> false))

let test_skill_mutation_reference () =
  let now = Clock.Mono.zero in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let reference_json name source revision =
    `Assoc [ "identity", `Assoc [ "source_id", `String source; "package_id", `String name; "name", `String name ];
             "content_revision", `String revision ]
  in
  let surface reference source : Wire_skills.skill_surface_entry =
    { reference; reference_json = Some (reference_json reference source "rev");
      kind = Wire_skills.Skill_instruction; summary = None; error = None }
  in
  let alpha = surface "compile-alpha" "workshop" and beta = surface "compile-beta" "team" in
  let catalog surfaces =
    let snap : Wire_skills.skills_snapshot =
      { state = "ready"; snapshot_revision = Some "rev"; surfaces; shadows = []; rejections = [] } in
    { initial with runtime = Runtime_skills_store.apply_skills ~observed_at:now snap initial.runtime }
  in
  let available = catalog [alpha; beta] in
  let beta_json = reference_json beta.reference "team" "rev" in
  let loaded reference_json access : Wire_skills.skill_editor_loaded =
    { reference = beta.reference; reference_json;
      snapshot_revision = "rev"; source_text = "before"; access }
  in
  let cached ?(reference_json = beta_json) access =
    { available with runtime = Runtime_skills_store.apply_skill_editor_loaded ~observed_at:now
        ~reference:"compile" (loaded reference_json access) available.runtime }
  in
  let submit m kind text =
    let opened, _ = Nav_forms.open_inline_modal m kind in
    match opened.inline_modal with
    | None -> Alcotest.fail "skill form did not open"
    | Some form ->
        let typed = Modal_form.modal_update_active_field (fun _ -> text) form in
        let _, cmds = Update_nav_submit.submit_inline_modal ~now { opened with inline_modal = Some typed } in
        cmds
  in
  let mutations m reference =
    submit m (Nav.Skill_edit_form { reference }) "after",
    submit m (Nav.Skill_delete_confirm { reference }) "DELETE"
  in
  let expect_none m reference =
    Alcotest.(check bool) ("no save or delete for " ^ reference) true
      (mutations m reference = ([], []))
  in
  let exact =
    [Cmd.Http_post {epoch = initial.epoch; req = Cmd.Post_skill_editor_save
         { modal_submission_id = initial.modal_submission_seq; reference = beta.reference; reference_json = beta_json; source_text = "after" }}],
    [Cmd.Http_delete {epoch = initial.epoch; req = Cmd.Delete_skill_editor
         { modal_submission_id = initial.modal_submission_seq; reference = beta.reference; reference_json = beta_json; confirmed = true }}]
  in
  List.iter (fun m ->
    List.iter (expect_none m) [ "compile"; ""; "  "; "COMPILE-BETA"; " compile-beta " ];
    Alcotest.(check bool) "exact operations keep the selected structured reference" true
      (mutations m beta.reference = exact)) [available; cached Wire_skills.Skill_read_write];
  let alias = cached Wire_skills.Skill_read_write in
  let edit, _ = Update.execute_slash ~now alias (Slash.Skill (Slash.Skill_edit "compile")) in
  Alcotest.(check bool) "previous read alias cannot open another skill's edit form" true
    (Option.is_none edit.inline_modal);
  expect_none (catalog [beta; surface beta.reference "other-source"]) beta.reference;
  expect_none (cached ~reference_json:(reference_json beta.reference "team" "earlier-revision")
                 Wire_skills.Skill_read_write) beta.reference;
  expect_none (cached Wire_skills.Skill_read_only) beta.reference

let test_preset_denial_refresh () =
  let now = Clock.Mono.zero in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let view, _ = Update.execute_slash ~now initial (Slash.Preset Slash.Preset_list) in
  let deny (m : Model.t) = fst (Update.step ~now m
    (Msg.Http_reply {epoch = m.epoch; reply = Msg.Reply_presets
      (Error (Msg.Http_error {status = 403; body = ""; api_error = None}))})) in
  let get = Cmd.Http_get {epoch = view.epoch; req = Cmd.Get_presets} in
  let denied = deny view in
  Alcotest.(check bool) "denied presets suppress passive reads" true
    (denied.runtime.presets_auth_denied && not (List.mem get (View_fetches.fetches_for_current_view denied)));
  let refreshed, cmds = Update_actions.execute_action ~now denied Keymap.Refresh in
  Alcotest.(check bool) "refresh clears the denial and requests the current presets" true
    (not refreshed.runtime.presets_auth_denied && List.mem get cmds);
  let denied_again = deny refreshed in
  Alcotest.(check bool) "a new denial suppresses subsequent passive reads" true
    (denied_again.runtime.presets_auth_denied &&
     not (List.mem get (View_fetches.fetches_for_current_view denied_again)))

let check_preset_receipts ~now (opened : Model.t) =
  let send (m : Model.t) =
    let form = Option.get m.inline_modal
        |> Modal_form.modal_update_active_field (fun _ -> "night") in
    let next, cmds =
      Update_nav_submit.submit_inline_modal ~now { m with inline_modal = Some form }
    in
    let pending = Option.get next.inline_modal in
    let submission_id = Some pending.submission_id in
    let req = Cmd.Post_preset_create { name = "night"; description = ""; submission_id } in
    Alcotest.(check bool) "a numbered create is issued exactly once" true
      (pending.submitting && cmds = [ Cmd.Http_post { epoch = next.epoch; req } ]);
    next, submission_id
  in
  let answer (m : Model.t) submission_id result =
    let reply = Msg.Reply_preset_mutation
        { submission_id; label = Say.make ~ko:"저장" ~en:"Saved"; result } in
    let next, cmds = Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply }) in
    Alcotest.(check bool) "refresh presets without resending" true
      (List.mem (Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_presets }) cmds
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds));
    next
  in
  let first, id = send opened in
  let uncertain = answer first id (Error (Msg.Decode_error "wrong preset")) in
  Alcotest.(check bool) "uncertain result keeps the draft and warns" true
    (match uncertain.inline_modal, uncertain.toast with
     | Some modal, Some { level = Model.Toast_warning; _ } ->
         not modal.submitting && Option.is_some modal.error
         && modal.fields = (Option.get first.inline_modal).fields
     | _ -> false);
  let second, later = send uncertain in
  List.iter (fun owner ->
      let still_waiting = answer second owner (Ok ()) in
      Alcotest.(check bool) "a slash command or an older answer cannot close a later form" true
        (id <> later && still_waiting.inline_modal = second.inline_modal))
    [ id; None ];
  Alcotest.(check bool) "only this form's acknowledgement closes it" true
    (Option.is_none (answer second later (Ok ())).inline_modal)

let check_browser_receipts ~now (opened : Model.t) =
  let open Wire_browser_lane in
  let send (m : Model.t) =
    let pending, commands = Update.step ~now m (Msg.Key_event (key Keymap.Input.Enter)) in
    let identity = List.find_map (function
      | Cmd.Http_post { req = Cmd.Post_browser_interact
           { modal_submission_id = Some id; client_id; tab_id; expected_url; action;
             selector = Some "#go"; _ }; _ } ->
          Some (id, Interaction { client_id; tab_id; expected_url; action })
      | _ -> None) commands in
    match identity with
    | Some (id, request) -> pending, id, request
    | None -> Alcotest.fail "expected the browser form to dispatch the selected interaction"
  in
  let selection = Option.get opened.inline_modal
    |> Modal_form.modal_cycle_field ~delta:1
    |> Modal_form.modal_update_active_field (fun _ -> "#go")
  in
  let pending, id, request = send { opened with inline_modal = Some selection } in
  let answer (m : Model.t) owner operation result =
    let reply = Msg.Reply_browser_op_receipt { modal_submission_id = owner; request = operation; result } in
    let next, commands = Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply }) in
    Alcotest.(check bool) "no implicit replay" false
      (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands);
    next
  in
  let result json =
    decode_browser_op_receipt ~request (Yojson.Safe.from_string json)
    |> Result.map_error (fun s -> Msg.Decode_error s)
  in
  let reply json = answer pending (Some id) request (result json) in
  let success (m : Model.t) =
    match m.toast with Some { level = Model.Toast_success; _ } -> true | Some _ | None -> false
  in
  let require_open label (m : Model.t) =
    match m.inline_modal with
    | Some modal ->
        Alcotest.(check (pair bool bool)) label (false,true)
          (modal.submitting, Option.is_some modal.error);
        Alcotest.(check bool) "no success notice" false (success m)
    | None -> Alcotest.fail "unconfirmed interaction closed the form"
  in
  let denied = reply {|{"ok":false,"error":"not available"}|} in
  require_open "refusal" denied;
  require_open "deferred" (reply {|{"ok":false,"status":"deferred"}|});
  require_open "malformed success" (reply {|{"ok":"true","data":{}}|});
  require_open "different tab"
    (reply {|{"ok":true,"data":{"clientId":"cl-1","tabId":3,"action":"click"}}|});
  require_open "another workspace"
    (reply {|{"ok":true,"data":{"clientId":"cl-1","browserSpace":{"id":5},"tabId":7,"action":"click"}}|});
  let confirmed = result {|{"ok":true,"data":{"clientId":"cl-1","tabId":7,"action":"click"}}|} in
  let done_ = answer pending (Some id) request confirmed in
  Alcotest.(check (pair bool bool)) "only its own confirmation closes the form" (true,true)
    (Option.is_none done_.inline_modal, success done_);
  let later, later_id, _ = send denied in
  Alcotest.(check bool) "same action has a new identity" false (id = later_id);
  let still_waiting (m : Model.t) =
    Option.exists (fun (modal : Model.inline_modal_state) ->
      modal.submitting && modal.submission_id = later_id) m.inline_modal
  in
  Alcotest.(check bool) "old receipt cannot close a later submission" true
    (still_waiting (answer later (Some id) request confirmed));
  Alcotest.(check bool) "a slash command has no form" true
    (still_waiting (answer later None Command (Ok Command_completed)))

let suites =
  [ ( "runtime_editor_authority"
    , [ Alcotest.test_case "Declaration reads and writes belong to one submission" `Quick test_declaration_submissions
      ; Alcotest.test_case "exact skill mutation reference" `Quick test_skill_mutation_reference
      ; Alcotest.test_case "preset access recheck" `Quick test_preset_denial_refresh
      ] )
  ; ( "skills_and_addons"
    , [ Alcotest.test_case
            "Wave 4 Layer 3: Skills Editor/CRUD, Prompts, Presets, Runtime Params & Async Requests"
            `Quick (fun () ->
              let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
              let ref_json =
                `Assoc
                  [
                    ( "identity"
                    , `Assoc
                        [
                          ("source_id", `String "workspace");
                          ("package_id", `String "ocaml-coding");
                          ("name", `String "ocaml-coding");
                        ] );
                    ("content_revision", `String "rev-1");
                  ]
              in
              let snap : Wire_skills.skills_snapshot =
                {
                  state = "ready";
                  snapshot_revision = Some "snap-1";
                  surfaces =
                    [
                      {
                        reference = "ocaml-coding";
                        reference_json = Some ref_json;
                        kind = Wire_skills.Skill_instruction;
                        summary = Some "OCaml pre-flight";
                        error = None;
                      };
                    ];
                  shadows = [];
                  rejections = [];
                }
              in
              let m1, _ =
                Update.step ~now:t0 m0
                  (Msg.Http_reply
                     { epoch = m0.epoch; reply = Msg.Reply_skills (Ok snap) })
              in
              let run_slash m cmd_str =
                match Slash.parse cmd_str with
                | Ok p -> Update.execute_slash ~now:t0 m p
                | Error _ -> Alcotest.fail ("slash parse failed: " ^ cmd_str)
              in
              (* /skill refresh emits Post_skills_refresh *)
              let _, cmds_ref = run_slash m1 "/skill refresh" in
              Alcotest.(check bool) "/skill refresh emits Post_skills_refresh"
                true
                (List.exists
                   (function
                     | Cmd.Http_post { req = Cmd.Post_skills_refresh; _ } -> true
                     | _ -> false)
                   cmds_ref);
              (* /skill read pushes Skill_dive and emits Post_skill_editor_read *)
              let m_dive, cmds_read = run_slash m1 "/skill read ocaml-coding" in
              Alcotest.(check bool) "/skill read pushes Skill_dive" true
                (Model.active_inspector m_dive
                 = Some (Nav.Skill_inspector "ocaml-coding"));
              Alcotest.(check bool) "Skill_dive fetches Post_skill_editor_read"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_skill_editor_read
                               { reference = "ocaml-coding"; _ };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_read);
              (* /skill delete opens 2-step confirmation modal; requires DELETE *)
              let m_del, _ = run_slash m1 "/skill delete ocaml-coding" in
              let m_del_bad, cmds_del_bad =
                Update_nav_submit.submit_inline_modal ~now:t0 m_del
              in
              Alcotest.(check bool) "Skill_delete_confirm rejects blank" false
                (List.exists
                   (function
                     | Cmd.Http_delete { req = Cmd.Delete_skill_editor _; _ } ->
                         true
                     | _ -> false)
                   cmds_del_bad);
              let m_del_typed =
                match m_del_bad.inline_modal with
                | Some modal ->
                    {
                      m_del_bad with
                      inline_modal =
                        Some
                          (Modal_form.modal_update_active_field
                             (fun _ -> "DELETE") modal);
                    }
                | None -> Alcotest.fail "expected Skill_delete_confirm modal"
              in
              let _, cmds_del_ok =
                Update_nav_submit.submit_inline_modal ~now:t0 m_del_typed
              in
              Alcotest.(check bool)
                "Skill_delete_confirm emits Delete_skill_editor on DELETE" true
                (List.exists
                   (function
                     | Cmd.Http_delete
                         {
                           req =
                             Cmd.Delete_skill_editor
                               {
                                 reference = "ocaml-coding";
                                 confirmed = true;
                                 _;
                               };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_del_ok);
              (* /prompt set & clear write over what the list shows, so without
                 the list they read it. *)
              let prompt_writes cmds =
                List.filter_map
                  (function
                    | Cmd.Http_post
                        {
                          req =
                            Cmd.Post_prompt_override
                              { write; modal_submission_id = None };
                          _;
                        } ->
                        Some write
                    | _ -> None)
                  cmds
              in
              let commands =
                [ "/prompt set system.hello hi there"; "/prompt clear system.hello" ]
              in
              List.iter
                (fun command ->
                  let _, cmds = run_slash m1 command in
                  Alcotest.(check bool) (command ^ " reads the unread list") true
                    (prompt_writes cmds = []
                    && List.exists
                         (function
                           | Cmd.Http_get { req = Cmd.Get_prompts; _ } -> true
                           | _ -> false)
                         cmds))
                commands;
              let hello : Wire_prompts.saved_text =
                {
                  node_id = "text-1";
                  key = "system.hello";
                  value = "hello";
                  held_back_reason = None;
                  default_moved = false;
                  revision = "r-1";
                }
              in
              let prompt_item ?saved key effective : Wire_prompts.prompt_item =
                {
                  node_id = "prompt-" ^ key;
                  key;
                  category = "system";
                  operator_surface = "primary";
                  description = "";
                  effective;
                  source = Prompts_graphql_t.(if Option.is_some saved then OVERRIDE else FILE);
                  saved;
                  revision = "r-1";
                  template_variables = [];
                }
              in
              let hello_prompt =
                prompt_item ~saved:hello "system.hello" "hello"
              in
              let dropped =
                {
                  hello with
                  node_id = "text-2";
                  key = "system.dropped";
                  held_back_reason = Some "no such prompt";
                }
              in
              let m_prompts =
                {
                  m1 with
                  runtime =
                    Runtime_prompts_store.apply_prompts_catalog ~observed_at:t0
                      {
                        prompts = [ hello_prompt; prompt_item "keeper" "" ];
                        held_back = [ dropped ];
                      }
                      m1.runtime;
                }
              in
              List.iter
                (fun (command, writes) ->
                  let _, cmds = run_slash m_prompts command in
                  Alcotest.(check bool) command true (prompt_writes cmds = writes))
                [
                  ( "/prompt set system.hello hi there"
                  , [ Wire_prompts.Save { prompt = hello_prompt; value = "hi there" } ] );
                  ("/prompt clear system.hello", [ Wire_prompts.Clear hello ]);
                  ("/prompt clear system.dropped", [ Wire_prompts.Clear dropped ]);
                  ("/prompt clear keeper", []);
                  ("/prompt set system.dropped hi", []);
                ];
              (* /preset list jumps to Tools_prompts_presets and fetches prompts/presets/async *)
              let m_pr, cmds_pr = run_slash m1 "/preset list" in
              Alcotest.(check bool) "Tools_prompts_presets fetches Get_prompts"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_prompts; _ } -> true
                     | _ -> false)
                   cmds_pr);
              Alcotest.(check bool) "Tools_prompts_presets fetches Get_presets"
                true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_presets; _ } -> true
                     | _ -> false)
                   cmds_pr);
              Alcotest.(check bool)
                "Tools_prompts_presets fetches Get_async_requests" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_async_requests; _ } -> true
                     | _ -> false)
                   cmds_pr);
              (* 403 silent auth latch on Get_async_requests *)
              let m_403, _ =
                Update.step ~now:t0 m_pr
                  (Msg.Http_reply
                     {
                       epoch = m_pr.epoch;
                       reply =
                         Msg.Reply_async_requests
                           (Error
                              (Msg.Http_error
                                 { status = 403; body = "admin only"; api_error = None }));
                     })
              in
              Alcotest.(check bool) "async_requests_auth_denied latched" true
                m_403.runtime.async_requests_auth_denied;
              let vf_403 = View_fetches.fetches_for_current_view m_403 in
              Alcotest.(check bool) "403 latched async-requests not refetched"
                false
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_async_requests; _ } -> true
                     | _ -> false)
                   vf_403);
              (* /preset restore & delete *)
              let _, cmds_rst = run_slash m1 "/preset restore baseline" in
              Alcotest.(check bool) "/preset restore emits Post_preset_restore"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_preset_restore { name = "baseline" }; _ }
                       ->
                         true
                     | _ -> false)
                   cmds_rst);
              let m_prompt, _ =
                Nav_forms.open_inline_modal m_prompts
                  (Nav.Prompt_override_form { key = "keeper" })
              in
              let first = "  line1\nPrintf.printf \"hi\\n\"" in
              let tail = "  indented  \n" in
              let m_prompt, _ =
                Update.step ~now:t0 m_prompt (Msg.Paste_text first)
              in
              let m_prompt, newline_cmds =
                Update.step ~now:t0 m_prompt
                  (Msg.Key_event (key ~shift:true Keymap.Input.Enter))
              in
              Alcotest.(check bool) "Shift+Enter only edits the prompt" true
                (List.is_empty newline_cmds);
              let m_prompt, fallback_cmds =
                Update.step ~now:t0 m_prompt
                  (Msg.Key_event (key ~ctrl:true (Keymap.Input.Char "j")))
              in
              Alcotest.(check bool) "Ctrl+J also edits without submitting" true
                (List.is_empty fallback_cmds);
              let m_prompt, _ =
                Update.step ~now:t0 m_prompt (Msg.Paste_text tail)
              in
              let _, cmds_prompt =
                Update.step ~now:t0 m_prompt (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check (option string)) "submit keeps newlines and literal escapes"
                (Some (first ^ "\n\n" ^ tail))
                (List.find_map
                   (function
                     | Cmd.Http_post
                         { req =
                             Cmd.Post_prompt_override
                               {
                                 write =
                                   Wire_prompts.Save
                                     { prompt = { key = "keeper"; _ }; value };
                                 modal_submission_id = Some _;
                               };
                           _ } ->
                         Some value
                     | _ -> None)
                   cmds_prompt);
              (* P1-1 & P1-2: Real Msg.Key_event tests for [n]/[a]/[x]/[R] hotkeys *)
              let press ch m_in =
                let m_next, cmds = Update.step ~now:t0 m_in (Msg.Key_event (char_key ch)) in
                (m_next, cmds)
              in
              let m_skills_view =
                let nav =
                  {
                    m1.nav with
                    workspace = Nav.Runtime;
                    inspector = None;
                    overlay = None;
                    pane_index = 1;
                  }
                in
                let runtime =
                  m1.runtime
                  |> Runtime_state.set_tab Nav.Runtime_tools_usage
                  |> Runtime_state.set_tools_subview
                       Runtime_state.Tools_keeper_skills
                  |> Runtime_skills_store.apply_skill_editor_sources ~observed_at:t0
                       [ "workspace" ]
                in
                { m1 with nav; runtime }
              in
              let m_new_sk, _ = press "n" m_skills_view in
              Alcotest.(check bool) "[n] on Tools_keeper_skills opens Skill_create_form"
                true
                (match m_new_sk.inline_modal with
                | Some { kind = Nav.Skill_create_form; _ } -> true
                | _ -> false);
              Alcotest.(check string) "[n] prefills source_id from skill_editor_sources"
                "workspace"
                (match m_new_sk.inline_modal with
                | Some modal -> Modal_form.modal_field_value ~key:"source_id" modal
                | None -> "");
              let _, cmds_ref_k = press "R" m_skills_view in
              Alcotest.(check bool) "[R] on Tools_keeper_skills emits Post_skills_refresh"
                true
                (List.exists
                   (function
                     | Cmd.Http_post { req = Cmd.Post_skills_refresh; _ } -> true
                     | _ -> false)
                   cmds_ref_k);
              (* P2-4: Read-only skill blocks [e] and [x] with warning toast *)
              let ro_loaded : Wire_skills.skill_editor_loaded =
                {
                  reference = "my-skill";
                  reference_json = ref_json;
                  snapshot_revision = "rev-1";
                  source_text = "# Read Only";
                  access = Wire_skills.Skill_read_only;
                }
              in
              let m_ro_dive =
                let m_d, _ =
                  Nav_open.open_inspector m_skills_view
                    (Nav.Skill_inspector "my-skill")
                in
                {
                  m_d with
                  runtime =
                    Runtime_skills_store.apply_skill_editor_loaded ~observed_at:t0
                      ~reference:"my-skill" ro_loaded m_d.runtime;
                }
              in
              let m_ro_e, _ = press "e" m_ro_dive in
              Alcotest.(check bool) "[e] on read-only skill does not open modal"
                true (Option.is_none m_ro_e.inline_modal);
              let m_ro_x, _ = press "x" m_ro_dive in
              Alcotest.(check bool) "[x] on read-only skill does not open modal"
                true (Option.is_none m_ro_x.inline_modal);
              let m_ro_n, _ = press "n" m_ro_dive in
              Alcotest.(check bool) "[n] on Skill_dive opens Skill_create_form"
                true
                (match m_ro_n.inline_modal with
                | Some { kind = Nav.Skill_create_form; _ } -> true
                | _ -> false);
              (* P1-1, P1-2, P1-5, P1-6: Sec_presets [n], [a], /preset show idx>0, 403 latch *)
              let presets_snap : Wire_presets.presets_listing =
                {
                  presets =
                    [
                      {
                        name = "alpha";
                        description = "first";
                        created_at = "2026-11-24T00:00:00Z";
                        override_count = 1;
                        override_keys = [ "k1" ];
                        keepers = [ "alice" ];
                        assignment_count = 1;
                        lane_count = 1;
                      };
                      {
                        name = "beta";
                        description = "second";
                        created_at = "2026-11-24T01:00:00Z";
                        override_count = 2;
                        override_keys = [ "k1"; "k2" ];
                        keepers = [ "alice"; "bob" ];
                        assignment_count = 2;
                        lane_count = 1;
                      };
                    ];
                  unreadable = [];
                }
              in
              let m_presets =
                let m_p, _ = run_slash m1 "/preset list" in
                {
                  m_p with
                  runtime =
                    Runtime_prompts_store.apply_presets_listing ~observed_at:t0
                      presets_snap m_p.runtime;
                }
              in
              let m_show_beta, cmds_beta = run_slash m_presets "/preset show beta" in
              Alcotest.(check int) "/preset show beta selects index 1" 1
                m_show_beta.runtime.pp_selected_index;
              Alcotest.(check bool) "/preset show beta fetches beta" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_preset_show { name = "beta" }; _ }
                       ->
                         true
                     | _ -> false)
                   cmds_beta);
              let m_pr_new, _ = press "n" m_show_beta in
              Alcotest.(check bool) "[n] on Sec_presets opens Preset_create_form"
                true
                (match m_pr_new.inline_modal with
                | Some { kind = Nav.Preset_create_form; _ } -> true
                | _ -> false);
              check_preset_receipts ~now:t0 m_pr_new;
              (* The first [a] opens the detail, which asks. The second restores. *)
              let restores_beta =
                List.exists (function
                  | Cmd.Http_post
                      { req = Cmd.Post_preset_restore { name = "beta" }; _ } ->
                      true
                  | _ -> false)
              in
              let detail_says needle m =
                List.exists
                  (fun (line : Detail_text.styled_line) ->
                    Text_util.contains_ci ~needle line.text)
                  (Runtime_detail_lines.runtime_pp_detail_lines ~width:200 m)
              in
              let asks (m : Model.t) =
                match m.runtime.preset_restore with
                | Some ("beta", Runtime_state.Restore_asked) -> true
                | Some _ | None -> false
              in
              let answered (m : Model.t) reply =
                fst
                  (Update.step ~now:t0 m
                     (Msg.Http_reply { epoch = m.epoch; reply }))
              in
              let m_opened, cmds_opened = press "a" m_show_beta in
              Alcotest.(check (pair int bool))
                "the first [a] goes to the detail and restores nothing" (1, false)
                (m_opened.nav.pane_index, restores_beta cmds_opened);
              Alcotest.(check bool) "[a] restores nothing before the detail is read"
                false
                (restores_beta (snd (press "a" m_opened)));
              let m_asked =
                answered m_opened
                  (Msg.Reply_preset_detail
                     {
                       name = "beta";
                       result =
                         Ok
                           {
                             Wire_presets.name = "beta";
                             description = "second";
                             created_at = "2026-11-24T01:00:00Z";
                             directory = "/w/.masc/presets/beta";
                             saved_settings_status = "differs";
                             saved_settings_reason = None;
                             default_prompts_status = "matches";
                             default_prompts_changes_count = 0;
                             override_keys = [ "k1"; "k2" ];
                             keeper_files = [ "alice"; "bob" ];
                             assignments = [];
                             lane_ids = [];
                             jobs_back_to_default = Some [];
                           };
                     })
              in
              Alcotest.(check bool) "the detail asks" true (asks m_asked);
              let m_left, _ =
                Update.step ~now:t0 m_asked
                  (Msg.Key_event (key Keymap.Input.Escape))
              in
              let m_again, cmds_again = press "a" m_left in
              Alcotest.(check (triple bool bool bool))
                "Esc takes the question back, and the next [a] asks anew"
                (false, false, true)
                (asks m_left, restores_beta cmds_again, asks m_again);
              let m_sent, cmds_sent = press "a" m_asked in
              Alcotest.(check (pair bool bool)) "the second [a] restores beta"
                (true, false)
                (restores_beta cmds_sent, asks m_sent);
              Alcotest.(check (triple bool bool bool))
                "no other restore goes out before the answer" (true, false, false)
                ( (match m_sent.runtime.preset_restore with
                  | Some ("beta", Runtime_state.Restore_sent) -> true
                  | Some _ | None -> false)
                , restores_beta (snd (press "a" m_sent))
                , restores_beta (snd (run_slash m_sent "/preset restore beta")) );
              let why =
                "runtime.exact_output_lanes.librarian_exact: no account that is \
                 on answers step 1, so connect one of codex or turn it on"
              in
              let m_failed =
                answered m_sent
                  (Msg.Reply_preset_restore
                     {
                       name = "beta";
                       result =
                         Error
                           (Msg.Http_error
                              {
                                status = 422;
                                body = "";
                                api_error =
                                  Some
                                    {
                                      code =
                                        Wire_common.Other_code
                                          "model_settings_refused";
                                      message = why;
                                      field = None;
                                      expected_instance = None;
                                      observed_instance = None;
                                      observed_workspace_sha256 = None;
                                    };
                              });
                     })
              in
              Alcotest.(check (pair bool bool))
                "the whole reason stays in the detail, over a refresh too"
                (true, true)
                ( detail_says why m_failed
                , detail_says why (fst (press "r" m_failed)) );
              let m_no_such =
                answered
                  (fst (run_slash m_show_beta "/preset restore betta"))
                  (Msg.Reply_preset_restore
                     {
                       name = "betta";
                       result =
                         Error
                           (Msg.Http_error
                              {
                                status = 400;
                                body =
                                  {|{"ok":false,"error":"preset not found: betta"}|};
                                api_error = None;
                              });
                     })
              in
              Alcotest.(check bool)
                "a name the list does not hold has the reason in the toast" true
                (match m_no_such.toast with
                | Some { level = Model.Toast_error; message; _ } ->
                    Text_util.contains_ci ~needle:"preset not found: betta"
                      (Say.resolve Say.Lang_ko message)
                | Some _ | None -> false);
              List.iter
                (fun (label, error, check_state) ->
                  let m, cmds =
                    Update.step ~now:t0 m_sent
                      (Msg.Http_reply
                         {
                           epoch = m_sent.epoch;
                           reply =
                             Msg.Reply_preset_restore
                               { name = "beta"; result = Error error };
                         })
                  in
                  Alcotest.(check (pair bool bool))
                    (label ^ " is no failed restore, and the settings are read again")
                    (true, true)
                    ( check_state m.runtime.preset_restore
                    , List.exists
                        (function
                          | Cmd.Http_get { req = Cmd.Get_presets; _ } -> true
                          | _ -> false)
                        cmds ))
                [
                  ( "a late answer"
                  , Msg.Transport
                      (Health.Timeout_detail
                         {
                           phase = Health.Timeout_response;
                           after_sec = Some 12.0;
                           path = Some Wire_presets.preset_restore_path;
                         })
                  , function
                    | Some ("beta", Runtime_state.Restore_unknown _) -> true
                    | Some _ | None -> false );
                  ( "an answer nobody can read"
                  , Msg.Decode_error "report: no field runtime"
                  , function
                    | Some ("beta", Runtime_state.Restore_unknown _) -> true
                    | Some _ | None -> false );
                ];
              let m_done =
                answered m_sent
                  (Msg.Reply_preset_restore
                     {
                       name = "beta";
                       result =
                         Ok
                           {
                             Wire_presets.restored = "beta";
                             autosave = "_autosave";
                             runtime_outcome =
                               Wire_presets.Preset_runtime_committed
                                 {
                                   comments_lost = false;
                                   warnings = [ Preset_jobs_kept "busy" ];
                                 };
                             overrides_applied_count = 2;
                             instructions_applied_count = 1;
                             skipped = [ ("bob", "no keeper TOML") ];
                           };
                     })
              in
              Alcotest.(check (pair bool bool))
                "a skipped Keeper is a warning, and the detail says why"
                (true, true)
                ( (match m_done.toast with
                  | Some { level = Model.Toast_warning; _ } -> true
                  | Some _ | None -> false)
                , detail_says "bob: no keeper TOML" m_done );
              Alcotest.(check bool) "and so is a job on the settings from before"
                true
                (detail_says "busy" m_done);
              let m_renewed, _ =
                Update.step ~now:t0 m_sent (Msg.Server_start_result (Ok ()))
              in
              Alcotest.(check bool)
                "a new session drops the answer, so the outcome is not known" true
                (match m_renewed.runtime.preset_restore with
                | Some ("beta", Runtime_state.Restore_unknown _) -> true
                | Some _ | None -> false);
              let autosave =
                {
                  (List.hd presets_snap.presets) with
                  name = "_autosave";
                  description = "state before restoring beta";
                }
              in
              Alcotest.(check bool)
                "the first [_autosave] in the list leaves beta selected" true
                (detail_says "bob: no keeper TOML"
                   (answered m_done
                      (Msg.Reply_presets
                         (Ok
                            {
                              presets_snap with
                              presets = autosave :: presets_snap.presets;
                            }))));
              let m_p403, _ =
                Update.step ~now:t0 m_pr
                  (Msg.Http_reply
                     {
                       epoch = m_pr.epoch;
                       reply =
                         Msg.Reply_presets
                           (Error
                              (Msg.Http_error
                                 { status = 403; body = "read_auth"; api_error = None }));
                     })
              in
              Alcotest.(check bool) "presets_auth_denied latched on 403" true
                m_p403.runtime.presets_auth_denied;
              Alcotest.(check bool) "403 latched presets not refetched" false
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_presets; _ } -> true
                     | _ -> false)
                   (View_fetches.fetches_for_current_view m_p403)))
      ; Alcotest.test_case
            "Wave 4 Layer 4: Internal job run detail, Add-ons & Browser Operator"
            `Quick (fun () ->
              let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
              let m1 =
                {
                  m0 with
                  nav = { m0.nav with workspace = Nav.Runtime; pane_index = 0 };
                  runtime =
                    m0.runtime
                    |> Runtime_state.set_tab Nav.Runtime_job_runs
                    |> Runtime_lane_runs_store.apply_exact_lane_runs ~observed_at:t0
                         [
                           {
                             run_id = "run-42";
                             lane = "verifier";
                             status =
                               Wire_lane_runs.Exact_output
                                 Wire_lane_runs.Exact_succeeded;
                             started_at_unix = 1700000000.0;
                             subject_id = Some "task-1";
                           };
                         ];
                }
              in
              let press ch m =
                let m', cmds = Update.step ~now:t0 m (Msg.Key_event (char_key ch)) in
                (m', cmds)
              in
              let type_text text m =
                String.fold_left (fun next c -> fst (press (String.make 1 c) next)) m text
              in
              let enter m = Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Enter)) in
              let posts cmds =
                List.filter_map (function Cmd.Http_post { req; _ } -> Some req | _ -> None)
                  cmds
              in
              let assert_removal matches_target target_id ~refresh expected m =
                let opened, initial = press "x" m in
                Alcotest.(check int) "one key issues no removal" 0 (List.length (posts initial));
                Alcotest.(check bool) "confirmation carries the selected identity" true
                  (Option.fold ~none:false ~some:(fun (modal : Model.inline_modal_state) ->
                     matches_target modal.kind) opened.inline_modal);
                let canceled, cancel_cmds = Update.step ~now:t0 opened (Msg.Key_event (key Keymap.Input.Escape)) in
                Alcotest.(check bool) "Escape cancels without any POST" true
                  (Option.is_none canceled.inline_modal && posts cancel_cmds = []);
                Alcotest.(check int) "blank confirmation issues no POST" 0
                  (List.length (posts (snd (enter opened))));
                Alcotest.(check int) "a different ID cannot confirm removal" 0
                  (List.length (posts (snd (enter (type_text "other" opened)))));
                let changed = refresh opened in
                let submitted, cmds = enter (type_text target_id changed) in
                Alcotest.(check bool) "confirmed operation remains pending until its receipt" true
                  (Option.fold ~none:false ~some:(fun (modal : Model.inline_modal_state) -> modal.submitting) submitted.inline_modal);
                match posts cmds with
                | [req] -> Alcotest.(check bool) "confirmed POST retains its original target" true (expected req)
                | _ -> Alcotest.fail "expected one confirmed POST"
              in
              let m_d, cmds_d = enter m1 in
              Alcotest.(check bool) "Enter opens the detail of run-42" true
                (Model.active_inspector m_d = Some (Nav.Exact_run_inspector "run-42"));
              Alcotest.(check bool) "Exact_run_dive fetches Get_exact_lane_run_detail" true
                (List.exists
                   (function
                     | Cmd.Http_get
                         { req = Cmd.Get_exact_lane_run_detail { run_id = "run-42" }; _ } ->
                         true
                     | _ -> false)
                   cmds_d);
              (* Stale Exact_run_dive reply dropped *)
              let m_stale, _ =
                Update.step ~now:t0 m_d
                  (Msg.Http_reply
                     {
                       epoch = m_d.epoch;
                       reply =
                         Msg.Reply_exact_lane_run_detail
                           {
                             run_id = "run-other";
                             result =
                               Ok
                                 {
                                   run_id = "run-other";
                                   run_kind = "exact_output";
                                   lane = "verifier";
                                   subject_id = None;
                                   actor = None;
                                   status = "succeeded";
                                   started_at = None;
                                   elapsed_s = None;
                                   selected_slot = None;
                                   skill_evidence_state = None;
                                   input_json = None;
                                   output_json = None;
                                   raw_json = `Assoc [];
                                 };
                           };
                     })
              in
              Alcotest.(check bool) "stale exact_run_detail ignored" true
                (Option.is_none
                   (Runtime_lane_runs_store.exact_run_detail_for ~run_id:"run-other" m_stale.runtime));
              (* Addons & Browser Operator mode *)
              let inst : Wire_lane_addons.addon_instance =
                {
                  instance_id = "inst-1";
                  addon_id = "demo-addon";
                  title = "Demo";
                  revision = "rev-1";
                  runtime_presence = Wire_lane_addons.Addon_live;
                  phase = Wire_lane_addons.Addon_observing;
                  execution_kind = Some "host_process";
                  observation_seq = 2;
                  rows_count = 3;
                  observation_pending = false;
                  visibility_kind = None;
                  visibility_keeper = None;
                  config_declaration_id = None;
                  host_cycles = None;
                  host_waiting_count = 0;
                  host_issue_kind = None;
                  resolved_image = None;
                  action_selector = Masc_tui_core.Nav.Action_choices
                   [ {action_field="kind"; action_value="ping"} ];
                }
              in
              let browser_cl : Wire_browser_lane.browser_client_row =
                {
                  client_id = "cl-1";
                  browser = "chromium";
                  version = "131";
                  engine_version = "131.0";
                  transport = "extension";
                  presence_state = Some "present";
                  presence_reason = None;
                  ownership = Some "operator";
                  space = None;
                  interactions = [];
                  last_activities = [];
                }
              in
              let tab_row : Wire_browser_lane.browser_tab_row =
                {
                  id = 7;
                  window_id = None;
                  active = true;
                  opened_by = Some Wire_browser_lane.Tab_origin_agent;
                  title = "Demo";
                  label = None;
                  url = "https://example.com";
                  dialog_present = false;
                  dialog_kind = None;
                }
              in
              let m_ab =
                {
                  m1 with
                  nav = { m1.nav with pane_index = 0 };
                  runtime =
                    m1.runtime
                    |> Runtime_state.set_tab Nav.Runtime_addons_browser
                    |> Runtime_addons_store.apply_lane_addons ~observed_at:t0
                         {
                           configuration_complete = true;
                           instances = [ inst ];
                           declarations = [];
                           issues = [];
                         }
                    |> Runtime_browser_store.apply_browser_lane ~observed_at:t0
                         {
                           ok = true;
                           available = true;
                           inventory_complete = true;
                           client_count = 1;
                           issue_count = 0;
                           automatic_browse_ok = true;
                           clients = [ browser_cl ];
                           issues = [];
                           detail = None;
                         }
                    |> Runtime_browser_store.apply_browser_tabs ~observed_at:t0
                         ~client_id:"cl-1"
                         (Wire_browser_lane.Tabs_read {
                           client_id = "cl-1"; space_id = None;
                           coverage = All_tabs;
                           tabs = [ tab_row ];
                         });
                }
              in
              Alcotest.(check bool) "Addons_browser fetches addon asks" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_lane_addon_asks _; _ } -> true
                     | _ -> false)
                   (View_fetches.fetches_for_current_view m_ab));
              let m_ab_n, _ = press "n" m_ab in
              Alcotest.(check bool) "[n] on Addons pane opens Addon_attach_form" true
                (match m_ab_n.inline_modal with
                | Some { kind = Nav.Addon_attach_form; _ } -> true
                | _ -> false);
              let m_ab_c, _ = press "c" m_ab in
              Alcotest.(check bool) "[c] on Addons pane opens Addon_act_form" true
                (match m_ab_c.inline_modal with
                | Some
                    {
                      kind =
                        Nav.Addon_act_form
                          {
                            instance_id = "inst-1";
                            expected_incarnation = "inst-1";
                          };
                      _;
                    } ->
                    true
                | _ -> false);
              let _, cmds_obs = press "O" m_ab in
              Alcotest.(check bool) "[O] on Addons pane emits Post_lane_addon_observe" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_lane_addon_observe { instance_id = "inst-1" }; _ } ->
                         true
                     | _ -> false)
                   cmds_obs);
              let _, cmds_sl = press "D" m_ab in
              Alcotest.(check bool) "[D] on Addons pane reads the selected instance" true
                (List.exists
                   (function
                     | Cmd.Http_get
                         { req = Cmd.Get_lane_addon_slice
                               { run_id = None; instance_id = Some "inst-1"; lane_id = None }; _ } ->
                         true
                     | _ -> false)
                   cmds_sl);
              let refresh_addon (m : Model.t) =
                let snapshot = Option.get (Observed.to_option m.runtime.lane_addons) in
                let runtime = Runtime_addons_store.apply_lane_addons ~observed_at:t1
                    {snapshot with instances = [{inst with instance_id = "later-instance"}]} m.runtime in
                {m with runtime}
              in
              assert_removal
                (function Nav.Addon_detach_confirm { target = Nav.Detach_worker "inst-1"; _ } -> true | _ -> false)
                "inst-1" ~refresh:refresh_addon
                (function Cmd.Post_lane_addon_detach (Nav.Detach_worker "inst-1") -> true | _ -> false) m_ab;
              let details = { m_ab with nav = { m_ab.nav with pane_index = 1 } } in
              let _, detail_cmds = press "O" details in
              Alcotest.(check bool) "a cached browser client does not own add-on detail" false
                (List.exists (function
                   | Cmd.Http_post { req = Cmd.Post_browser_scene _; _ } -> true
                   | _ -> false) detail_cmds);
              let m_br, _ = press "t" m_ab in
              let _, cmds_br_d = press "D" m_br in
              Alcotest.(check bool) "[D] on Browser pane does NOT fetch addon slice" false
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_lane_addon_slice _; _ } -> true
                     | _ -> false)
                   cmds_br_d);
              let m_br_c, _ = press "c" m_br in
              Alcotest.(check bool) "[c] on Browser pane opens Browser_interact_form" true
                (match m_br_c.inline_modal with
                | Some
                    {
                      kind =
                        Nav.Browser_interact_form
                          {
                            client_id = "cl-1";
                            tab_id = 7;
                            expected_url = Some "https://example.com";
                          };
                      _;
                    } ->
                    true
                | _ -> false);
              check_browser_receipts ~now:t0 m_br_c;
              (* P1-1: stale Reply_lane_addon_declaration ignored when not pending *)
              let m_decl_stale, _ =
                Update.step ~now:t0 m_ab
                  (Msg.Http_reply
                     {
                       epoch = m_ab.epoch;
                       reply =
                         Msg.Reply_lane_addon_declaration
                           {
                             read_id = 1;
                             source_path = "stale.toml";
                             result =
                               Ok
                                 {
                                   file_name = "stale.toml";
                                   source_path = "stale.toml";
                                   source_text = "id = \"stale\"";
                                   source_revision = String.make 64 'b';
                                   desired_revision = None;
                                   valid = true;
                                   messages = [];
                                 };
                           };
                     })
              in
              Alcotest.(check bool) "stale addon decl reply does not hijack overlay" true
                (Option.is_none m_decl_stale.nav.overlay);
              (* P1-2: stale Reply_browser_scene for wrong client ignored *)
              let m_sc_stale, _ =
                Update.step ~now:t0 m_br
                  (Msg.Http_reply
                     {
                       epoch = m_br.epoch;
                       reply =
                         Msg.Reply_browser_scene
                           {
                             client_id = "other-client";
                             tab_id = 7;
                             result =
                               Ok (Wire_browser_lane.View_read
                                 {
                                   document_id = "d1";
                                   target = { target_client = "other-client"; target_space = None; target_tab = 7 };
                                   url = "https://other.test";
                                   title = "Other";
                                   width = 100.0;
                                   height = 100.0;
                                   scroll_x = 0.0;
                                   scroll_y = 0.0;
                                   view = "content";
                                   truncated = false;
                                   elapsed_ms = None;
                                   nodes = [];
                                 });
                           };
                     })
              in
              Alcotest.(check bool) "stale browser scene ignored" true
                (Option.is_none (Observed.to_option m_sc_stale.runtime.browser_scene));
              let _, cmds_sc = press "O" m_br in
              Alcotest.(check bool) "[O] on Browser pane emits Post_browser_scene" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_browser_scene
                               { client_id = "cl-1"; tab_id = 7; _ };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_sc);
              let _, cmds_sh = press "W" m_br in
              Alcotest.(check bool) "[W] on Browser pane emits Post_browser_screenshot" true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_browser_screenshot
                               { client_id = "cl-1"; tab_id = 7 };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_sh))
      ] )
  ]
