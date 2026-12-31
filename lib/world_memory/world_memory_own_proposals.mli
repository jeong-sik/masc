(** The World facts one Keeper proposed that are active or that a wiki page
    holds now, each tied to the memories of that Keeper it rests on now. The
    Keeper's Librarian is shown them, so that it can replace an earlier
    promotion instead of adding a reworded copy, and does not propose again what
    a page says. *)

type standing =
  | Replaceable  (** {!alone}: its proposer may replace it. *)
  | Not_replaceable
  | In_wiki_page of string
      (** It is no longer active: this page took it over
          ({!World_memory_settlement}). *)

type t =
  { fact_id : string
  ; scope : World_memory_types.scope
  ; claim : string
  ; from : string list
  (** Memory ids that current Memory holds: a cited source itself, or the
      memory that took its place. Never empty, none repeated. *)
  ; standing : standing
  }

val is_text_fact : World_memory_types.world_fact -> bool
(** Whether the fact is known by its text, and not by a claim of the shared
    ledger. Only such a fact can fold into a ledger claim's fact. *)

val alone : keeper_id:string -> World_memory_types.world_fact -> bool
(** Whether the fact is this Keeper's to replace. It is the one proposer, the
    fact is still [Working], and {!is_text_fact} holds. The fact of a ledger
    claim is where every Keeper's promotion of that claim joins, so ending it
    would leave the others nowhere to join: the ledger alone decides it. *)

val select
  :  keeper_id:string
  -> held:(string -> string option)
  -> settled_in:(string -> string option)
  -> World_memory_types.world_fact list
  -> t list
(** [held] says which current memory a cited source is now, or [None] when no
    current memory holds it. A fact with no source held is left out.
    [settled_in] names the page that holds an ended fact of this id; one that
    ended in another way is left out. In the order the facts were first
    written. *)

val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> keepers_dir:string
  -> keeper_id:string
  -> current:Keeper_memory_os_types.fact list
  -> (t list, string) result
(** Reads World Memory, then follows each cited source through the Keeper's
    merges, revisions and superseding writes ({!Keeper_memory_left}). A source
    whose history does not read is not held. Without a World database there are
    none.

    A fact that several Keepers proposed shows the wording of the last of them,
    so it is left out unless [reads_keeper] allows every one
    ({!World_memory_types.fact_readable}). *)
