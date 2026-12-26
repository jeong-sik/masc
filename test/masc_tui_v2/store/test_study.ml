open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let now = Clock.Mono.of_ns 1_000_000_000L

let key (model : Model.t) key =
  Update.step ~now model (Msg.Key_event { key; mods = Keymap.Input.no_mods })

let receive (model : Model.t) reply =
  Update.step ~now model (Msg.Http_reply { epoch = model.epoch; reply })

let notice (model : Model.t) event =
  Update.step ~now model
    (Msg.Sse_event { epoch = model.epoch; event =
      Msg.Sse_observer_delivery { cursor = None; decoded = Wire_observer.Event event } })

let questions_changed m =
  notice m (Wire_observer.Observation_changed { topic = `Installation_asks; scope = `Workspace })

let grade_changed m =
  notice m (Wire_observer.Dataset_changed { dataset = `Lane_addons; keeper = None })

let posted commands =
  List.exists (function Cmd.Http_post _ -> true | _ -> false) (Cmd.flatten commands)

let study_reads commands =
  List.filter_map (function
    | Cmd.Http_get { req = Cmd.Get_study request; _ } -> Some request
    | _ -> None) (Cmd.flatten commands)

let request commands =
  match study_reads commands with
  | [] -> Alcotest.fail "missing study read"
  | [request] -> request
  | _ :: _ :: _ -> Alcotest.fail "duplicate study reads"

let shown model =
  Option.fold ~none:None
    ~some:(fun (p : Study_session.position) -> Some p.card.item_id)
    (Study_session.current model.Model.runtime.study_session)

let session ?(auth_session = Rbac.admin_session) workspace =
  let m = Model.initial ~auth_session ~cols:112 ~rows:32 () in
  { m with nav = { m.nav with workspace } }

let presentation : Wire_lane_addons.study =
  { instance_id = "worker-7"; questions_lane = "questions";
    review_lane = "missed"; measures_lane = "totals" }

let ask : Wire_lane_addons.lane_addon_ask_row =
  { declaration_id = "learning"; ask_id = "round"; title = "Course"; asked_at = 1.;
    context = None; asked_for = None; study = Some presentation;
    questions =
      [{ question_id = "q"; header = "h"; prompt = "What changed?";
         mode = Wire_approvals.Ask_single; allow_free_text = false; free_text_hint = None;
         choices = [{ choice_id = "a"; label = "one"; description = None };
                    { choice_id = "b"; label = "two"; description = None }] }];
    resolution = Wire_approvals.Ask_open }

let with_ask m =
  fst (receive m (Msg.Reply_lane_addon_asks (Ok [ask])))

let opened m =
  let model, commands = key (with_ask m) (Keymap.Input.Function 7) in
  Alcotest.(check bool) "opening does not answer or read the keys" true
    (not (posted commands) && study_reads commands = []);
  model

let submitted () =
  let model = opened (session Nav.Knowledge) in
  let picked, _ = key model (Keymap.Input.Char "b") in
  let next, commands = key picked Keymap.Input.Enter in
  Alcotest.(check bool) "answer goes to the declaration, with its chosen id" true
    (List.exists (function
      | Cmd.Http_post { req = Cmd.Post_lane_addon_ask_answer
           { declaration_id = "learning"; ask_id = "round";
             answers = ["q", Wire_approvals.Ask_chose ["b"]] }; _ } -> true
      | _ -> false) (Cmd.flatten commands));
  next

let receipt model =
  receive model (Msg.Reply_lane_addon_ask_answer
    { declaration_id = "learning"; ask_id = "round"; result = Ok () })

let card item_id verdict : Wire_study.card =
  { item_id; topic = "Wiki"; prompt = "What changed?"; choices = ["one"; "two"];
    response = Some ["two"]; expected = Wire_study.Choices ["one"]; verdict;
    sources = [{ source_id = "wiki"; pin = "demo@1"; quote = "one" }];
    grading_problem = None; rationale = None; explanation = None }

let report review : Wire_study.report =
  { round = [card "current" Incorrect]; review; measures =
      Some { score = { n = 2; d = 3 }; participation = { n = 3; d = 4 };
             recovery = { n = 1; d = 2 } } }

let answer model (read : Wire_study.request) reply =
  receive model (Msg.Reply_study { generation = read.generation; result = Ok reply })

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
    let late = with_ask pulse in
    let next, shortcut = key late (Keymap.Input.Function 7) in
    Alcotest.(check bool) "ordinary add-ons remain readable but both question routes are private"
      true (Cmd.reads Cmd.Get_lane_addons current
            && not (Rbac_policy.can_fetch_get auth_session history)
            && not (Rbac_policy.can_fetch_get auth_session open_read)
            && slash auth_session true <> Rbac.Allowed && slash auth_session false <> Rbac.Allowed);
    Alcotest.(check bool) "bootstrap, screen refresh, notices and F7 skip private reads" true
      (List.for_all (fun commands -> not (Cmd.reads open_read commands))
         [View_fetches.bootstrap_fetches pulse; current; notified; shortcut]
       && not (Rbac_policy.can_run_keymap_action_in_model pulse Keymap.Open_addon_question)
       && Option.is_none next.nav.overlay && Option.is_none (Study_window.announced next)
       && Option.is_none (Observed.to_option next.runtime.lane_addon_asks));
    List.iter (fun active ->
      let cleared, effects = Update_session.apply_auth_session_transition
          ~now ~next_session:auth_session active in
      Alcotest.(check bool) "leaving the operator session clears both the question and grades"
        true (Option.is_none cleared.ask_modal && Option.is_none cleared.nav.overlay
              && Option.is_none (Observed.to_option cleared.runtime.lane_addon_asks)
              && cleared.runtime.study_session.page = Dormant
              && not (Cmd.reads open_read effects) && study_reads effects = []))
      [question; sheet])
    [Rbac.worker_session; Rbac.admin_pat; Rbac.worker_pat; Rbac.service_worker]

let test_answers_and_review () =
  let model = submitted () in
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
    rationale = Some "The answer omitted the second event.";
    explanation = Some "The ledger includes both events." } in
  let remaining = card "remaining" Skipped in
  let initial = report [missed; remaining] in
  let published, deferred = answer changed first (Results initial) in
  let second = request deferred in
  Alcotest.(check (option string)) "the current round comes first" (Some "current") (shown published);
  let reviewing, _ = key published Keymap.Input.Tab in
  let turned, effects = key reviewing (Keymap.Input.Char " ") in
  Alcotest.(check bool) "recalling an answer does not grade it" true
    (not reviewing.runtime.study_session.revealed && turned.runtime.study_session.revealed
     && shown turned = Some "missed" && not (posted effects));
  let reordered, _ = answer turned second (Results (report [remaining; missed])) in
  Alcotest.(check bool) "the open card follows its item" true
    (shown reordered = Some "missed" && reordered.runtime.study_session.revealed);
  let reading, reads = grade_changed reordered in
  let overturned = { missed with expected = Withheld; explanation = None } in
  let revised, _ = answer reading (request reads) (Results (report [remaining; overturned])) in
  Alcotest.(check bool) "a changed ruling needs a fresh reveal on the same question" true
    (shown revised = Some "missed" && not revised.runtime.study_session.revealed);
  let reopened, _ = key revised (Keymap.Input.Char " ") in
  let reading, reads = grade_changed reopened in
  let replaced, _ = answer reading (request reads) (Results (report [remaining])) in
  Alcotest.(check bool) "a recovered item leaves the next answer hidden" true
    (shown replaced = Some "remaining" && not replaced.runtime.study_session.revealed);
  let closed, _ = key replaced Keymap.Input.Escape in
  let _, later = grade_changed closed in
  Alcotest.(check bool) "closing returns to Knowledge and stops reading grades" true
    (Option.is_none closed.nav.overlay && Nav.equal_workspace closed.nav.workspace Nav.Knowledge
     && study_reads later = [])

let test_practice () =
  let first = card "a" Incorrect and second = card "b" Skipped in
  let target : Wire_study.target =
    { declaration_id = "learning"; ask_id = "round"; title = "Course"; study = presentation } in
  let report = report [first; second] in
  let reading, reads = Study_window.show (Snapshot target) (session Nav.Pulse) in
  let initial, _ = answer reading (request reads) (Results report) in
  let press k m =
    let next, commands = key m k in
    Alcotest.(check bool) "practice is local and leaves the published report intact" true
      (Cmd.flatten commands = [] && next.runtime.study_session.page = Grades report);
    next
  in
  let flip = press (Keymap.Input.Char " ") and enter = press Keymap.Input.Enter in
  let review = initial |> enter |> press Keymap.Input.Tab |> enter in
  Alcotest.(check bool) "Enter alone cannot skip a recall" true
    (shown review = Some "a" && not review.runtime.study_session.revealed
     && Study_session.completed review.runtime.study_session = 0);
  let again = review |> flip |> press Keymap.Input.Right in
  Alcotest.(check bool) "another try leaves the card in the deck" true
    (shown again = Some "b" && not again.runtime.study_session.revealed
     && Study_session.completed again.runtime.study_session = 0);
  let one = again |> flip |> enter in
  Alcotest.(check bool) "remembering the last card returns to the first unfinished one" true
    (shown one = Some "a" && not one.runtime.study_session.revealed
     && Study_session.completed one.runtime.study_session = 1);
  let back = one |> press Keymap.Input.Tab |> press Keymap.Input.Tab
      |> flip |> press Keymap.Input.Right in
  Alcotest.(check bool) "one remaining card can be recalled again after switching tabs" true
    (shown back = Some "a" && not back.runtime.study_session.revealed
     && Study_session.completed back.runtime.study_session = 1);
  let done_ = back |> flip |> enter in
  Alcotest.(check bool) "finishing hides the last answer" true
    (shown done_ = None && Study_session.finished done_.runtime.study_session
     && not done_.runtime.study_session.revealed);
  let restart = enter done_ in
  Alcotest.(check bool) "restart brings back all cards face down" true
    (shown restart = Some "a" && Study_session.completed restart.runtime.study_session = 0
     && not restart.runtime.study_session.revealed)

let test_history_and_failures () =
  let left, _ = key (submitted ()) Keymap.Input.Escape in
  let settled, reads = receipt left in
  Alcotest.(check bool) "late ACK does not take over the screen" true
    (Option.is_none settled.nav.overlay && study_reads reads = []);
  let latest, reads = key settled (Keymap.Input.Function 9) in
  let history = request reads in
  let target : Wire_study.target =
    { declaration_id = "learning"; ask_id = "round"; title = "Course"; study = presentation } in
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
    [ "question", [Alcotest.test_case "notice and keyboard focus" `Quick test_notice;
                   Alcotest.test_case "operator-only question reads and cache" `Quick test_operator_questions];
      "result", [Alcotest.test_case "answer, grade changes and recall" `Quick test_answers_and_review;
                 Alcotest.test_case "local review, repeat, finish and restart" `Quick test_practice;
                 Alcotest.test_case "changes during empty and failed lookups" `Quick test_change_during_lookup;
                 Alcotest.test_case "history, late replies, retries and access" `Quick test_history_and_failures] ]
