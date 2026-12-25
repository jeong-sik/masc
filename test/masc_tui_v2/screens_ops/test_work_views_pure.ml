(* Pure deterministic tests for the [2] Work tab's Goals·Verdicts layer in
   {!Work_goal_zoomed_view}, {!Work_verification_parts} and {!Work_json_card}:
   the goal pipeline stepper, the rejection diff, the dive JSON split, the
   evidence-to-required matcher and the goal/task JSON projections. No session state and no I/O — the same inputs always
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

let with_raw_json show model =
  { model with Model.infra = { model.Model.infra with Infra_store.show_raw_json = show } }

let theme_of model = Theme.of_preset model.Model.theme_preset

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
  { Wire_verification.request_id = "req-1"
  ; task_id = "task-1"
  ; task_title = "memo 키 규칙 수리"
  ; submitted_by = "ocaml-dev"
  ; created_at_unix = None
  ; completion_contract = [ "표적 시험 초록" ]
  ; required_artifacts = [ "artifact:patch" ]
  ; submitted_evidence = Wire_verification.Submitted [ "artifact:patch" ]
  ; evidence_projection_error = None
  ; review_observation = None }

let goal ?(verdict = Wire_goals.Criterion_pending) ?(phase = Wire_goals.Executing) () =
  { Wire_goals.id = "goal-1795158933041"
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
  ; proof_refusal = Wire_goals.Proof_not_refused
  ; created_at = None
  ; updated_at = None
  ; linked_task_count = Observed.absent }

let task ?(status = Wire_tasks.Todo) ?(goal_link = Wire_tasks.Unlinked) () =
  { Wire_tasks.id = "task-4168"
  ; title = "memo 키 규칙 수리"
  ; description = Some "후속 수리"
  ; priority = 3
  ; status
  ; goal_link
  ; created_at = None
  ; updated_at = None
  ; unanswered_rejection = None
  }

let stepper_run ~w ~h phase =
  let model =
    Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:8
      ~lang:Say.Lang_en ()
  in
  let theme = theme_of model in
  let grid = Cell_grid.create ~cols:80 ~rows:8 in
  let rect = Rect.make ~x:0 ~y:0 ~w ~h in
  (Work_goal_zoomed_view.draw_goal_pipeline_stepper grid ~rect ~theme ~model phase, grid)

(* --- Goal pipeline stepper --- *)

let goal_pipeline_cases =
  let empty_rect_paints_nothing () =
    let rows, _grid = stepper_run ~w:0 ~h:3 Wire_goals.Executing in
    Alcotest.(check int) "no rows for an empty rect" 0 rows
  in
  let plain_phase_paints_one_row () =
    List.iter
      (fun phase ->
        let rows, _grid = stepper_run ~w:80 ~h:3 phase in
        Alcotest.(check int) "one stage row" 1 rows)
      [ Wire_goals.Executing
      ; Wire_goals.Verifying
      ; Wire_goals.Awaiting_confirmation
      ; Wire_goals.Completed ]
  in
  let held_phases_paint_the_hold_note () =
    let rows, _grid =
      stepper_run ~w:80 ~h:3 (Wire_goals.Blocked Wire_goals.Resume_executing) in
    Alcotest.(check int) "two rows with a hold note" 2 rows;
    let paused_rows, _paused_grid =
      stepper_run ~w:80 ~h:3 (Wire_goals.Paused Wire_goals.Resume_verifying) in
    Alcotest.(check int) "paused paints two rows" 2 paused_rows;
    let dropped_rows, _dropped_grid = stepper_run ~w:80 ~h:3 Wire_goals.Dropped in
    Alcotest.(check int) "dropped paints two rows" 2 dropped_rows
  in
  let a_hold_note_needs_a_second_row () =
    let rows, _grid =
      stepper_run ~w:80 ~h:1 (Wire_goals.Blocked Wire_goals.Resume_executing) in
    Alcotest.(check int) "no hold note without a second row" 1 rows
  in
  [ Alcotest.test_case "an empty rect paints nothing" `Quick empty_rect_paints_nothing
  ; Alcotest.test_case "plain phases paint the single stage row" `Quick
      plain_phase_paints_one_row
  ; Alcotest.test_case "held phases paint the hold note" `Quick
      held_phases_paint_the_hold_note
  ; Alcotest.test_case "a hold note needs a second row" `Quick
      a_hold_note_needs_a_second_row ]

(* --- Rejection diff rows --- *)

let rejection_cases =
  let rows_of ~model req = Work_verification_parts.build_rejection_diff_rows ~model req in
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
        submitted_evidence = Wire_verification.Submitted []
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
            { Wire_verification.state = Wire_verification.Review_approved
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
            { Wire_verification.state = Wire_verification.Review_rejected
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
  [ Alcotest.test_case "the contract is the removed side" `Quick
      contract_is_the_removed_side
  ; Alcotest.test_case "empty evidence and a gap land on the added side" `Quick
      empty_evidence_and_gap_are_added
  ; Alcotest.test_case "a blank critique is left out" `Quick
      a_blank_critique_is_left_out
  ; Alcotest.test_case "a critique quotes the verifier" `Quick
      a_critique_quotes_the_verifier ]

(* --- Dive JSON split --- *)

let dive_split_cases =
  let raw_json_off_keeps_the_whole_dive () =
    let model = with_raw_json false model_en in
    let rect = Rect.make ~x:3 ~y:2 ~w:100 ~h:10 in
    let main, json_pane = Work_json_card.split_dive_with_json ~model rect in
    Alcotest.(check int) "the main pane keeps the dive width" 100 main.w;
    Alcotest.(check bool) "the json pane is closed" true (Rect.is_empty json_pane)
  in
  let wide_dive_splits_into_two_panes () =
    let model = with_raw_json true model_en in
    let rect = Rect.make ~x:3 ~y:2 ~w:100 ~h:10 in
    let main, json_pane = Work_json_card.split_dive_with_json ~model rect in
    Alcotest.(check bool) "the main pane is the wider one" true (main.w > json_pane.w);
    Alcotest.(check bool) "the json pane is open" false (Rect.is_empty json_pane);
    Alcotest.(check int) "the panes share the height" main.h json_pane.h;
    Alcotest.(check bool) "the json pane starts at or after the main pane"
      true (json_pane.x >= main.x + main.w)
  in
  let eighty_eight_columns_decide_the_split () =
    let model = with_raw_json true model_en in
    let l88, r88 =
      Work_json_card.split_dive_with_json ~model (Rect.make ~x:0 ~y:0 ~w:88 ~h:4) in
    Alcotest.(check bool) "88 columns still split" false (Rect.is_empty r88);
    Alcotest.(check bool) "88 columns keep a main pane" true (l88.w > 0);
    let l87, r87 =
      Work_json_card.split_dive_with_json ~model (Rect.make ~x:0 ~y:0 ~w:87 ~h:4) in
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
                           submitted_evidence = Wire_verification.Submitted submitted } in
  [ Alcotest.test_case "references never imply a verified artifact" `Quick (fun () ->
        let open Work_store in
        Alcotest.(check bool) "required name and both references retain their roles" true
          (verification_evidence_rows req =
             Required_artifact "artifact:report.txt" ::
             List.map (fun text -> Submitted_reference text) submitted))
  ; Alcotest.test_case "a newer pending request cannot reuse its previous submission" `Quick (fun () ->
        let status = Wire_tasks.AwaitingVerification
          { assignee = "composer"; started_at = ""; submitted_at = ""; verification_id = "second" } in
        let task = task ~status () in
        let early = { req with task_id = task.id; request_id = "first" } in
        let current = { early with request_id = "second" } in
        let foreign = { current with task_id = "different-task" } in
        let lookup rows =
          Work_store.apply_verifications ~observed_at:(Clock.Mono.of_ns 1L) rows Work_store.empty
          |> Work_store.verification_for_task ~task
          |> Option.map (fun (r : Wire_verification.verification_request) -> r.request_id)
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
    let json = Work_dive_content.json_of_goal (goal ()) in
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
      Work_dive_content.json_of_goal (goal ~verdict:(Wire_goals.Criterion_invalid "rev-broke") ())
    in
    (match member "criterion_verdict" invalid with
     | `Assoc [ ("invalid", `String r) ] ->
         Alcotest.(check string) "invalid carries its reason" "rev-broke" r
     | other ->
         Alcotest.fail ("unexpected invalid criterion json: " ^ Yojson.Safe.to_string other));
    let unavailable =
      Work_dive_content.json_of_goal
        (goal ~verdict:(Wire_goals.Criterion_unavailable "no artifact") ())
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
      [ (Wire_tasks.Todo, "Todo")
      ; (Wire_tasks.Claimed { assignee = "k"; claimed_at = "t" }, "Claimed")
      ; (Wire_tasks.InProgress { assignee = "k"; started_at = "t" }, "InProgress")
      ; (Wire_tasks.AwaitingVerification
           { assignee = "k"; started_at = "t"; submitted_at = "t"; verification_id = "vrf-1" },
         "AwaitingVerification")
      ; (Wire_tasks.Done { assignee = "k"; completed_at = "t"; notes = None }, "Done")
      ; (Wire_tasks.Cancelled { cancelled_by = "k"; cancelled_at = "t"; reason = None },
         "Cancelled") ]
    in
    List.iter
      (fun (status, name) ->
        let json = Work_dive_content.json_of_task (task ~status ()) in
        Alcotest.(check string) ("state: " ^ name) name
          (str_field (member "status" json) "state"))
      statuses;
    let linked =
      Work_dive_content.json_of_task
        (task
           ~status:
             (Wire_tasks.Done
                { assignee = "ocaml-dev"; completed_at = "2026-11-29T12:00:00Z";
                  notes = Some "12 tests" })
           ~goal_link:(Wire_tasks.Linked "goal-1795158933041") ())
    in
    (match member "goal_id" linked with
     | `String gid ->
         Alcotest.(check string) "the linked goal id" "goal-1795158933041" gid
     | other ->
         Alcotest.fail ("goal_id should be a string: " ^ Yojson.Safe.to_string other));
    Alcotest.(check string) "the completion notes are projected" "12 tests"
      (str_field (member "status" linked) "notes");
    let unlinked = Work_dive_content.json_of_task (task ()) in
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
        (Wire_tasks.InProgress
           { assignee = "sample-keeper"; started_at = "2026-12-01T00:00:00Z" })
      ()
  in
  let rejected delivery =
    { in_progress with
      Wire_tasks.unanswered_rejection =
        Some { Wire_tasks.committed_at = "2026-12-01T06:00:00Z"; delivery }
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
      [ Wire_tasks.Delivered; Wire_tasks.Awaiting_delivery ]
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
