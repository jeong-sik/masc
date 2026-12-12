module Laws = Librarian_reader_laws

type t =
  { file : Keeper_turn_log.Log_id.t
  ; offset : int
  ; covered : Keeper_turn_log.mark
  ; partition : Agent_core.Checkpoint_objects.digest option
  ; through : Librarian_unit.item_name Laws.coverage
  }

let of_position ~file ~offset ~covered (position : Librarian_log.position) =
  let (through, partition) : Librarian_unit.item_name Laws.coverage * _ =
    match position with
    | Before_first -> First, None
    | Through { line; within = Whole } -> Entire line, None
    | Through { line; within = Item name } -> Inside (line, name), None
    | Through { line; within = Bound_item (name, digest) } -> Inside (line, name), Some digest
  in
  { file; offset; covered; through; partition }
;;

let of_tail : Librarian_log.line -> t = function
  | Started { turn_log; turn_log_offset; covered; _ } ->
    of_position ~file:turn_log ~offset:turn_log_offset ~covered Before_first
  | Committed { turn_log; turn_log_offset; covered; covers_through; _ } ->
    of_position ~file:turn_log ~offset:turn_log_offset ~covered covers_through
;;
