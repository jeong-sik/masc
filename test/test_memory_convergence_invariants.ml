(** Convergence invariants of Memory molt requests and per-id history
    (task-4202, follow-up of the #54391 review):

    1. Held molt requests form a join semilattice: no request overwrites
       another, in the machine state and in any arrival order.
    2. Without a molt receiver, a run of growing commits logs the
       uninstalled-receiver warning once per (location, keeper_id, maximum_bytes).
    3. Compaction keeps per-id counters, so add -> retract -> add counts stay
       exact after the detail rows are folded. *)

open Alcotest
module Lattice = Masc.Pending_molt_lattice
module Lifecycle = Masc.Librarian_lifecycle
module Machine = Masc.Librarian_machine
module Render = Masc.Keeper_memory_os_render
module Archive = Masc.Librarian_archive
module Types = Masc.Keeper_memory_os_types

(* ===== 1. Pending molt lattice ===== *)

let compaction epoch_id = Lifecycle.Compaction_epoch_advanced { epoch_id }

let growth current_bytes threshold_bytes =
  Lifecycle.Memory_growth_molt_requested { current_bytes; threshold_bytes }
;;

let samples =
  let singles =
    List.map Lattice.of_trigger
      [ compaction 3
      ; compaction 7
      ; growth 900 200
      ; growth 950 200
      ; growth 950 300
      ]
  in
  let pairs = List.concat_map (fun a -> List.map (Lattice.join a) singles) singles in
  Lattice.bottom :: (singles @ pairs)
;;

let lattice_testable = testable (fun fmt t ->
    Format.pp_print_string fmt (Yojson.Safe.to_string (Lattice.to_json t))) Lattice.equal

let test_join_laws () =
  List.iter
    (fun a ->
       check lattice_testable "idempotent" a (Lattice.join a a);
       check lattice_testable "bottom is the identity" a (Lattice.join Lattice.bottom a);
       List.iter
         (fun b ->
            check lattice_testable "commutative" (Lattice.join a b) (Lattice.join b a);
            check bool "join is an upper bound" true (Lattice.leq a (Lattice.join a b));
            List.iter
              (fun c ->
                 check lattice_testable "associative"
                   (Lattice.join (Lattice.join a b) c)
                   (Lattice.join a (Lattice.join b c)))
              samples)
         samples)
    samples
;;

let test_compaction_and_growth_are_both_kept () =
  (* #54391 review: a request of one kind never replaces a held request of
     the other kind. *)
  let held = Lattice.latch (Lattice.latch Lattice.bottom (compaction 7)) (growth 900 200) in
  check bool "both reasons are held" true
    (Lattice.triggers held = [ compaction 7; growth 900 200 ]);
  check bool "the compaction labels the molt ask" true (Lattice.primary held = Some (compaction 7));
  let reversed = Lattice.latch (Lattice.latch Lattice.bottom (growth 900 200)) (compaction 7) in
  check lattice_testable "arrival order does not matter" held reversed;
  check bool "a later epoch replaces the held epoch" true
    (Lattice.triggers (Lattice.latch held (compaction 9)) = [ compaction 9; growth 900 200 ]);
  check bool "dropping a lapsed growth request keeps the compaction" true
    (Lattice.equal (Lattice.without_growth held) (Lattice.of_trigger (compaction 7)))
;;

let test_ownership_across_exchange () =
  let before = Lattice.of_trigger (compaction 7) in
  let taken, wakes = Lattice.offer Lattice.bottom (growth Int.max_int 200) in
  let earlier, second = Lattice.offer taken (compaction 8) in
  let later, wake_next = Lattice.offer Lattice.bottom (compaction 8) in
  check bool "only an empty mailbox schedules a wake" true (wakes && not second && wake_next);
  let published = Lattice.of_trigger (growth Int.max_int 201) in
  let stopped taken = Lattice.recover Before_follow ~before ~taken ~published in
  check lattice_testable "a failed observer cannot replay issued work" published
    (Lattice.recover Followed ~before ~taken:earlier ~published);
  check lattice_testable "racing the exchange preserves the same work"
    (stopped earlier) (Lattice.join (stopped taken) later);
  check bool "keep the newer epoch and break equal growth ties by threshold" true
    (Lattice.triggers (stopped earlier) = [ compaction 8; growth Int.max_int 201 ])
;;

let test_stopped_machine_keeps_both_reasons () =
  let tmp = Filename.get_temp_dir_name () in
  let place : Machine.place =
    { keeper_id = "lattice-keeper"
    ; memory_dir = Filename.concat tmp "lattice-keeper-memory"
    ; turns_dir = Filename.concat tmp "lattice-keeper-turns"
    }
  in
  let m0 = Machine.stopped ~lane:None ~last_ask:2 Masc.Librarian_store.Store_unwritable in
  let m1 = Machine.decide place m0 ~at:10.0 (Machine.Molts_requested (Lattice.of_trigger (compaction 7))) in
  let m2 = Machine.decide place m1 ~at:11.0 (Machine.Molts_requested (Lattice.of_trigger (growth 900 200))) in
  check bool "Stopped after epoch 7 and a growth request keeps both" true
    (Lattice.triggers m2.pending_molt = [ compaction 7; growth 900 200 ]);
  let m3 =
    Machine.decide place m2 ~at:12.0
      (Machine.Molts_requested (Lattice.of_trigger (compaction 5)))
  in
  check bool "an older epoch from the mailbox does not lower the held one" true
    (Lattice.triggers m3.pending_molt = [ compaction 7; growth 900 200 ])
;;

(* ===== 2. Uninstalled-receiver warning once per budget ===== *)

let mk_fact claim : Types.fact =
  Types.observed ~claim ~category:Types.Fact ~now:100.0
    ~origin:{ kind = Types.Authored; trace_id = "" }
;;

let test_payload_bytes () =
  let check_size ordinary_facts source_lines =
    let exact =
      List.map Render.render_fact ordinary_facts @ source_lines |> String.concat "\n" |> String.length
    in
    let measured = Render.measure_facts_budget ~maximum_bytes:exact ~ordinary_facts ~source_lines in
    check int "serialized byte count" exact measured.total_bytes;
    check bool "inclusive maximum" true (Render.facts_budget_fits measured);
    check int "same count for recheck" measured.total_bytes
      (Render.facts_payload_bytes ~ordinary_facts ~source_lines)
  in
  List.iter (fun ordinary ->
      List.iter (check_size ordinary) [ []; [""]; [""; ""]; ["한글"; "a\nb"] ])
    [ []; [mk_fact "x"]; [mk_fact "x"; mk_fact "🚲"] ];
  let join = Masc.Keeper_memory_budget_laws.Payload.join Int.max_int in
  check (option int) "last separator fits" (Some Int.max_int)
    (join (Some (Int.max_int - 1)) (Some 0));
  check (option int) "addition saturates" (Some Int.max_int)
    (join (Some Int.max_int) (Some Int.max_int))
;;

let over_budget ~maximum_bytes =
  Render.measure_facts_budget ~maximum_bytes
    ~ordinary_facts:[ mk_fact (String.make (maximum_bytes * 2) 'x') ]
    ~source_lines:[]
;;

let location : Render.location = { base_path = "first"; keepers_dir = "first/keepers" }

let test_uninstalled_receiver_warns_once () =
  Render.set_molt_receiver None;
  Render.reset_uninstalled_receiver_warnings_for_testing ();
  let budget = over_budget ~maximum_bytes:200 in
  check bool "the payload is past the threshold" false (Render.facts_budget_fits budget);
  Render.notify_molt_if_recommended ~location ~keeper_id:"k-a" (Render.Molt_recommended budget);
  Render.notify_molt_if_recommended ~location ~keeper_id:"k-a" (Render.Molt_recommended budget);
  check int "two consecutive excesses of one (keeper, budget) warn once" 1
    (Render.uninstalled_receiver_warning_count ());
  Render.notify_molt_if_recommended ~location ~keeper_id:"k-b" (Render.Molt_recommended budget);
  check int "another keeper is its own combination" 2 (Render.uninstalled_receiver_warning_count ());
  Render.notify_molt_if_recommended ~location ~keeper_id:"k-a"
    (Render.Molt_recommended (over_budget ~maximum_bytes:300));
  check int "another threshold is its own combination" 3 (Render.uninstalled_receiver_warning_count ());
  Render.set_molt_receiver None;
  Render.notify_molt_if_recommended ~location ~keeper_id:"k-a" (Render.Molt_recommended budget);
  check int "a new uninstall episode warns again" 4 (Render.uninstalled_receiver_warning_count ());
  Render.notify_molt_if_recommended ~location:{ base_path = "second"; keepers_dir = "second/keepers" }
    ~keeper_id:"k-a" (Render.Molt_recommended budget);
  check int "another workspace is its own receiver" 5 (Render.uninstalled_receiver_warning_count ());
  Render.reset_uninstalled_receiver_warnings_for_testing ()
;;

let test_backstop_edges () =
  let q = Int.max_int / 4 in
  List.iter (fun (maximum_bytes, expected) ->
    check int "saturated backstop" expected (Render.hard_backstop_bytes ~maximum_bytes))
    [ -1, 0; 0, 0; 1, 4; q, q * 4; q + 1, Int.max_int; Int.max_int, Int.max_int ]
;;

let test_evaluate_is_silent () =
  (* The decision itself no longer reports: a backstop past 4x with no
     receiver comes back as a value and changes no warning state. *)
  Render.set_molt_receiver None;
  Render.reset_uninstalled_receiver_warnings_for_testing ();
  let facts = [ mk_fact (String.make 4000 'y') ] in
  (match
     Render.evaluate_facts_budget ~origin:(Source_proposal location) ~keeper_id:"k-silent" ~previous_bytes:0 ~ordinary_facts:facts
       ~source_lines:[]
   with
   | Render.Within_threshold _ | Render.Molt_recommended _ | Render.Backstop_exceeded _ -> ());
  check int "evaluating leaves the warning count alone" 0
    (Render.uninstalled_receiver_warning_count ())
;;

(* ===== 3. Per-id counters across compaction ===== *)

let rec remove_tree path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
;;

let with_temp_dir f =
  let dir = Filename.temp_file "memory-convergence-" ".tmp" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)
;;

let source : Masc.Keeper_memory_os_current_types.source = { kind = Librarian; trace_id = "t" }

let change ~seq ?(added = []) ?(removed = []) () : Masc.Librarian_memory_change.t =
  { seq; revision = seq; at = Float.of_int seq; line_at = 0; source; added; removed }
;;

let retraction = Masc.Librarian_effects.Retracted { by = Masc.Librarian_effects.Keeper; reason = "r" }

let test_add_retract_add_survives_compaction () =
  with_temp_dir
  @@ fun dir ->
  let log_path = Filename.concat dir "keeper-log.jsonl" in
  let archive_path = Masc.Librarian_log_store.archive_path_of_log_path log_path in
  let flipped = mk_fact "added, retracted and added again" in
  let id = Types.memory_id flipped in
  let flips =
    [ change ~seq:1 ~added:[ flipped ] ()
    ; change ~seq:2 ~removed:[ flipped, retraction ] ()
    ; change ~seq:3 ~added:[ flipped ] ()
    ]
  in
  (* Enough later commits that the three above fall past the detail limit. *)
  let filler =
    List.init Archive.max_detailed_rows (fun i ->
      change ~seq:(i + 4) ~added:[ mk_fact (Printf.sprintf "filler %d" i) ] ())
  in
  let base = Result.get_ok (Archive.history log_path) in
  let before = Masc.Keeper_memory_id_history.of_history ~memory_id:id { base with changes = flips @ filler } in
  check int "before folding: two inserts" 2 before.inserted;
  check int "before folding: one retraction" 1 before.retracted;
  (match Archive.write_history ~archive_path { base with changes = flips @ filler } with
   | Ok () -> ()
   | Error detail -> fail detail);
  let folded = Result.get_ok (Archive.history log_path) in
  check bool "the flips were folded away" true (Option.is_some folded.folded);
  check bool "no Left row is left for the re-added id" true
    (List.for_all (fun (e : Archive.left) -> not (String.equal (Types.memory_id e.fact) id))
       folded.unsequenced);
  let after = Masc.Keeper_memory_id_history.of_history ~memory_id:id folded in
  check int "after folding: still two inserts" 2 after.inserted;
  check int "after folding: still one retraction" 1 after.retracted;
  check bool "after folding: the counts are exact" false after.lower_bound;
  check bool "no prefix was lost" false after.folded;
  let damaged =
    Masc.Keeper_memory_id_history.of_history ~memory_id:id { folded with unreadable = 1 }
  in
  check bool "damage limits counts" true damaged.lower_bound;
  check bool "a damaged detail does not erase prefix coverage" false damaged.folded;
  check bool "after folding: the last retraction time survives" true (after.last_retracted_at = Some 2.0);
  (match folded.id_counts with
   | Some counts ->
     check bool "the causal length says the id is held" true
       (Masc.Memory_id_clset.present (Masc.Memory_id_clset.find counts id))
   | None -> fail "compaction wrote no per-id counters");
  (* A second compaction keeps the counters it read. *)
  let more =
    List.init 5 (fun i ->
      change ~seq:(Archive.max_detailed_rows + 4 + i)
        ~added:[ mk_fact (Printf.sprintf "later %d" i) ] ())
  in
  (match
     Archive.write_history ~archive_path { folded with changes = folded.changes @ more }
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  let refolded = Result.get_ok (Archive.history log_path) in
  let again = Masc.Keeper_memory_id_history.of_history ~memory_id:id refolded in
  check int "after a second fold: two inserts" 2 again.inserted;
  check int "after a second fold: one retraction" 1 again.retracted;
  check bool "after a second fold: still exact" false again.lower_bound;
  check bool "second fold also retained the prefix" false again.folded;
  (* An older writer folded another commit without advancing the counter row. *)
  let boundary = Option.get folded.folded in
  let legacy_fold =
    { folded with
      folded = Some { boundary with through_seq = boundary.through_seq + 1 }
    ; changes = List.tl folded.changes @ more
    }
  in
  let before_refold = Masc.Keeper_memory_id_history.of_history ~memory_id:id legacy_fold in
  check bool "the counter row is behind the legacy fold" true before_refold.folded;
  (match Archive.write_history ~archive_path legacy_fold with
   | Ok () -> ()
   | Error detail -> fail detail);
  let after_refold =
    Masc.Keeper_memory_id_history.of_history ~memory_id:id
      (Result.get_ok (Archive.history log_path))
  in
  check bool "folding later details preserves the lower bound" true after_refold.folded
;;

let test_partial_history () =
  let module C = Masc.Memory_id_clset in
  let module Receipt = Masc.Keeper_memory_id_history in
  with_temp_dir @@ fun dir ->
  let log_path = Filename.concat dir "partial.jsonl" in
  let archive_path = Masc.Librarian_log_store.archive_path_of_log_path log_path in
  let read () = Result.get_ok (Archive.history log_path) in
  let base = read () in
  let fact = mk_fact "incomplete" in
  let memory_id = Types.memory_id fact in
  let changes =
    [ change ~seq:1 ~added:[fact] ()
    ; change ~seq:3 ~removed:[fact, retraction] ()
    ]
  in
  let publish history =
    match Archive.write_history ~archive_path history with
    | Error detail -> fail detail
    | Ok () -> read ()
  in
  let gap = publish { base with changes } in
  let receipt = Receipt.of_history ~memory_id gap in
  check int "known insert" 1 receipt.inserted;
  check int "known retraction" 1 receipt.retracted;
  check bool "missing sequence despite a valid footer" true receipt.lower_bound;
  check bool "a detail gap is not a fold" false receipt.folded;
  check bool "both surfaces mark incomplete counts" true (Archive.memory_id_counts gap).lower_bound;
  let ahead = C.record_commit C.empty ~seq:1 ~at:1. ~added:[memory_id] ~removed:[] in
  let overlap = publish { base with changes; id_counts = Some ahead } in
  let after = Receipt.of_history ~memory_id overlap in
  check int "no count from a detached copy" 0 after.inserted;
  check bool "a counter which overlaps detail is not exact" true after.lower_bound;
  check bool "preserve the overlapping archive" true
    (Result.is_error (Archive.write_history ~archive_path overlap))
;;

let test_verified_counter_block () =
  let module C = Masc.Memory_id_clset in
  with_temp_dir @@ fun dir ->
  let log_path = Filename.concat dir "counter-check.jsonl" in
  let archive_path = Masc.Librarian_log_store.archive_path_of_log_path log_path in
  let read () = Result.get_ok (Archive.history log_path) in
  let base = read () in
  let fact = mk_fact "cold counter" in
  let id = Types.memory_id fact in
  let trace = change ~seq:1 ~added:[fact] () :: change ~seq:2 ~removed:[fact, retraction] ()
              :: change ~seq:3 ~added:[fact] () ::
              List.init Archive.max_detailed_rows (fun i -> change ~seq:(i + 4) ()) in
  Result.get_ok (Archive.write_history ~archive_path { base with changes = trace });
  let intact = In_channel.with_open_bin archive_path In_channel.input_lines in
  let header, counter, detail = match intact with
    | header :: counter :: detail -> header, counter, detail
    | [] | [_] -> fail "expected a folded retraction with counters"
  in
  let count history = Archive.memory_id_counts history |> fun c -> C.find c id in
  check int "verified retraction" 1 (count (read ())).retracted;
  let restore rows = Fs_compat.save_file archive_path (String.concat "\n" rows ^ "\n") in
  let damaged label rows =
    restore (rows @ detail);
    let before = Fs_compat.load_file archive_path in
    let history = read () in
    check int (label ^ " rejected count") 0 (count history).retracted;
    check bool (label ^ " lower bound") true (Archive.memory_id_counts history).lower_bound;
    check bool (label ^ " refuse to overwrite") true
      (Result.is_error (Archive.write_history ~archive_path history));
    check string (label ^ " original preserved") before (Fs_compat.load_file archive_path)
  in
  let old_header = "[\"librarian.id_counts.v1\",3,false]" in
  let row n at = Yojson.Safe.to_string
    (`List [`String "librarian.id_count.v1"; `String id; `Int n; `Int 1; `Int 0; `Float at]) in
  damaged "more inserts than commits" [old_header; row 4 2.];
  let forged = match C.row_of_json (Yojson.Safe.from_string (row 4 2.)) with
    | Some (Id_row counts) -> C.record_commit counts ~seq:3 ~at:3. ~added:[] ~removed:[]
    | _ -> fail "counter fixture"
  in
  damaged "valid digest does not justify impossible counts"
    [Yojson.Safe.to_string (C.header_json forged); row 4 2.];
  damaged "legacy duplicate" [old_header; counter; counter];
  let seed = C.seed_from_removals C.empty [id, Retraction, 2.] in
  let scan = List.fold_left (fun current raw ->
    C.accept current (Option.get (C.row_of_json (Yojson.Safe.from_string raw))))
    C.start [row 0 2.; row 0 1.]
  in
  check bool "a join cannot erase conflicting headerless rows" true
    (Result.is_error (C.finish scan ~seed:(fun () -> seed)));
  damaged "orphan" [counter];
  damaged "missing row" [header];
  damaged "duplicate header" [header; header; counter];
  damaged "duplicate row" [header; counter; counter];
  damaged "malformed extra row" [header; counter; row (-1) 2.];
  let zero = C.accept C.start (Option.get (C.row_of_json (C.header_json seed))) in
  check bool "an empty block cannot discard inherited removals" true
    (Result.is_error (C.finish zero ~seed:(fun () -> seed)));
  let changed = `List [ `String "librarian.id_count.v1"; `String id; `Int 2; `Int 2; `Int 0; `Float 2. ] in
  damaged "same number of rows with different counts" [header; Yojson.Safe.to_string changed];
  restore ("[\"librarian.id_counts.v1\",3,false]" :: counter :: detail);
  let legacy = read () in
  check int "legacy counters survive" 1 (count legacy).retracted;
  check bool "legacy header cannot certify completeness" true (Archive.memory_id_counts legacy).lower_bound;
  Result.get_ok (Archive.write_history ~archive_path legacy);
  check bool "rewriting legacy data cannot erase uncertainty" true (Archive.memory_id_counts (read ())).lower_bound;
  restore [counter];
  let orphan = read () in
  check bool "even without a fold marker, an orphan is not exact" true
    (Archive.memory_id_counts orphan).lower_bound;
  check int "no retraction credited to a bare row" 0 (count orphan).retracted
;;

let test_saturated_counters () =
  let module C = Masc.Memory_id_clset in
  let row = `List [ `String "librarian.id_count.v1"; `String "id"; `Int Int.max_int;
                    `Int Int.max_int; `Int Int.max_int; `Float 1. ] in
  let full = match C.row_of_json row with
    | Some (Id_row counts) -> counts
    | _ -> fail "expected a counter row"
  in
  let current = C.find full "id" in
  check int "saturated length" Int.max_int (C.causal_length current);
  check bool "odd length survives overflow" true (C.present current);
  check bool "even length survives overflow" false (C.present { current with removed_otherwise = 0 });
  let counts = C.record_commit full ~seq:2 ~at:2. ~added:["id"]
      ~removed:["id", Retraction; "id", Other_removal] in
  let final = C.find counts "id" in
  check bool "saturated counters are lower bounds" true counts.lower_bound;
  check int "no wrapped inserts" Int.max_int final.inserted;
  check int "no wrapped retractions" Int.max_int final.retracted;
  check int "no wrapped removals" Int.max_int final.removed_otherwise;
  check (option (float 0.)) "latest time still advances" (Some 2.) final.last_retracted_at
;;

let test_clset_join_laws () =
  let module C = Masc.Memory_id_clset in
  let a = C.record_commit C.empty ~seq:1 ~at:1.0 ~added:[ "x"; "x"; "y" ] ~removed:[] in
  let b = C.record_commit a ~seq:2 ~at:2.0 ~added:[] ~removed:[ "x", C.Retraction ] in
  let c = C.seed_from_removals C.empty [ "z", C.Other_removal, 0.5 ] in
  check int "an id listed twice in one commit is one insert" 1 (C.find a "x").inserted;
  List.iter
    (fun (p, q) ->
       check bool "commutative" true (C.equal (C.join p q) (C.join q p));
       check bool "idempotent" true (C.equal (C.join p p) p))
    [ a, b; b, c; a, c ];
  check bool "associative" true (C.equal (C.join (C.join a b) c) (C.join a (C.join b c)));
  check bool "the join of a copy and its successor is the successor" true (C.equal (C.join a b) b);
  check bool "seeded counters are a lower bound" true c.lower_bound;
  check bool "an id that left has an even causal length" false (C.present (C.find b "x"))
;;

let () =
  run "memory_convergence_invariants"
    [ ( "pending_molt_lattice"
      , [ test_case "join laws" `Quick test_join_laws
        ; test_case "a second offer races the exchange" `Quick test_ownership_across_exchange
        ; test_case "compaction and growth are both kept" `Quick test_compaction_and_growth_are_both_kept
        ; test_case "stopped machine keeps both reasons" `Quick test_stopped_machine_keeps_both_reasons
        ] )
    ; ( "molt_warning_once"
      , [ test_case "uninstalled receiver warns once per budget" `Quick
            test_uninstalled_receiver_warns_once
        ; test_case "backstop edges" `Quick test_backstop_edges
        ; test_case "both readers charge the same joined bytes" `Quick test_payload_bytes
        ; test_case "evaluate_facts_budget is silent" `Quick test_evaluate_is_silent
        ] )
    ; ( "memory_id_clset"
      , [ test_case "add retract add survives compaction" `Quick
            test_add_retract_add_survives_compaction
        ; test_case "detail gap and counter overlap" `Quick test_partial_history
        ; test_case "verified counter block" `Quick test_verified_counter_block
        ; test_case "saturation" `Quick test_saturated_counters
        ; test_case "clset join laws" `Quick test_clset_join_laws
        ] )
    ]
;;
