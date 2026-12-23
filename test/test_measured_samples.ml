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
      | S.Strict_coverage -> xs.((n * percent) / 100)
      | S.Linear ->
        let lower = xs.(offset / 100) and upper = xs.((offset + 99) / 100) in
        let b = offset mod 100 in
        let a = 100 - b in
        (* Convert the actual binary samples to rationals exactly. Only
           the final conversion may round, including ties to even. *)
        let numerator = Q.(of_float lower * of_int a + of_float upper * of_int b) in
        Q.(to_float (numerator / of_int 100)))

let check_population data =
  let t = S.create () in
  List.iter (S.add t) data;
  let xs = List.filter (fun x -> Float.is_finite x && x >= 0.) data |> Array.of_list in
  Array.sort Float.compare xs;
  let count = Array.length xs in
  check int "measured count" count (S.length t);
  let value = float 0. in
  let cutoffs = S.nearest_ranks_in_place t in
  let cutoff key p project =
    check (option value) key (sorted S.Nearest_rank p xs) (Option.map project cutoffs)
  in
  cutoff "empirical median" R.P50 (fun c -> c.S.p50);
  cutoff "empirical p95" R.P95 (fun c -> c.S.p95);
  cutoff "empirical p99" R.P99 (fun c -> c.S.p99);
  check (option value) "empirical maximum"
    (if count = 0 then None else Some xs.(count - 1))
    (Option.map (fun c -> c.S.max_value) cutoffs);
  let read = S.reader ~population:t in
  List.iter (fun rule ->
    List.iter (fun p ->
      let expected = sorted rule p xs in
      let median = sorted rule R.P50 xs in
      let pair = S.summary_in_place rule ~tail:p t in
      check (option value) "median" median (Option.map (fun s -> s.S.median) pair);
      check (option value) "tail" expected (Option.map (fun s -> s.S.tail) pair);
      check (option value) "maximum"
        (if count = 0 then None else Some xs.(count - 1))
        (Option.map (fun s -> s.S.maximum) pair))
      [ R.P50; R.P90; R.P95; R.P99 ])
    [ S.Linear; S.Nearest_rank; S.Strict_coverage; S.Rounded ];
  check (option value) "rounded reader after selection" (sorted S.Rounded R.P95 xs)
    (Option.map (fun s -> s.S.tail) (read t))

let check_observations () =
  let a = S.create () and b = S.create ~capacity:2 () in
  List.iter (fun value ->
    match S.of_float value with
    | None -> check bool "only invalid values are absent" false
        (Float.is_finite value && value >= 0.)
    | Some measured ->
      check (float 0.) "preserved" value (measured :> float);
      S.add_measured a measured;
      S.add_measured b measured)
    [ -1.; Float.nan; Float.infinity; Float.neg_infinity; 0.; 5.; 0.; 8.; Float.max_float ];
  check int "valid" 5 (S.length a);
  check int "shared" 5 (S.length b);
  check (option (float 0.)) "zeroes participate" (Some 5.)
    (Option.map (fun s -> s.S.median) (S.summary_in_place S.Nearest_rank ~tail:R.P95 b));
  check (option (float 0.)) "both populations keep the peak" (Some Float.max_float)
    (Option.map (fun s -> s.S.tail) (S.summary_in_place S.Nearest_rank ~tail:R.P95 a))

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

let check_rounding () =
  let smallest = Float.next_after 0. 1. in
  let previous_max = Float.next_after Float.max_float 0. in
  let midpoint x y expected =
    let t = S.create () in
    S.add t x;
    S.add t y;
    check (option (float 0.)) "nearest even midpoint" (Some expected)
      (Option.map (fun s -> s.S.median) (S.summary_in_place S.Linear ~tail:R.P95 t))
  in
  midpoint 1. 9007199254740994. 4503599627370498.;
  midpoint smallest (2. *. smallest) (2. *. smallest);
  midpoint previous_max Float.max_float previous_max;
  (* The discarded fraction turns an even tie into a strict round-up. *)
  let near_tie a =
    check_population (List.init 46 (fun i -> if i = 45 then 0x1.ffffffffffffep+0 else a))
  in
  near_tie 0.;
  near_tie smallest;
  (* Choose populations so that p99 straddles the two runs at each
     nonzero hundredth. Include exponent gaps wider than a machine word. *)
  for n = 2 to 100 do
    List.iter (fun (a, b) ->
      check_population (List.init n (fun i -> if i = n - 1 then b else a)))
      [ smallest, Float.max_float
      ; previous_max, Float.max_float
      ; smallest, 7. *. smallest
      ; 0x1.dbdd59c0bc0fp-647, 0x1.60e8fdcc80c56p+148
      ; 0x0.cfe6cdcb6b9b5p-1022, 0x1.73ff9994117b5p-1019 ]
  done

let check_writes_after_reads () =
  let t = S.create ~capacity:4 () in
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

module Reservoir = S.Reservoir

let check_replacement () =
  let calls = ref [] in
  let draw bound =
    calls := bound :: !calls;
    match bound with
    | 2 -> 0
    | 3 -> 2
    | _ -> fail "unexpected draw"
  in
  let sample = Reservoir.create ~capacity:1 ~draw () in
  let read () = Reservoir.summary_in_place S.Strict_coverage ~tail:P95 sample in
  List.iter (Reservoir.add sample) [Float.nan; -1.; Float.infinity; Float.neg_infinity];
  check bool "no observation" true (Option.is_none (read ()));
  List.iter (Reservoir.add sample) [9.; 0.; Float.nan; 4.];
  check (list int) "one draw per valid overflow" [2; 3] (List.rev !calls);
  check int "all observations" 3 (Reservoir.seen sample);
  check int "bounded sample" 1 (Reservoir.retained sample);
  let summary = Option.get (read ()) in
  check (float 0.) "kept zero" 0. summary.median;
  check (float 0.) "exact evicted maximum" 9. summary.maximum;
  List.iter (fun draw ->
    let sample = Reservoir.create ~capacity:1 ~draw () in
    Reservoir.add sample 5.;
    (match Reservoir.add sample 10. with
     | exception Invalid_argument _ -> ()
     | _ -> fail "accepted an out-of-range draw");
    check int "failed draw keeps the population" 1 (Reservoir.seen sample);
    let summary = Option.get (Reservoir.summary_in_place S.Strict_coverage ~tail:P95 sample) in
    check (float 0.) "failed draw keeps the maximum" 5. summary.maximum)
    [ (fun _ -> -1); Fun.id ]

(* For a sample of two, lower and upper median reveal the entire selected
   pair. Count all equal-weight draw histories without relying on a seed
   or accepting a statistical tolerance. *)
let check_pair_distribution () =
  let population = 7 in
  let counts = Array.make_matrix population population 0 in
  let choices = Array.make (population + 1) 0 in
  let rec enumerate size =
    if size <= population then
      for draw = 0 to size - 1 do
        choices.(size) <- draw;
        enumerate (size + 1)
      done
    else (
      let sample = Reservoir.create ~capacity:2 ~draw:(Array.get choices) () in
      for i = 0 to population - 1 do Reservoir.add sample (float_of_int i) done;
      let read = Option.get (Reservoir.summary_in_place S.Nearest_rank ~tail:P95 sample) in
      let a = int_of_float read.median and b = int_of_float read.tail in
      counts.(a).(b) <- counts.(a).(b) + 1)
  in
  enumerate 3;
  let rec factorial n = if n = 0 then 1 else n * factorial (n - 1) in
  for i = 0 to population - 1 do
    for j = 0 to population - 1 do
      check int "pair frequency"
        (if i < j then factorial (population - 2) else 0) counts.(i).(j)
    done
  done

let check_reservoir_endpoints () =
  let sample = Reservoir.create ~capacity:5 ~draw:(fun bound -> bound - 6) () in
  let put = List.iter (Reservoir.add sample) in
  let read median tail peak =
    let observed = Option.get (Reservoir.summary_in_place S.Strict_coverage ~tail:P95 sample) in
    check (triple (float 0.) (float 0.) (float 0.)) "sample ranks and global maximum"
      (median, tail, peak) (observed.median, observed.tail, observed.maximum)
  in
  put [0.; 5.; 10.; 15.; 20.];
  put [3.; 3.; 3.; 3.; 3.];
  read 3. 3. 20.;
  put [Float.max_float];
  read 3. 3. Float.max_float;
  check int "constant storage after overflow" 5 (Reservoir.retained sample)

let () =
  run "measured_samples"
    [ "observations",
      [ test_case "share validated measurements" `Quick check_observations
      ; test_case "correct rounding at all hundredths" `Quick check_rounding
      ; test_case "partition shapes and extreme finite values" `Quick check_small
      ; test_case "every hundredth and both endpoints" `Quick check_boundaries
      ; test_case "append after destructive selection" `Quick check_writes_after_reads ]
    ; "reservoir",
      [ test_case "draw boundary and invalid durations" `Quick check_replacement
      ; test_case "every ordered draw history gives uniform pairs" `Quick check_pair_distribution
      ; test_case "refresh extrema after replacement" `Quick check_reservoir_endpoints ] ]
