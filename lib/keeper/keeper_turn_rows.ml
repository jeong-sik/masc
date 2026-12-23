module Window = Runtime_model_input_tail_window

(* The number of the turn whose row opens [atom]. *)
let turn_at openings atom =
  Option.bind (Window.opening_message openings atom) Keeper_turn_bridge.bridged_turn_ref_of_message
  |> Option.map Ids.Turn_ref.absolute_turn
;;

let rec first_unread openings ~read_through ~from =
  match turn_at openings from with
  | Some turn when turn <= read_through -> first_unread openings ~read_through ~from:(from + 1)
  | Some _ | None -> from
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
