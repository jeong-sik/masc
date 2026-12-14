(** What a Task move's details say about its handoff.

    A Task's revision digest is made from the details of the move, and the
    task log and the audit log write the same details. *)

module D = Masc_domain

let producer = "worker-1"

(* What [keeper_task_done] sends: the result as the summary, the evidence
   refs, and a fresh [updated_at] on every call. *)
let submission ~result ~evidence_refs ~updated_at : D.task_handoff_context =
  {
    summary = result;
    reason = None;
    next_step = None;
    failure_mode = None;
    evidence_refs;
    updated_at = Some updated_at;
    updated_by = Some producer;
  }

let contains ~needle haystack =
  let needle_length = String.length needle in
  let rec from index =
    index + needle_length <= String.length haystack
    && (String.equal (String.sub haystack index needle_length) needle
        || from (index + 1))
  in
  needle_length > 0 && from 0

(* The details also go to the task log and the audit log, so they carry a
   digest of the handoff and never its text, its evidence refs or the
   verification id. *)
let test_details_carry_a_digest_not_the_handoff () =
  let started_at = "2026-12-09T00:00:00Z" in
  let verification_id = "verification-under-test" in
  let result = "Ran the suite on a clean checkout, 12 of 12 passed" in
  let evidence_ref = "artifact://runs/clean_checkout.log" in
  let details handoff =
    Workspace_task_observation.details_json
      (Workspace_hooks.Task_moved
         {
           task_id = "task-001";
           agent_name = producer;
           action = D.Submit_for_verification;
           from_status = D.InProgress { assignee = producer; started_at };
           to_status =
             D.AwaitingVerification
               {
                 assignee = producer;
                 started_at;
                 submitted_at = "2026-12-09T00:01:00Z";
                 verification_id;
               };
           notes = None;
           reason = None;
           handoff;
           duration_ms = None;
           authority = None;
         })
  in
  let handoff =
    submission ~result ~evidence_refs:[ evidence_ref ]
      ~updated_at:"2026-12-09T00:01:00Z"
  in
  let written = details (Some handoff) in
  let text = Yojson.Safe.to_string written in
  Alcotest.(check bool) "no result text" false (contains ~needle:result text);
  Alcotest.(check bool) "no evidence ref" false
    (contains ~needle:evidence_ref text);
  Alcotest.(check bool) "no verification id" false
    (contains ~needle:verification_id text);
  let has_digest = function
    | `Assoc fields -> List.mem_assoc "handoff_digest" fields
    | _ -> Alcotest.fail "the details are a JSON object"
  in
  Alcotest.(check bool) "a written handoff is named by its digest" true
    (has_digest written);
  Alcotest.(check bool) "no handoff, no digest" false (has_digest (details None))

let () =
  Alcotest.run "patchbay_task_revision"
    [
      ( "task revision digest",
        [
          Alcotest.test_case "the details name the handoff by its digest"
            `Quick test_details_carry_a_digest_not_the_handoff;
        ] );
    ]
