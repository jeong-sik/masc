(** One drop on a patch: whether it lands, what it still has to ask, and the
    change it makes.

    Nothing is kept between calls. The caller sends the same drop again with
    an answer for every question it was shown. *)

(** Why the answers sent with a drop did not finish it. *)
type rejection =
  | Answer_missing of string  (** The [field_id] of a question left open. *)
  | Answer_invalid of
      { field_id : string
      ; detail : string
      }
  | Answers_refused of Patchbay_drop_board.refusal_reason
      (** The answers name a drop the patch does not take. *)

val rejection_to_string : rejection -> string

type outcome =
  | Committed of Patchbay_drop_intake.dock_commit
  | Refused of Patchbay_drop_board.refusal_reason
      (** The target does not take this subject. *)
  | Needs_answers of
      { questions : Patchbay_drop_intake.intake_question list
      ; rejected : rejection option
      }
      (** [rejected] is [None] when the call carried no answers. [questions]
          can be longer than the list the answers were written for: answers
          that close a loop add the questions about how the loop wakes. *)

(** [Error] when the drop is allowed but its result cannot be laid out. *)
val drop :
  ctx:Patchbay_drop_board.patch_context ->
  subject:Patchbay_drop_board.drag_subject ->
  target:Patchbay_drop_board.snap_target ->
  answers:(string * Patchbay_drop_intake.intake_answer) list ->
  (outcome, string) result
