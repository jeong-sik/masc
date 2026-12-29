(** The collaboration view counts only [New] as a dispatch. Both outcomes
    identify an operation the sender can look up after resuming. *)
type admission = New | Existing

type t = private
  { target : string
  ; operation_id : string
  ; admission : admission
  }

(** Call only for a correlated, successful [masc_keeper_delegate] result.
    [None] means there is no unambiguous acceptance. A receipt can name
    the target even when the ledger omitted a large input. When present,
    the target in the request and the one in the receipt must agree. *)
val of_result : input:Yojson.Safe.t option -> output:string -> t option

(** The durable, untruncated result of a successful delegate tool call.
    An input preview may be absent only when the result names the peer. *)
val of_ledger : Yojson.Safe.t -> t option
