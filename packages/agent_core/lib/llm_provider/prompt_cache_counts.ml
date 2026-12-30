type t = { input : int; read : int; write : int option }

let make ~input ~read ~write =
  match read with
  | Some read
    when read >= 0 && read <= input
         && Option.for_all (fun n -> n >= 0 && n <= input - read) write ->
    Some { input; read; write }
  | Some _ | None -> None
;;

let add left right =
  (* The parts cannot exceed their input. *)
  if right.input > max_int - left.input then None
  else
    let write = match left.write, right.write with
      | Some a, Some b -> Some (a + b)
      | None, _ | Some _, None -> None
    in
    Some { input = left.input + right.input; read = left.read + right.read; write }
;;

let ratio counts =
  if counts.input = 0 then None
  else if counts.read = counts.input then Some 1.
  else
    let share = Float.of_int counts.read /. Float.of_int counts.input in
    (* Above 2^53, two different integers can become the same float. *)
    Some (if share >= 1. then Float.pred 1. else share)
;;

let percent counts = Option.map (( *. ) 100.) (ratio counts)
