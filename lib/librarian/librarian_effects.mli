(** What one commit does to a Keeper's Memory
    (RFC librarian-call-only-proposes §8.1).

    The effects are complete: Memory after the commit is {!apply} of Memory
    before it, so a snapshot can be rewritten from the snapshot before it and
    the commit line. *)

open Keeper_memory_os_types

(** Who made a direct write (RFC §8.5). *)
type actor =
  | Keeper (** The Keeper whose Memory it is, by its own tool call. *)
  | Operator of string (** The operator's name. *)

(** Why a fact left Memory. The fact itself stays on the commit line, so a
    removed claim can be found later together with what replaced it.

    An answer causes [Dropped], [Merged_into] and [Revised_into]. A cleanup
    answer can also cause [Molted]. A direct
    write causes [Superseded_by] and [Retracted]. Either can cause
    [Support_lost]. *)
type removal =
  | Dropped of { reason : string }
  | Merged_into of string (** Memory id of the fact that now says it. *)
  | Revised_into of string
  | Superseded_by of string (** Memory id of the claim written in its place. *)
  | Retracted of
      { by : actor
      ; reason : string
      }
  | Support_lost of { missing : string list }
  (** A derived fact whose premises are no longer in Memory. *)
  | Molted of { reason : string }
  (** Archived while making room or during structural cleanup. *)

(** Why one op of an answer was left out. The other ops still apply. *)
type why_not =
  | Unknown_ref (** A name the question did not give, or a fact not in Memory. *)
  | Ref_used_twice (** An earlier op of the same answer already named this fact. *)
  | Source_outside_question (** A unit name the question did not give. *)
  | Source_reserved_for_personal_memory
  (** The answer used this input for a personal fact. The same input cannot
      support an ordinary write in that answer. *)
  | Removed_during_flight of { seq : int }
  (** A direct write removed the fact after the question was made. [seq] is
      the commit that removed it. *)
  | Not_valid_alone
  (** The answer saw one item and no Memory, and tried to remove a fact. *)
  | Not_valid_in_range
  (** An ordinary read requested an operation reserved for cleanup. *)
  | Not_valid_in_room
  (** The answer saw Memory and no unit, and tried to add a fact or to see
      one again: both need a unit, and making room is not reading. *)
  | Successor_unsupported
  (** The fact the op stated or saw again is not in Memory after the answer: it is a
      derived fact, and its premises are not there. Usually the same answer
      removed them. A fact whose premises were already gone before the
      answer is recorded the same way when an op states it. *)
  | Promotion_refused
  (** A source of the op is not for everybody: its direct or transitive
      provenance includes a personal fact or a Board post that is not public,
      or a premise that is not in Memory. *)
  | Refused_by_world_memory of { reason : string }
  (** World Memory does not take the scope, the claim or the facets of a
      [Promote_to_world] op. [reason] is what it said, such as the limit and
      the size of the claim. *)
  | Too_many_promotions
  (** The answer had as many promotions before this one as one answer may
      make. *)

type t =
  { added : fact list
  ; touched : string list (** Only [last_seen] moves. *)
  ; removed : (fact * removal) list
  ; not_applied : (int * why_not * Librarian_answer.new_fact option) list
  (** Op number in the answer counted from 0, the reason, and the claim it
      carried. A refusal at a source boundary ([Promotion_refused],
      [Source_reserved_for_personal_memory]) carries no claim. Ascending by op
      number. *)
  ; sources : (string * int list) list
  (** For a fact an op stated or saw again: the turn log offsets of the units
      it named. *)
  ; promotions : Librarian_lifecycle.world_promotion list
  (** Verified local-to-world memory promotion proposals emitted by
      [Promote_to_world] ops in this commit. *)
  }

val empty : t

val ordinary_projection : t -> t
(** Hide personal facts and private receipts from ordinary journal readers. *)

(** Stable token for a metric label or a log field. *)
val why_not_kind : why_not -> string

val add_facts : fact list -> fact list -> fact list
(** Add ordinary rows and consolidate observations of the same personal fact. *)

(** Memory after the commit made at [at]: removed facts leave, touched facts
    are seen at [at], added facts follow in order. *)
val apply : at:float -> fact list -> t -> fact list
