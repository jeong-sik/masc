open Alcotest
module S = Measured_samples
module R = Tool_rank_laws

let rank_percent = function
  | R.P50 -> 50
  | R.P90 -> 90
  | R.P95 -> 95
  | R.P99 -> 99

(* An independent full sort on small populations. Every product fits in int. *)
let sorted rule p xs =
  let n = Array.length xs and percent = rank_percent p in
  if n = 0 then None
  else
    let offset = (n - 1) * percent in
    Some (match rule with
      | S.Rounded -> xs.((offset + 50) / 100)
      | S.Nearest_rank -> xs.(((n * percent) + 99) / 100 - 1)
      | S.Linear ->
        let lower = xs.(offset / 100) and upper = xs.((offset + 99) / 100) in
        Float.fma (upper -. lower) (float_of_int (offset mod 100) /. 100.) lower)

let check_population data =
  let t = S.create () in
  List.iter (S.add t) data;
  let xs = List.filter (fun x -> Float.is_finite x && x >= 0.) data |> Array.of_list in
  Array.sort Float.compare xs;
  let count = Array.length xs in
  check int "measured count" count (S.length t);
  let value = float 0. in
  let read = S.reader ~population:t in
  List.iter (fun rule ->
    List.iter (fun p ->
      let expected = sorted rule p xs in
      let median = sorted rule R.P50 xs in
      check (option value) "point" expected (S.percentile_in_place rule p t);
      let pair = S.summary_in_place rule ~tail:p t in
      check (option value) "median" median (Option.map (fun s -> s.S.median) pair);
      check (option value) "tail" expected (Option.map (fun s -> s.S.tail) pair);
      check (option value) "maximum"
        (if count = 0 then None else Some xs.(count - 1))
        (Option.map (fun s -> s.S.maximum) pair))
      [ R.P50; R.P90; R.P95; R.P99 ])
    [ S.Linear; S.Nearest_rank; S.Rounded ];
  check (option value) "rounded reader after selection" (sorted S.Rounded R.P95 xs)
    (Option.map (fun s -> s.S.tail) (read t))

let check_small () =
  let rec visit depth samples =
    check_population samples;
    if depth > 0 then
      List.iter (fun v -> visit (depth - 1) (v :: samples)) [ 0.; 1.; 2. ]
  in
  visit 5 [];
  check_population [ -0.; 0.; -1.; Float.nan; Float.infinity; Float.neg_infinity ];
  check_population [ Float.max_float; Float.max_float; (Float.next_after 0. 1.); 0.; 1. ];
  check_population [ (Float.next_after 0. 1.); Float.next_after 1. 0.; 1.; Float.next_after 1. 2. ]

let check_boundaries () =
  let source = Random.State.make [| 50; 90; 95; 99 |] in
  for residue = 0 to 99 do
    let count = 100 + residue in
    let xs = List.init count (fun _ -> Random.State.float source 1e6) in
    check_population xs;
    check_population (List.rev xs);
    check_population (List.init count (fun i -> if i < residue then 10. else 0.))
  done

let check_writes_after_reads () =
  let t = S.create () in
  let read = S.reader ~population:t in
  let data = [ 1.; 1.; 0.; 0.; 0.; 10.; 1.; 0.; 4.; 3.; 3.; 2.; 100. ] in
  let rec go seen = function
    | [] -> ()
    | x :: rest ->
      S.add t x;
      let actual = S.summary_in_place S.Linear ~tail:P95 t in
      let xs = Array.of_list (x :: seen) in
      Array.sort Float.compare xs;
      check (option (float 0.)) "linear median after append"
        (sorted S.Linear R.P50 xs) (Option.map (fun s -> s.S.median) actual);
      check (option (float 0.)) "rounded p95 after append"
        (sorted S.Rounded R.P95 xs) (Option.map (fun s -> s.S.tail) (read t));
      go (x :: seen) rest
  in
  go [] data

let () =
  run "measured_samples"
    [ "observations",
      [ test_case "partition shapes and extreme finite values" `Quick check_small
      ; test_case "every hundredth and both endpoints" `Quick check_boundaries
      ; test_case "append after destructive selection" `Quick check_writes_after_reads ] ]
