(* What a Work tab draws, how far its keys scroll it and which pane a click
   lands on agree with each other, whatever the size of the terminal. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_ops

let at = Clock.Mono.zero
let timestamp = "2026-12-20T00:00:00Z"
let last_line = "LASTLINE"

(* Longer than any of the panes below. *)
let long_text =
  String.concat "\n\n" (List.init 60 (Printf.sprintf "line %d") @ [ last_line ])

let goal phase : Wire_goals.goal =
  {
    id = "goal";
    title = "Goal";
    phase;
    priority = 1;
    due_date = None;
    measure = "measure";
    procedure = long_text;
    criterion_revision = None;
    criterion_verdict = Wire_goals.Criterion_valid;
    last_review_note = None;
    last_review_at = None;
    proof_refusal = Wire_goals.Proof_not_refused;
    created_at = None;
    updated_at = None;
    linked_task_count = Observed.absent;
  }

let task status : Wire_tasks.task =
  {
    id = "task";
    title = "Task";
    description = Some long_text;
    priority = 1;
    status;
    goal_link = Wire_tasks.Linked "goal";
    created_at = None;
    updated_at = None;
    unanswered_rejection = None;
  }

let awaiting_verification =
  Wire_tasks.AwaitingVerification
    {
      assignee = "alpha";
      started_at = timestamp;
      submitted_at = timestamp;
      verification_id = "request";
    }

let verification state : Wire_verification.verification_request =
  {
    request_id = "request";
    task_id = "task";
    task_title = "Task";
    submitted_by = "alpha";
    created_at_unix = None;
    completion_contract = [ "contract" ];
    required_artifacts = [ "artifact" ];
    submitted_evidence = Wire_verification.Submitted [ "evidence" ];
    evidence_projection_error = None;
    review_observation = Some { state; detail = "detail"; actor = "judge" };
  }

let coverage : Wire_verification.verification_coverage =
  {
    backlog_issue = None;
    awaiting_unresolved_total = None;
    unreadable_total = None;
    truncated = false;
  }

let ledger ~events : Wire_candle.candle_ledger =
  let granted seq keeper : Wire_candle.candle_event =
    {
      seq;
      at_unix = 0.;
      kind = Wire_candle.Candle_granted { keeper; amount_milli = 1; reason = "r" };
    }
  in
  {
    ledger_state = Wire_candle.Ledger_present;
    total_events = events;
    balance_error = None;
    policy_configuration = "policy";
    pricing_mode = "fixed";
    disabled_reason = None;
    half_life_sec = None;
    issued_milli = "1";
    burned_milli = "0";
    circulating_milli = "1";
    total_supply_milli = "1";
    active_keepers = 1;
    diagnostics =
      {
        unattributed_count = 0;
        backlog_fenced_count = 0;
        zero_linked_tasks_goals = 0;
        held_windows_count = 0;
      };
    balances = [];
    recent_events =
      List.init events (fun i ->
          granted i (if i = events - 1 then last_line else "alpha"));
  }

let gate ~decisions : Wire_gate.gate_snapshot =
  let decided i : Wire_gate.gate_resolved_row =
    {
      id = string_of_int i;
      event = "resolved";
      keeper = "alpha";
      tool = (if i = decisions - 1 then last_line else "tool");
      decision = "approve";
      decision_kind = None;
      decision_reason = None;
      decision_source = None;
      authorization_source = None;
      actor = None;
      ts = float_of_int (decisions - i);
    }
  in
  {
    generated_at = None;
    pending = [];
    pending_error = None;
    retry_meta = [];
    rules = [];
    rules_error = None;
    recent_resolved = List.init decisions decided;
    recent_resolved_error = None;
    recent_resolved_partial = false;
    hitl = None;
  }

let work ?(phase = Wire_goals.Executing) ?(status = Wire_tasks.Todo)
    ?(verifications = []) () =
  Work_store.empty
  |> Work_store.apply_planning ~observed_at:at
       { goals = [ goal phase ]; tasks = [ task status ] }
  |> Work_store.apply_verifications ~coverage ~observed_at:at verifications
  |> Work_store.apply_candle_ledger ~observed_at:at (ledger ~events:60)
  |> Work_store.apply_gate_snapshot ~observed_at:at (gate ~decisions:60)

let model tab work ~cols ~rows =
  let m =
    Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
      ~lang:Say.Lang_en ()
  in
  {
    m with
    nav = { m.nav with workspace = Nav.Work };
    work = { (Work_store.set_tab tab work) with selected_index = 0 };
  }

let lines_drawn (m : Model.t) =
  let rect = Surface_frame.ui_body_rect m in
  let grid = Cell_grid.create ~cols:rect.w ~rows:rect.h in
  Screen_work.render ~model:m ~cache:(Card.Cache.create ()) ~rect grid;
  List.init rect.h (fun y ->
      String.init rect.w (fun x ->
          match (Cell_grid.get grid ~x ~y).glyph with
          | Cell_grid.Ascii c -> c
          | Cell_grid.Empty | Cell_grid.Braille _ | Cell_grid.Utf8 _
          | Cell_grid.Continuation ->
              ' '))

let find_text needle (m : Model.t) =
  let n = String.length needle in
  let column line =
    List.find_opt
      (fun x -> String.equal (String.sub line x n) needle)
      (List.init (Int.max 0 (String.length line - n + 1)) Fun.id)
  in
  List.find_mapi
    (fun y line -> Option.map (fun x -> (x, y)) (column line))
    (lines_drawn m)

let sizes =
  [ (80, 24); (80, 45); (100, 24); (120, 24); (120, 32); (160, 45); (220, 60) ]

let press key m = fst (Update_nav_move.apply_move m key)
let focus pane_index (m : Model.t) = { m with nav = { m.nav with pane_index } }

let click_body m (x, y) =
  let body = Pane_layout.body_rect m in
  Update.step ~now:at m
    (Msg.Mouse_event
       (Input_decoder.Left_press { col = body.x + x + 1; row = body.y + y + 1 }))
  |> fst

(* The last line of the pane is on the screen at the end of its scroll and not
   one row before it, and a click on that line focuses the pane. *)
let check_pane ~pane_of tab work =
  List.iter
    (fun (cols, rows) ->
      let label what = Printf.sprintf "%dx%d: %s" cols rows what in
      let m = model tab work ~cols ~rows in
      let pane = pane_of m in
      let at_end = press Keymap.End (focus pane m) in
      match find_text last_line at_end with
      | None -> Alcotest.fail (label "the end of the scroll hides the last line")
      | Some place ->
          Alcotest.(check bool)
            (label "one row up hides it") true
            (Option.is_none (find_text last_line (press Keymap.Up at_end)));
          Alcotest.(check int)
            (label "a click on it focuses its pane") pane
            (click_body (focus 0 at_end) place).nav.pane_index)
    sizes

let goal_detail m = if Pane_layout.work_pipeline_has_linked_card m then 2 else 1

let test_goal () =
  List.iter
    (fun phase -> check_pane ~pane_of:goal_detail Nav.Work_pipeline (work ~phase ()))
    Wire_goals.[ Executing; Dropped; Paused Resume_executing ];
  List.iter
    (fun state ->
      check_pane ~pane_of:goal_detail Nav.Work_pipeline
        (work ~verifications:[ verification state ] ()))
    Wire_verification.[ Review_approved; Review_rejected; Review_failed ]

let test_task () =
  let second _ = 1 in
  check_pane ~pane_of:second Nav.Work_tasks (work ());
  (* Awaiting a request that the read does not hold takes a row to say so. *)
  check_pane ~pane_of:second Nav.Work_tasks (work ~status:awaiting_verification ());
  check_pane ~pane_of:second Nav.Work_tasks
    (work ~status:awaiting_verification
       ~verifications:[ verification Wire_verification.Review_running ]
       ())

let test_candle () =
  check_pane ~pane_of:(fun _ -> 1) Nav.Work_candle_scorecard (work ())

(* With nothing waiting, the inbox lists what was decided before. *)
let test_past_decisions () =
  check_pane ~pane_of:(fun _ -> 0) Nav.Work_inbox (work ())

let () =
  Alcotest.run "masc_tui_work_panes"
    [
      ( "a pane scrolls to its last line, where a click focuses it"
      , [
          Alcotest.test_case "Goal detail" `Quick test_goal;
          Alcotest.test_case "Task detail" `Quick test_task;
          Alcotest.test_case "Candle events" `Quick test_candle;
          Alcotest.test_case "Past decisions" `Quick test_past_decisions;
        ] );
    ]
