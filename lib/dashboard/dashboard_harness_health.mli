(** Dashboard_harness_health — operator harness-label parsing and recording
    for [POST /api/v1/dashboard/harness-label].

    Harness-health reads are served via GraphQL [Query.harnessHealth]
    ({!Graphql_api}). *)

(** {1 Operator labels} *)

type label_request =
  { label_notes_hash : Eval_calibration.notes_hash
  ; label_verdict : Eval_calibration.label_verdict
  ; label_reason : string
  ; selected_note : Harness_note.t option
  }

type write_error = Note_changed | Source_unavailable | Write_unconfirmed

type label_receipt

val label_receipt_to_yojson : label_receipt -> Yojson.Safe.t
(** Identity, decision, sharing choice and follow-up status from the
    committed row. No reason, quotation, path or labeler is included. *)

val parse_label_body : string -> (label_request, string) result
(** Parse the harness-label POST body:
    [{"notes_hash": <64 hex>, "verdict": "approve" | "reject",
      "reason": <string>, "shared_note"?: <exact submission preview>}].
    The verdict is the one the human holds, not agreement with the machine:
    divergence mining compares it against the evaluator's verdict under the
    same notes hash. *)

val record_operator_label :
  config:Workspace.config -> labeler:string -> label_request -> (label_receipt, write_error) result
(** Verify an optional quotation against the retained submission before
    appending the judgment. A mismatch writes nothing. *)
