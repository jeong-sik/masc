(* The Work view chooses a verification by Task and request identity.
   Its detail panel must distinguish a missing submission from an empty one. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_ops
open Yojson.Safe.Util

(* --- Fixtures --- *)

let request =
  { Wire_verification.request_id = "req-1"
  ; task_id = "task-1"
  ; task_title = "memo 키 규칙 수리"
  ; submitted_by = "ocaml-dev"
  ; created_at_unix = None
  ; completion_contract = [ "표적 시험 초록" ]
  ; required_artifacts = Ok [ "artifact:patch" ]
  ; submitted_evidence = Wire_verification.Submitted [ "artifact:patch" ]
  ; evidence_projection_error = None
  ; review_observation = None }

let goal ?(verdict = Wire_goals.Criterion_pending) ?(phase = Wire_goals.Executing) () =
  { Wire_goals.id = "goal-1795158933041"
  ; node_id = "node-goal-1795158933041"
  ; title = "TUI 고도화"
  ; phase
  ; priority = 1
  ; due_date = None
  ; measure = "6 stacked PRs"
  ; procedure = "verify the six TUI layers"
  ; criterion_revision = Some "d29e0181"
  ; measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded
  ; criterion_verdict = verdict
  ; last_review_note = None
  ; last_review_at = None
  ; proof = Wire_goals.Proof_idle
  ; created_at = None
  ; updated_at = None }

let task ?(status = Wire_tasks.Todo) ?(goal_link = Wire_tasks.Unlinked) () =
  { Wire_tasks.id = "task-4168"
  ; title = "memo 키 규칙 수리"
  ; description = Some "후속 수리"
  ; priority = 3
  ; status
  ; goal_link
  ; contract = None
  ; created_at = None
  ; updated_at = None
  ; unanswered_rejection = None
  }

(* --- Verification submissions --- *)

let evidence_cases =
  let artifact = "artifact:report.txt" in
  let submitted = [ artifact ^ " (unreadable: missing)"; "note: expected " ^ artifact ] in
  let req = { request with required_artifacts = Ok [ artifact ];
                           submitted_evidence = Wire_verification.Submitted submitted } in
  [ Alcotest.test_case "references never imply a verified artifact" `Quick (fun () ->
        let open Work_store in
        Alcotest.(check bool) "required name and both references retain their roles" true
          (verification_evidence_rows req =
             Required_artifact artifact ::
             List.map (fun text -> Submitted_reference text) submitted))
  ; Alcotest.test_case "a newer pending request cannot reuse its previous submission" `Quick (fun () ->
        let status = Wire_tasks.AwaitingVerification
          { assignee = "composer"; started_at = ""; submitted_at = ""; verification_id = "second" } in
        let task = task ~status () in
        let early = { req with task_id = task.id; request_id = "first" } in
        let review : Wire_verification.review_observation =
          { state = Wire_verification.Review_rejected; actor = "keeper-42"; detail = "missing fixture" }
        in
        let error = "could not read evidence" in
        let current =
          { early with request_id = "second"; review_observation = Some review
          ; submitted_evidence = Wire_verification.Submitted []; evidence_projection_error = Some error }
        in
        let foreign = { current with task_id = "different-task" } in
        let lookup rows =
          Work_store.apply_verifications ~observed_at:(Clock.Mono.of_ns 1L) rows Work_store.empty
          |> Work_store.verification_for_task ~task
        in
        Alcotest.(check bool) "old and foreign submissions excluded" true
          (Option.is_none (lookup [early; foreign]));
        let selected =
          match lookup [early; foreign; current] with
          | None -> Alcotest.fail "current submission missing"
          | Some row -> row
        in
        let json = Work_dive_content.json_of_verification selected in
        let observation = member "review_observation" json in
        Alcotest.(check string) "same task" task.id (json |> member "task_id" |> to_string);
        Alcotest.(check string) "current request" current.request_id
          (json |> member "request_id" |> to_string);
        Alcotest.(check string) "reviewer" review.actor (observation |> member "actor" |> to_string);
        Alcotest.(check string) "rejection" review.detail (observation |> member "detail" |> to_string);
        Alcotest.(check bool) "empty evidence" true (member "submitted_evidence" json = `List []);
        Alcotest.(check string) "read error" error (json |> member "evidence_projection_error" |> to_string);
        let _, observed = Work_store.verification_diff_text ~lang:Say.Lang_ko selected in
        List.iter
          (fun needle ->
            Alcotest.(check bool) ("rejection shows " ^ needle) true
              (Text_util.contains_ci ~needle observed))
          [ review.actor; review.detail; error ];
        let gap = Wire_verification.Submission_unavailable error in
        let missing = { current with submitted_evidence = Wire_verification.Submission_gap gap } in
        Alcotest.(check bool) "unavailable evidence stays unknown" true
          (member "submitted_evidence" (Work_dive_content.json_of_verification missing) = `Null);
        let both = { missing with required_artifacts = Error error } in
        let receipt = Work_dive_content.json_of_verification both in
        Alcotest.(check bool) "a failed list has no reported contents" true
          (member "required_artifacts" receipt = `Null && member "submitted_evidence" receipt = `Null);
        List.iter (fun key ->
            Alcotest.(check string) key error (receipt |> member key |> to_string))
          [ "required_artifacts_error"; "submitted_evidence_error" ];
        Alcotest.(check bool) "two failures occupy separate rows" true
          (Work_store.verification_evidence_rows both =
             [ Work_store.Requirements_issue error; Work_store.Submission_issue gap ]);
        let expected, observed = Work_store.verification_diff_text ~lang:Say.Lang_ko both in
        Alcotest.(check bool) "the missing requirement belongs to the expected side" true
          (Text_util.contains_ci ~needle:error expected && Text_util.contains_ci ~needle:error observed);
        Alcotest.(check bool) "one issue even when both reads report the same failure" true
          (Work_store.verification_evidence_rows missing =
             [ Work_store.Required_artifact artifact; Work_store.Submission_issue gap ])) ]

(* --- JSON projections --- *)

let json_cases =
  let str_field json k =
    match member k json with
    | `String s -> s
    | other ->
        Alcotest.fail
          (Printf.sprintf "field %s is not a string: %s" k (Yojson.Safe.to_string other))
  in
  let goal_measurement_is_data () =
    let evidence = "note:[review](https://example.org/report)" in
    let measurement = Wire_goals.Measurement_reported
      { observed_value = "12 / 30"; evidence; actor = "operator"; recorded_at = "2026-12-26T00:00:00Z" }
    in
    let current = { (goal ()) with measurement } in
    let observation = member "measurement" (Work_dive_content.json_of_goal current) in
    Alcotest.(check (list string)) "the reported fields remain separate from the goal target"
      ["reported"; "12 / 30"; "operator"; "2026-12-26T00:00:00Z"; evidence]
      (List.map (str_field observation) ["state"; "observed_value"; "actor"; "recorded_at"; "evidence"]);
    List.iter (fun (measurement, state) ->
      let row = member "measurement" (Work_dive_content.json_of_goal { current with measurement }) in
      Alcotest.(check string) "why a measurement is absent" state (str_field row "state");
      Alcotest.(check bool) "the earlier value and evidence are absent" true
        (member "observed_value" row = `Null && member "evidence" row = `Null))
      [ Wire_goals.Measurement_criterion_mismatch, "criterion_mismatch"
      ; Wire_goals.Measurement_not_recorded, "not_recorded"
      ; Wire_goals.Measurement_unavailable "read failed", "unavailable" ]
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
  ; Alcotest.test_case "a goal exports only its current reported measurement" `Quick
      goal_measurement_is_data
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
    [ ("verification references", evidence_cases)
    ; ("json projections", json_cases)
    ; ("task badge", task_badge_cases) ]
