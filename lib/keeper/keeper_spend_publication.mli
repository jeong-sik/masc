(** The exact cost rows committed with a Keeper's cumulative positions.
    A restart can publish a missing row without resolving from an already
    advanced cursor. Raw observations and manual cost entries are never
    publications. *)
type t = private
  { agent : string
  ; key : Cost_ledger.inference_key
  ; day : string
  ; payload : Yojson.Safe.t
  }

val of_json : Yojson.Safe.t -> (t, string) result
val covers : t -> Cost_ledger.inference_identity -> bool
(** A Keeper allocates a trace and turn number before writing any raw
    observations. A publication for that turn covers its committed input. *)
