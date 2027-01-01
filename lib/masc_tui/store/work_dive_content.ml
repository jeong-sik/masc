open Masc_tui_protocol

let rejection_diff_row_count ~lang v =
  let before, after = Work_store.verification_diff_text ~lang v in
  List.length (Masc_tui_ui.Diff.rows ~before ~after)

let evidence_checklist_row_count v =
  List.length (Work_store.verification_evidence_rows v)

let raw_json_depth = 4

let json_of_goal (g : Wire_goals.goal) : Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let crit =
    match g.criterion_verdict with
    | Wire_goals.Criterion_pending -> `String "pending"
    | Wire_goals.Criterion_valid -> `String "valid"
    | Wire_goals.Criterion_invalid r -> `Assoc [ ("invalid", `String r) ]
    | Wire_goals.Criterion_unavailable r -> `Assoc [ ("unavailable", `String r) ]
  in
  let measurement =
    match g.measurement with
    | Wire_goals.Measurement_not_recorded -> `Assoc [("state", `String "not_recorded")]
    | Measurement_unavailable detail ->
        `Assoc [("state", `String "unavailable"); ("detail", `String detail)]
    | Measurement_criterion_mismatch -> `Assoc [("state", `String "criterion_mismatch")]
    | Measurement_reported { observed_value; actor; recorded_at; evidence } ->
        `Assoc
          [ ("state", `String "reported")
          ; ("observed_value", `String observed_value)
          ; ("actor", `String actor)
          ; ("recorded_at", `String recorded_at)
          ; ("evidence", `String evidence)
          ]
  in
  let refusal =
    match g.proof with
    | Wire_goals.Proof_idle | Wire_goals.Proof_observed { refusal = None; _ } -> `Null
    | Wire_goals.Proof_observed { refusal = Some reason; _ } -> `Assoc [ ("refused", `String reason) ]
    | Wire_goals.Proof_unreadable detail ->
        `Assoc [ ("unreadable", `String detail) ]
  in
  `Assoc
    [
      ("id", `String g.id);
      ("title", `String g.title);
      ("phase", `String (Wire_goals.goal_phase_to_string g.phase));
      ("priority", `Int g.priority);
      ("due_date", opt_s g.due_date);
      ("measure", `String g.measure);
      ("measurement", measurement);
      ("procedure", `String g.procedure);
      ("criterion_revision", opt_s g.criterion_revision);
      ("criterion_verdict", crit);
      ("last_review_note", opt_s g.last_review_note);
      ("proof_refusal", refusal);
    ]

let json_of_task (tk : Wire_tasks.task) : Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let st_json =
    match tk.status with
    | Wire_tasks.Todo -> `Assoc [ ("state", `String "Todo") ]
    | Wire_tasks.Claimed { assignee; claimed_at } ->
        `Assoc
          [
            ("state", `String "Claimed");
            ("assignee", `String assignee);
            ("claimed_at", `String claimed_at);
          ]
    | Wire_tasks.InProgress { assignee; started_at } ->
        `Assoc
          [
            ("state", `String "InProgress");
            ("assignee", `String assignee);
            ("started_at", `String started_at);
          ]
    | Wire_tasks.AwaitingVerification
        { assignee; started_at; submitted_at; verification_id } ->
        `Assoc
          [
            ("state", `String "AwaitingVerification");
            ("assignee", `String assignee);
            ("started_at", `String started_at);
            ("submitted_at", `String submitted_at);
            ("verification_id", `String verification_id);
          ]
    | Wire_tasks.Done { assignee; completed_at; notes } ->
        `Assoc
          [
            ("state", `String "Done");
            ("assignee", `String assignee);
            ("completed_at", `String completed_at);
            ("notes", opt_s notes);
          ]
    | Wire_tasks.Cancelled { cancelled_by; cancelled_at; reason } ->
        `Assoc
          [
            ("state", `String "Cancelled");
            ("cancelled_by", `String cancelled_by);
            ("cancelled_at", `String cancelled_at);
            ("reason", opt_s reason);
          ]
  in
  let gl_json =
    match tk.goal_link with
    | Wire_tasks.Unlinked -> `Null
    | Wire_tasks.Linked gid -> `String gid
  in
  `Assoc
    [
      ("id", `String tk.id);
      ("title", `String tk.title);
      ("priority", `Int tk.priority);
      ("goal_id", gl_json);
      ("status", st_json);
      ("description", opt_s tk.description);
      ("contract", Option.fold tk.contract ~none:`Null ~some:Wire_tasks.task_contract_json);
    ]

let json_of_verification (v : Wire_verification.verification_request) :
    Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let obs_json =
    match v.review_observation with
    | None -> `Null
    | Some obs ->
        `Assoc
          [
            ("state", `String (Wire_verification.review_state_name obs.state));
            ("actor", `String obs.actor);
            ("detail", `String obs.detail);
          ]
  in
  `Assoc
    [
      ("request_id", `String v.request_id);
      ("task_id", `String v.task_id);
      ("task_title", `String v.task_title);
      ("submitted_by", `String v.submitted_by);
      ( "completion_contract"
      , `List (List.map (fun s -> `String s) v.completion_contract) );
      ("required_artifacts",
       (match v.required_artifacts with
        | Ok names -> `List (List.map (fun s -> `String s) names)
        | Error _ -> `Null));
      ("required_artifacts_error",
       (match v.required_artifacts with Ok _ -> `Null | Error reason -> `String reason));
      ("submitted_evidence_error",
       (match v.submitted_evidence with
        | Wire_verification.Submitted _ -> `Null
        | Submission_gap (Submission_unavailable reason) -> `String reason));
      ( "submitted_evidence"
      , Wire_verification.submitted_evidence_json v.submitted_evidence );
      ("evidence_projection_error", opt_s v.evidence_projection_error);
      ("review_observation", obs_json);
    ]
