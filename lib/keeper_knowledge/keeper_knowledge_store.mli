(** One Keeper's knowledge in one SQLite file
    (RFC a-keeper-keeps-knowledge-until-its-source-ends §3.5).

    The file holds the items and, append-only, the operations of every
    committed answer. {!Keeper_knowledge.commit} decides what an answer
    changes. This module reads the store it needs and writes the change in
    one transaction. Every call blocks on the file. *)

type t

type error =
  | Unavailable of string (** The file cannot be read or written now. *)
  | Refused of string
  (** The file is not a store of this version, or its rows do not hold
      together. It is left as it is. *)

val error_to_string : error -> string

(** The store of the Keeper whose directory this is. A missing one is made,
    empty. The file is readable by its owner alone. *)
val open_ : directory:string -> (t, error) result

val read : t -> (Keeper_knowledge.store, error) result

type outcome =
  | Committed of Keeper_knowledge.store
  | Rejected of (int * Keeper_knowledge.refusal) list
  | Moved
  (** Another answer was committed after the question was made, so this one
      is not applied. *)

(** Applies the answer to a question made when [answers] answers were
    committed. Each commit adds one, also one without operations, so the
    same count means the same items and the same place in the turn log. [at]
    is the time to record. *)
val commit
  :  t
  -> at:float
  -> answers:int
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
