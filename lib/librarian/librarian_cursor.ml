module Laws = Librarian_reader_laws

type t =
  { file : Keeper_turn_log.Log_id.t
  ; offset : int
  ; covered : Keeper_turn_log.mark
  ; through : Librarian_unit.item_name Laws.coverage
  }

let of_tail : Librarian_log.line -> t = function
  | Started { turn_log; turn_log_offset; covered; _ } ->
    { file = turn_log; offset = turn_log_offset; covered; through = First }
  | Committed { turn_log; turn_log_offset; covered; covers_through; _ } ->
    let through : Librarian_unit.item_name Laws.coverage =
      match covers_through with
      | Before_first -> First
      | Through { line; within = Whole } -> Entire line
      | Through { line; within = Item name } -> Inside (line, name)
    in
    { file = turn_log; offset = turn_log_offset; covered; through }
;;

let usable t ~present = Laws.usable t.through t.offset present
