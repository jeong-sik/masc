(** Outcome-kind polymorphic variant and projection helpers for keeper execution
    receipts. *)

type outcome_kind =
  [ `Ok
  | `Skipped
  | `Error
  | `Cancelled
  ]

val outcome_kind_to_string : outcome_kind -> string
val outcome_kind_to_receipt_tag : outcome_kind -> string

(** Inverse of {!outcome_kind_to_receipt_tag}; [None] for any other string. *)
val outcome_kind_of_receipt_tag : string -> outcome_kind option
