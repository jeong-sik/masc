open Result.Syntax
module G = Goal_confirmation_graphql_t

type proof = {
  goal_node_id : string;
  criterion_revision : string;
  request_id : string;
  verification_run_id : string;
  actor : string;
  recorded_at : string;
  evidence : string;
}

type standing =
  | Proven of proof
  | Confirmed_unfinished of proof
  | Unproven
  | Not_waiting

let read_path ~node_id = Goal_confirmation_graphql_query.get_path ~id:node_id

let read_answer of_string json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  match of_string (Yojson.Safe.to_string data) with
  | answer -> Ok answer
  | exception Atdgen_runtime.Oj_run.Error msg ->
      Error ("goal confirmation GraphQL decode failed: " ^ msg)
  | exception Yojson.Json_error msg ->
      Error ("goal confirmation GraphQL JSON error: " ^ msg)

let evidence_reference : G.evidence -> string = function
  | G.EvidenceArtifact e
  | G.EvidenceBoardPost e
  | G.EvidenceNote e
  | G.EvidenceTask e
  | G.EvidenceUnresolvable e ->
      e.reference

let proof_of ~goal_node_id (v : G.verdict) =
  {
    goal_node_id;
    criterion_revision = v.criterion.revision;
    request_id = v.request_id;
    verification_run_id = v.verification_run_id;
    actor = v.actor;
    recorded_at = v.recorded_at;
    evidence = evidence_reference v.evidence;
  }

let read_proof ~goal_node_id verdict =
  let proof = proof_of ~goal_node_id verdict in
  if List.exists (fun value -> String.trim value = "")
       [goal_node_id; proof.criterion_revision; proof.request_id; proof.verification_run_id]
  then Error "the Goal proof has an incomplete identity"
  else Ok proof

let decode_standing ~node_id json =
  let* (root : G.query_root) =
    read_answer Goal_confirmation_graphql_j.query_root_of_string json
  in
  match root.node with
  | None -> Error "the server has no Goal with this id"
  | Some (G.Goal { id; _ }) when String.trim id = "" || not (String.equal id node_id) ->
      Error "the proof read did not answer for the requested Goal"
  | Some (G.Goal { phase = { kind }; id; verification }) -> (
      match (kind, verification) with
      | ( ( G.EXECUTING | G.VERIFYING | G.COMPLETED | G.DROPPED | G.PAUSED
          | G.BLOCKED )
        , (G.GoalVerificationLedgerError _ | G.GoalVerificationRecord _) ) ->
          Ok Not_waiting
      | G.AWAITING_CONFIRMATION, G.GoalVerificationLedgerError { detail } ->
          Error ("the server cannot read the Goal's verification ledger: " ^ detail)
      | G.AWAITING_CONFIRMATION, G.GoalVerificationRecord { completion } -> (
          match completion with
          | G.GoalProofProven { verdict } ->
              Result.map (fun proof -> Proven proof) (read_proof ~goal_node_id:id verdict)
          | G.GoalHumanConfirmed { verdict } ->
              Result.map (fun proof -> Confirmed_unfinished proof) (read_proof ~goal_node_id:id verdict)
          | G.GoalCompletionIdle _ | G.GoalProofPending _ | G.GoalProofRefuted _
          | G.GoalStaleCriterion _ ->
              Ok Unproven))

let confirm_body proof =
  Goal_confirmation_graphql_mutation.post_body
    ~criterion_revision:proof.criterion_revision ~goal_id:proof.goal_node_id
    ~request_id:proof.request_id ~verification_run_id:proof.verification_run_id

let decode_confirmed proof json =
  let* (root : G.mutation_root) =
    read_answer Goal_confirmation_graphql_j.mutation_root_of_string json
  in
  match root.confirm_goal with
  | G.GoalConfirmed { goal = { id; phase; verification } } ->
      let* verdict =
        match phase.kind, verification with
        | G.COMPLETED, G.GoalVerificationRecord { completion = G.GoalHumanConfirmed { verdict } } ->
            Ok verdict
        | G.COMPLETED, G.GoalVerificationRecord
            { completion = (G.GoalCompletionIdle _ | G.GoalProofPending _ | G.GoalProofProven _
                          | G.GoalProofRefuted _ | G.GoalStaleCriterion _) }
        | G.COMPLETED, G.GoalVerificationLedgerError _
        | ( (G.EXECUTING | G.VERIFYING | G.AWAITING_CONFIRMATION | G.DROPPED | G.PAUSED | G.BLOCKED),
            (G.GoalVerificationLedgerError _ | G.GoalVerificationRecord _) ) ->
            Error "the response did not confirm completion of the Goal"
      in
      let* observed = read_proof ~goal_node_id:id verdict in
      if String.equal observed.goal_node_id proof.goal_node_id
         && String.equal observed.criterion_revision proof.criterion_revision
         && String.equal observed.request_id proof.request_id
         && String.equal observed.verification_run_id proof.verification_run_id
      then Ok ()
      else Error "the confirmation answered for a different Goal or proof"
  | G.GoalConfirmationFailed { detail } -> Error detail
