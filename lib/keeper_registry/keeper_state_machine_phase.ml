(** The extracted lifecycle supplies the constructors and their order.
    Keep the established OCaml names and wire labels here. *)

type phase = Keeper_state_machine_laws.phase =
  | Offline
  | Running
  | Draining
  | Paused
  | Stopped
  | Crashed
  | Restarting

let phase_to_string = function
  | Offline -> "offline"
  | Running -> "running"
  | Draining -> "draining"
  | Paused -> "paused"
  | Stopped -> "stopped"
  | Crashed -> "crashed"
  | Restarting -> "restarting"
;;

let all_phases = Keeper_state_machine_laws.all_phases

let phase_of_string =
  (* Index once, using the same labels as the writer. Candidates sharing
     an initial byte are distinguished by the entire wire value. *)
  let index label = Char.code label.[0] in
  let max_index =
    List.fold_left (fun i p -> max i (index (phase_to_string p))) 0 all_phases
  in
  let labels = Array.make (max_index + 1) [] in
  List.iter (fun phase ->
    let label = phase_to_string phase in
    let i = index label in
    labels.(i) <- (label, Some phase) :: labels.(i)) all_phases;
  let rec lookup wire = function
    | [] -> None
    | (label, result) :: rest ->
      if String.equal wire label then result else lookup wire rest
  in
  fun wire ->
    if String.equal wire "" || index wire > max_index then None
    else lookup wire labels.(index wire)
;;
