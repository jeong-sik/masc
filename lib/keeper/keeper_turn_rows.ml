module Window = Runtime_model_input_tail_window

let turn_at openings atom =
  Option.bind (Window.opening_message openings atom) Keeper_turn_ref_metadata.turn_number_of_message
;;

let first_unread openings ~read_through ~from =
  let atom_count = Window.openings_atom_count openings in
  let rec end_of turn atom =
    if Option.equal Int.equal (turn_at openings atom) (Some turn)
    then end_of turn (atom + 1)
    else atom
  in
  let rec pass atom =
    match turn_at openings atom with
    | Some turn when turn <= read_through ->
      let next = end_of turn (atom + 1) in
      if next < atom_count && Option.is_none (turn_at openings next) then atom else pass next
    | Some _ | None -> atom
  in
  pass from
;;

type run =
  { from : int
  ; last_turn : int
  }

let run_before openings ~atom =
  let rec walk first last_turn =
    match turn_at openings (first - 1) with
    | Some turn -> walk (first - 1) (Int.max turn last_turn)
    | None -> { from = Window.sends_from openings ~first_atom:first; last_turn }
  in
  Option.map (walk (atom - 1)) (turn_at openings (atom - 1))
;;
