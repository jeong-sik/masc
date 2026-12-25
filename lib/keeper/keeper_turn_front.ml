type t =
  { stored : Keeper_carried_front.seed_reader
  ; mutable moved : Keeper_carried_front.seed option
  }

let nothing_stored ~runtime_id:_ ~openings:_ = Keeper_carried_front.no_seed_read

let create reader =
  { stored = Option.value reader ~default:nothing_stored; moved = None }
;;

let stored t = t.stored
let moved t = t.moved
let move_to t seed = t.moved <- Some seed
let restore t prior = t.moved <- prior

let read t ~runtime_id ~openings =
  let stored = t.stored ~runtime_id ~openings in
  match t.moved with
  | None -> stored
  | Some _ as seed ->
    let is_refusal = function
      | Keeper_carried_front.Dropped_refused_start _ -> true
      | Keeper_carried_front.Dropped_seed _ -> false
    in
    { Keeper_carried_front.no_seed_read with
      seed
    ; refused_start = stored.refused_start
    ; dropped = List.filter is_refusal stored.dropped
    }
;;
