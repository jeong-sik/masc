open Alcotest

module P = Alloc_profile
module T = Alloc_profile.For_testing

let keys sites = List.map (fun (site : P.site_totals) -> site.key) sites

let with_clean f =
  T.reset ();
  Fun.protect ~finally:T.reset f
;;

let test_tables_follow_the_block_lifecycle () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.01;
  let a1 = T.observe_alloc ~key:"a" ~n_samples:2 in
  let a2 = T.observe_alloc ~key:"a" ~n_samples:2 in
  let _a3 = T.observe_alloc ~key:"a" ~n_samples:2 in
  let b = T.observe_alloc ~key:"b" ~n_samples:5 in
  T.observe_promote b;
  T.observe_dealloc a1;
  T.observe_dealloc a2;
  let report = P.report ~top:10 in
  check (list string) "allocated: a (6) ahead of b (5)" [ "a"; "b" ] (keys report.allocated);
  check (list string) "live: b (5) ahead of a (2)" [ "b"; "a" ] (keys report.live);
  check (list string) "major: only b" [ "b" ] (keys report.major);
  check int "live samples" 7 report.live_samples;
  check int "allocated samples" 11 report.allocated_samples;
  check int "nothing allocated in the major heap directly" 0 report.direct_major_samples;
  (* 5 samples at one sample per hundred words estimate 500 words. *)
  check int "b live words" 500 (List.hd report.live).words;
  check int "major words" 500 report.major_words;
  check int "drained" 0 report.pending_events
;;

let test_direct_major_allocation_counts_as_major_not_promotion () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.1;
  let big = T.observe_alloc_in_major ~key:"big" ~n_samples:3 in
  let report = P.report ~top:5 in
  check int "major samples" 3 report.major_samples;
  check int "direct major samples" 3 report.direct_major_samples;
  check (list string) "live" [ "big" ] (keys report.live);
  T.observe_dealloc big;
  check int "freed" 0 (P.report ~top:5).live_samples
;;

let test_top_cuts_the_tables_not_the_totals () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.5;
  (* See below: only the table matters here, not the block handles. *)
  List.iter (fun key -> ignore (T.observe_alloc ~key ~n_samples:1)) [ "x"; "y"; "z" ];
  let report = P.report ~top:2 in
  check int "two rows" 2 (List.length report.allocated);
  check int "three samples counted" 3 report.allocated_samples;
  check int "six words estimated" 6 report.allocated_words;
  check int "three sites" 3 report.sites
;;

let test_no_rate_means_no_word_estimate () =
  with_clean @@ fun () ->
  (* See below: the block is never promoted or freed in this case. *)
  ignore (T.observe_alloc ~key:"k" ~n_samples:3);
  let report = P.report ~top:5 in
  check int "samples still counted" 3 report.allocated_samples;
  check int "words are zero without a rate" 0 report.allocated_words;
  check bool "not sampling" false report.sampling
;;

let test_sites_past_the_bound_fold_into_one () =
  with_clean @@ fun () ->
  for index = 1 to P.max_sites + 5 do
    (* See below: the site count is what the case checks, not the handles. *)
    ignore (T.observe_alloc ~key:(Printf.sprintf "site-%d" index) ~n_samples:1)
  done;
  let report = P.report ~top:1 in
  check int "table bound plus the overflow site" (P.max_sites + 1) report.sites;
  check int "every sample counted" (P.max_sites + 5) report.allocated_samples;
  check (list string) "the overflow site is the largest" [ P.overflow_site_key ]
    (keys report.allocated)
;;

(* A key built here has this test's own frames in it, so it is attributed and
   must not carry the marker. A window with nothing but skipped frames still
   produces a key -- it names the top library frames -- but it says up front
   that it found no caller, because those frames name how the bytes were built
   and not who asked for them. *)
let test_a_key_says_when_it_found_no_caller () =
  let attributed = P.key_of_callstack (Printexc.get_callstack 64) in
  check bool
    "a stack with masc frames is not marked"
    false
    (String.starts_with ~prefix:P.unattributed_marker attributed);
  let empty = P.key_of_callstack (Printexc.get_callstack 0) in
  check bool
    "a window with no caller is marked"
    true
    (String.starts_with ~prefix:P.unattributed_marker empty)
;;

let test_callstack_key_is_bounded_text () =
  let key = P.key_of_callstack (Printexc.get_callstack 64) in
  let lines = List.filter (fun line -> line <> "") (String.split_on_char '\n' key) in
  check bool "non-empty" true (lines <> []);
  check bool "at most the frames a key keeps" true (List.length lines <= P.frames_per_key)
;;

(* The scenario the callback rule exists for: with a real profile sampling
   at a high rate, [report] allocates while it holds the table lock, memprof
   callbacks run on this same thread at those allocations, and nothing may
   raise or be lost. *)
let test_report_under_a_live_profile_does_not_raise () =
  with_clean @@ fun () ->
  P.start ~sampling_rate:0.01;
  Fun.protect ~finally:P.stop @@ fun () ->
  let sink = ref [] in
  for _ = 1 to 20_000 do
    sink := Array.make 64 0 :: !sink
  done;
  let first = P.report ~top:5 in
  check bool "sampling" true first.sampling;
  check bool "samples were taken" true (first.allocated_samples > 0);
  sink := [];
  Gc.full_major ();
  (* Deallocation callbacks run at poll points after the collection; one
     report drains what has run, the next catches the stragglers. *)
  ignore (P.report ~top:5 : P.report); (* See above: this report only drains. *)
  let second = P.report ~top:5 in
  check bool "frees were reported after the sink was dropped" true
    (second.live_samples < first.live_samples);
  check int "nothing dropped" 0 second.dropped_samples
;;

let test_the_starting_domain_table_counts_only_its_own_allocations () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.01;
  (* See the wire case: the tables are what the case checks, not the handles. *)
  ignore (T.observe_alloc ~key:"pool" ~n_samples:9);
  ignore (T.observe_alloc_on_starting_domain ~key:"main" ~n_samples:4);
  ignore (T.observe_alloc_on_starting_domain ~key:"both" ~n_samples:2);
  ignore (T.observe_alloc ~key:"both" ~n_samples:1);
  let report = P.report ~top:10 in
  check (list string) "allocated: every domain" [ "pool"; "main"; "both" ]
    (keys report.allocated);
  check (list string) "starting domain: main (4) ahead of both (2), no pool"
    [ "main"; "both" ] (keys report.starting_domain_allocated);
  check int "allocated samples" 16 report.allocated_samples;
  check int "starting domain samples" 6 report.starting_domain_allocated_samples;
  check int "starting domain words" 600 report.starting_domain_allocated_words
;;

(* A real profile: this domain starts it and allocates, a domain it spawns
   allocates as much under another function. Both are in the total; the
   starting domain's table holds this domain's site and not the other's. *)
let allocate_arrays count =
  let sink = ref [] in
  for _ = 1 to count do
    sink := Array.make 64 0 :: !sink
  done;
  ignore (Sys.opaque_identity !sink : int array list)
;;

let allocate_on_the_starting_domain count = allocate_arrays count; ()
let allocate_on_a_spawned_domain count = allocate_arrays count; ()

let test_a_live_profile_tells_the_starting_domain_apart () =
  with_clean @@ fun () ->
  P.start ~sampling_rate:0.01;
  Fun.protect ~finally:P.stop @@ fun () ->
  allocate_on_the_starting_domain 20_000;
  Domain.join (Domain.spawn (fun () -> allocate_on_a_spawned_domain 20_000));
  let report = P.report ~top:50 in
  let names (site : P.site_totals) marker =
    (* A key is the call stack as text; the function's name is in it. *)
    let rec has_from index =
      index + String.length marker <= String.length site.key
      && (String.sub site.key index (String.length marker) = marker || has_from (index + 1))
    in
    has_from 0
  in
  let in_table table marker = List.exists (fun site -> names site marker) table in
  check bool "this domain's samples are counted" true
    (report.starting_domain_allocated_samples > 0);
  check bool "the spawned domain's samples are only in the total" true
    (report.allocated_samples > report.starting_domain_allocated_samples);
  check bool "the spawned domain's site is in the total table" true
    (in_table report.allocated "allocate_on_a_spawned_domain");
  check bool "this domain's site is in the starting-domain table" true
    (in_table report.starting_domain_allocated "allocate_on_the_starting_domain");
  check bool "the spawned domain's site is not" false
    (in_table report.starting_domain_allocated "allocate_on_a_spawned_domain")
;;

let test_wire_shape () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.1;
  (* See below: the wire shape is what the case checks, not the handle. *)
  ignore (T.observe_alloc ~key:"site\nframe2" ~n_samples:1);
  match P.report_to_yojson (P.report ~top:5) with
  | `Assoc fields ->
    List.iter
      (fun key -> check bool key true (List.mem_assoc key fields))
      [ "live"
      ; "major"
      ; "allocated"
      ; "starting_domain_allocated"
      ; "starting_domain_allocated_samples"
      ; "starting_domain_allocated_bytes"
      ; "dropped_samples"
      ; "pending_events"
      ; "sites"
      ];
    check bool "rate" true (List.mem ("sampling_rate", `Float 0.1) fields)
  | _ -> fail "object"
;;

let test_complete_counters_keep_unranked_sites_and_ids () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.1;
  let first = T.observe_alloc ~key:"first" ~n_samples:1 in
  for index=2 to 40 do
    ignore (T.observe_alloc ~key:(string_of_int index) ~n_samples:index)
  done;
  let before = P.counter_snapshot () in
  check int "every site, beyond the old top30" 40 (List.length before.counters);
  let ids = List.map (fun (row:P.site_counters) -> row.id) before.counters in
  let stacks = match P.callstacks ~expected:before.identity ids with
    | Ok stacks -> stacks
    | Error _ -> fail "lookup of captured IDs failed" in
  let first_id = fst (List.find (fun (_,key) -> String.equal key "first") stacks) in
  ignore (T.observe_alloc_on_starting_domain ~key:"first" ~n_samples:1000);
  T.observe_promote first;
  T.observe_dealloc first;
  let after = P.counter_snapshot () in
  check bool "same profile identity" true (before.identity=after.identity);
  check int "complete delta includes an initially low-ranked site" 1000
    (after.totals.allocated_samples-before.totals.allocated_samples);
  let row = List.find (fun (row:P.site_counters) -> row.id=first_id) after.counters in
  check int "same key keeps its ID" 1001 row.counts.allocated_samples;
  check int "main-domain allocation" 1000 row.counts.starting_domain_samples;
  check int "promotion" 1 row.counts.major_samples;
  check int "deallocation" 1000 row.counts.live_samples;
  check bool "duplicate lookup IDs collapse" true
    (P.callstacks ~expected:after.identity [first_id;first_id] = Ok [first_id,"first"]);
  let report = P.report ~top:1 in
  check int "counter total equals existing report total" report.allocated_samples after.totals.allocated_samples;
  check int "top still cuts only its own table" 1 (List.length report.allocated)
;;

let test_counter_lookup_rejects_stale_identity_and_unknown_ids () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.1;
  ignore (T.observe_alloc ~key:"old" ~n_samples:1);
  let before=P.counter_snapshot () in
  let old_id=(List.hd before.counters).id in
  let unknown=Option.get (P.site_id_of_int 2) in
  check bool "unknown ID is explicit" true
    (P.callstacks ~expected:before.identity [unknown] = Error (P.Unknown_site unknown));
  T.set_sampling_rate 0.2;
  check bool "rate transition rejects old identity" true
    (P.callstacks ~expected:before.identity [old_id] = Error P.Profile_changed);
  T.reset ();
  T.set_sampling_rate 0.1;
  ignore (T.observe_alloc ~key:"new" ~n_samples:1);
  let after=P.counter_snapshot () in
  check bool "reset does not alias an old identity" true (before.identity<>after.identity);
  check bool "old ID cannot resolve to a new stack" true
    (P.callstacks ~expected:before.identity [old_id] = Error P.Profile_changed);
  check bool "invalid numeric IDs cannot be constructed" true
    (P.site_id_of_int 0=None && P.site_id_of_int (-1)=None && P.site_id_of_int (P.max_sites+2)=None)
;;

let test_counter_snapshot_preserves_overflow_and_zero_live_rows () =
  with_clean @@ fun () ->
  T.set_sampling_rate 0.1;
  let freed=T.observe_alloc_in_major ~key:"freed" ~n_samples:3 in
  T.observe_dealloc freed;
  for index=1 to P.max_sites+4 do
    ignore (T.observe_alloc ~key:(string_of_int index) ~n_samples:1)
  done;
  let snapshot=P.counter_snapshot () in
  check int "bounded complete table" (P.max_sites+1) (List.length snapshot.counters);
  check int "overflow retains all samples" (P.max_sites+7) snapshot.totals.allocated_samples;
  check int "direct major is available per-site and in totals" 3 snapshot.totals.direct_major_samples;
  let overflow=Option.get snapshot.overflow_id in
  check bool "overflow ID resolves to its existing marker" true
    (P.callstacks ~expected:snapshot.identity [overflow]=Ok [overflow,P.overflow_site_key]);
  check bool "zero-live rows remain in complete counters" true
    (List.exists (fun (row:P.site_counters) -> row.counts.live_samples=0 && row.counts.allocated_samples=3)
      snapshot.counters)
;;

let test_draining_reopens_a_full_stack () =
  with_clean @@ fun () ->
  for _ = 1 to P.max_pending_events do
    ignore (T.observe_alloc ~key:"waiting" ~n_samples:1)
  done;
  check bool "a full stack refuses a new block" true
    (Option.is_none (T.admit_alloc ~key:"refused" ~n_samples:2));
  P.drain_pending ();
  check bool "a drained stack tracks the next block" true
    (Option.is_some (T.admit_alloc ~key:"tracked" ~n_samples:3));
  let report = P.report ~top:10 in
  check int "the refused block is counted as dropped" 2 report.dropped_samples;
  check int "what waited and the tracked block reached the table"
    (P.max_pending_events + 3) report.allocated_samples;
  check (list string) "the refused block has no site" [ "waiting"; "tracked" ] (keys report.allocated)
;;

let test_counter_reads_serialize_with_real_profile_transitions () =
  with_clean @@ fun () ->
  let running=Atomic.make true and failure=Atomic.make None in
  let reader=Thread.create (fun () ->
    try while Atomic.get running do
      let snapshot=P.counter_snapshot () in
      let sum=List.fold_left (fun n (row:P.site_counters) -> n+row.counts.allocated_samples) 0 snapshot.counters in
      if sum<>snapshot.totals.allocated_samples then failwith "partial counter copy";
      ignore (P.callstacks ~expected:snapshot.identity (List.map (fun (row:P.site_counters)->row.id) snapshot.counters));
      Thread.yield ()
    done with exn -> Atomic.set failure (Some exn)) () in
  Fun.protect ~finally:(fun () -> P.stop (); Atomic.set running false; Thread.join reader) (fun () ->
    for _=1 to 3 do
      P.start ~sampling_rate:0.01;
      allocate_on_the_starting_domain 5000;
      let snapshot=P.counter_snapshot () in
      check bool "real allocations are captured" true (snapshot.totals.allocated_samples>0);
      let invalid_rejected = try P.start ~sampling_rate:2.0; false with Invalid_argument _ -> true in
      check bool "runtime rejects an invalid rate" true invalid_rejected;
      check bool "failed start preserves valid profile identity" true
        (snapshot.identity=(P.counter_snapshot ()).identity);
      check bool "failed start leaves the valid sampler running" true (P.counter_snapshot ()).sampling;
      P.stop ();
      check bool "stop invalidates captured identity" true
        (P.callstacks ~expected:snapshot.identity []=Error P.Profile_changed)
    done);
  check bool "concurrent lifecycle reader did not raise" true (Atomic.get failure=None)
;;

let () =
  run
    "alloc_profile"
    [ ( "tables"
      , [ test_case "lifecycle" `Quick test_tables_follow_the_block_lifecycle
        ; test_case "direct major" `Quick test_direct_major_allocation_counts_as_major_not_promotion
        ; test_case "top" `Quick test_top_cuts_the_tables_not_the_totals
        ; test_case "no rate" `Quick test_no_rate_means_no_word_estimate
        ; test_case "site bound" `Quick test_sites_past_the_bound_fold_into_one
        ; test_case "callstack key" `Quick test_callstack_key_is_bounded_text
        ; test_case "key says when unattributed" `Quick test_a_key_says_when_it_found_no_caller
        ; test_case "starting domain table" `Quick
            test_the_starting_domain_table_counts_only_its_own_allocations
        ; test_case "wire" `Quick test_wire_shape
        ; test_case "complete numeric counters and stable IDs" `Quick test_complete_counters_keep_unranked_sites_and_ids
        ; test_case "counter identity guards" `Quick test_counter_lookup_rejects_stale_identity_and_unknown_ids
        ; test_case "complete overflow and zero-live rows" `Quick test_counter_snapshot_preserves_overflow_and_zero_live_rows
        ; test_case "draining reopens a full stack" `Quick test_draining_reopens_a_full_stack
        ] )
    ; ( "profile"
      , [ test_case "report under sampling" `Quick test_report_under_a_live_profile_does_not_raise
        ; test_case "starting domain under sampling" `Quick
            test_a_live_profile_tells_the_starting_domain_apart
        ; test_case "counter readers during real profile transitions" `Quick
            test_counter_reads_serialize_with_real_profile_transitions
        ] )
    ]
;;
