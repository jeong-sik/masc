(** [Otel_metric_store_core.metric_total] adds up the series filed under one
    name. [/health] reads three such totals per request, and the store holds a
    series for every label set of every metric, so a total reads only its own
    name's series.

    The store keeps its series behind a signature whose writes file a series
    under both its key and its name, and only when no series holds that key.
    These cases pin what a total counts: every series of its name, whichever
    call created it, and no series of another name. *)

open Alcotest
module Store = Otel_metric_store_core

let near = float 1e-9

let test_a_total_sums_its_own_series_and_no_other () =
  let name = "masc_test_metric_total_sums_total" in
  Store.inc_counter name ~labels:[ "lane", "a" ] ~delta:2.0 ();
  Store.inc_counter name ~labels:[ "lane", "b" ] ~delta:3.0 ();
  Store.register_counter ~name ~help:name ~labels:[ "lane", "c" ] ();
  Store.inc_counter (name ^ "_other") ~delta:100.0 ();
  check near "every series of the name and no other" 5.0 (Store.metric_total name);
  Store.inc_counter name ~labels:[ "lane", "a" ] ~delta:4.0 ();
  check near "a later update to a series already held" 9.0 (Store.metric_total name)
;;

(* Every call that can create a series creates one here, and every series is
   then moved off its starting value, so a series left out of its name's total
   shows as a wrong sum. *)
let test_every_way_in_counts_toward_its_name () =
  let counter = "masc_test_metric_total_created_total" in
  ignore (Store.declare_counter counter : string);
  Store.register_counter ~name:counter ~help:counter ~labels:[ "via", "register" ] ();
  Store.inc_counter counter ();
  Store.inc_counter counter ~labels:[ "via", "register" ] ~delta:2.0 ();
  Store.inc_counter counter ~labels:[ "via", "inc" ] ~delta:4.0 ();
  check
    near
    "counter series from declare, register and inc"
    7.0
    (Store.metric_total counter);
  let gauge = "masc_test_metric_total_gauge" in
  ignore (Store.declare_gauge gauge : string);
  Store.register_gauge ~name:gauge ~help:gauge ~labels:[ "via", "register" ] ();
  Store.set_gauge gauge 0.25;
  Store.set_gauge gauge ~labels:[ "via", "register" ] 0.5;
  Store.set_gauge gauge ~labels:[ "via", "set" ] 1.5;
  Store.inc_gauge gauge ~labels:[ "via", "inc" ] ~delta:2.0 ();
  Store.dec_gauge gauge ~labels:[ "via", "dec" ] ~delta:0.5 ();
  check
    near
    "gauge series from declare, register, set, inc and dec"
    3.75
    (Store.metric_total gauge);
  let histogram = "masc_test_metric_total_seconds" in
  ignore (Store.declare_histogram histogram : string);
  Store.register_histogram ~name:histogram ~help:histogram ~labels:[ "via", "register" ] ();
  Store.register_histogram_buckets histogram [ 1.0; 10.0 ];
  Store.observe_histogram histogram 2.5;
  Store.observe_histogram histogram ~labels:[ "via", "register" ] 0.5;
  Store.observe_histogram histogram ~labels:[ "via", "observe" ] 5.0;
  check near "the histogram's sum series" 8.0 (Store.metric_total histogram);
  check
    near
    "its count series, under their own name"
    3.0
    (Store.metric_total (Store.histogram_count_name histogram));
  (* 2.5 and 5.0 land in le=10 and +Inf; 0.5 in le=1, le=10 and +Inf. *)
  check
    near
    "its bucket series, under their own name"
    7.0
    (Store.metric_total (histogram ^ "_bucket"))
;;

(* A write to a series that already exists changes that series. Inserting it
   again under the same key would leave two series behind one key, and the
   name's total would count both. *)
let test_a_series_already_held_is_not_filed_again () =
  let lane = [ "lane", "a" ] in
  let gauge = "masc_test_metric_total_filed_once" in
  Store.set_gauge gauge ~labels:lane 0.5;
  Store.set_gauge gauge ~labels:lane 1.5;
  Store.register_gauge ~name:gauge ~help:gauge ~labels:lane ();
  check near "a gauge set twice counts its last value" 1.5 (Store.metric_total gauge);
  let counter = "masc_test_metric_total_filed_once_total" in
  Store.inc_counter counter ~labels:lane ~delta:2.0 ();
  Store.register_counter ~name:counter ~help:counter ~labels:lane ();
  check near "a counter registered after counting keeps one series" 2.0
    (Store.metric_total counter);
  check (option near) "and that series keeps its count" (Some 2.0)
    (Store.get_metric_value counter ~labels:lane ());
  let histogram = "masc_test_metric_total_filed_once_seconds" in
  Store.observe_histogram histogram ~labels:lane 3.0;
  Store.register_histogram ~name:histogram ~help:histogram ~labels:lane ();
  check near "a histogram registered after observing keeps one sum" 3.0
    (Store.metric_total histogram);
  check (option near) "and that sum keeps its value" (Some 3.0)
    (Store.get_metric_value histogram ~labels:lane ())
;;

(* Observing a histogram again moves the series the first observation filed:
   its sum, its count and every bucket the value falls in. *)
let test_a_second_observation_moves_the_same_series () =
  let lane = [ "lane", "a" ] in
  let histogram = "masc_test_metric_total_observed_twice_seconds" in
  Store.register_histogram_buckets histogram [ 1.0 ];
  Store.observe_histogram histogram ~labels:lane 0.5;
  Store.observe_histogram histogram ~labels:lane 0.25;
  check near "its sum" 0.75 (Store.metric_total histogram);
  check
    (option near)
    "held in one sum series"
    (Some 0.75)
    (Store.get_metric_value histogram ~labels:lane ());
  check near "its count" 2.0 (Store.metric_total (Store.histogram_count_name histogram));
  (* Both values land in le=1 and +Inf. *)
  check near "its buckets" 4.0 (Store.metric_total (histogram ^ "_bucket"))
;;

let test_a_name_never_written_totals_zero () =
  check near "no series" 0.0 (Store.metric_total "masc_test_metric_total_never_written")
;;

let test_named_snapshot_preserves_series_and_detaches_values () =
  let name = "masc_test_named_snapshot" in
  let labels = [ "action", "a"; "stage", "prepare" ] in
  Store.register_counter ~name ~help:"original help" ~labels ();
  Store.inc_counter name ~labels ~delta:2.0 ();
  Store.set_gauge name ~labels:[ "lane", "gauge" ] 3.5;
  ignore (Store.declare_counter name : string);
  for i = 1 to 1000 do
    Store.inc_counter (name ^ "_other") ~labels:[ "row", string_of_int i ] ()
  done;
  let ordered = List.sort (fun (a : Store.metric) b -> compare a.labels b.labels) in
  let expected =
    Store.snapshot ()
    |> List.filter (fun (metric : Store.metric) -> String.equal metric.name name)
    |> ordered
  in
  let captured = Store.snapshot_named name |> ordered in
  check int "all three series, including zero" 3 (List.length captured);
  check bool "name, help, type, value and original label order agree" true
    (expected = captured);
  let counter = List.find (fun (metric : Store.metric) -> metric.labels = labels) captured in
  Store.inc_counter name ~labels ~delta:4.0 ();
  check near "an update does not change a captured value" 2.0 counter.value;
  counter.value <- 999.0;
  check (option near) "a renderer cannot change the store" (Some 6.0)
    (Store.get_metric_value name ~labels ());
  let current =
    Store.snapshot_named name
    |> List.find (fun (metric : Store.metric) -> metric.labels = labels)
  in
  check near "the next snapshot observes the update" 6.0 current.value
;;

let test_named_snapshot_missing_name_is_empty () =
  check int "an unknown name has no series" 0
    (List.length (Store.snapshot_named "masc_test_named_snapshot_missing"))
;;

let test_snapshot_names_copies_the_union_once () =
  let histogram = "masc_test_selected_snapshot_seconds" in
  let count = Store.histogram_count_name histogram in
  let unrelated = histogram ^ "_other" in
  Store.register_histogram_buckets histogram [ 1. ];
  Store.observe_histogram histogram 0.25;
  Store.observe_histogram histogram ~labels:[ "worker", "a" ] 2.;
  Store.inc_counter unrelated ();
  let captured = Store.snapshot_names [ count; histogram; "missing"; histogram ] in
  let expected =
    Store.snapshot ()
    |> List.filter (fun (m : Store.metric) ->
      String.equal m.name histogram || String.equal m.name count)
  in
  check int "all requested series exactly once" 4 (List.length captured);
  check bool "sum and count rows only" true
    (List.sort compare expected = List.sort compare captured);
  Store.observe_histogram histogram 1.;
  check (float 0.) "old values stay detached" 4.25
    (List.fold_left (fun acc (m : Store.metric) -> acc +. m.value) 0. captured);
  check int "empty request has no rows" 0 (List.length (Store.snapshot_names []))
;;

let test_snapshot_names_during_observation () =
  let name = "masc_test_concurrent_snapshot_seconds" in
  let count = Store.histogram_count_name name in
  let bucket = name ^ "_bucket" in
  Store.register_histogram_buckets name [];
  Store.observe_histogram name 1.;
  let consistent () =
    match Store.snapshot_names [ name; count; bucket ] with
    | [ a; b; c ] -> Float.equal a.value b.value && Float.equal b.value c.value
    | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> false
  in
  let writer =
    Domain.spawn (fun () ->
      for _ = 1 to 1000 do Store.observe_histogram name 1. done)
  in
  let coherent = ref true in
  for _ = 1 to 1000 do
    if not (consistent ()) then coherent := false
  done;
  Domain.join writer;
  check bool "sum, count and +Inf come from the same observation" true !coherent;
  let final =
    Store.snapshot_names [ name; count; bucket ]
    |> List.map (fun (m : Store.metric) -> m.name, m.labels, m.value)
  in
  let expected =
    [ name, [], 1001.; count, [], 1001.; bucket, [ "le", "+Inf" ], 1001. ]
  in
  check (list (triple string (list (pair string string)) (float 0.)))
    "all writes reached the snapshot" (List.sort compare expected) (List.sort compare final)
;;

let reading ?(labels = []) ?(kind = Store.Gauge) name value : Store.metric =
  { name; labels; help = name; metric_type = kind; value }
;;

let publish rows =
  match Store.replace_runtime_observations rows with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let test_replace_runtime_observations () =
  let accumulated = "masc_test_persistent_total" in
  Store.inc_counter accumulated ();
  let name = "masc_test_current" and other = "masc_test_retired" in
  let left = reading name 10. in
  let right = reading ~labels:[ "source", "runtime" ] name 11. in
  publish [ left; right; reading other 0. ];
  left.value <- -1.;
  let held = Store.snapshot_named name in
  let total () = Store.metric_total name in
  check near "publishing copies values" 21. (total ());
  let refuse rows =
    match Store.replace_runtime_observations rows with
    | Ok () -> fail "accepted an ambiguous observation"
    | Error _ ->
      check near "preserves current sample" 21. (total ());
      check near "leaves the accumulator alone" 1. (Store.metric_total accumulated)
  in
  refuse [ right; right ];
  refuse [ reading ~kind:Counter name 5.; right ];
  refuse [ right; reading accumulated 0. ];
  refuse [ right; reading other Float.nan ];
  refuse [ reading ~kind:Counter name (-1.) ];
  let seen = List.find (fun (row : Store.metric) -> row.labels = []) held in
  seen.value <- 200.;
  check (option near) "reader holds a copy" (Some 10.) (Store.get_metric_value name ());
  publish [ reading name 12. ];
  check near "old labels no longer contribute" 12. (total ());
  check (option near) "old name absent" None (Store.get_metric_value other ());
  check int "old name absent in named reads" 0 (List.length (Store.snapshot_named other));
  Store.inc_counter accumulated ();
  check near "accumulator survived replacement" 2. (Store.metric_total accumulated);
  publish []
;;

let test_published_family_handoff () =
  let name = "masc_test_family_handoff" and other = "masc_test_stays_periodic" in
  let labels = ["role","reader"] in
  publish [reading name 5.;reading other 3.];
  Store.inc_counter name ~labels ();
  check near "a different label cannot claim a sampled name" 5. (Store.metric_total name);
  check (option near) "failed claim creates no key" None (Store.get_metric_value name ~labels ());
  publish [reading other 4.];
  Store.inc_counter name ~labels ();
  check near "an absent name can transfer to an accumulator" 1. (Store.metric_total name);
  check (option near) "old labels were removed" None (Store.get_metric_value name ());
  check bool "the periodic writer cannot take it back" true
    (Result.is_error (Store.replace_runtime_observations [reading other 9.;reading name 6.]));
  check near "the remaining periodic name is intact" 4. (Store.metric_total other);
  publish [];
  check near "the accumulator survives the next publication" 1. (Store.metric_total name)
;;

let test_histogram_family_ownership () =
  let family name = [name; Store.histogram_count_name name; name ^ "_bucket"] in
  let refused name =
    match Store.replace_runtime_observations [reading name 8.] with
    | Ok () -> fail ("periodic writer took a histogram name: " ^ name)
    | Error _ -> () in
  let registered = "masc_test_declared_buckets" in
  Store.register_histogram_buckets registered [1.];
  List.iter refused (family registered);
  check int "registering bounds creates no sample" 0 (List.length (Store.snapshot_names (family registered)));
  let declared = "masc_test_declared_histogram" in
  Store.register_histogram ~name:declared ~help:declared ();
  List.iter refused (family declared);
  let observed = "masc_test_lazy_histogram" in
  Store.observe_histogram observed 2.;
  List.iter refused (family observed);
  check near "sum retained" 2. (Store.metric_total observed);
  check near "count retained" 1. (Store.metric_total (Store.histogram_count_name observed))
;;

let test_histogram_collision_is_atomic () =
  let name = "masc_test_histogram_collision" in
  let count = Store.histogram_count_name name and bucket = name ^ "_bucket" in
  List.iter (fun owned ->
    publish [reading owned 7.];
    Store.observe_histogram name 5.;
    Store.register_histogram_buckets name [1.];
    ignore (Store.declare_histogram name : string);
    let rows = Store.snapshot_names [name;count;bucket] in
    check (list (pair string near)) "neither a partial update nor a partial declaration"
      [owned, 7.] (List.map (fun (row : Store.metric) -> row.name, row.value) rows);
    publish []) [count;bucket;name];
  Store.observe_histogram name 3.;
  check near "registration can recover when released" 3. (Store.metric_total name);
  check near "the refused sample did not change count" 1. (Store.metric_total count);
  check int "the refused bucket registration was discarded" 0 (List.length (Store.snapshot_named bucket))
;;

let test_runtime_observations_are_published_together () =
  let first = "masc_test_observation_row" and last = "masc_test_observation_stamp" in
  let send n =
    let x = float_of_int n in
    publish [ reading first x; reading last x ]
  in
  send 0;
  let writer = Domain.spawn (fun () -> for i = 1 to 1000 do send i done) in
  let coherent = ref true in
  for _ = 1 to 1000 do
    match Store.snapshot_names [first;last] with
    | [a;b] when Float.equal a.value b.value -> ()
    | _ -> coherent := false
  done;
  Domain.join writer;
  check bool "no mixed frame under replacement" true !coherent;
  check near "last sample visible" 1000. (Store.metric_total first);
  publish []
;;

module Key = Otel_metric_key.Index

let series =
  (* On OCaml 5.5 these first two inputs also share the cached hash.
     Their distinct identities must survive any hash function. *)
  [ "", []
  ; "", [ "", "" ]
  ; "value", [ "a", "b:c" ]
  ; "value", [ "a:b", "c" ]
  ; "value", [ "a", "b"; "a", "c" ]
  ; "value", [ "a", "c"; "a", "b" ]
  ; "value", [ "a", "b"; "a", "b" ]
  ; "value", [ "a", "b" ]
  ; "value", []
  ; "value", [ "", "" ]
  ; "value\000", [ "", "한글" ]
  ; "value", [ "\000", "한글" ]
  ]
;;

let test_series_identity () =
  let copy s = Bytes.to_string (Bytes.of_string s) in
  List.iter
    (fun (name, labels) ->
      let key = Key.make name labels in
      List.iter
        (fun (other, pairs) ->
          let duplicate =
            Key.make (copy other) (List.map (fun (k, v) -> copy k, copy v) pairs)
          in
          let same =
            String.equal
              (Otel_metric_key.metric_key name labels)
              (Otel_metric_key.metric_key other pairs)
          in
          check bool "stable and structured identities agree" same (Key.equal key duplicate);
          if same then
            List.iter
              (fun seed ->
                check int "equal keys share a hash for each seed"
                  (Key.seeded_hash seed key) (Key.seeded_hash seed duplicate))
              [ 0; 79 ])
        series)
    series
;;

let test_series_collision () =
  let module Table = Hashtbl.Make (struct
    type t = Key.t

    let equal = Key.equal
    let hash _ = 0
  end) in
  let table = Table.create 1 in
  List.iteri (fun i (name, labels) -> Table.replace table (Key.make name labels) i) series;
  List.iteri
    (fun i (name, labels) ->
      check int "colliding series keep independent values" i (Table.find table (Key.make name labels)))
    series
;;

let test_seeded_series () =
  let module Table = Hashtbl.MakeSeeded (Key) in
  let labels suffix = List.init 16 (fun i -> "shared", string_of_int i) @ [ "lane", suffix ] in
  List.iter
    (fun random ->
      let table = Table.create ~random 2 in
      let key suffix = Key.make "requests" (labels suffix) in
      Table.replace table (key "active") 1;
      Table.replace table (key "background") 2;
      check int "same labels resolve across allocations" 1 (Table.find table (key "active"));
      check int "the final label disambiguates the series" 2 (Table.find table (key "background")))
    [ false; true ]
;;

let test_store_keeps_ordered_labels () =
  let name = "masc_test_structured_series" in
  let prefix = List.init 16 (fun i -> "shared", string_of_int i) in
  let variants = List.map (fun (suffix, labels) -> prefix @ (("name", suffix) :: labels)) series in
  List.iteri
    (fun i labels -> Store.inc_counter name ~labels ~delta:(float_of_int (i + 1)) ())
    variants;
  List.iteri
    (fun i labels ->
      let expected = float_of_int (i + 1) in
      let copy = List.map (fun (k, v) -> k, Bytes.to_string (Bytes.of_string v)) labels in
      Store.inc_counter name ~labels:copy ~delta:expected ();
      check (option near) "a repeated write reaches exactly one original series"
        (Some (2. *. expected)) (Store.get_metric_value name ~labels ()))
    variants;
  check int "same prefix, independent series"
    (List.length variants) (List.length (Store.snapshot_named name))
;;

let () =
  run
    "otel_metric_total"
    [ ( "periodic observations"
      , [ test_case "replace only the periodic sample" `Quick test_replace_runtime_observations
        ; test_case "name ownership transfers only after withdrawal" `Quick
            test_published_family_handoff
        ; test_case "reserve the histogram family before its first sample" `Quick
            test_histogram_family_ownership
        ; test_case "conflicting histogram writes leave no partial cells" `Quick
            test_histogram_collision_is_atomic
        ; test_case "publish the sample and stamp together" `Quick
            test_runtime_observations_are_published_together ] )
    ; ( "identity"
      , [ test_case "structured keys preserve the stable identity" `Quick test_series_identity
        ; test_case "colliding keys remain distinct" `Quick test_series_collision
        ; test_case "default and randomized tables" `Quick test_seeded_series
        ; test_case "store preserves ordered label identity" `Quick test_store_keeps_ordered_labels
        ] )
    ; ( "totals"
      , [ test_case
            "a total sums its own series and no other"
            `Quick
            test_a_total_sums_its_own_series_and_no_other
        ; test_case
            "every way in counts toward its name"
            `Quick
            test_every_way_in_counts_toward_its_name
        ; test_case
            "a series already held is not filed again"
            `Quick
            test_a_series_already_held_is_not_filed_again
        ; test_case
            "a second observation moves the same series"
            `Quick
            test_a_second_observation_moves_the_same_series
        ; test_case
            "a name never written totals zero"
            `Quick
            test_a_name_never_written_totals_zero
        ; test_case
            "named snapshots preserve series and detach values"
            `Quick
            test_named_snapshot_preserves_series_and_detaches_values
        ; test_case
            "a missing name has an empty snapshot"
            `Quick
            test_named_snapshot_missing_name_is_empty
        ; test_case "a multi-name read copies the union once" `Quick
            test_snapshot_names_copies_the_union_once
        ; test_case "a multi-name read sees a complete observation" `Quick
            test_snapshot_names_during_observation
        ] )
    ]
;;
