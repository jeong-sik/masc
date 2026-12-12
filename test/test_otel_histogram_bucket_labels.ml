(** A bucket's [le] label must name the bound the comparison actually used.

    The label is produced from the registered bound, and a lossy rendering
    makes the exported bucket advertise a threshold the store never compared
    against: [Printf.sprintf "%g" 1048576.] yields ["1.04858e+06"], which
    parses back to 1048580. A dashboard reading that label would attribute
    observations to a bound four bytes away from the real one, and byte-scale
    bounds are exactly what a request-size histogram registers.

    The expected labels below are written as literals rather than re-derived
    from the bounds, so a change to the rendering has to be stated here to
    pass rather than silently agreeing with itself. *)

open Alcotest

let bucket_count ~name ~le =
  Otel_metric_store_core.metric_value_or_zero
    (name ^ "_bucket")
    ~labels:[ "le", le ]
    ()
;;

let observe_into ~name ~bounds value =
  Otel_metric_store_core.register_histogram_buckets name bounds;
  Otel_metric_store_core.observe_histogram name value
;;

(* MiB-scale bounds need more than six significant digits, which is where a
   default [%g] rendering starts losing them. *)
let test_mib_scale_bounds_keep_their_exact_label () =
  let name = "masc_test_histogram_mib_bounds" in
  observe_into ~name ~bounds:[ 262144.; 524288.; 1048576.; 2097152.; 16777216. ] 1.0;
  List.iter
    (fun le ->
       check
         (float 0.5)
         (Printf.sprintf "an observation below every bound lands in le=%s" le)
         1.
         (bucket_count ~name ~le))
    [ "262144"; "524288"; "1048576"; "2097152"; "16777216" ]
;;

(* Sub-second bounds must not pick up a spurious exponent or trailing dot. *)
let test_fractional_bounds_keep_their_exact_label () =
  let name = "masc_test_histogram_fractional_bounds" in
  observe_into ~name ~bounds:[ 0.001; 0.025; 0.5; 1.0; 2.5; 1000. ] 0.0;
  List.iter
    (fun le ->
       check
         (float 0.5)
         (Printf.sprintf "an observation below every bound lands in le=%s" le)
         1.
         (bucket_count ~name ~le))
    [ "0.001"; "0.025"; "0.5"; "1"; "2.5"; "1000" ]
;;

(* Without this, a label that named the wrong threshold would still satisfy the
   checks above, because nothing would have compared against it. *)
let test_bounds_below_the_observation_stay_empty () =
  let name = "masc_test_histogram_boundary" in
  observe_into ~name ~bounds:[ 1048576.; 2097152. ] 1_500_000.;
  check
    (float 0.5)
    "a bound below the observation stays empty"
    0.
    (bucket_count ~name ~le:"1048576");
  check
    (float 0.5)
    "a bound above the observation counts it"
    1.
    (bucket_count ~name ~le:"2097152")
;;

module Store = Otel_metric_store_core

let cell name labels le =
  Store.get_metric_value (name ^ "_bucket") ~labels:(("le", le) :: labels) ()
;;

let check_cell = check (option (float 0.))

let test_replacing_bounds_changes_only_future_observations () =
  let name = "masc_test_replaced_bounds" in
  let bucket = cell name [] in
  Store.observe_histogram name 10.;
  check_cell "unregistered" None (bucket "+Inf");
  Store.register_histogram_buckets name [ 2.; 1.; 2. ];
  Store.observe_histogram name Float.nan;
  Store.observe_histogram name Float.infinity;
  check_cell "non-finite values create no cells" None (bucket "2");
  Store.observe_histogram name 2.;
  check_cell "miss creates an explicit zero" (Some 0.) (bucket "1");
  check_cell "equal and repeated upper bounds" (Some 2.) (bucket "2");
  Store.register_histogram_buckets name [ 1.; 3. ];
  Store.observe_histogram name 0.5;
  check_cell "replaced bound freezes" (Some 2.) (bucket "2");
  check_cell "retained bound counts" (Some 1.) (bucket "1");
  check_cell "new bound has no backfill" (Some 1.) (bucket "3");
  Store.register_histogram_buckets name [];
  Store.observe_histogram name 0.;
  check_cell "no finite bounds" (Some 1.) (bucket "3");
  check_cell "infinite bucket survives replacements" (Some 3.) (bucket "+Inf");
  check (float 0.) "all finite sums" 12.5 (Store.metric_total name);
  check (float 0.) "all finite counts" 4.
    (Store.metric_total (Store.histogram_count_name name))
;;

let test_domains_share_cells_and_keep_label_order () =
  let name = "masc_test_concurrent_bounds" in
  let a = [ "keeper", "k"; "runtime_id", "r" ] in
  let b = List.rev a in
  let labels = ("le", "1") :: a in
  Store.inc_counter (name ^ "_bucket") ~labels ~delta:7. ();
  Store.register_histogram_buckets name [ 1.; 2. ];
  let record () =
    for _ = 1 to 100 do
      Store.observe_histogram name ~labels:a 1.;
      Store.observe_histogram name ~labels:b 2.
    done
  in
  let worker = Domain.spawn record in
  record ();
  Domain.join worker;
  check_cell "existing cell and both writers" (Some 207.) (cell name a "1");
  check_cell "ordered labels distinguish the second series" (Some 0.) (cell name b "1");
  check_cell "second series counts" (Some 200.) (cell name b "2");
  check_cell "one infinite bucket per series" (Some 200.) (cell name a "+Inf");
  check (float 0.) "sum across label sets" 600. (Store.metric_total name);
  check (float 0.) "count across label sets" 400.
    (Store.metric_total (Store.histogram_count_name name))
;;

let () =
  run
    "otel histogram bucket labels"
    [ ( "le labels"
      , [ test_case
            "MiB-scale bounds keep their exact label"
            `Quick
            test_mib_scale_bounds_keep_their_exact_label
        ; test_case
            "fractional bounds keep their exact label"
            `Quick
            test_fractional_bounds_keep_their_exact_label
        ; test_case
            "bounds below the observation stay empty"
            `Quick
            test_bounds_below_the_observation_stay_empty
        ; test_case "replacement affects future observations" `Quick
            test_replacing_bounds_changes_only_future_observations
        ; test_case "domains share cells and keep label order" `Quick
            test_domains_share_cells_and_keep_label_order
        ] )
    ]
;;
