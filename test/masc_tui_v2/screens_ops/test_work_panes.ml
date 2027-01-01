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
    node_id = "node-goal";
    title = "Goal";
    phase;
    priority = 1;
    due_date = None;
    measure = "measure";
    procedure = long_text;
    criterion_revision = None;
    measurement = Masc_tui_protocol.Wire_goals.Measurement_criterion_mismatch;
    criterion_verdict = Wire_goals.Criterion_valid;
    last_review_note = None;
    last_review_at = None;
    proof = Wire_goals.Proof_idle;
    created_at = None;
    updated_at = None;
  }

let task ?(description = long_text) status : Wire_tasks.task =
  {
    id = "task";
    title = "Task";
    description = Some description;
    priority = 1;
    status;
    goal_link = Wire_tasks.Linked "goal";
    contract = None;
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
    required_artifacts = Ok [ "artifact" ];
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
    policy_configuration = Wire_candle.Configuration_enabled;
    pricing_mode = "fixed";
    half_life = Wire_candle.Half_life_off;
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
      decision_kind = Wire_gate.Gate_approved;
      decision_reason = None;
      decision_source = None;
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

let work ?(phase = Wire_goals.Executing) ?description ?(status = Wire_tasks.Todo)
    ?(verifications = []) () =
  Work_store.empty
  |> Work_store.apply_planning ~observed_at:at
       (Tui_planning_fixture.snapshot ~goals:[ goal phase ] ~tasks:[ task ?description status ])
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
  let cache = Card.Cache.create () in
  (match m.nav.inspector with
  | Some (Nav.Verification_inspector req_id) ->
      Work_dive.render ~req_id ~model:m ~cache ~rect grid
  | Some
      ( Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _
      | Nav.File_inspector _ )
  | None ->
      Screen_work.render ~model:m ~cache ~rect grid);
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
let check_pane ?(view = Fun.id) ~pane_of tab work =
  List.iter
    (fun (cols, rows) ->
      let label what = Printf.sprintf "%dx%d: %s" cols rows what in
      let m = view (model tab work ~cols ~rows) in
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

(* --- One Goal, Task or verification on the whole screen --- *)

let zoomed (m : Model.t) = { m with nav = { m.nav with zoomed = true } }

let inspecting (m : Model.t) =
  {
    m with
    nav = { m.nav with inspector = Some (Nav.Verification_inspector "request") };
  }

let rejected_at_length =
  {
    (verification Wire_verification.Review_rejected) with
    review_observation =
      Some
        {
          state = Wire_verification.Review_rejected;
          detail = long_text;
          actor = "judge";
        };
  }

let test_zoomed_task () =
  let check = check_pane ~view:zoomed Nav.Work_tasks in
  check ~pane_of:(fun _ -> 0) (work ());
  let verified =
    work ~status:awaiting_verification ~verifications:[ rejected_at_length ] ()
  in
  check ~pane_of:(fun _ -> 0) verified;
  check ~pane_of:(fun _ -> 1) (work ~description:"short" ~status:awaiting_verification
    ~verifications:[ rejected_at_length ] ())

let test_literal_task_requirements () =
  let criteria : Wire_tasks.task_contract =
    {
      completion_contract = [ "파일 이름 패턴 *test*"; "> 인용"; "명령 `ls`"; "```" ];
      required_evidence =
        [ "- [proof]: report.csv"; "board:p-proof"; "https://example.test/raw.csv";
          "[결과](https://example.test/report)" ];
    }
  in
  let guide = "https://example.test/guide" in
  let row =
    { (task ~description:("[안내](" ^ guide ^ ")") Wire_tasks.Todo) with
      contract = Some criteria }
  in
  let work =
    Work_store.apply_planning ~observed_at:at (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[ row ])
      Work_store.empty
  in
  let m = model Nav.Work_tasks work ~cols:120 ~rows:32 in
  let empty = { Wire_tasks.completion_contract = []; required_evidence = [] } in
  let prose = { row with status = awaiting_verification; contract = Some empty } in
  let prose_work =
    Work_store.apply_planning ~observed_at:at (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[ prose ])
      Work_store.empty
    |> Work_store.apply_verifications ~coverage ~observed_at:at
         [ verification Wire_verification.Review_running ]
  in
  let dive = zoomed (model Nav.Work_tasks prose_work ~cols:120 ~rows:32) in
  (match find_text "Description" dive with
   | None -> Alcotest.fail "An empty contract changed the description pane"
   | Some at ->
       Alcotest.(check int) "the description still takes focus" 0
         (click_body (focus 1 dive) at).nav.pane_index);
  Alcotest.(check bool) "empty requirements alone have no pane" false
    (Task_detail_layout.has_description { prose with description = None });
  let bp = Surface_frame.ui_bp m and inner = Surface_frame.ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let check = function
    | None -> Alcotest.fail "Missing task content"
    | Some description ->
        let lines = Task_detail_layout.description_lines ~theme description in
        let literals =
          List.concat_map (fun (line : Markdown.rendered_line) -> line.spans) lines
          |> List.filter_map (fun (span : Markdown.styled_span) ->
                 match span.hyperlink with None -> Some span.text | Some _ -> None)
        in
        List.iter
          (fun input ->
            if not (List.mem input literals) then
              Alcotest.failf "Requirement was interpreted as markup: %S" input)
          (criteria.completion_contract @ criteria.required_evidence);
        Alcotest.(check (list string)) "only the description creates a link"
          [ guide ] (List.map fst (Markdown.link_first_lines lines))
  in
  check (Task_detail_layout.of_task ~lang:m.lang ~bp inner work row).description;
  check (Task_dive_layout.of_task ~lang:m.lang ~bp inner work row).description

let test_goal_observation_links () =
  let guide = "https://example.test/guide" in
  let observation =
    Wire_goals.Measurement_reported
      { observed_value = "[4 of 6](https://example.test/count)"
      ; actor = "operator"
      ; recorded_at = timestamp
      ; evidence = "note:[report](https://example.test/report)" }
  in
  let g =
    { (goal Wire_goals.Executing) with criterion_revision = Some "r1";
      measurement = observation; procedure = "[Instructions](" ^ guide ^ ")" }
  in
  let work =
    Work_store.apply_planning ~observed_at:at (Tui_planning_fixture.snapshot ~goals:[g] ~tasks:[]) Work_store.empty
  in
  let m = model Nav.Work_pipeline work ~cols:120 ~rows:32 in
  let bp = Surface_frame.ui_bp m and inner = Surface_frame.ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let check area content =
    let lines = Goal_detail_layout.criteria_lines ~theme ~area content in
    Alcotest.(check (list string)) "only the procedure creates a link"
      [guide] (List.map fst (Markdown.link_first_lines lines))
  in
  let card = Goal_detail_layout.of_goal ~bp ~warn_links:false ~verifications:[] inner m g in
  let dive = Goal_dive_layout.of_goal ~bp ~lang:m.lang inner work g in
  check card.criteria.body card.criteria_content;
  check dive.criteria dive.criteria_content

let test_goal_progress_is_the_server_count () =
  let drawn ?(listed = true) counts =
    let g = goal Wire_goals.Executing in
    let row = task Wire_tasks.Todo in
    model Nav.Work_pipeline ~cols:140 ~rows:40
      (Work_store.apply_planning ~observed_at:at
         {
           goals = [ g ];
           tasks = (if listed then [ row; { row with id = "second" } ] else []);
           linked_counts = Ok (Wire_tasks.String_map.singleton "goal" counts);
         }
         Work_store.empty)
  in
  let shows needle m = Option.is_some (find_text needle m) in
  let counted = drawn (Ok { Wire_tasks.total = 12; done_count = 5 }) in
  Alcotest.(check bool) "five of twelve, with two rows in the list" true (shows "5/12" counted);
  let uncounted = drawn (Error "row unread") in
  Alcotest.(check bool) "the rows are no count" false (shows "0/2" uncounted);
  Alcotest.(check bool) "the card says why there is none" true (shows "row unread" uncounted);
  let left_out = Say.resolve counted.lang (Say.make ~ko:"작업 12개" ~en:"not in this list: 12") in
  let unlisted counts = drawn ~listed:false (Ok counts) in
  Alcotest.(check bool) "an empty list says how many Tasks it leaves out" true
    (shows left_out (unlisted { Wire_tasks.total = 12; done_count = 12 }));
  Alcotest.(check bool) "and nothing of a Goal without Tasks" false
    (shows left_out (unlisted { Wire_tasks.total = 0; done_count = 0 }))

let test_selected_task_requirements () =
  let criteria : Wire_tasks.task_contract =
    {
      completion_contract = [ "contract" ];
      required_evidence = "artifact" :: List.init 60 (Printf.sprintf "trace-%d");
    }
  in
  let first =
    { (task awaiting_verification) with description = None; contract = Some criteria }
  in
  let plain = { (task Wire_tasks.Todo) with id = "plain"; description = None } in
  let request =
    { (verification Wire_verification.Review_running) with
      required_artifacts = Ok [ "artifact"; "review-log" ];
      submitted_evidence = Wire_verification.Submitted [ "artifact" ];
    }
  in
  let work =
    Work_store.empty
    |> Work_store.apply_planning ~observed_at:at (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[ first; plain ])
    |> Work_store.apply_verifications ~coverage ~observed_at:at [ request ]
  in
  let selected m =
    match Work_dive_panes.subject (zoomed m) with
    | Some (Work_dive_panes.Task row as subject) ->
        let expected =
          Option.fold row.contract ~none:`Null ~some:Wire_tasks.task_contract_json
        in
        (match Work_dive_panes.raw_json subject with
         | `Assoc fields ->
             Alcotest.(check bool) "raw criteria belong to the open task" true
               (List.assoc_opt "contract" fields = Some expected)
         | _ -> Alcotest.fail "Expected a task object");
        row
    | Some (Work_dive_panes.Goal _ | Work_dive_panes.Verification _) | None ->
        Alcotest.fail "Expected a selected task"
  in
  let m = model Nav.Work_tasks work ~cols:120 ~rows:32 in
  let row = selected m in
  Alcotest.(check bool) "the task retains its original requirements" true
    (row.contract = Some criteria);
  let end_of_detail = press Keymap.End (focus 1 m) in
  Alcotest.(check bool) "requirements scroll even without a description" true
    (end_of_detail.work.detail_scroll_offset > 0);
  let dive = zoomed m in
  let end_of_task = press Keymap.End (focus 0 dive) in
  Alcotest.(check bool) "Dive can reach the remaining requirements" true
    (end_of_task.work.task_dive_desc_scroll > 0);
  let layout =
    Task_dive_layout.of_task ~lang:dive.lang ~bp:(Surface_frame.ui_bp dive)
      (Surface_frame.ui_body_rect dive) dive.work row
  in
  (match layout.verification with
   | None -> Alcotest.fail "Expected the linked submission"
   | Some { request = shown; _ } ->
       Alcotest.(check (list string)) "no repeated completion criteria" []
         shown.completion_contract;
       Alcotest.(check (result (list string) string)) "extra verification requirements remain"
         (Ok [ "review-log" ]) shown.required_artifacts;
       Alcotest.(check bool) "a requested artifact can also have been submitted" true
         (shown.submitted_evidence = request.submitted_evidence));
  Alcotest.(check bool) "opening verification still finds the full receipt" true
    (Work_store.verification_for_task ~task:row dive.work = Some request);
  let next = press Keymap.Down (focus 0 end_of_detail) in
  let next_row = selected next in
  Alcotest.(check string) "selection moved" plain.id next_row.id;
  Alcotest.(check bool) "the next task inherits no requirements" true
    (Option.is_none next_row.contract);
  Alcotest.(check int) "the previous task's scroll is cleared" 0 next.work.detail_scroll_offset;
  Alcotest.(check int) "nothing from the previous task remains to scroll" 0
    (Work_scroll_limits.work_detail_max_scroll next)

let test_open_verification () =
  check_pane ~view:inspecting
    ~pane_of:(fun _ -> 0)
    Nav.Work_tasks
    (work ~verifications:[ rejected_at_length ] ())

(* Each part of the card, and the raw JSON beside it, takes the focus when its
   own heading is clicked. *)
let test_parts_take_clicks () =
  let raw_json = "Structured Json_tree" in
  let check view tab parts =
    List.iter
      (fun ((cols, rows), show_raw_json) ->
        let m : Model.t =
          view
            (model tab ~cols ~rows
               (work ~description:"short" ~status:awaiting_verification
                  ~verifications:[ verification Wire_verification.Review_rejected ]
                  ()))
        in
        let m = { m with infra = { m.infra with show_raw_json } } in
        let drawn =
          List.filter_map
            (fun name -> Option.map (fun at -> (name, at)) (find_text name m))
            (parts @ [ raw_json ])
        in
        let label what =
          Printf.sprintf "%dx%d raw JSON %b: %s" cols rows show_raw_json what
        in
        Alcotest.(check int)
          (label "every part is a pane")
          (List.length drawn)
          (Pane_layout.focusable_pane_count m);
        List.iteri
          (fun pane (name, at) ->
            List.iter
              (fun from ->
                Alcotest.(check int)
                  (label (Printf.sprintf "a click on %s from pane %d" name from))
                  pane
                  (click_body (focus from m) at).nav.pane_index)
              (List.init (List.length drawn) Fun.id))
          drawn)
      (List.concat_map (fun size -> [ (size, false); (size, true) ]) sizes)
  in
  check zoomed Nav.Work_pipeline [ "Linked Tasks Shown"; "Verifier Runs & Evidence" ];
  check zoomed Nav.Work_tasks [ "Description"; "Verification Evidence" ];
  check inspecting Nav.Work_tasks [ "[Evidence]" ]

(* A verification and its raw JSON differ in length. Each stops at its own last
   line, so one row up from there moves what is drawn. *)
let test_parts_stop_at_their_own_end () =
  let request =
    {
      rejected_at_length with
      completion_contract = List.init 60 (Printf.sprintf "contract %d");
    }
  in
  List.iter
    (fun (cols, rows) ->
      let m =
        inspecting
          (model Nav.Work_tasks
             (work ~verifications:[ request ] ())
             ~cols ~rows)
      in
      let m = { m with infra = { m.infra with show_raw_json = true } } in
      let label pane what = Printf.sprintf "%dx%d pane %d: %s" cols rows pane what in
      Alcotest.(check int) (label 0 "the card and its JSON") 2
        (Pane_layout.focusable_pane_count m);
      List.iter
        (fun pane ->
          let start = focus pane m in
          let at_end = press Keymap.End start in
          let moves a b = lines_drawn a <> lines_drawn b in
          Alcotest.(check bool) (label pane "it scrolls") true (moves start at_end);
          Alcotest.(check bool) (label pane "one row up moves it") true
            (moves at_end (press Keymap.Up at_end)))
        [ 0; 1 ])
    [ (120, 24); (120, 32) ]

let task_name = Printf.sprintf "task-%02d"
let request_name = Printf.sprintf "request-%02d"

(* The rows of a list slide when the selection passes the last one drawn. *)
let test_zoomed_goal_lists () =
  let n = 40 in
  let tasks =
    List.init n (fun i ->
        { (task Wire_tasks.Todo) with id = task_name i; title = task_name i })
  in
  let verifications =
    List.init n (fun i ->
        {
          (verification Wire_verification.Review_running) with
          request_id = request_name i;
          task_id = task_name i;
          task_title = "t";
        })
  in
  let check ~verifications ~pane ~name =
    List.iter
      (fun (cols, rows) ->
        let work =
          Work_store.empty
          |> Work_store.apply_planning ~observed_at:at
               (Tui_planning_fixture.snapshot ~goals:[ goal Wire_goals.Executing ] ~tasks)
          |> Work_store.apply_verifications ~coverage ~observed_at:at verifications
        in
        let m = focus pane (zoomed (model Nav.Work_pipeline work ~cols ~rows)) in
        let shown =
          List.length
            (List.filter
               (fun i -> Option.is_some (find_text (name i) m))
               (List.init n Fun.id))
        in
        let first times =
          let m = List.fold_left (fun m () -> press Keymap.Down m) m (List.init times ignore) in
          if pane = 0 then m.work.goal_dive_task_scroll else m.work.goal_dive_verif_scroll
        in
        let label what = Printf.sprintf "%dx%d pane %d: %s" cols rows pane what in
        Alcotest.(check bool) (label "some rows are drawn, not all") true
          (shown > 0 && shown < n);
        Alcotest.(check int) (label "the last row drawn does not slide it") 0
          (first (shown - 1));
        Alcotest.(check int) (label "the row after it does, by one") 1 (first shown))
      sizes
  in
  check ~verifications:[] ~pane:0 ~name:task_name;
  check ~verifications ~pane:1 ~name:request_name

(* When the Task on the last row leaves the list none is selected, and the
   screen does not show the one above it. *)
let test_zoomed_task_leaves () =
  let listed ids =
    Work_store.apply_planning ~observed_at:at
      (Tui_planning_fixture.snapshot ~goals:[] ~tasks:(List.map (fun id -> { (task Wire_tasks.Todo) with id; title = id }) ids))
  in
  let m =
    zoomed
      (model Nav.Work_tasks (listed [ "first"; "second" ] Work_store.empty) ~cols:120
         ~rows:32)
  in
  let on_second = { m with work = { m.work with selected_index = 1 } } in
  let shown name m = Option.is_some (find_text name m) in
  Alcotest.(check bool) "the second Task is open" true (shown "second" on_second);
  let left = { on_second with work = listed [ "first" ] on_second.work } in
  Alcotest.(check bool) "no Task is selected" true
    (Option.is_none (Work_store.selected_task left.work));
  Alcotest.(check bool) "and none is shown" false (shown "first" left)

(* --- The list of a tab --- *)

(* The rows the list in the focused pane shows, by the number in their names. *)
let listed ~name ~count (m : Model.t) =
  let list =
    List.nth
      (Work_panes.in_focus_order ~bp:(Surface_frame.ui_bp m)
         (Surface_frame.ui_body_rect m) m)
      m.nav.pane_index
  in
  let lines =
    List.filteri (fun y _ -> y >= list.y && y < Rect.bottom list) (lines_drawn m)
    |> List.map (fun line -> String.sub line list.x list.w)
  in
  List.filter
    (fun i -> List.exists (Text_util.contains_ci ~needle:(name i)) lines)
    (List.init count Fun.id)

(* Down to the last row that is drawn, and from the end back up to the first,
   the list stays where it is. *)
let check_list ?(sizes = sizes) ?(pane = 0) tab ~prefix work =
  let count = 60 in
  let name = Printf.sprintf "%s-%02d" prefix in
  let times n key m = List.fold_left (fun m _ -> press key m) m (List.init n Fun.id) in
  List.iter
    (fun (cols, rows) ->
      let label what = Printf.sprintf "%s at %dx%d: %s" prefix cols rows what in
      let m = focus pane (model tab (work ~name ~count) ~cols ~rows) in
      let rows_of = listed ~name ~count in
      let first = rows_of m in
      let shown = List.length first in
      Alcotest.(check bool) (label "some rows are drawn, not all") true
        (shown > 0 && shown < count);
      Alcotest.(check (list int))
        (label "the last row that is drawn does not slide it")
        first
        (rows_of (times (shown - 1) Keymap.Down m));
      Alcotest.(check (list int))
        (label "the row after it does, by one")
        (List.map succ first)
        (rows_of (times shown Keymap.Down m));
      let at_end = press Keymap.End m in
      Alcotest.(check (list int))
        (label "up to its first row from the end, it stays")
        (rows_of at_end)
        (rows_of (times (shown - 1) Keymap.Up at_end)))
    sizes

let test_goals_list () =
  check_list Nav.Work_pipeline ~prefix:"goal" (fun ~name ~count ->
      let row i = { (goal Wire_goals.Executing) with id = name i; title = name i } in
      Work_store.apply_planning ~observed_at:at
        (Tui_planning_fixture.snapshot ~goals:(List.init count row) ~tasks:[])
        Work_store.empty)

(* Beside the Goals, under the Tasks of the selected one if there is one. *)
let test_verifications_list () =
  let beside_the_goals =
    List.filter
      (fun (cols, rows) ->
        Pane_layout.work_pipeline_has_linked_card
          (model Nav.Work_pipeline Work_store.empty ~cols ~rows))
      sizes
  in
  Alcotest.(check bool) "some sizes have room for it" true (beside_the_goals <> []);
  List.iter
    (fun (goals, tasks) ->
      check_list ~sizes:beside_the_goals ~pane:1 Nav.Work_pipeline ~prefix:"request"
        (fun ~name ~count ->
          let row i =
            {
              (verification Wire_verification.Review_running) with
              request_id = name i;
              task_id = name i;
              task_title = "t";
            }
          in
          Work_store.empty
          |> Work_store.apply_planning ~observed_at:at (Tui_planning_fixture.snapshot ~goals ~tasks)
          |> Work_store.apply_verifications ~coverage ~observed_at:at
               (List.init count row)))
    (let executing = goal Wire_goals.Executing in
     let linked = task Wire_tasks.Todo in
     let unlinked = { linked with goal_link = Wire_tasks.Unlinked } in
     [
       ([], []);
       ([ executing ], []);
       ([ executing ], [ linked ]);
       ([ executing ], List.init 20 (fun _ -> linked));
       ([ executing ], List.init 20 (fun _ -> unlinked));
     ])

(* A draft under the screen leaves the card beside the Goals a few rows for its
   notices, its Tasks and the verifications. *)
let test_keys_act_on_what_is_drawn () =
  let name = Printf.sprintf "request-%02d" and count = 3 in
  let request i =
    {
      (verification Wire_verification.Review_running) with
      request_id = name i;
      task_id = name i;
      task_title = "t";
    }
  in
  let linked = task Wire_tasks.Todo in
  let unlinked = { linked with goal_link = Wire_tasks.Unlinked } in
  let drawn ~rows ~goals ~multiline tasks =
    let work =
      Work_store.empty
      |> Work_store.apply_planning ~observed_at:at
           (Tui_planning_fixture.snapshot ~goals:(List.init goals (fun _ -> goal Wire_goals.Executing)) ~tasks)
      |> Work_store.apply_verifications
           ~coverage:{ coverage with awaiting_unresolved_total = Some 1 }
           ~observed_at:at (List.init count request)
    in
    let m = focus 1 (model Nav.Work_pipeline work ~cols:140 ~rows) in
    let m =
      if multiline then
        { m with
          drafts =
            m.drafts
            |> Drafts.set_active_keeper "alpha-1"
            |> Drafts.insert_text "line1\nline2\nline3"
        }
      else m
    in
    if not (Pane_layout.work_pipeline_has_linked_card m) then None
    else begin
      let label what =
        Printf.sprintf "%d rows, %d Goals, %d Tasks, multiline=%b: %s"
          rows goals (List.length tasks) multiline what
      in
      let drawn = listed ~name ~count m <> [] in
      Alcotest.(check bool) (label "the keys act on one when it is drawn") drawn
        (Pane_layout.work_pipeline_verifs_visible m);
      if not drawn then
        Alcotest.(check int) (label "and ask for nothing when none is") 0
          (Msg.Key_event
             { key = Keymap.Input.Char "a"; mods = Keymap.Input.no_mods }
          |> Update.step ~now:at m |> snd |> List.length);
      Some drawn
    end
  in
  let cases =
    List.concat_map
      (fun rows ->
        List.concat_map
          (fun goals ->
            List.concat_map
              (fun multiline ->
                List.filter_map (drawn ~rows ~goals ~multiline)
                  [ []; [ unlinked ]; [ linked; unlinked ]; [ linked; linked; linked ] ])
              [ false; true ])
          (List.init 13 Fun.id))
      (List.init 11 (fun i -> 24 + i))
  in
  Alcotest.(check (list bool)) "both happen" [ false; true ]
    (List.sort_uniq Bool.compare cases);
  let work =
    Work_store.apply_verifications ~observed_at:at (List.init count request)
      (Work_store.apply_planning ~observed_at:at
         (Tui_planning_fixture.snapshot ~goals:[ goal Wire_goals.Executing ] ~tasks:[])
         Work_store.empty)
  in
  let m = focus 1 (model Nav.Work_pipeline work ~cols:160 ~rows:45) in
  Alcotest.(check (list int)) "the window loses the focus and the list stays"
    (List.init count Fun.id)
    (listed ~name ~count { m with terminal_focused = false })

let test_tasks_list () =
  check_list Nav.Work_tasks ~prefix:"task" (fun ~name ~count ->
      let row i = { (task Wire_tasks.Todo) with id = name i; title = name i } in
      Work_store.apply_planning ~observed_at:at
        (Tui_planning_fixture.snapshot ~goals:[] ~tasks:(List.init count row))
        Work_store.empty)

let test_schedules_list () =
  check_list Nav.Work_schedules ~prefix:"keeper" (fun ~name ~count ->
      let row i : Wire_schedules.schedule_row =
        {
          schedule_instance_id = name i;
          schedule_id = name i;
          status = Wire_schedules.Sched_scheduled;
          source = "toml";
          due_at_unix = 0.;
          next_due_at_unix = None;
          recurrence_kind = "cron";
          recurrence_summary = "hourly";
          payload_kind = None;
          payload_support = "supported";
          payload_target = None;
          payload_keeper_name = Some (name i);
          payload_summary = None;
          last_wake_unix = None;
          last_disposition = Wire_schedules.Wake_never;
          observation = None;
        }
      in
      Work_store.apply_schedules ~observed_at:at
        (List.init count row, None)
        Work_store.empty)

let test_harness_list () =
  check_list Nav.Work_harness ~prefix:"verdict" (fun ~name ~count ->
      let row i : Wire_verification.harness_verdict_row =
        {
          timestamp = 0.;
          task_id = name i;
          task_title = name i;
          agent_name = "alpha";
          decision = Wire_verification.Harness_approve;
          reason = "";
          evaluator_runtime = "judge";
          notes_hash = "";
          review_request_id = None;
        }
      in
      Work_store.apply_harness_health ~observed_at:at
        {
          generated_at = 0.;
          scope_note = "";
          last_signal_at = None;
          calibration =
            {
              total_verdicts = count;
              approve_count = count;
              reject_count = 0;
              labeled_count = 0;
              false_positive_count = 0;
              false_negative_count = 0;
              agreement_rate = None;
              distinct_runtime_count = 0;
              verdicts_with_generator_runtime = 0;
              distinct_runtime_rate = None;
              unreadable_record_count = 0;
            };
          recent_verdicts = List.init count row;
          unreadable_verdicts_count = 0;
        }
        Work_store.empty)

(* A half-life puts its curve over the balances. *)
let test_balances_list () =
  List.iter
    (fun half_life ->
      check_list Nav.Work_candle_scorecard ~prefix:"keeper" (fun ~name ~count ->
          let row i : Wire_candle.candle_balance_row =
            {
              keeper = name i;
              balance_milli = 1;
              decayed_milli = "0";
              last_event_unix = None;
              owned_items = [];
            }
          in
          Work_store.apply_candle_ledger ~observed_at:at
            { (ledger ~events:0) with half_life; balances = List.init count row }
            Work_store.empty))
    [ Wire_candle.Half_life_off; Wire_candle.Half_life_hours 1 ]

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
          Alcotest.test_case "Only the Goal procedure adds a link" `Quick test_goal_observation_links;
          Alcotest.test_case "Task detail" `Quick test_task;
          Alcotest.test_case "Candle events" `Quick test_candle;
          Alcotest.test_case "Past decisions" `Quick test_past_decisions;
          Alcotest.test_case "Zoomed Task" `Quick test_zoomed_task;
          Alcotest.test_case "Open verification" `Quick test_open_verification;
        ] );
      ( "a list slides at its last row"
      , [
          Alcotest.test_case "Goals" `Quick test_goals_list;
          Alcotest.test_case "Verifications beside the Goals" `Quick
            test_verifications_list;
          Alcotest.test_case "Tasks" `Quick test_tasks_list;
          Alcotest.test_case "Schedules" `Quick test_schedules_list;
          Alcotest.test_case "Harness verdicts" `Quick test_harness_list;
          Alcotest.test_case "Candle balances" `Quick test_balances_list;
        ] );
      ( "the keys act on what is drawn"
      , [
          Alcotest.test_case "Verifications beside the Goals" `Quick
            test_keys_act_on_what_is_drawn;
        ] );
      ( "one thing on the whole screen"
      , [
          Alcotest.test_case "a click focuses the part under it" `Quick
            test_parts_take_clicks;
          Alcotest.test_case "each part stops at its own end" `Quick
            test_parts_stop_at_their_own_end;
          Alcotest.test_case "a list slides at its last row" `Quick
            test_zoomed_goal_lists;
          Alcotest.test_case "the last Task leaves none in its place" `Quick
            test_zoomed_task_leaves;
          Alcotest.test_case "creation requirements follow task selection and stay distinct from submissions"
            `Quick test_selected_task_requirements;
          Alcotest.test_case "a Goal's progress is what the server counted" `Quick
            test_goal_progress_is_the_server_count;
          Alcotest.test_case "task requirements stay literal beside a Markdown description"
            `Quick test_literal_task_requirements;
        ] );
    ]
