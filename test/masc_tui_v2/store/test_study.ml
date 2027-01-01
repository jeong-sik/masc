open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_study_fixture

let test_notice () =
  List.iter (fun workspace ->
    let base = session workspace in
    let model, reads = questions_changed base in
    let asks = Cmd.Get_lane_addon_asks { include_resolved = false } in
    Alcotest.(check bool) "reads pending questions at entry and on a change" true
      (Cmd.reads asks (View_fetches.bootstrap_fetches base) && Cmd.reads asks reads);
    let waiting, _ = questions_changed model in
    let reread, catch_up = receive waiting (Msg.Reply_lane_addon_asks (Ok [ask])) in
    Alcotest.(check bool) "a notice during the read is not lost" true (Cmd.reads asks catch_up);
    let still_waiting, _ = key reread (Keymap.Input.Function 7) in
    Alcotest.(check bool) "the superseded read cannot reopen an answered question" true
      (Option.is_none (Study_window.announced reread) && Option.is_none still_waiting.ask_modal);
    let ready = with_ask reread in
    Alcotest.(check bool) "an arrival leaves the current workspace and keyboard alone" true
      (Nav.equal_workspace ready.nav.workspace workspace && Option.is_none ready.nav.overlay
       && Option.is_some (Study_window.announced ready));
    let next = opened ready in
    Alcotest.(check bool) "the footer's key opens the pending question in place" true
      (Nav.equal_workspace next.nav.workspace workspace
       && match next.ask_modal with
          | Some { lane_addon_declaration_id = Some "learning"; opens_study = true; _ } -> true
          | _ -> false))
    Nav.all_workspaces;
  let base = session Nav.Keepers in
  let drafts = base.drafts |> Drafts.set_active_keeper "k"
    |> Drafts.set_focus true |> Drafts.insert_text "draft" in
  let writing, _ = key (with_ask { base with drafts }) (Keymap.Input.Function 7) in
  Alcotest.(check bool) "an editor retains the keyboard and draft" true
    (Option.is_none writing.nav.overlay && Drafts.is_focused writing.drafts
     && String.equal (Drafts.current_draft writing.drafts).text "draft")

let test_read_notes_with_a_draft () =
  let quote = "    let x = 1;" in
  let note = { Shared_types.Study_notes.question_id = "q"; topic = "Changes";
               summary = "[Reference](https://example.org)";
               quotes = [quote; String.concat "\n" (List.init 30 (fun i -> string_of_int i))] } in
  let row = { ask with study_notes = [note] } in
  let before = opened ~row (Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 ()) in
  let picked, _ = key before (Keymap.Input.Char "a") in
  let read, opening = key picked (Keymap.Input.Char "/") in
  let view (m : Model.t) = match m.ask_modal with
    | None -> Alcotest.fail "no question"
    | Some modal -> Ask_prompt.for_viewport m modal in
  let book = view read in
  let module Markdown = Masc_tui_ui.Markdown in
  Alcotest.(check bool) "reading space grows, with literal indentation and no active links" true
    (book.height > (view picked).height && Markdown.link_first_lines book.lines = []
     && List.exists (fun (line : Markdown.rendered_line) ->
          List.exists (fun (span : Markdown.styled_span) ->
              String.equal span.text ("“" ^ quote ^ "”")) line.spans) book.lines);
  let scrolled, scrolling = key read Keymap.Input.Page_down in
  let earlier, returning = key scrolled Keymap.Input.Page_up in
  Alcotest.(check bool) "open and scroll in the supplied book without a request" true
    (opening = [] && scrolling = [] && returning = [] && earlier.ask_modal = read.ask_modal
     && match scrolled.ask_modal with
        | Some modal -> modal.notes_open && modal.study_notes = [note] && modal.prompt_scroll = book.height
        | None -> false);
  let line, _ = key scrolled (Keymap.Input.Char "J") in
  Alcotest.(check int) "also move by one line" (book.height + 1) (view line).offset;
  let back, closing = key scrolled (Keymap.Input.Char "B") in
  Alcotest.(check bool) "closing returns to this question" true
    (closing = [] && back.ask_modal = picked.ask_modal);
  let _, submission = key back Keymap.Input.Enter in
  Alcotest.(check bool) "the original answer reaches the installation" true
    (List.exists (function
       | Cmd.Http_post { req = Cmd.Post_lane_addon_ask_answer
           { declaration_id = "learning"; ask_id = "round";
             answers = ["q", Wire_approvals.Ask_chose ["a"]] }; _ } -> true
       | _ -> false) submission)

let test_notes_while_writing () =
  let q = match ask.questions with
    | [q] -> { q with allow_free_text = true; choices = [] }
    | [] | _ :: _ :: _ -> Alcotest.fail "expected one starting question" in
  let note = { Shared_types.Study_notes.question_id = q.question_id; topic = "자료";
               summary = "당시의 근거"; quotes = ["기록"] } in
  let row = { ask with questions = [q]; study_notes = [note] } in
  let type_key m ch = fst (key m (Keymap.Input.Char ch)) in
  let writing = type_key (opened ~row (session Nav.Knowledge)) "i" in
  let answer = List.fold_left type_key writing ["한"; "/"; "B"; "글"] in
  let paused, _ = key answer Keymap.Input.Escape in
  let reading = type_key paused "/" in
  let back = type_key reading "/" in
  Alcotest.(check bool) "a shortcut types text in an editor and opens the book after Escape" true
    (match answer.ask_modal, reading.ask_modal, back.ask_modal with
     | Some edit, Some book, Some closed ->
         edit.editing_free_text && not edit.notes_open && book.notes_open && not closed.notes_open
         && String.equal (Ask_modal_draft.ask_question_draft_for back closed q).free_text "한/B글"
     | _ -> false)

let test_cycle_questions () =
  let second = { ask with ask_id = "second" } in
  let other = { ask with declaration_id = "other"; asked_at = 2.; study = None } in
  let deliver m rows = fst (receive m (Msg.Reply_lane_addon_asks (Ok rows))) in
  let step (expected : Wire_lane_addons.lane_addon_ask_row) model =
    let next, commands = key model (Keymap.Input.Function 7) in
    Alcotest.(check bool) "walking the queue opens the expected question without sending anything"
      true (commands = [] && match next.ask_modal with
        | Some modal -> modal.lane_addon_declaration_id = Some expected.declaration_id
                       && String.equal modal.ask.ask_id expected.ask_id
        | None -> false);
    next
  in
  let first = deliver (session Nav.Knowledge) [other; second; ask] |> step ask in
  let stays, reads = key first (Keymap.Input.Function 9) in
  Alcotest.(check bool) "F9 cannot leave an open question for an unrelated grade" true
    (stays.ask_modal = first.ask_modal && study_reads reads = [] && not (posted reads));
  let settings, other_commands = key first (Keymap.Input.Function 10) in
  Alcotest.(check bool) "an unrelated function key reaches its global action" true
    (settings.nav.overlay = Some (Nav.Settings Nav.Settings_general_ui)
     && study_reads other_commands = [] && not (posted other_commands));
  let next = deliver first [ask; other; second] |> step second in
  let again = next |> step other |> step ask in
  let selected, _ = key again (Keymap.Input.Char "b") in
  let around = selected |> step second |> step other |> step ask in
  match around.ask_modal with
  | Some modal ->
      Alcotest.(check bool) "a picked answer is there when the walk comes back to its question" true
        (Ask_modal_draft.ask_modal_build_answers around modal
         = Ok ["q", Wire_approvals.Ask_chose ["b"]])
  | None -> Alcotest.fail "lost the current answer"

let test_operator_questions () =
  let open_read = Cmd.Get_lane_addon_asks { include_resolved = false } in
  let history = Cmd.Get_lane_addon_asks { include_resolved = true } in
  let slash session include_resolved =
    Rbac_policy.decide_slash_parsed session (Slash.Addon (Slash.Addon_asks { include_resolved }))
  in
  Alcotest.(check bool) "the operator can inspect pending and answered questions" true
    (Rbac_policy.can_fetch_get Rbac.admin_session history
     && slash Rbac.admin_session false = Rbac.Allowed && slash Rbac.admin_session true = Rbac.Allowed);
  let inbox = with_ask (session Nav.Pulse) in
  let sheet, _ = key inbox (Keymap.Input.Function 9) in
  let question = opened inbox in
  List.iter (fun auth_session ->
    let pulse = session ~auth_session Nav.Pulse in
    let addons = { pulse with nav = { pulse.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_addons_browser pulse.runtime } in
    let current = View_fetches.fetches_for_current_view ~force:true addons in
    let _, notified = questions_changed pulse in
    let shared = { ask with study = None } in
    let late, _ = receive pulse (Msg.Reply_lane_addon_asks (Ok [shared])) in
    let next, shortcut = key late (Keymap.Input.Function 7) in
    Alcotest.(check bool) "a member can read the server-filtered list but cannot answer or request grades"
      true (Cmd.reads Cmd.Get_lane_addons current && Cmd.reads open_read current
            && Rbac_policy.can_fetch_get auth_session history
            && slash auth_session true = Rbac.Allowed && slash auth_session false = Rbac.Allowed
            && Runtime_addons_store.open_lane_addon_asks next.runtime = [shared]);
    Alcotest.(check bool) "shared questions do not enter the operator study loop" true
      (List.for_all (fun commands -> study_reads commands = [] && not (posted commands))
         [notified; shortcut]
       && not (Rbac_policy.can_run_keymap_action_in_model pulse Keymap.Open_addon_question)
       && Option.is_none next.nav.overlay && Option.is_none (Study_window.announced next));
    List.iter (fun active ->
      let cleared, effects = Update_session.apply_auth_session_transition
          ~now ~next_session:auth_session active in
      Alcotest.(check bool) "leaving the operator session clears both the question and grades"
        true (Option.is_none cleared.ask_modal && Option.is_none cleared.nav.overlay
              && Option.is_none (Observed.to_option cleared.runtime.lane_addon_asks)
              && cleared.runtime.study_session.page = Dormant
              && study_reads effects = []))
      [question; sheet])
    [Rbac.worker_session; Rbac.admin_pat; Rbac.worker_pat; Rbac.service_worker]

let test_recorded_with_warning () =
  List.iter (fun result ->
    let m = submitted () in
    let next, reads = receipt ~result m in
    let lookup = request reads in
    Alcotest.(check bool) "look up the recorded answer without a new POST" true
      (not (posted reads) && Study_window.active next && Option.is_none next.ask_modal
       && Model.Ask_draft_map.is_empty next.ask_drafts
       && lookup.query = Resolve { declaration_id = "learning"; ask_id = "round" });
    Alcotest.(check bool) "delivery trouble is still reported" true
      (match next.toast with Some { level = Model.Toast_warning; _ } -> true | Some _ | None -> false);
    List.iter (fun (declaration_id, ask_id) ->
      let other, commands = receipt ~declaration_id ~ask_id ~result m in
      Alcotest.(check bool) "a different reply leaves the current draft alone" true
        (not (Study_window.active other) && not (posted commands) && study_reads commands = []
         && match other.ask_modal with
            | Some modal ->
                modal.submitting && modal.lane_addon_declaration_id = Some "learning"
                && modal.ask.ask_id = "round"
                && Ask_modal_draft.ask_modal_build_answers other modal
                   = Ok ["q", Wire_approvals.Ask_chose ["b"]]
            | None -> false))
      ["other", "round"; "learning", "other"])
    [Ok (Some { Wire_lane_addons.keeper_name = "alpha"; detail = "unavailable" });
     Error (Msg.Decode_error "malformed delivery report")]

let test_uncertain_answer () =
  let result = Error (Msg.Transport Health.Timeout) in
  let pending = submitted () in
  let _, unrelated = receipt ~declaration_id:"other" ~result pending in
  let _, refused = receipt ~result:(Error (Msg.Transport Health.Connect_refused)) pending in
  Alcotest.(check bool) "a known refusal or another installation cannot start recovery"
    true (study_reads (unrelated @ refused) = []);
  let checking, reads = receipt ~result pending in
  let first = request reads in
  let _, repeated = key checking Keymap.Input.Enter in
  Alcotest.(check bool) "a lost reply looks up only the original quiz and blocks duplicate submission"
    true (first.query = Resolve { declaration_id = "learning"; ask_id = "round" }
          && Study_window.recovery checking = Checking && not (posted (reads @ repeated)));
  let interrupted, effects = receive checking (Msg.Reply_study
    { generation = first.generation; result = Error (Msg.Transport Health.Timeout) }) in
  let retained model =
    Study_window.recovery model = Check_record
    && match model.ask_modal with
       | Some modal -> not modal.submitting
          && Ask_modal_draft.ask_modal_build_answers model modal
             = Ok ["q", Wire_approvals.Ask_chose ["b"]]
       | None -> false
  in
  Alcotest.(check bool) "failure retains the draft without polling" true
    (retained interrupted && study_reads effects = [] && not (posted effects));
  let closed, _ = receive interrupted (Msg.Reply_lane_addon_asks (Ok [])) in
  let retry, reads = key closed (Keymap.Input.Function 9) in
  let lookup = request reads in
  let target : Wire_study.target =
    { declaration_id = "learning"; ask_id = "round"; title = "Recovered"; study = presentation } in
  let left, _ = key checking Keymap.Input.Escape in
  let late, ignored = answer left first (Latest_answer (Some target)) in
  Alcotest.(check bool) "a delayed lookup cannot take over a closed screen" true
    (Option.is_none late.nav.overlay && study_reads ignored = []);
  List.iter (fun other ->
    let still_here, effects = answer retry lookup (Latest_answer other) in
    Alcotest.(check bool) "another quiz cannot claim the draft" true
      (retained still_here && study_reads effects = [] && not (posted effects)))
    [None; Some { target with declaration_id = "other" }; Some { target with ask_id = "other" }];
  let recorded owner =
    Wire_study.Recorded_awaiting_worker { declaration_id = owner; ask_id = target.ask_id } in
  let unrelated, _ = answer retry lookup (recorded "other") in
  Alcotest.(check bool) "an offline installation cannot take another draft" true (retained unrelated);
  let confirmed, checks = answer retry lookup (recorded target.declaration_id) in
  let new_check = request checks in
  let between, deferred = answer confirmed new_check (recorded target.declaration_id) in
  Alcotest.(check bool) "confirmed without a worker waits for a notice and never submits again"
    true (Study_window.active between && Option.is_none between.ask_modal
          && Model.Ask_draft_map.is_empty between.ask_drafts
          && new_check.query = lookup.query && between.runtime.study_session.page = Study_session.Loading
          && not (posted checks) && deferred = []);
  let recovered, reads = answer retry lookup (Latest_answer (Some target)) in
  Alcotest.(check bool) "F9 recovers that exact quiz even after its question closes" true
    (lookup.query = first.query && lookup.generation > first.generation
     && Study_window.active recovered && Model.Ask_draft_map.is_empty recovered.ask_drafts
     && (request reads).query = Snapshot target && not (posted reads));
  let ordinary = { ask with study = None } in
  let inbox, _ = receive (session Nav.Work) (Msg.Reply_lane_addon_asks (Ok [ordinary])) in
  let opened, _ = key inbox (Keymap.Input.Function 7) in
  let sending, _ = key (fst (key opened (Keymap.Input.Char "b"))) Keymap.Input.Enter in
  let trouble, effects = receipt ~result sending in
  let dismissed, _ = receive trouble (Msg.Reply_lane_addon_asks (Ok [])) in
  let _, pressed = key dismissed (Keymap.Input.Function 9) in
  Alcotest.(check bool) "a non-study question has no recovery action" true
    (Study_window.recovery dismissed = Unavailable && study_reads (effects @ pressed) = [])

let test_answers_and_review () =
  let disabled = { ask with study = Some Wire_lane_addons.Study_disabled } in
  let model = submitted ~row:disabled () in
  let refreshed, _ = receive model (Msg.Reply_lane_addon_asks (Ok [])) in
  let resolving, reads = receipt refreshed in
  let lookup = request reads in
  Alcotest.(check bool) "find the answered question even after it leaves the open queue" true
    (Study_window.active resolving && lookup.query = Resolve { declaration_id = "learning"; ask_id = "round" });
  let between_workers, commands = answer resolving lookup (Latest_answer None) in
  Alcotest.(check bool) "a recorded answer waits for the same installation without polling" true
    (between_workers.runtime.study_session.page = Loading && study_reads commands = []);
  let active, reads = grade_changed between_workers in
  let retry = request reads in
  Alcotest.(check bool) "the next change looks up that exact answer" true (retry.query = lookup.query);
  let replacement : Wire_study.target =
    { declaration_id = "learning"; ask_id = "round"; title = "Course";
      study = { presentation with instance_id = "worker-9" } }
  in
  let waiting, reads = answer active retry (Latest_answer (Some replacement)) in
  let first = request reads in
  Alcotest.(check bool) "read the replacement worker after it takes over"
    true (Study_window.active waiting
          && match first.query with
             | Snapshot { declaration_id = "learning"; ask_id = "round";
                          study = { instance_id = "worker-9"; _ }; _ } -> true
             | _ -> false);
  let changed, more = grade_changed waiting in
  Alcotest.(check bool) "updates during a read do not fork more reads" true
    (study_reads more = []);
  let missed = { (card "missed" Incorrect) with
    study_note = Some { topic = "Ledger"; summary = "Keep both events." };
    rationale = Some "The answer omitted the second event.";
    explanation = Some "The ledger includes both events." } in
  let remaining = card "remaining" Skipped in
  let initial = report [missed; remaining] in
  let published, deferred = answer changed first (Results initial) in
  let second = request deferred in
  Alcotest.(check (option string)) "the current round comes first" (Some "current") (shown published);
  let reviewing, _ = key published Keymap.Input.Tab in
  let turned, effects = key reviewing (Keymap.Input.Char " ") in
  let selected_note model =
    Option.bind (Study_session.current model.Model.runtime.study_session)
      (fun p -> p.card.study_note)
  in
  Alcotest.(check bool) "recalling an answer does not grade it" true
    (not reviewing.runtime.study_session.revealed && turned.runtime.study_session.revealed
     && shown turned = Some "missed" && selected_note turned = missed.study_note && not (posted effects));
  let reordered, _ = answer turned second (Results (report [remaining; missed])) in
  Alcotest.(check bool) "the open card follows its item" true
    (shown reordered = Some "missed" && reordered.runtime.study_session.revealed);
  let reading, reads = grade_changed reordered in
  let overturned = { missed with expected = Withheld; explanation = None; study_note = None } in
  let revised, _ = answer reading (request reads) (Results (report [remaining; overturned])) in
  Alcotest.(check bool) "a changed ruling needs a fresh reveal on the same question" true
    (shown revised = Some "missed" && not revised.runtime.study_session.revealed);
  let reopened, _ = key revised (Keymap.Input.Char " ") in
  Alcotest.(check bool) "the old note disappears after a reversal" true (Option.is_none (selected_note reopened));
  let reading, reads = grade_changed reopened in
  let replaced, _ = answer reading (request reads) (Results (report [remaining])) in
  Alcotest.(check bool) "a recovered item leaves the next answer hidden" true
    (shown replaced = Some "remaining" && not replaced.runtime.study_session.revealed);
  let closed, _ = key replaced Keymap.Input.Escape in
  let _, later = grade_changed closed in
  Alcotest.(check bool) "closing returns to Knowledge and stops reading grades" true
    (Option.is_none closed.nav.overlay && Nav.equal_workspace closed.nav.workspace Nav.Knowledge
     && study_reads later = [])

let test_wait_refresh () =
  let module Sheet = Study_session in
  let target : Wire_study.target =
    { declaration_id = "learning"; ask_id = "round"; title = "Course"; study = presentation } in
  let reply session (request : Wire_study.request) entry =
    let report = { (report []) with round = [entry] } in
    fst (Sheet.receive ~generation:request.generation (Ok (Wire_study.Results report)) session) in
  let publish session entry =
    match Sheet.refresh session with
    | next, Some request -> reply next request entry
    | _, None -> Alcotest.fail "expected a fresh study lookup" in
  let waiting reason =
    { (card "pending" Awaiting_judgment) with grading_problem = Some (Grade_wait reason) } in
  let sheet, first = Sheet.open_sheet (Snapshot target) Sheet.empty in
  let started = reply sheet first (waiting None) |> Sheet.scroll_by ~max_scroll:30 12 in
  let held time = waiting (Some (Model_held (Some time))) in
  let one = publish started (held "2027-01-01T01:00:00Z") in
  let changed = held "2027-01-01T01:05:00Z" in
  let two = publish one changed in
  Alcotest.(check bool) "a new wait reaches the card without moving the reader" true
    (one.scroll = started.scroll && two.scroll = started.scroll && started.scroll > 0
     && Option.map (fun (p : Sheet.position) -> p.card) (Sheet.current two) = Some changed);
  let settled = publish two (card "pending" Correct) in
  Alcotest.(check int) "a new judgment opens at the beginning" 0 settled.scroll

let test_history_and_failures () =
  let left, _ = key (submitted ()) Keymap.Input.Escape in
  let settled, reads = receipt left in
  Alcotest.(check bool) "late ACK does not take over the screen" true
    (Option.is_none settled.nav.overlay && study_reads reads = []);
  let latest, reads = key settled (Keymap.Input.Function 9) in
  let history = request reads in
  let target : Wire_study.target =
    { declaration_id = "learning"; ask_id = "round"; title = "Course"; study = presentation } in
  let dormant, none = answer latest history
      (Recorded_awaiting_worker { declaration_id = target.declaration_id; ask_id = target.ask_id }) in
  let _, resumed = grade_changed dormant in
  Alcotest.(check bool) "a new worker resumes the latest answer by id, without polling" true
    (dormant.runtime.study_session.page = Loading && study_reads none = []
     && (request resumed).query = Resolve { declaration_id = target.declaration_id; ask_id = target.ask_id });
  let reading, reads = answer latest history (Latest_answer (Some target)) in
  let pending = request reads in
  let failed, _ = receive reading (Msg.Reply_study
    { generation = pending.generation; result = Error (Msg.Decode_error "invalid data") }) in
  Alcotest.(check bool) "a failure has no invented score" true
    (match failed.runtime.study_session.page with Failed _ -> true | _ -> false);
  let retrying, reads = key failed (Keymap.Input.Char "r") in
  Alcotest.(check bool) "retry looks up the worker and cannot switch to a more recent answer"
    true ((request reads).query = Resolve { declaration_id = "learning"; ask_id = "round" });
  let stale, _ = answer retrying pending (Results (report [])) in
  Alcotest.(check bool) "a stale reply cannot replace a new read" true
    (Option.is_none (shown stale) && (request reads).generation <> pending.generation);
  let shown_again, reads = answer retrying (request reads) (Latest_answer (Some target)) in
  let first = card "first" Incorrect and selected = card "selected" Skipped in
  let published, _ = answer shown_again (request reads) (Results (report [first; selected])) in
  let review, _ = key published Keymap.Input.Tab in
  let picked, _ = key review Keymap.Input.Right in
  let changing, reads = grade_changed picked in
  let changing, _ = grade_changed changing in
  let finding, retry = receive changing (Msg.Reply_study
    { generation = (request reads).generation; result = Error (Msg.Decode_error "retired") }) in
  Alcotest.(check bool) "a retired worker during review triggers a fresh lookup without another POST"
    true (not (posted retry)
          && (request retry).query = Resolve { declaration_id = "learning"; ask_id = "round" });
  let loading, reads = answer finding (request retry) (Latest_answer (Some target)) in
  let restored, effects =
    answer loading (request reads) (Results (report [first; card "new" Skipped; selected])) in
  Alcotest.(check bool) "recovery keeps the selected review item without another refresh" true
    (shown restored = Some "selected" && study_reads effects = []);
  let worker = session ~auth_session:Rbac.worker_session Nav.Work in
  let denied, cmds = key worker (Keymap.Input.Function 9) in
  Alcotest.(check bool) "only an operator can open study" true
    (Option.is_none denied.nav.overlay && study_reads cmds = []
     && not (Rbac_policy.can_fetch_get worker.auth_session (Cmd.Get_study history)))

let test_change_during_lookup () =
  let check_query query =
    let loading, reads = Study_window.show query (session Nav.Knowledge) in
    let first = request reads in
    let changed, _ = grade_changed loading in
    let again, effects = grade_changed changed in
    Alcotest.(check bool) "coalesce notices during a lookup" true (study_reads effects = []);
    let reply model (req : Wire_study.request) result =
      receive model (Msg.Reply_study { generation = req.generation; result })
    in
    let settle outcome =
      let rereading, commands = reply again first outcome in
      let second = request commands in
      Alcotest.(check bool) "one new lookup keeps the same identity" true
        (second.generation > first.generation && second.query = query && not (posted commands));
      let settled, commands = reply rereading second outcome in
      Alcotest.(check bool) "an unchanged empty or failed lookup does not poll" true
        (settled.runtime.study_session.read = Idle && study_reads commands = [])
    in
    settle (Ok (Wire_study.Latest_answer None));
    settle (Error (Msg.Decode_error "unavailable"));
    let _, refused = reply again first (Error (Msg.Http_error { status = 403; body = ""; api_error = None })) in
    Alcotest.(check bool) "a notice cannot retry a forbidden read" true (study_reads refused = [])
  in
  check_query Wire_study.Latest;
  check_query (Wire_study.Resolve { declaration_id = "learning"; ask_id = "round" })

let () =
  Alcotest.run "study"
    [ "installation", [Alcotest.test_case "register only selected quiz sources" `Quick
                          Test_study_installation.test_register];
      "question", [Alcotest.test_case "notice and keyboard focus" `Quick test_notice;
                   Alcotest.test_case "open study notes without submitting a draft" `Quick test_read_notes_with_a_draft;
                   Alcotest.test_case "read notes while composing a Korean answer" `Quick test_notes_while_writing;
                   Alcotest.test_case "cycle waiting questions without dropping a draft" `Quick test_cycle_questions;
                   Alcotest.test_case "shared questions and operator-only study" `Quick test_operator_questions];
      "result", [Alcotest.test_case "recorded answer with delivery warning" `Quick test_recorded_with_warning;
                 Alcotest.test_case "recover a quiz when the answer reply gets lost" `Quick test_uncertain_answer;
                 Alcotest.test_case "answer, grade changes and recall" `Quick test_answers_and_review;
                 Alcotest.test_case "recall the selected miss in the same round"
                   `Quick Test_study_practice.test_selected_miss;
                 Alcotest.test_case "local review, repeat, finish and restart"
                   `Quick Test_study_practice.test_practice;
                 Alcotest.test_case "practice follows current lessons in one sheet"
                   `Quick Test_study_practice.test_practice_refresh;
                 Alcotest.test_case "changes during empty and failed lookups" `Quick test_change_during_lookup;
                 Alcotest.test_case "updating a grade wait preserves the reader's position" `Quick test_wait_refresh;
                 Alcotest.test_case "history, late replies, retries and access" `Quick test_history_and_failures] ]
