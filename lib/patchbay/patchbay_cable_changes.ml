module Signal = Patchbay_signal
module Jack = Patchbay_first_class

type t = { removed : Signal.cable list; added : Signal.cable list }

let empty = { removed = []; added = [] }

let is_empty = function
  | { removed = []; added = [] } -> true
  | { removed = _ :: _; _ } | { added = _ :: _; _ } -> false

(* Compare the typed ports, including the reader on a connector answer and the
   judge on a tool call. Both are absent from the printable jack address. *)
module Counts = Map.Make (struct
  type t = string option
    * (Signal.cable_ends * Signal.to_members * Jack.wake_mode * Signal.cable_filter * bool
       * Signal.gate_condition option)
  let compare = Stdlib.compare
end)

(* Only the comparison key is ordered. Keep the draft's evaluation order
   and repeated conditions in the cables returned to the caller. *)
let rec gate_key (gate : Signal.gate_condition) : Signal.gate_condition =
  match gate with
  | Gate_all terms -> Gate_all (List.sort Stdlib.compare (List.map gate_key terms))
  | Gate_not inner -> Gate_not (gate_key inner)
  | Gate_const _ | Gate_goal_phase_is _ | Gate_group_has_idle _ | Gate_approval_clear -> gate

let canonical_filter (filter : Signal.cable_filter) : Signal.cable_filter =
  match filter with
  | Filter_effects items -> Filter_effects (List.sort Stdlib.compare items)
  | Filter_writers items -> Filter_writers (List.sort Stdlib.compare items)
  | Filter_slack_mentions { writers; allow } ->
    Filter_slack_mentions
      { writers = Option.map (List.sort Stdlib.compare) writers;
        allow = Patchbay_slack_mentions.selection allow }
  | Filter_channels (These_channels ids) ->
    Filter_channels (These_channels (List.sort String.compare ids))
  | (Filter_channels Every_channel | Filter_any | Filter_verdict _
    | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _) as other -> other

let canonical_members = function
  | Signal.Every_member -> Signal.Every_member
  | Signal.These_members names -> Signal.These_members (List.sort String.compare names)

let route (cable : Signal.cable) =
  Signal.ends_of_cable cable, canonical_members cable.to_members, cable.wake,
  canonical_filter cable.filter, cable.exclude_actor, Option.map gate_key cable.gate

let same_route a b = route a = route b

let unmatched key candidates against =
  let counts = List.fold_left (fun counts cable ->
    Counts.update (key cable) (function None -> Some 1 | Some n -> Some (n + 1)) counts
  ) Counts.empty against in
  let rec walk counts acc = function
    | [] -> List.rev acc
    | cable :: rest ->
        let k = key cable in
        match Counts.find_opt k counts with
        | None -> walk counts (cable :: acc) rest
        | Some 1 -> walk (Counts.remove k counts) acc rest
        | Some n -> walk (Counts.add k (n - 1) counts) acc rest
  in
  walk counts [] candidates

let between ~before ~after =
  (* [a; b] -> [b] must remove a even when a and b deliver identically.
     Only after reserving these pairs may a provisional id be ignored. *)
  let exact (c : Signal.cable) = Some c.id, route c in
  let left = unmatched exact before after and right = unmatched exact after before in
  let renamed c = None, route c in
  { removed = unmatched renamed left right; added = unmatched renamed right left }
