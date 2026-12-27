(** Every version of a shared fact, kept after the change log has dropped its
    changes. *)

open World_memory_types

type action =
  | Recorded
  | Revised
  | Retracted

val action : previous_scope:scope option -> lifecycle -> action
(** What the write of a version did; [previous_scope] is the scope of the one
    before it, if there was one. *)

val action_to_string : action -> string

val is_public : scope:scope -> previous_scope:scope option -> bool
(** Whether a version is kept: neither it nor the one before it is private. *)

type writer = Librarian_promotion of { keeper_id : string }

type event =
  { seq : int
  ; revision : int
  ; claim : string
  ; at_unix : float
  ; lifecycle : lifecycle
  ; action : action
  ; actor : string
  ; writer : writer option  (** Only a Keeper's promotion names one. *)
  ; promotion_source_recorded : bool
        (** A receipt of the promotion is stored. It says nothing about where
            the promotion came from; {!read_promotion_source} does, for a reader
            of the writer. *)
  }

type t =
  { captured : event
  ; events : event list
  ; complete : bool
  }

(** One version of a fact, as somebody saw it. *)
type captured =
  { fact_id : string
  ; revision : int
  ; updated_seq : int
  ; claim : string
  }

(** The Librarian's promotion that wrote a version. *)
type promotion =
  { keeper_id : string
  ; receipt : Librarian_lifecycle.world_promotion_receipt option
  }

val record
  :  Sqlite3.db
  -> previous:world_fact option
  -> fact:world_fact
  -> promotion:promotion option
  -> actor:string
  -> now:float
  -> (unit, World_memory_db.error) result
(** Inside the write transaction that wrote [fact]. Only a version that
    {!is_public} is kept: nobody could be shown another. *)

val read
  :  base_path:string
  -> captured list
  -> (t option list, World_memory_db.error) result
(** The history around each captured version, in the order asked, all from one
    read transaction: the version, its near neighbours, the first and the last,
    in the order of their sequences. [complete] says that every revision from
    the first to the current one is there. [None] when the version is not the
    stored one, or its fact is private now. *)

val read_promotion_source
  :  base_path:string
  -> captured
  -> event_seq:int
  -> can_read_source:(string -> bool)
  -> ((string * Librarian_lifecycle.world_promotion_receipt) option, World_memory_db.error) result
(** The Keeper that promoted one version of the captured fact, and its receipt.
    [None] when the captured version is not proved, nobody promoted that
    version, no receipt is stored, or [can_read_source] refuses the Keeper. *)
