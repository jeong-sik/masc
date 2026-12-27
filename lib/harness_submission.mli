(** A short quotation from the exact submission that a judge saw.
    The caller checks workspace administrator access before reading. *)
type t = Harness_note.t

type error =
  | Original_missing
  | Original_unreadable
  | Original_mismatch
  | Note_unreadable

val read :
  config:Workspace.config ->
  Eval_calibration.verdict_record ->
  (t option, error) result
(** [Ok None] means the verdict has no retained source or the submission
    contains no note. A broken link is an error. No current Task is read. *)
