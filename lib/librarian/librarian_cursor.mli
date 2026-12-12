(** The same commit tail supplies both the reader's starting position
    and the set of rows that protect bundles from collection. *)
type t = private
  { file : Keeper_turn_log.Log_id.t
  ; offset : int
  ; covered : Keeper_turn_log.mark
  ; partition : Agent_core.Checkpoint_objects.digest option
  ; through : Librarian_unit.item_name Librarian_reader_laws.coverage
  }

val of_tail : Librarian_log.line -> t
