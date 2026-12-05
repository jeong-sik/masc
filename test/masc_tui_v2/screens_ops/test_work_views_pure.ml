(* Pure deterministic tests for the [2] Work tab's Goals·Verdicts layer in
   {!Work_views}: the goal pipeline stepper, the rejection diff, the dive
   JSON split, the evidence-to-required matcher and the goal/task JSON
   projections. No session state and no I/O — the same inputs always
   produce the same rows. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_ops
open Yojson.Safe.Util

let model_en =
  Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:24
    ~lang:Say.Lang_en ()

let model_ko =
  Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:24
    ~lang:Say.Lang_ko ()

let with_raw_json show model =
  { model with Model.infra = { model.Model.infra with Infra_store.show_raw_json = show } }

let theme_of model = Theme.of_preset model.Model.theme_preset

(* Grid text extraction, mirroring the helpers in test_screens_ops.ml. *)

let grid_row_text (grid : Cell_grid.t) ~y =
  let buf = Buffer.create (Cell_grid.cols grid) in
  for x = 0 to Cell_grid.cols grid - 1 do
    let cell = Cell_grid.get grid ~x ~y in
    match cell.glyph with
    | Cell_grid.Empty -> Buffer.add_char buf ' '
    | Cell_grid.Ascii ch -> Buffer.add_char buf ch
    | Cell_grid.Braille mask -> Buffer.add_string buf (Cell_grid.braille_utf8 mask)
    | Cell_grid.Utf8 s -> Buffer.add_string buf s
    | Cell_grid.Continuation -> ()
  done;
  Buffer.contents buf

let contains_sub ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  if n = 0 then true
  else if n > h then false
  else
    let rec loop i =
      if i + n > h then false
      else if String.equal (String.sub haystack i n) needle then true
      else loop (i + 1)
    in
    loop 0

let row_text (r : Diff.numbered) =
  match r.nrow with Diff.Context s | Diff.Removed s | Diff.Added s -> s

(* --- Fixtures --- *)

let request =
  { Wire_work.request_id = "req-1"
  ; task_id = "task-1"
  ; task_title = "memo 키 규칙 수리"
  ; submitted_by = "ocaml-dev"
  ; created_at_unix = None
  ; completion_contract = [ "표적 시험 초록" ]
  ; required_artifacts = [ "artifact:patch" ]
  ; submitted_evidence = Wire_work.Submitted [ "artifact:patch" ]
  ; evidence_projection_error = None
  ; review_observation = None }

let goal ?(verdict = Wire_work.Criterion_pending) ?(phase = Wire_work.Executing) () =
  { Wire_work.id = "goal-1795158933041"
  ; title = "TUI 고도화"
  ; phase
  ; priority = 1
  ; due_date = None
  ; measure = "6 stacked PRs"
  ; procedure = "verify the six TUI layers"
  ; criterion_revision = Some "d29e0181"
  ; criterion_verdict = verdict
  ; last_review_note = None
  ; last_review_at = None
  ; created_at = None
  ; updated_at = None
  ; linked_task_count = Observed.absent }

let task ?(status = Wire_work.Todo) ?(goal_link = Wire_work.Unlinked) () =
  { Wire_work.id = "task-4168"
  ; title = "memo 키 규칙 수리"
  ; description = Some "후속 수리"
  ; priority = 3
  ; status
  ; goal_link
  ; created_at = None
  ; updated_at = None
  ; unanswered_rejection = None
  }

let stepper_run ?(lang = Say.Lang_en) ~w ~h phase =
  let model =
    Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:8 ~lang ()
  in
  let theme = theme_of model in
  let grid = Cell_grid.create ~cols:80 ~rows:8 in
  let rect = Rect.make ~x:0 ~y:0 ~w ~h in
  (Work_views.draw_goal_pipeline_stepper grid ~rect ~theme ~model phase, grid)

(* --- Goal pipeline stepper --- *)

let goal_pipeline_cases =
  let empty_rect_paints_nothing () =
    let rows, _grid = stepper_run ~w:0 ~h:3 Wire_work.Executing in
    Alcotest.(check int) "no rows for an empty rect" 0 rows
  in
  let plain_phase_paints_one_row () =
    List.iter
      (fun (phase, needle) ->
        let rows, grid = stepper_run ~w:80 ~h:3 phase in
        Alcotest.(check int) "one stage row" 1 rows;
        Alcotest.(check bool)
          ("the stage row mentions " ^ needle)
          true
          (contains_sub ~needle (grid_row_text grid ~y:0)))
      [ (Wire_work.Executing, "Executing")
      ; (Wire_work.Verifying, "Verifying")
      ; (Wire_work.Awaiting_confirmation, "Confirm")
      ; (Wire_work.Completed, "Candle") ]
  in
  let past_stages_keep_their_labels () =
    let rows, grid = stepper_run ~w:80 ~h:3 Wire_work.Verifying in
    Alcotest.(check int) "one stage row" 1 rows;
    Alcotest.(check bool) "the passed stage keeps its label"
      true (contains_sub ~needle:"Executing" (grid_row_text grid ~y:0))
  in
  let phase_icons_match_the_stage_labels () =
    (* [Ops_common.put_line] trims every segment it draws, so the space the
       stepper puts between a mark and its label (and the active pill's
       padding) does not reach the grid: the row reads "✓Executing─>○ ...".
       Compare with spaces removed so the assertion pins the mark+label
       pairing rather than that padding. *)
    let squeeze s = String.concat "" (String.split_on_char ' ' s) in
    let assert_parts phase parts =
      let rows, grid = stepper_run ~w:120 ~h:3 phase in
      Alcotest.(check int) "one stage row" 1 rows;
      let text = squeeze (grid_row_text grid ~y:0) in
      List.iter
        (fun part ->
          Alcotest.(check bool) ("stepper contains " ^ part) true
            (contains_sub ~needle:(squeeze part) text))
        parts
    in
    let check = Glyph.to_utf8 Glyph.Check_mark
    and healthy = Glyph.to_utf8 Glyph.Live_healthy
    and idle = Glyph.to_utf8 Glyph.Live_idle
    and ai = Glyph.to_utf8 Glyph.Ai_spark in
    assert_parts Wire_work.Executing
      [ healthy ^ " Executing"; idle ^ " Verifying"; idle ^ " Confirm"
      ; idle ^ " Completed"; idle ^ " Candle" ];
    assert_parts Wire_work.Verifying
      [ check ^ " Executing"; healthy ^ " Verifying"; idle ^ " Confirm"
      ; idle ^ " Completed"; idle ^ " Candle" ];
    assert_parts Wire_work.Awaiting_confirmation
      [ check ^ " Executing"; check ^ " Verifying"; healthy ^ " Confirm"
      ; idle ^ " Completed"; idle ^ " Candle" ];
    assert_parts Wire_work.Completed
      [ check ^ " Executing"; check ^ " Verifying"; check ^ " Confirm"
      ; check ^ " Completed"; ai ^ " Candle" ]
  in
  let held_phases_paint_the_hold_note () =
    let rows, grid =
      stepper_run ~w:80 ~h:3 (Wire_work.Blocked Wire_work.Resume_executing) in
    Alcotest.(check int) "two rows with a hold note" 2 rows;
    let note = grid_row_text grid ~y:1 in
    Alcotest.(check bool) "the note names the hold"
      true (contains_sub ~needle:"Blocked" note);
    Alcotest.(check bool) "the note names what is preserved"
      true (contains_sub ~needle:"prior progress preserved" note);
    let paused_rows, paused_grid =
      stepper_run ~w:80 ~h:3 (Wire_work.Paused Wire_work.Resume_verifying) in
    Alcotest.(check int) "paused paints two rows" 2 paused_rows;
    Alcotest.(check bool) "the paused note"
      true (contains_sub ~needle:"Paused" (grid_row_text paused_grid ~y:1));
    let dropped_rows, dropped_grid = stepper_run ~w:80 ~h:3 Wire_work.Dropped in
    Alcotest.(check int) "dropped paints two rows" 2 dropped_rows;
    Alcotest.(check bool) "the dropped note"
      true (contains_sub ~needle:"Dropped" (grid_row_text dropped_grid ~y:1))
  in
  let a_hold_note_needs_a_second_row () =
    let rows, _grid =
      stepper_run ~w:80 ~h:1 (Wire_work.Blocked Wire_work.Resume_executing) in
    Alcotest.(check int) "no hold note without a second row" 1 rows
  in
  let korean_model_writes_the_korean_hold_note () =
    let rows, grid =
      stepper_run ~lang:Say.Lang_ko ~w:80 ~h:3
        (Wire_work.Blocked Wire_work.Resume_executing) in
    Alcotest.(check int) "two rows" 2 rows;
    let note = grid_row_text grid ~y:1 in
    Alcotest.(check bool) "차단됨" true (contains_sub ~needle:"차단됨" note);
    Alcotest.(check bool) "이전 진행 단계 보존됨"
      true (contains_sub ~needle:"이전 진행 단계 보존됨" note)
  in
  [ Alcotest.test_case "an empty rect paints nothing" `Quick empty_rect_paints_nothing
  ; Alcotest.test_case "plain phases paint the single stage row" `Quick
      plain_phase_paints_one_row
  ; Alcotest.test_case "past stages keep their labels" `Quick
      past_stages_keep_their_labels
  ; Alcotest.test_case "phase icons match stage labels" `Quick
      phase_icons_match_the_stage_labels
  ; Alcotest.test_case "held phases paint the hold note" `Quick
      held_phases_paint_the_hold_note
  ; Alcotest.test_case "a hold note needs a second row" `Quick
      a_hold_note_needs_a_second_row
  ; Alcotest.test_case "the Korean model writes the Korean hold note" `Quick
      korean_model_writes_the_korean_hold_note ]

(* --- Rejection diff rows --- *)

let rejection_cases =
  let rows_of ~model req = Work_views.build_rejection_diff_rows ~model req in
  let has_row rows row =
    List.exists (fun (r : Diff.numbered) -> Diff.equal_numbered r row) rows
  in
  let contract_is_the_removed_side () =
    let rows = rows_of ~model:model_en request in
    Alcotest.(check int) "two removed and one added" 3 (List.length rows);
    Alcotest.(check bool) "the contract line is the first old line" true
      (has_row rows
         { Diff.nrow = Diff.Removed "Contract: 표적 시험 초록"
         ; old_line = Some 1
         ; new_line = None });
    Alcotest.(check bool) "the required artifact line is quoted" true
      (has_row rows
         { Diff.nrow = Diff.Removed "Required: artifact:patch"
         ; old_line = Some 2
         ; new_line = None });
    Alcotest.(check bool) "the evidence line is the first new line" true
      (has_row rows
         { Diff.nrow = Diff.Added "Evidence: artifact:patch"
         ; old_line = None
         ; new_line = Some 1 })
  in
  let empty_evidence_and_gap_are_added () =
    let req =
      { request with
        submitted_evidence = Wire_work.Submitted []
      ; evidence_projection_error = Some "artifact missing" }
    in
    let rows = rows_of ~model:model_en req in
    Alcotest.(check int) "two removed and two added" 4 (List.length rows);
    Alcotest.(check bool) "the none line is quoted" true
      (has_row rows
         { Diff.nrow = Diff.Added "Submitted evidence: none"
         ; old_line = None
         ; new_line = Some 1 });
    Alcotest.(check bool) "the gap line is quoted" true
      (has_row rows
         { Diff.nrow = Diff.Added "Evidence gap: artifact missing"
         ; old_line = None
         ; new_line = Some 2 })
  in
  let a_blank_critique_is_left_out () =
    let req =
      { request with
        review_observation =
          Some
            { Wire_work.state = Wire_work.Review_approved
            ; detail = "   "
            ; actor = "code-reviewer-brother" } }
    in
    let rows = rows_of ~model:model_en req in
    Alcotest.(check bool) "no verifier line for a blank critique" false
      (List.exists
         (fun (r : Diff.numbered) -> contains_sub ~needle:"Verifier" (row_text r))
         rows)
  in
  let a_critique_quotes_the_verifier () =
    let req =
      { request with
        review_observation =
          Some
            { Wire_work.state = Wire_work.Review_rejected
            ; detail = "source ok at head f15f545023"
            ; actor = "code-reviewer-brother" } }
    in
    let rows = rows_of ~model:model_en req in
    Alcotest.(check bool) "the critique is quoted verbatim" true
      (has_row rows
         { Diff.nrow =
             Diff.Added "Verifier (code-reviewer-brother): source ok at head f15f545023"
         ; old_line = None
         ; new_line = Some 2 })
  in
  let korean_model_writes_korean_labels () =
    let rows = rows_of ~model:model_ko request in
    Alcotest.(check bool) "계약 라벨" true
      (has_row rows
         { Diff.nrow = Diff.Removed "계약: 표적 시험 초록"
         ; old_line = Some 1
         ; new_line = None });
    Alcotest.(check bool) "필수 산출물 라벨" true
      (has_row rows
         { Diff.nrow = Diff.Removed "필수 산출물: artifact:patch"
         ; old_line = Some 2
         ; new_line = None });
    Alcotest.(check bool) "증거 라벨" true
      (has_row rows
         { Diff.nrow = Diff.Added "증거: artifact:patch"
         ; old_line = None
         ; new_line = Some 1 })
  in
  [ Alcotest.test_case "the contract is the removed side" `Quick
      contract_is_the_removed_side
  ; Alcotest.test_case "empty evidence and a gap land on the added side" `Quick
      empty_evidence_and_gap_are_added
  ; Alcotest.test_case "a blank critique is left out" `Quick
      a_blank_critique_is_left_out
  ; Alcotest.test_case "a critique quotes the verifier" `Quick
      a_critique_quotes_the_verifier
  ; Alcotest.test_case "the Korean model writes Korean labels" `Quick
      korean_model_writes_korean_labels ]

(* --- Dive JSON split --- *)

let dive_split_cases =
  let raw_json_off_keeps_the_whole_dive () =
    let model = with_raw_json false model_en in
    let rect = Rect.make ~x:3 ~y:2 ~w:100 ~h:10 in
    let main, json_pane = Work_views.split_dive_with_json ~model rect in
    Alcotest.(check int) "the main pane keeps the dive width" 100 main.w;
    Alcotest.(check bool) "the json pane is closed" true (Rect.is_empty json_pane)
  in
  let wide_dive_splits_into_two_panes () =
    let model = with_raw_json true model_en in
    let rect = Rect.make ~x:3 ~y:2 ~w:100 ~h:10 in
    let main, json_pane = Work_views.split_dive_with_json ~model rect in
    Alcotest.(check bool) "the main pane is the wider one" true (main.w > json_pane.w);
    Alcotest.(check bool) "the json pane is open" false (Rect.is_empty json_pane);
    Alcotest.(check int) "the panes share the height" main.h json_pane.h;
    Alcotest.(check bool) "the json pane starts at or after the main pane"
      true (json_pane.x >= main.x + main.w)
  in
  let eighty_eight_columns_decide_the_split () =
    let model = with_raw_json true model_en in
    let l88, r88 =
      Work_views.split_dive_with_json ~model (Rect.make ~x:0 ~y:0 ~w:88 ~h:4) in
    Alcotest.(check bool) "88 columns still split" false (Rect.is_empty r88);
    Alcotest.(check bool) "88 columns keep a main pane" true (l88.w > 0);
    let l87, r87 =
      Work_views.split_dive_with_json ~model (Rect.make ~x:0 ~y:0 ~w:87 ~h:4) in
    Alcotest.(check int) "87 columns collapse the main pane" 0 l87.w;
    Alcotest.(check int) "the json pane takes the whole narrow dive" 87 r87.w
  in
  [ Alcotest.test_case "raw json off keeps the whole dive" `Quick
      raw_json_off_keeps_the_whole_dive
  ; Alcotest.test_case "a wide dive splits into main and json panes" `Quick
      wide_dive_splits_into_two_panes
  ; Alcotest.test_case "88 columns decide the split" `Quick
      eighty_eight_columns_decide_the_split ]

(* --- Verification submissions --- *)

let evidence_cases =
  let submitted = [ "artifact:report.txt (unreadable: missing)"; "note: expected artifact:report.txt" ] in
  let req = { request with required_artifacts = [ "artifact:report.txt" ];
                           submitted_evidence = Wire_work.Submitted submitted } in
  [ Alcotest.test_case "references never imply a verified artifact" `Quick (fun () ->
        let open Work_store in
        Alcotest.(check bool) "required name and both references retain their roles" true
          (verification_evidence_rows req =
             Required_artifact "artifact:report.txt" ::
             List.map (fun text -> Submitted_reference text) submitted))
  ; Alcotest.test_case "a newer pending request cannot reuse its previous submission" `Quick (fun () ->
        let status = Wire_work.AwaitingVerification
          { assignee = "composer"; started_at = ""; submitted_at = ""; verification_id = "second" } in
        let task = task ~status () in
        let early = { req with task_id = task.id; request_id = "first" } in
        let current = { early with request_id = "second" } in
        let foreign = { current with task_id = "different-task" } in
        let lookup rows =
          Work_store.apply_verifications ~observed_at:(Clock.Mono.of_ns 1L) rows Work_store.empty
          |> Work_store.verification_for_task ~task
          |> Option.map (fun (r : Wire_work.verification_request) -> r.request_id)
        in
        Alcotest.(check (option string)) "old and foreign submissions excluded" None
          (lookup [early; foreign]);
        Alcotest.(check (option string)) "current identity selected regardless of list order"
          (Some "second") (lookup [early; current])) ]


(* --- JSON projections --- *)

let json_cases =
  let str_field json k =
    match member k json with
    | `String s -> s
    | other ->
        Alcotest.fail
          (Printf.sprintf "field %s is not a string: %s" k (Yojson.Safe.to_string other))
  in
  let goal_json_projects_the_layer_fields () =
    let json = Work_views.json_of_goal (goal ()) in
    Alcotest.(check string) "the phase string" "executing" (str_field json "phase");
    Alcotest.(check string) "the measure" "6 stacked PRs" (str_field json "measure");
    Alcotest.(check string) "the criterion revision" "d29e0181"
      (str_field json "criterion_revision");
    Alcotest.(check string) "a pending criterion is a plain string" "pending"
      (str_field json "criterion_verdict");
    (match member "due_date" json with
     | `Null -> ()
     | other -> Alcotest.fail ("due_date should be null: " ^ Yojson.Safe.to_string other));
    let invalid =
      Work_views.json_of_goal (goal ~verdict:(Wire_work.Criterion_invalid "rev-broke") ())
    in
    (match member "criterion_verdict" invalid with
     | `Assoc [ ("invalid", `String r) ] ->
         Alcotest.(check string) "invalid carries its reason" "rev-broke" r
     | other ->
         Alcotest.fail ("unexpected invalid criterion json: " ^ Yojson.Safe.to_string other));
    let unavailable =
      Work_views.json_of_goal
        (goal ~verdict:(Wire_work.Criterion_unavailable "no artifact") ())
    in
    (match member "criterion_verdict" unavailable with
     | `Assoc [ ("unavailable", `String r) ] ->
         Alcotest.(check string) "unavailable carries its reason" "no artifact" r
     | other ->
         Alcotest.fail
           ("unexpected unavailable criterion json: " ^ Yojson.Safe.to_string other))
  in
  let task_json_projects_every_status () =
    let statuses =
      [ (Wire_work.Todo, "Todo")
      ; (Wire_work.Claimed { assignee = "k"; claimed_at = "t" }, "Claimed")
      ; (Wire_work.InProgress { assignee = "k"; started_at = "t" }, "InProgress")
      ; (Wire_work.AwaitingVerification
           { assignee = "k"; started_at = "t"; submitted_at = "t"; verification_id = "vrf-1" },
         "AwaitingVerification")
      ; (Wire_work.Done { assignee = "k"; completed_at = "t"; notes = None }, "Done")
      ; (Wire_work.Cancelled { cancelled_by = "k"; cancelled_at = "t"; reason = None },
         "Cancelled") ]
    in
    List.iter
      (fun (status, name) ->
        let json = Work_views.json_of_task (task ~status ()) in
        Alcotest.(check string) ("state: " ^ name) name
          (str_field (member "status" json) "state"))
      statuses;
    let linked =
      Work_views.json_of_task
        (task
           ~status:
             (Wire_work.Done
                { assignee = "ocaml-dev"; completed_at = "2026-11-29T12:00:00Z";
                  notes = Some "12 tests" })
           ~goal_link:(Wire_work.Linked "goal-1795158933041") ())
    in
    (match member "goal_id" linked with
     | `String gid ->
         Alcotest.(check string) "the linked goal id" "goal-1795158933041" gid
     | other ->
         Alcotest.fail ("goal_id should be a string: " ^ Yojson.Safe.to_string other));
    Alcotest.(check string) "the completion notes are projected" "12 tests"
      (str_field (member "status" linked) "notes");
    let unlinked = Work_views.json_of_task (task ()) in
    (match member "goal_id" unlinked with
     | `Null -> ()
     | other ->
         Alcotest.fail ("unlinked goal_id should be null: " ^ Yojson.Safe.to_string other));
    Alcotest.(check string) "the plain todo state" "Todo"
      (str_field (member "status" unlinked) "state")
  in
  [ Alcotest.test_case "a goal projects its layer fields" `Quick
      goal_json_projects_the_layer_fields
  ; Alcotest.test_case "a task projects every status variant" `Quick
      task_json_projects_every_status ]

(* Which badge a Task's row carries. A rejected Task is InProgress again;
   while the rejection is unanswered its badge is not the one for work under
   way. The cases compare the tone the badge is drawn in, not its words. *)
let task_badge_cases =
  let tone tk =
    let _glyph, tone, _label = Ops_common.task_badge tk in
    tone
  in
  let in_progress =
    task
      ~status:
        (Wire_work.InProgress
           { assignee = "sample-keeper"; started_at = "2026-12-01T00:00:00Z" })
      ()
  in
  let rejected delivery =
    { in_progress with
      Wire_work.unanswered_rejection =
        Some { Wire_work.committed_at = "2026-12-01T06:00:00Z"; delivery }
    }
  in
  let a_task_in_progress_is_active () =
    Alcotest.(check bool) "in progress, no rejection" true
      (tone in_progress = Theme.Status_active)
  in
  let a_rejected_task_is_not_work_under_way () =
    List.iter
      (fun delivery ->
        Alcotest.(check bool) "an unanswered rejection" true
          (tone (rejected delivery) = Theme.Status_critical))
      [ Wire_work.Rejection_delivered; Wire_work.Rejection_awaiting_delivery ]
  in
  [ Alcotest.test_case "a Task in progress is badged as active" `Quick
      a_task_in_progress_is_active
  ; Alcotest.test_case "a rejected Task is not badged as work under way" `Quick
      a_rejected_task_is_not_work_under_way ]

let () =
  Alcotest.run "work_views_pure"
    [ ("goal pipeline stepper", goal_pipeline_cases)
    ; ("rejection diff rows", rejection_cases)
    ; ("dive json split", dive_split_cases)
    ; ("verification references", evidence_cases)
    ; ("json projections", json_cases)
    ; ("task badge", task_badge_cases) ]
