(** Dashboard_harness_health — operator harness-label parsing and recording
    for [POST /api/v1/dashboard/harness-label].

    Harness-health reads are served via GraphQL [Query.harnessHealth]
    ({!Graphql_api}). *)

(** {1 Operator labels} *)

type label_request =
  { label_notes_hash : Eval_calibration.notes_hash
  ; label_verdict : Eval_calibration.label_verdict
  ; label_reason : string
  }

val parse_label_body : string -> (label_request, string) result
(** Parse the harness-label POST body:
    [{"notes_hash": <64 hex>, "verdict": "approve" | "reject",
      "reason": <string>}].
    The verdict is the one the human holds, not agreement with the machine:
    divergence mining compares it against the evaluator's verdict under the
    same notes hash. *)

val record_operator_label : base_path:string -> labeler:string -> label_request -> unit
(** Append the label to the calibration ledger, joined to its verdict by
    [label_notes_hash]. *)
