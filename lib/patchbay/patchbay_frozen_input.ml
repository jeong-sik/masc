type t = Goal of Patchbay_goal_input.t | Task of Patchbay_task_input.evidence | Addon of Patchbay_addon_input.t

let event_id = function
  | Goal row -> row.Patchbay_goal_input.event_id
  | Task row -> row.occurrence
  | Addon row -> row.event_id

let matches_ref input (pointer : Patchbay_first_class.payload_ref) = match input with
  | Goal row -> Patchbay_goal_input.matches_ref row pointer
  | Addon row -> Patchbay_first_class.equal_payload_ref row.pointer pointer
  | Task row -> Patchbay_first_class.equal_payload_ref_kind pointer.kind Task_ref
                && String.equal row.task pointer.id && String.equal row.revision pointer.revision_digest

let equal a b = match a,b with
  | Goal a,Goal b -> Patchbay_goal_input.equal a b
  | Task a,Task b -> a = b
  | Addon a,Addon b -> a = b
  | Goal _,(Task _ | Addon _) | Task _,(Goal _ | Addon _) | Addon _,(Goal _ | Task _) -> false

let merge inputs =
  let module Occurrences = Map.Make (String) in
  List.fold_left (fun result input ->
    Result.bind result (fun known ->
      let id = event_id input in
      match Occurrences.find_opt id known with
      | None -> Ok (Occurrences.add id input known)
      | Some previous when equal previous input -> Ok known
      | Some _ -> Error ("conflicting frozen input at occurrence " ^ id))) (Ok Occurrences.empty) inputs
  |> Result.map (fun map -> List.map snd (Occurrences.bindings map))

let goals = List.filter_map (function Goal row -> Some row | Task _ | Addon _ -> None)
let tasks = List.filter_map (function Task row -> Some row | Goal _ | Addon _ -> None)
let addons = List.filter_map (function Addon row -> Some row | Goal _ | Task _ -> None)

let to_yojson = function
  | Goal row -> Patchbay_goal_input.to_yojson row
  | Task row -> `Assoc ["task_transition", Patchbay_task_input.evidence_to_yojson row]
  | Addon row -> `Assoc ["addon", Patchbay_addon_input.to_yojson row]

let of_yojson = function
  | `Assoc ["addon", row] ->
      Patchbay_addon_input.of_yojson row |> Result.map (fun value -> Addon value)
  | `Assoc ["task_transition", row] ->
      Patchbay_task_input.evidence_of_yojson row |> Result.map (fun value -> Task value)
  | raw -> Patchbay_goal_input.of_yojson raw |> Result.map (fun value -> Goal value)
