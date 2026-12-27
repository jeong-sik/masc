open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_study_fixture

let target : Wire_study.target =
  { declaration_id = "learning"; ask_id = "round"; title = "Course"; study = presentation }

let load target review model =
  let reading, reads = Study_window.show (Snapshot target) model in
  fst (answer reading (request reads) (Results (report review)))

let press k (m : Model.t) =
  let next, commands = key m k in
  Alcotest.(check bool) "practice is local and leaves the published report intact" true
    (commands = [] && next.runtime.study_session.page = m.runtime.study_session.page);
  next

let flip = press (Keymap.Input.Char " ")
let enter = press Keymap.Input.Enter
let tab = press Keymap.Input.Tab
let count (m : Model.t) = Study_session.completed m.runtime.study_session

let test_selected_miss () =
  let earlier = card "another" Skipped in
  let missed = card "selected" Incorrect in
  let selected attempt =
    let reading, reads = Study_window.show (Snapshot target) (session Nav.Pulse) in
    let report = { (report [earlier; attempt]) with round = [card "first" Correct; missed] } in
    let round, _ = answer reading (request reads) (Results report) in
    round |> press Keymap.Input.Right |> tab
  in
  let exercise = selected missed in
  Alcotest.(check bool) "Tab recalls the selected miss with the answer hidden" true
    (shown exercise = Some "selected" && not exercise.runtime.study_session.revealed);
  let back = exercise |> flip |> tab in
  Alcotest.(check bool) "the same attempt stays selected on the way back" true
    (shown back = Some "selected" && not back.runtime.study_session.revealed);
  List.iter (fun changed ->
    Alcotest.(check (option string)) "do not focus another attempt or a different ruling"
      (Some "another") (shown (selected changed)))
    [{ missed with observed_at = 2. }; { missed with judgment_id = Some "later" }]

let test_practice () =
  let initial = load target [card "a" Incorrect; card "b" Skipped] (session Nav.Pulse) in
  let review = initial |> enter |> tab |> enter in
  Alcotest.(check bool) "Enter alone cannot skip a recall" true
    (shown review = Some "a" && not review.runtime.study_session.revealed && count review = 0);
  let again = review |> flip |> press Keymap.Input.Right in
  Alcotest.(check bool) "another try leaves the card in the deck" true
    (shown again = Some "b" && not again.runtime.study_session.revealed && count again = 0);
  let one = again |> flip |> enter in
  Alcotest.(check bool) "remembering the last card returns to the first unfinished one" true
    (shown one = Some "a" && not one.runtime.study_session.revealed && count one = 1);
  let back = one |> tab |> tab |> flip |> press Keymap.Input.Right in
  Alcotest.(check bool) "one remaining card can be recalled again after switching tabs" true
    (shown back = Some "a" && not back.runtime.study_session.revealed && count back = 1);
  let done_ = back |> flip |> enter in
  Alcotest.(check bool) "finishing hides the last answer" true
    (shown done_ = None && Study_session.finished done_.runtime.study_session
     && not done_.runtime.study_session.revealed);
  let restart = enter done_ in
  Alcotest.(check bool) "restart brings back all cards face down" true
    (shown restart = Some "a" && count restart = 0
     && not restart.runtime.study_session.revealed);
  let last = press Keymap.Input.Left restart in
  let wrapped = press Keymap.Input.Right last in
  Alcotest.(check bool) "review wraps in both directions" true
    (shown last = Some "b" && shown wrapped = Some "a");
  let empty = load target [] initial |> tab |> flip |> enter in
  Alcotest.(check bool) "an empty review is not a completed practice" true
    (shown empty = None && not (Study_session.finished empty.runtime.study_session))

let test_practice_refresh () =
  let first = { (card "a" Incorrect) with judgment_id = Some "grade-1"; rationale = Some "Missing evidence" }
  and second = card "b" Skipped in
  let narrow = Model.initial ~auth_session:Rbac.admin_session ~cols:44 ~rows:14 () in
  let one = narrow |> load target [first; second] |> tab |> flip |> enter in
  Alcotest.(check bool) "a narrow overlay handles its own practice keys" true
    (count one = 1 && shown one = Some "b");
  let refreshing, reads = key one (Keymap.Input.Char "r") in
  let read = request reads in
  Alcotest.(check bool) "reload reads only the current round" true
    (not (posted reads) && read.query = Snapshot target);
  let reordered, _ = answer refreshing read (Results (report [second; first])) in
  Alcotest.(check bool) "unchanged lessons stay complete across reloads and reordering" true
    (count reordered = 1 && shown reordered = Some "b");
  let finished = reordered |> flip |> enter in
  let reconsider label changed_card other =
    let updating, reads = grade_changed finished in
    let next, effects = answer updating (request reads) (Results (report [other; changed_card])) in
    Alcotest.(check bool) label true
      (count next = 1 && shown next = Some changed_card.item_id && not next.runtime.study_session.revealed
       && not (Study_session.finished next.runtime.study_session) && not (posted effects));
    next
  in
  ignore (reconsider "an identical later attempt returns to the deck"
            { second with observed_at = 2. } first);
  let changed = reconsider "a new judgment with identical wording needs fresh recall"
      { first with judgment_id = Some "grade-2" } second in
  let pending, reads = key changed (Keymap.Input.Char "r") in
  let closed, effects = key pending Keymap.Input.Escape in
  Alcotest.(check bool) "closing drops progress even during a refresh" true
    (count closed = 0 && not (Study_window.active closed) && not (posted effects));
  let reopened = closed |> load target [first; second] |> tab in
  let stale, _ = answer reopened (request reads) (Results (report [second])) in
  Alcotest.(check bool) "the next sheet ignores earlier replies" true
    (count stale = 0 && shown stale = Some "a");
  let other = { target with declaration_id = "elsewhere" } in
  let switched = changed |> load other [second] |> tab in
  Alcotest.(check bool) "a matching item id at another installation starts fresh" true
    (count switched = 0 && shown switched = Some "b");
  let identity : Wire_common.auth_whoami =
    { principal = { kind = Human; id = "other" }; role = Admin;
      binding = { kind = Session; id = "other-session" } } in
  let logged_in, _ = receive changed (Msg.Reply_auth_whoami (Ok identity)) in
  Alcotest.(check bool) "the next operator cannot inherit practice or the old report" true
    (count logged_in = 0 && logged_in.runtime.study_session.page = Dormant
     && not (Study_window.active logged_in))
