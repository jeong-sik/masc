(** What an answer does to Memory, as a pure function
    (RFC librarian-call-only-proposes §8.2, step 1, §8.3 + Living Evolutionary
    Memory).

    A flaw in one op leaves out that op and nothing else.

    {b Evolutionary ops.}
    - [Add], [Merge], [Revise]: accept both [Observed] and [Derived] bases.
      A [Derived] fact is kept only when at least one derivation has all of
      its premises supported after the commit; otherwise the op is withdrawn
      as [Successor_unsupported].
    - [Synthesize]: resolves short premise refs ([m1], [m2], ...) to canonical
      memory IDs, constructs a [Derived] fact citing those premises, and
      preserves the premise facts in Memory.
    - [Molt]: archives named facts as {!Librarian_effects.Molted} only
      when making room or running a structural cleanup. An ordinary read
      leaves this operation out without spending its references.
    - [Promote_to_world]: resolves supporting local fact refs to canonical
      [source_fact_ids] and records a {!Librarian_lifecycle.world_promotion}
      in [effects.promotions] without removing local facts. If any supporting
      source leaves Memory in the same answer, the promotion is withdrawn as
      [Successor_unsupported]. {!World_memory_write.content} judges its scope,
      claim and facets, so World Memory takes what the effects hold. The names
      in [replaces] resolve against [shared] alone, and one answer names each
      at most once. A promotion replaces facts of its own scope only. *)

open Keeper_memory_os_types

(** Whether a fact of [facts], or anything it is derived from, is a personal
    fact or was read from a Board post that is not public. A premise that
    [facts] does not hold counts as one, because nothing says where it was
    read. No answer promotes such a fact to World Memory. *)
val rests_on_private
  :  is_public_board_post:(Board_types.Post_id.t -> bool)
  -> facts:fact list
  -> fact
  -> bool

(** A World fact the answer may replace, and the scope it was shared in. *)
type shared_fact =
  { fact_id : string
  ; scope : World_memory_types.scope
  }

type read =
  | Range of
      { memory : (string * string) list
      ; shared : (string * shared_fact) list
      (** Short name of each promotion of this Keeper that the question let the
          answer replace. *)
      ; units : (string * int) list
      }
  | Item_alone of { units : (string * int) list }

type personal_source =
  { unit_name : string
  ; item_index : int
  ; observation : Keeper_external_attention.item
  }
(** A verified original observation taken from this question's shown items. *)

type shown =
  | Read of read
  | Room of
      { memory : (string * string) list
      ; shared : (string * shared_fact) list
      }
  | Molt of
      { memory : (string * string) list
      ; shared : (string * shared_fact) list
      ; trigger : Librarian_lifecycle.molt_trigger
      }
  (** Proactive declarative consolidation, synthesis, and molting triggered at
      a structural lifecycle boundary (no new units). *)

type working_state =
  | Kept
  | Replaced of string
  | Alone of Librarian_log.alone_working_state

type t =
  { facts : fact list
  ; effects : Librarian_effects.t
  ; working_state : working_state
  }

(** [keeper] is the name of the Keeper whose Memory this is. It may promote
    into its own private scope and into no other Keeper's.

    [removed_since] lists removals in commit order. Resolve references,
    explicit premises and output ids against the latest removal of each
    id, even if a later direct write has restored it. *)
val of_answer
  :  ?is_public_board_post:(Board_types.Post_id.t -> bool)
  -> ?redact:Keeper_secret_redaction.t
  -> ?personal_sources:personal_source list
  -> keeper:string
  -> shown:shown
  -> facts:fact list
  -> removed_since:(string * int) list
  -> at:float
  -> trace_id:string
  -> Librarian_answer.t
  -> t
