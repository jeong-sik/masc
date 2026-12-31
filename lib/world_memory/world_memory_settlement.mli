(** Ends shared World facts whose content a wiki page now holds. The page is
    where they are read and corrected from then on. *)

type outcome =
  | Settled
  | Already_ended
      (** It was [Superseded] or [Molted] before. Sending the same page and
          ids again is no failure. *)
  | Not_found
      (** Nobody has this id, or it names no shared fact that the caller may
          read. The two answer alike, so an answer does not tell that a fact is
          there. *)

val settle
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> now:float
  -> actor:string
  -> page:string
  -> revision:int
  -> string list
  -> ((string * outcome) list, World_memory_db.error) result
(** One outcome for each id, in the order given, all from one transaction. A
    shared fact that the caller reads ({!World_memory_snapshot.shared}) and that
    is active becomes [Superseded], whoever proposed it and whether or not it is
    the fact of a shared ledger claim. The others stay as they are. The
    database keeps the page and its revision for each, and the fact's versions
    name [actor].

    No fact takes its place, so {!World_memory_promotion} writes neither the
    same text nor the same ledger claim again. *)

val page_on
  :  Sqlite3.db
  -> fact_id:string
  -> (string option, World_memory_db.error) result
(** The page that settled this fact. *)

val page_of_text
  :  Sqlite3.db
  -> scope:World_memory_types.scope
  -> claim:string
  -> (string option, World_memory_db.error) result
(** The page that settled a fact of this scope and exact text. A text can have
    been proposed again under an id of its own after its first fact was
    replaced, so the text's first id alone does not tell. *)

val settled_on
  :  Sqlite3.db
  -> ((World_memory_types.world_fact * string) list, World_memory_db.error) result
(** Every settled fact with the page that holds its content now. *)
