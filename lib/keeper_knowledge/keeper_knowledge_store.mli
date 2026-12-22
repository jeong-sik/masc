(** One Keeper's knowledge in one SQLite file
    (RFC a-keeper-keeps-knowledge-until-its-source-ends §3.5).

    The file holds the items and, append-only, the operations of every
    committed answer. {!Keeper_knowledge.commit} decides what an answer
    changes. This module gives it the items that the answer can depend on and
    writes the change, in one transaction. Every call blocks on the file. *)

type t

type error =
  | Unavailable of string (** The file cannot be read or written now. *)
  | Refused of string
  (** The file is not a store of this version, or its rows do not hold
      together. They are left as they are. *)

val error_to_string : error -> string

(** The store in the file at [path]. A file that is missing or empty becomes
    an empty store. After it only the file's owner can read the file. *)
val open_ : path:string -> (t, error) result

(** Which state of the store was read. Every committed answer makes a new
    one. A copy of the file has the same one, and no other store does. *)
type position

val read : t -> (position * Keeper_knowledge.store, error) result

type outcome =
  | Committed
  | Rejected of (int * Keeper_knowledge.refusal) list
  | Moved
  (** The store is in another state: another answer was committed, the file
      was put back from a copy, or another store lies at its path. This
      answer is not applied. *)

(** Applies the answer to a question made from the store that was read at
    the position. Each commit moves it, also one without operations. [at] is
    the time to record. The file is locked while [capacity] and
    [source_state] are called, so neither may wait for anything. After
    [Unavailable] the answer may have been kept; {!read} tells. *)
val commit
  :  t
  -> at:float
  -> position
  -> capacity:(Keeper_knowledge.scope -> int)
  -> source_state:(Keeper_knowledge.source -> Keeper_knowledge.source_state)
  -> Keeper_knowledge.question
  -> Keeper_knowledge.operation list
  -> (outcome, error) result

type answer =
  { number : int (** What {!Keeper_knowledge.status} calls the answer. *)
  ; at : float
  ; read_to : int
  ; operations : Keeper_knowledge.operation list
  }

(** Every committed answer, oldest first. *)
val answers : t -> (answer list, error) result
