type t = Goal of Patchbay_goal_input.t | Task of Patchbay_task_input.evidence

let event_id = function Goal row -> row.Patchbay_goal_input.event_id | Task row -> row.occurrence

let matches_ref input (pointer : Patchbay_first_class.payload_ref) = match input with
  | Goal row -> Patchbay_goal_input.matches_ref row pointer
  | Task row -> Patchbay_first_class.equal_payload_ref_kind pointer.kind Task_ref
                && String.equal row.task pointer.id && String.equal row.revision pointer.revision_digest

let equal a b = match a,b with
  | Goal a,Goal b -> Patchbay_goal_input.equal a b
  | Task a,Task b -> a = b
  | Goal _,Task _ | Task _,Goal _ -> false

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

let goals = List.filter_map (function Goal row -> Some row | Task _ -> None)
let tasks = List.filter_map (function Task row -> Some row | Goal _ -> None)

(* v3 already stores the unwrapped, strictly decoded Goal row here. The Task
   branch has a disjoint closed shape, so earlier v3 receipts still identify
   exactly the Goal inputs they actually held. *)
let to_yojson = function
  | Goal row -> Patchbay_goal_input.to_yojson row
  | Task row -> `Assoc ["task_transition", Patchbay_task_input.evidence_to_yojson row]

let of_yojson = function
  | `Assoc ["task_transition", row] ->
      Patchbay_task_input.evidence_of_yojson row |> Result.map (fun value -> Task value)
  | raw -> Patchbay_goal_input.of_yojson raw |> Result.map (fun value -> Goal value)
