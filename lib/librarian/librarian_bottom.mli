(** The size facts of the head item, held by its writer between asks (RFC
    librarian-call-only-proposes §7.4).

    Once the width memory has narrowed to one item, no question is
    narrower. From there a slot's refusal for size is a fact about that
    question: sending the same question to the same slot again is the same
    call twice. The writer keeps those facts for the head item's two
    questions, the one that shows it with Memory and the one that shows it
    alone, and an ask does not call a slot that has one.

    A fact is held under the question's id and the slot's key. Another
    rendering of Memory, a changed prompt or a different item can give a
    different id. The snapshot basis is checked separately. The question
    asked alone can keep its id across writes. A change of target or window
    gives the slot another key, even under the same name. The writer
    empties this when reading moves, on an operator's [Resume] and at boot,
    the three times of §7.4.
    Nothing here reads a file or a clock.

    The decision functions are extracted from
    [proofs/librarian_bottom/LibrarianBottomLaws.v]. *)

(** Which of the head item's two questions. *)
type which = Librarian_bottom_laws.which =
  | With_memory (** The head item with Memory and the working state. *)
  | Alone (** The head item and nothing else ([Read_item_alone]). *)

type t

val empty : t

(** The facts held under this question's id: the slots an ask of it does
    not call, with what each said. *)
val known
  :  t
  -> which
  -> Librarian_question_id.t
  -> (Librarian_memory_lane.slot_key * Librarian_slot_outcome.size_fact) list

(** Takes the uniquely attributed [Refused (Sized _)] outcomes of a one-item question. Under the
    id held they join the facts held, a slot's new fact in place of its old
    one; under another id they replace them. A result with no size fact
    changes nothing. A refusal that gives no size and a silence are not
    kept: the provider may answer the next call otherwise. *)
val learn
  :  t
  -> which
  -> Librarian_question_id.t
  -> (Librarian_memory_lane.slot_key * Librarian_slot_outcome.unanswered) list
  -> t

(** What every slot the lane declares now said to one question. *)
type verdict =
  | Input (** Each has a size fact, and each fact is [Input_too_large]. *)
  | All_not_input (** Each has a size fact, and not every fact is [Input_too_large]. *)
  | Not_all
  (** One has none: it refused without a size, said nothing, was not in the
      walk, had multiple outcomes, or was declared and not admitted. *)

(** Folds the outcomes of one question over the slots [lane] declares. A
    slot whose fact was held is in [slots] already: the ask filled it from
    {!known} and did not call it. A slot in [slots] that [lane] no longer
    declares is not read. *)
val fold
  :  Librarian_memory_lane.t
  -> (Librarian_memory_lane.slot_key * Librarian_slot_outcome.unanswered) list
  -> verdict

(** A slot declared now has no single outcome or explicitly stayed silent.
    A declared slot that was never admitted also counts as silent. *)
val silent
  :  Librarian_memory_lane.t
  -> (Librarian_memory_lane.slot_key * Librarian_slot_outcome.unanswered) list
  -> bool

(** The result of judging a one-item ask. A stale snapshot or a changed
    lane with no overlap calls for a new range. Only a unanimous input
    refusal can advance to the item alone or skip it. *)
val decide
  :  which
  -> current:bool
  -> replaced:bool
  -> Librarian_memory_lane.t
  -> (Librarian_memory_lane.slot_key * Librarian_slot_outcome.unanswered) list
  -> Librarian_bottom_laws.action
