type t = { input : int; read : int; write : int option }

let consistent ~input ~read ~write =
  let nonnegative n = n >= 0 in
  Option.for_all nonnegative input && Option.for_all nonnegative read
  && Option.for_all nonnegative write
  && match input, read, write with
     | Some n, Some r, w -> r <= n && Option.for_all (fun w -> w <= n - r) w
     | Some n, None, Some w -> w <= n
     | None, Some r, Some w -> w <= max_int - r
     | Some _, None, None | None, (Some _ | None), None | None, None, Some _ -> true
;;

let make ~input ~read ~write =
  match read with
  | Some r when consistent ~input:(Some input) ~read ~write ->
    Some { input; read = r; write }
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
