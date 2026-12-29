(** A read of one retained submission, independent of ledger append order. *)

val related : verification_id:string -> Yojson.Safe.t -> bool
(** Select the named verification and rows that explicitly name it as their
    predecessor. The caller has already selected the Task. *)

type t

val of_rows : task_id:string -> verification_id:string -> Yojson.Safe.t list -> t
(** Inspect the selected rows together. A successor can arrive before the
    original. A replacement establishes supersession, while a correction link
    alone cannot establish the missing verdict. Contradictory records never
    establish a decision. *)

val matching_changes : t -> int
(** Count only the requested verification's own rows, including replays. *)

val to_yojson : t -> Yojson.Safe.t
(** Only identifiers, recorded times, authority and the observed state. *)
