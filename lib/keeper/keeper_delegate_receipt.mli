(** A newly accepted delegation. The pair identifies the operation for a
    status lookup. Neither completion nor the current state follows from it. *)
type t = private
  { target : string
  ; operation_id : string
  }

(** Call only for a correlated, successful [masc_keeper_delegate] result.
    [None] means there is no unambiguous new submission. A receipt can name
    the target even when the ledger omitted a large input. When present,
    the target in the request and the one in the receipt must agree. *)
val submitted : input:Yojson.Safe.t option -> output:string -> t option
