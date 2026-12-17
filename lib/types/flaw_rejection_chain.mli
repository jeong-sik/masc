(** A Task's chain of rejections that named flaws (RFC
    a-production-template-brings-qualified-desks-and-typed-checks D5).

    The chain is the Task's {!Types_core.Flaw_rejection} rows, oldest first.
    A rejection that names no flaws is not in it. The extracted progress laws
    ({!Failure_progress_laws}) compute a new row's progress, the same laws a
    group check's failures use. *)

(** [rows] and, after them, the rejection of [verification_id] with its
    progress against [rows]; and that new row. Refuses a verification id
    [rows] already hold. *)
val append
  :  Types_core.Flaw_rejection.t list
  -> verification_id:string
  -> authority:Types_core.completion_authority
  -> flaws:Rejection_flaws.t
  -> rejected_at:string
  -> (Types_core.Flaw_rejection.t list * Types_core.Flaw_rejection.t, string) result
