module AR = Task.Anti_rationalization

type candidate =
  { runtime_id : string
  ; certainty : AR.failure_certainty
  ; error_category : string
  ; failure : AR.candidate_failure
  }

let schema = "verifier_review_unknown/v3"
let legacy_schema = "verifier_review_unknown/v2"

(* The walk's two classifications, restated so their cases are enumerated here.
   A case added to either type fails to compile at its restatement, and the
   derived list then carries it to the reader. *)
type certainty = AR.failure_certainty =
  | Before_dispatch
  | Definite_refusal
  | Outcome_unknown
  | Dispatch_unobserved
[@@deriving enumerate]

type failure = AR.candidate_failure =
  | Reviews_again
  | Model_absent
  | Producer_must_act
[@@deriving enumerate]

let certainty_label = function
  | Before_dispatch -> "before_dispatch"
  | Definite_refusal -> "definite_refusal"
  | Outcome_unknown -> "outcome_unknown"
  | Dispatch_unobserved -> "dispatch_unobserved"

let failure_label = function
  | Reviews_again -> "reviews_again"
  | Model_absent -> "model_absent"
  | Producer_must_act -> "producer_must_act"

let candidate_to_json { runtime_id; certainty; error_category; failure } =
  `Assoc
    [ "runtime_id", `String runtime_id
    ; "certainty", `String (certainty_label certainty)
    ; "error_category", `String error_category
    ; "failure", `String (failure_label failure)
    ]

let reply_observation ~runtime_id report =
  let fact = match report with
    | AR.Verdict_reported -> "reply_received"
    | AR.No_report_call -> "reply_without_report"
  in
  `Assoc [ "fact", `String fact; "runtime_id", `String runtime_id ]

let to_json ~candidates ~replies_without_report ~result =
  `Assoc
    [ "schema", `String schema
    ; "candidate_failures", `List (List.map candidate_to_json candidates)
    ; "replies_without_report", `List (List.map (fun id -> `String id) replies_without_report)
    ; "result", result
    ]

let cancelled = `Assoc [ "cause", `String "review_cancelled" ]

type reading =
  | No_walk_result
  | Walk_result of
      { candidates : candidate list
      ; replies_without_report : string list
      ; result : Yojson.Safe.t
      }

let certainty_of_label label =
  List.find_opt (fun certainty -> String.equal (certainty_label certainty) label) all_of_certainty

let failure_of_label label =
  List.find_opt (fun failure -> String.equal (failure_label failure) label) all_of_failure

let candidate_of_json json =
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"walk result candidate"
      ~required:[ "runtime_id"; "certainty"; "error_category"; "failure" ]
      json
  in
  match
    ( List.assoc "runtime_id" fields
    , List.assoc "certainty" fields
    , List.assoc "error_category" fields
    , List.assoc "failure" fields )
  with
  | `String runtime_id, `String certainty, `String error_category, `String failure
    when String.trim runtime_id <> "" && String.trim error_category <> "" ->
    (match certainty_of_label certainty, failure_of_label failure with
     | Some certainty, Some failure -> Ok { runtime_id; certainty; error_category; failure }
     | None, (Some _ | None) | Some _, None ->
       Error "walk result candidate has an unknown certainty or failure")
  | _, _, _, _ -> Error "walk result candidate is malformed"

type observed =
  | Cancellation
  | Typed of candidate list * string list * Yojson.Safe.t

let observed_of_json json =
  let open Result.Syntax in
  let untyped =
    Error "attempt holds an unknown-outcome observation without the walk's per-candidate failures"
  in
  if Yojson.Safe.equal json cancelled then Ok Cancellation
  else
    let* fields =
      Json_decode_fields.object_fields
        ~context:"walk result"
        ~required:[ "schema"; "candidate_failures"; "result" ]
        ~optional:[ "replies_without_report" ]
        json
    in
    let* replies =
      match List.assoc "schema" fields, List.assoc_opt "replies_without_report" fields with
      | `String found, None when String.equal found legacy_schema -> Ok []
      | `String found, Some _ when String.equal found schema ->
        let* ids = Json_decode_fields.require_string_list json "replies_without_report" in
        if List.exists (fun id -> String.trim id = "") ids
        then Error "review reply has an empty runtime id"
        else Ok ids
      | _, _ -> untyped
    in
    match List.assoc "candidate_failures" fields with
    | `List candidates ->
      let* reversed =
        List.fold_left
          (fun decoded row ->
             let* decoded = decoded in
             let+ candidate = candidate_of_json row in
             candidate :: decoded)
          (Ok []) candidates
      in
      Ok (Typed (List.rev reversed, replies, List.assoc "result" fields))
    | _ -> untyped

let read progress =
  let module P = Lane_addon_request_progress in
  List.fold_left
    (fun reading event ->
       Result.bind reading (fun reading ->
         match event with
         | P.Execution_observed (P.Outcome_unknown json) ->
           Result.bind (observed_of_json json) (fun observed ->
             match observed, reading with
             | Cancellation, (No_walk_result | Walk_result _) -> Ok reading
             | Typed (candidates, replies_without_report, result), No_walk_result ->
               Ok (Walk_result { candidates; replies_without_report; result })
             | Typed _, Walk_result _ -> Error "attempt holds more than one walk result")
         | P.Execution_observed (P.Waiting _ | P.Absent _)
         | P.Transport_observed _ | P.Approval_intended _ | P.Approval_wait_retained _
         | P.Dispatch_intended | P.Admission_declined _ | P.Judgment_retained _
         | P.Commit_intended _ | P.Commit_uncertain _
         | P.Commit_retry_observed _ | P.Commit_observed _ | P.Commit_conflicted _
         | P.Refused _ | P.Successor_intended _ | P.Successor_observed _
         | P.Observer _ -> Ok reading))
    (Ok No_walk_result)
    (P.events progress)
