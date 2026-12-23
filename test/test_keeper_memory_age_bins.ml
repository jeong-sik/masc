module Age_bins = Masc.Keeper_memory_age_bins

let now = 1_000_000_000.0
let hour = Masc_time_constants.hour
let day = Masc_time_constants.day

(* A fact first seen at 0 under a clock at [age]: the age is exact, with no
   rounding from subtracting it off a large clock. *)
let index bin = Option.get (List.find_index (( = ) bin) Age_bins.bins)
let index_at age = index (Age_bins.classify ~now:age 0.0)

(* The four exact edges, written out here rather than read from the module. *)
let exact_edges =
  [ "1h", Age_bins.Hour, hour, 1
  ; "1d", Age_bins.Day, day, 9
  ; "7d", Age_bins.Week, Masc_time_constants.days_to_seconds 7, 17
  ; "30d", Age_bins.Month, Masc_time_constants.days_to_seconds 30, 23
  ]
;;

let test_an_age_on_an_edge_starts_the_next_bin () =
  Alcotest.(check int) "24 bins" 24 (List.length Age_bins.bins);
  Alcotest.(check (list int)) "the bins run newest first"
    (List.init 24 Fun.id) (List.map index Age_bins.bins);
  Alcotest.(check int) "a first_seen ahead of now is in the newest bin" 0
    (index (Age_bins.classify ~now (now +. 100.0)));
  Alcotest.(check int) "a fact seen now is in the newest bin" 0 (index_at 0.0);
  List.iter
    (fun (label, edge, age, bin) ->
      Alcotest.(check int) (label ^ " starts its bin") bin (index (Age_bins.edge_bin edge));
      Alcotest.(check int) ("an age of exactly " ^ label) bin (index_at age);
      Alcotest.(check int) ("one second under " ^ label) (bin - 1) (index_at (age -. 1.0)))
    exact_edges;
  Alcotest.(check int) "a year is in the oldest bin" 23
    (index_at (Masc_time_constants.days_to_seconds 365))
;;

(* Between two edges the bins start on equal log steps: the age halfway
   (on the log axis) through step j of a span is in the span's bin j. *)
let test_the_bins_between_two_edges_are_equal_log_steps () =
  let spans =
    [ "1h to 1d", hour, day, 1, 8
    ; "1d to 7d", day, 7.0 *. day, 9, 8
    ; "7d to 30d", 7.0 *. day, 30.0 *. day, 17, 6
    ]
  in
  List.iter
    (fun (label, low, high, first, steps) ->
      List.iter
        (fun step ->
          let age = low *. Float.pow (high /. low) ((float_of_int step +. 0.5) /. float_of_int steps) in
          Alcotest.(check int) (Printf.sprintf "%s, step %d" label step) (first + step) (index_at age))
        (List.init steps Fun.id))
    spans
;;

let test_the_edge_words_are_the_edges () =
  Alcotest.(check bool) "the edges, youngest first, in the units people read" true
    (List.map Age_bins.edge_span Age_bins.[ Hour; Day; Week; Month ]
     = Age_bins.[ Hours 1; Days 1; Days 7; Days 30 ])
;;

let total bins = List.fold_left (fun sum bin -> sum + Age_bins.count bins bin) 0 Age_bins.bins

let test_the_bins_add_up_to_the_facts () =
  Alcotest.(check int) "no facts" 0 (total (Age_bins.of_first_seen ~now []));
  let timestamps =
    [ now +. 10.0
    ; now -. 300.0
    ; now -. (2.0 *. hour)
    ; now -. (10.0 *. hour)
    ; now -. (2.0 *. day)
    ; now -. (10.0 *. day)
    ; now -. (90.0 *. day)
    ]
  in
  let bins = Age_bins.of_first_seen ~now timestamps in
  Alcotest.(check int) "every fact is counted once" (List.length timestamps) (total bins);
  Alcotest.(check int) "two facts under an hour" 2
    (Age_bins.count bins (List.hd Age_bins.bins));
  Alcotest.(check int) "one fact at 30 days or older" 1
    (Age_bins.count bins (List.nth Age_bins.bins 23))
;;

let test_json_holds_the_counts_newest_first () =
  let bins = Age_bins.of_first_seen ~now [ now; now -. (40.0 *. day) ] in
  Alcotest.(check string) "24 counts"
    ("[1," ^ String.concat "," (List.init 22 (fun _ -> "0")) ^ ",1]")
    (Yojson.Safe.to_string (Age_bins.to_json bins))
;;

let () =
  Alcotest.run
    "keeper_memory_age_bins"
    [ ( "bins"
      , [ Alcotest.test_case "an age on an edge starts the next bin" `Quick
            test_an_age_on_an_edge_starts_the_next_bin
        ; Alcotest.test_case "the bins between two edges are equal log steps" `Quick
            test_the_bins_between_two_edges_are_equal_log_steps
        ; Alcotest.test_case "the edge words are the edges" `Quick test_the_edge_words_are_the_edges
        ; Alcotest.test_case "the bins add up to the facts" `Quick test_the_bins_add_up_to_the_facts
        ; Alcotest.test_case "json holds the counts, newest first" `Quick
            test_json_holds_the_counts_newest_first
        ] )
    ]
;;
