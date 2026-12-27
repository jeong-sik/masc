module Signal = Patchbay_signal
module Jack = Patchbay_first_class

type t = { removed : Signal.cable list; added : Signal.cable list }

let is_empty = function
  | { removed = []; added = [] } -> true
  | { removed = _ :: _; _ } | { added = _ :: _; _ } -> false

(* Compare the typed ports, including the reader on a connector answer and the
   judge on a tool call. Both are absent from the printable jack address. *)
module Route = Map.Make (struct
  type t = Signal.cable_ends * Jack.wake_mode * Signal.cable_filter * bool * Signal.gate_condition option
  let compare = Stdlib.compare
end)

(* Only the comparison key is ordered. Keep the draft's evaluation order
   and repeated conditions in the cables returned to the caller. *)
let rec gate_key (gate : Signal.gate_condition) : Signal.gate_condition =
  match gate with
  | Gate_all terms -> Gate_all (List.sort Stdlib.compare (List.map gate_key terms))
  | Gate_not inner -> Gate_not (gate_key inner)
  | Gate_const _ | Gate_goal_phase_is _ | Gate_group_has_idle _ | Gate_approval_clear -> gate

let route (cable : Signal.cable) =
  let filter : Signal.cable_filter =
    match cable.filter with
    | Filter_effects items -> Filter_effects (List.sort Stdlib.compare items)
    | Filter_writers items -> Filter_writers (List.sort Stdlib.compare items)
    | Filter_channels (These_channels ids) ->
        Filter_channels (These_channels (List.sort String.compare ids))
    | (Filter_channels Every_channel | Filter_any | Filter_verdict _
      | Filter_tool_name _ | Filter_goal_id _ | Filter_has_ref _) as other -> other
  in
  Signal.ends_of_cable cable, cable.wake, filter, cable.exclude_actor, Option.map gate_key cable.gate

let same_route a b = route a = route b

let unmatched candidates against =
  let counts = List.fold_left (fun counts cable ->
    Route.update (route cable) (function None -> Some 1 | Some n -> Some (n + 1)) counts
  ) Route.empty against in
  let rec walk counts acc = function
    | [] -> List.rev acc
    | cable :: rest ->
        let key = route cable in
        match Route.find_opt key counts with
        | None -> walk counts (cable :: acc) rest
        | Some 1 -> walk (Route.remove key counts) acc rest
        | Some n -> walk (Route.add key (n - 1) counts) acc rest
  in
  walk counts [] candidates

let between ~before ~after =
  { removed = unmatched before after; added = unmatched after before }
