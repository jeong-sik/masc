(* The curator's classification decisions, against the rules of RFC
   curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside and the
   walks in proofs/curator_narrowing/CuratorNarrowingLaws.v. A run drives one pass to
   its end with a reply for each batch sent; the frame and the kept size cut
   a request as Workspace_memory_request.prepare would. *)

module N = Masc.Workspace_memory_narrowing
module Ledger = Masc.Workspace_memory_ledger
module Request = Masc.Workspace_memory_request

let fact n : Ledger.fact_ref =
  Ledger.Ordinary { keeper_id = "keeper"; claim_sha256 = Printf.sprintf "f%d" n }
;;

let facts = List.map fact

let name : Ledger.fact_ref -> string = function
  | Ledger.Ordinary { claim_sha256; keeper_id = _ } -> claim_sha256
  | Ledger.Source_bound { claim_sha256; keeper_id = _; path = _ } -> claim_sha256
;;

let names list = List.map name list
let label numbers = List.map (Printf.sprintf "f%d") numbers
let first_lane = { N.lane = "lane-1"; requests = 0 }

let size =
  Alcotest.testable
    (fun ppf -> function
       | Request.Fill_frame -> Format.pp_print_string ppf "fill_frame"
       | Request.Up_to count -> Format.fprintf ppf "up_to %d" count)
    ( = )
;;

type reply =
  | Answered
  | Heard of (N.slot * N.word) list

let start ?(wake = N.Commit) ?(slots = [ "a" ]) ?(generation = first_lane) memory pending =
  N.start memory ~generation ~slots ~wake ~pending:(facts pending)
;;

(* Drives a pass to its end. [frame] is how many facts a request holds at
   most. Returns the memory and every batch sent with the slots walked. *)
let run ?(frame = max_int) memory pass ~reply =
  let rec loop memory pass sent_so_far =
    match N.next memory pass with
    | None -> memory, List.rev sent_so_far
    | Some request ->
      let room =
        match request.N.size with
        | Request.Fill_frame -> frame
        | Request.Up_to count -> min count frame
      in
      let sent = List.take room request.N.facts in
      let result =
        match reply sent request.N.slots with
        | Answered -> N.answered memory pass ~sent
        | Heard heard -> N.unanswered memory pass ~sent ~heard
      in
      (match result with
       | Ok (memory, pass) -> loop memory pass ((names sent, request.N.slots) :: sent_so_far)
       | Error error -> Alcotest.fail (N.error_to_string error))
  in
  loop memory pass []
;;

let batches sent = List.map fst sent
let check_batches message expected sent =
  Alcotest.(check (list (list string))) message (List.map label expected) (batches sent)
;;

let fresh ?(slots = [ "a" ]) () = N.empty first_lane ~slots

let all_refused () =
  let memory, pass = start (fresh ()) [ 1; 2; 3; 4 ] in
  run memory pass ~reply:(fun _ _ -> Heard [ "a", N.Unsized ])
;;

(* §4.2: a lane that refuses every request sets each fact aside after
   2N - 1 refused batches, and asks none of them again (bugs resend,
   rebuild_from_all). *)
let test_every_request_refused () =
  let memory, sent = all_refused () in
  check_batches
    "each refused batch splits in two and none is sent twice"
    [ [ 1; 2; 3; 4 ]; [ 1; 2 ]; [ 1 ]; [ 2 ]; [ 3; 4 ]; [ 3 ]; [ 4 ] ]
    sent;
  Alcotest.(check (list string))
    "every fact is set aside"
    (label [ 1; 2; 3; 4 ])
    (List.sort String.compare (names (N.set_aside memory)));
  Alcotest.(check bool) "nothing waits for the tick" false (N.waiting memory);
  let memory, pass = start ~wake:N.Tick memory [ 1; 2; 3; 4 ] in
  Alcotest.(check bool) "a tick pass asks nothing" true (Option.is_none (N.next memory pass))
;;

let poison sent _ = if List.mem (fact 2) sent then Heard [ "a", N.Unsized ] else Answered

(* §4.2 and §5: one refused fact is set aside and the others are classified
   in the same pass (bug fail_fast). *)
let test_poison_fact () =
  let memory, pass = start (fresh ()) [ 1; 2; 3 ] in
  let memory, sent = run memory pass ~reply:poison in
  check_batches "the pass goes on past each refusal" [ [ 1; 2; 3 ]; [ 1 ]; [ 2; 3 ]; [ 2 ]; [ 3 ] ] sent;
  Alcotest.(check (list string)) "only the refused fact is set aside" (label [ 2 ]) (names (N.set_aside memory));
  Alcotest.(check bool) "nothing waits for the tick" false (N.waiting memory)
;;

(* §4.2: an unusable answer and a missed deadline are not refusals. The fact
   waits, and the tick asks it again only at the slots that did not refuse
   it (bug aside_on_unusable). *)
let test_unspoken_slot_keeps_the_fact () =
  let slots = [ "a"; "b" ] in
  let memory, pass = start ~slots (fresh ~slots ()) [ 1 ] in
  let memory, _ =
    run memory pass ~reply:(fun _ _ -> Heard [ "a", N.Unusable; "b", N.Unsized ])
  in
  Alcotest.(check (list string)) "not set aside" [] (names (N.set_aside memory));
  Alcotest.(check bool) "waits for the tick" true (N.waiting memory);
  let memory, pass = start ~wake:N.Tick ~slots memory [ 1 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Heard [ "a", N.Sized ]) in
  Alcotest.(check (list (list string))) "the tick walks the slot that did not refuse" [ [ "a" ] ]
    (List.map snd sent);
  Alcotest.(check (list string)) "set aside once every slot refused" (label [ 1 ])
    (names (N.set_aside memory));
  let memory, pass = start ~slots (fresh ~slots ()) [ 2 ] in
  let memory, _ = run memory pass ~reply:(fun _ _ -> Heard [ "a", N.Overdue ]) in
  Alcotest.(check bool) "a missed deadline waits too" true (N.waiting memory);
  let memory, pass = start ~wake:N.Tick ~slots memory [ 2 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  Alcotest.(check (list (list string))) "the tick walks both slots" [ [ "a"; "b" ] ] (List.map snd sent)
;;

let refuse_over_two word sent _ = if List.length sent > 2 then Heard [ "a", word ] else Answered

(* §4.1: the size is kept only after a batch that came down by size
   refusals is answered, and later batches are cut to it (bug
   size_after_unsized). *)
let test_size_from_sized_refusals_only () =
  let memory, pass = start (fresh ()) [ 1; 2; 3; 4 ] in
  let memory, _ = run memory pass ~reply:(refuse_over_two N.Sized) in
  Alcotest.(check size) "kept after size refusals" (Request.Up_to 2) (N.size memory);
  let memory, pass = start memory [ 5; 6; 7 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "later batches are cut to it" [ [ 5; 6 ]; [ 7 ] ] sent;
  let memory, pass = start (fresh ()) [ 1; 2; 3; 4 ] in
  let memory, _ = run memory pass ~reply:(refuse_over_two N.Unsized) in
  Alcotest.(check size) "not kept after a refusal with no size" Request.Fill_frame (N.size memory);
  let slots = [ "a"; "b" ] in
  let memory, pass = start ~slots (fresh ~slots ()) [ 1; 2; 3; 4 ] in
  let memory, _ =
    run memory pass ~reply:(fun sent _ ->
      if List.length sent > 2 then Heard [ "a", N.Sized; "b", N.Unusable ] else Answered)
  in
  Alcotest.(check size) "not kept when another slot answered unusably" Request.Fill_frame
    (N.size memory)
;;

(* §4.3: a new generation, a request to start over and a new slot list
   each start from an empty memory (bug keep_floor). *)
let test_new_generation_empties_memory () =
  let memory, _ = all_refused () in
  let check_empty message (memory, pass) =
    Alcotest.(check (list string)) (message ^ ": nothing set aside") [] (names (N.set_aside memory));
    Alcotest.(check size) (message ^ ": no kept size") Request.Fill_frame (N.size memory);
    let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
    check_batches (message ^ ": every fact is asked again") [ [ 1; 2; 3; 4 ] ] sent
  in
  check_empty "lane" (start ~generation:{ N.lane = "lane-2"; requests = 0 } memory [ 1; 2; 3; 4 ]);
  check_empty "request" (start ~generation:{ N.lane = "lane-1"; requests = 1 } memory [ 1; 2; 3; 4 ]);
  check_empty "slots" (start ~slots:[ "a"; "b" ] memory [ 1; 2; 3; 4 ])
;;

(* §4.3: a pass that started before the generation changed writes nothing
   of what it hears and ends (bug late_write). *)
let test_older_pass_writes_nothing () =
  let memory, pass = start (fresh ()) [ 1 ] in
  let restarted = N.restart memory ~requests:1 in
  match N.unanswered restarted pass ~sent:(facts [ 1 ]) ~heard:[ "a", N.Unsized ] with
  | Error error -> Alcotest.fail (N.error_to_string error)
  | Ok (memory, pass) ->
    Alcotest.(check (list string)) "the refusal is not kept" [] (names (N.set_aside memory));
    Alcotest.(check bool) "the pass ends" true (Option.is_none (N.next memory pass))
;;

(* §4.1 and §4.4: a fresh batch that met only quiet slots waits. A pass a
   commit woke does not ask it; the next tick pass asks it with the new
   facts as one batch (bug no_quiet_memory). *)
let test_quiet_batch_waits_for_the_tick () =
  let memory, pass = start (fresh ()) [ 1; 2; 3 ] in
  let memory, _ = run memory pass ~reply:(fun _ _ -> Heard []) in
  Alcotest.(check bool) "waits" true (N.waiting memory);
  let memory, pass = start memory [ 1; 2; 3; 4 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "a commit pass asks only the new fact" [ [ 4 ] ] sent;
  let memory, pass = start ~wake:N.Tick memory [ 1; 2; 3; 5 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "the tick asks the waiting facts with the new one" [ [ 1; 2; 3; 5 ] ] sent;
  Alcotest.(check bool) "nothing waits" false (N.waiting memory)
;;

(* §4.1: after the older half, the newer half is made again on its own; it
   does not take in the facts after it (bug rebuild_from_all). *)
let test_halves_stay_apart () =
  let memory, pass = start (fresh ()) [ 1; 2; 3 ] in
  let _, sent =
    run ~frame:2 memory pass ~reply:(fun sent _ ->
      if List.length sent > 1 then Heard [ "a", N.Unsized ] else Answered)
  in
  check_batches "each half alone, then the fact the frame left out" [ [ 1; 2 ]; [ 1 ]; [ 2 ]; [ 3 ] ] sent
;;

(* §5: an unusable answer and a missed deadline narrow a batch. *)
let test_unusable_or_overdue_batch_narrows () =
  List.iter
    (fun word ->
       let memory, pass = start (fresh ()) [ 1; 2 ] in
       let _, sent =
         run memory pass ~reply:(fun sent _ -> if List.length sent > 1 then Heard [ "a", word ] else Answered)
       in
       check_batches "narrowed" [ [ 1; 2 ]; [ 1 ]; [ 2 ] ] sent)
    [ N.Unusable; N.Overdue ]
;;

(* §4.1 and §4.4: halves that met only quiet slots are kept as they are.
   A commit pass leaves them; a tick pass asks its new facts first, then each
   half as it is. *)
let test_tick_asks_places_as_they_are () =
  let memory, pass = start (fresh ()) [ 1; 2; 3; 4 ] in
  let memory, _ =
    run memory pass ~reply:(fun sent _ ->
      if List.length sent = 4 then Heard [ "a", N.Unsized ] else Heard [])
  in
  let memory, pass = start memory [ 1; 2; 3; 4 ] in
  Alcotest.(check bool) "a commit pass leaves the places" true (Option.is_none (N.next memory pass));
  let memory, pass = start ~wake:N.Tick memory [ 1; 2; 3; 4; 5 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "new facts first, then each place" [ [ 5 ]; [ 1; 2 ]; [ 3; 4 ] ] sent;
  Alcotest.(check bool) "nothing waits" false (N.waiting memory)
;;

(* §4.3: a fact that leaves the pending facts is forgotten, and asked as a
   new fact when it comes back. *)
let test_fact_change_forgets () =
  let memory, pass = start (fresh ()) [ 1; 2; 3 ] in
  let memory, _ = run memory pass ~reply:poison in
  let memory, _ = start memory [] in
  Alcotest.(check (list string)) "forgotten" [] (names (N.set_aside memory));
  let memory, pass = start memory [ 2 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "asked again" [ [ 2 ] ] sent
;;

let test_sent_must_lead_the_request () =
  let memory, pass = start (fresh ()) [ 1; 2; 3 ] in
  let refused = function
    | Error error -> N.error_to_string error
    | Ok _ -> "accepted"
  in
  Alcotest.(check string) "nothing sent"
    (N.error_to_string N.Not_a_prefix_of_the_request)
    (refused (N.answered memory pass ~sent:[]));
  Alcotest.(check string) "not the first facts"
    (N.error_to_string N.Not_a_prefix_of_the_request)
    (refused (N.answered memory pass ~sent:(facts [ 2 ])));
  let memory, empty_pass = start memory [] in
  Alcotest.(check string) "no request out" (N.error_to_string N.No_item)
    (refused (N.answered memory empty_pass ~sent:(facts [ 1 ])))
;;

let test_slot_pairs () =
  let words =
    [ N.Sized, true; N.Unsized, true; N.Unusable, false; N.Overdue, false; N.Quiet, false ]
  in
  let slots = [ "a"; "b" ] in
  List.iter
    (fun (a, refused_a) ->
       List.iter
         (fun (b, refused_b) ->
            let initial = start ~slots (fresh ~slots ()) [ 1 ] in
            let memory, _ =
              run (fst initial) (snd initial)
                ~reply:(fun _ _ -> Heard [ "outside", N.Sized; "b", b; "a", a ])
            in
            let all = refused_a && refused_b in
            Alcotest.(check (list string)) "only actual refusals set aside"
              (if all then label [ 1 ] else []) (names (N.set_aside memory));
            let memory, pass = start ~slots ~wake:N.Tick memory [ 1 ] in
            let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
            let eligible =
              (if refused_a then [] else [ "a" ]) @ (if refused_b then [] else [ "b" ])
            in
            Alcotest.(check (list (list string))) "next tick preserves eligible lane order"
              (if all then [] else [ eligible ]) (List.map snd sent))
         words)
    words
;;

let accepted = function Ok answer -> answer | Error e -> Alcotest.fail (N.error_to_string e)

let test_interrupted_split () =
  let pending = [ 1; 2; 3; 4 ] in
  let memory, pass = start (fresh ()) pending in
  let memory, _ =
    accepted (N.unanswered memory pass ~sent:(facts pending) ~heard:[ "a", N.Sized ])
  in
  (* The next walk did not run. The owner can stop when the provider rests
     or an internal failure interrupts the pass. *)
  let memory, pass = start ~wake:N.Tick memory (pending @ [ 5 ]) in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "new arrivals do not rebuild the refused batch" [ [ 5 ]; [ 1; 2 ]; [ 3; 4 ] ] sent;
  Alcotest.check size "keeps the original size evidence" (Request.Up_to 2) (N.size memory)
;;

let test_interrupted_newer_half () =
  let pending = [ 1; 2; 3 ] in
  let memory, pass = start (fresh ()) pending in
  let memory, pass =
    accepted (N.unanswered memory pass ~sent:(facts pending) ~heard:[ "a", N.Sized ])
  in
  let memory, pass = accepted (N.answered memory pass ~sent:(facts [ 1 ])) in
  let _, uninterrupted = run memory pass ~reply:(fun _ _ -> Answered) in
  let memory, resumed = start ~wake:N.Tick memory [ 2; 3 ] in
  let _, continued = run memory resumed ~reply:(fun _ _ -> Answered) in
  check_batches "newer half uses the learned cap" [ [ 2 ]; [ 3 ] ] uninterrupted;
  Alcotest.(check (list (list string))) "a pause does not widen the unsent half"
    (batches uninterrupted) (batches continued)
;;

let test_interrupted_prefix () =
  let pending = [ 1; 2; 3; 4; 5; 6 ] in
  let memory, pass = start (fresh ()) pending in
  let memory, _ =
    run memory pass ~reply:(fun rows _ ->
      if List.length rows = 6 then Heard [ "a", N.Unsized ] else Heard [])
  in
  let memory, pass = start ~wake:N.Tick memory pending in
  let memory, _ = accepted (N.answered memory pass ~sent:(facts [ 1 ])) in
  let memory, pass = start memory [ 2; 3; 4; 5; 6; 7 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "the unsent remainder cannot join new work" [ [ 7 ] ] sent;
  let memory, pass = start ~wake:N.Tick memory [ 2; 3; 4; 5; 6 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "both surviving siblings stay intact" [ [ 2; 3 ]; [ 4; 5; 6 ] ] sent
;;

let test_unsent_suffix_and_quiet_sibling () =
  let pending = [ 1; 2; 3; 4; 5; 6 ] in
  let memory, pass = start (fresh ()) pending in
  let memory, _ =
    run memory pass ~reply:(fun sent _ ->
      if List.length sent = 6 then Heard [ "a", N.Sized ] else Heard [])
  in
  let memory, pass = start ~wake:N.Tick memory pending in
  let memory, _ = accepted (N.answered memory pass ~sent:(facts [ 1 ])) in
  Alcotest.check size "the frame admitted one row" (Request.Up_to 1) (N.size memory);
  let memory, resumed = start ~wake:N.Tick memory [ 2; 3; 4; 5; 6 ] in
  let _, sent = run memory resumed ~reply:(fun _ _ -> Answered) in
  check_batches "only the unsent suffix is cut, the quiet sibling is retried as is"
    [ [ 2 ]; [ 3 ]; [ 4; 5; 6 ] ] sent
;;

let test_interrupted_quiet_tick () =
  let memory, pass = start (fresh ()) [ 1; 2 ] in
  let memory, _ = run memory pass ~reply:(fun _ _ -> Heard []) in
  let memory, _ = start ~wake:N.Tick memory [ 1; 2 ] in
  let memory, pass = start memory [ 1; 2; 3 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "an unstarted walk does not spend a tick" [ [ 3 ] ] sent
;;

(* The owner cannot force a timer wake, an unavailable reader or a
   replacement generation to coincide with the same cancellation. *)
let test_withdrawal_keeps_waiting_evidence () =
  let memory, pass = start (fresh ()) [1; 2] in
  let memory, _ = run memory pass ~reply:(fun _ _ -> Heard []) in
  let memory, tick = start ~wake:N.Tick memory [1; 2; 3; 4] in
  let memory, _ = accepted (N.input_changed memory tick ~sent:(facts [1; 2; 3]) ~affected:(facts [2])) in
  Alcotest.(check bool) "the former selection cannot publish" false (N.live memory tick);
  let drive expected label (memory, pass) =
    let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
    check_batches label expected sent
  in
  drive [[3]; [4]; [5]] "a commit skips waiting sources and keeps the older turn before arrivals"
    (start memory [5; 1; 3; 4]);
  drive [[1; 3]; [4]; [5]] "a tick may recover the waiting survivor"
    (start ~wake:N.Tick memory [5; 1; 3; 4]);
  drive [[1; 3]; [4]; [2]; [5]] "a subject with changed evidence follows those still waiting"
    (start ~wake:N.Tick memory [5; 1; 2; 3; 4]);
  drive [[5; 1; 3; 4]] "an unreadable store does not prove a replacement"
    (N.start memory ~generation:first_lane ~slots:["a"] ~wake:N.Tick
       ~unavailable:(fun f -> Ledger.compare_fact_ref f (fact 2) = 0) ~pending:(facts [5; 1; 3; 4]));
  drive [[5; 1; 3; 4]] "a new generation does not inherit the withdrawn grouping"
    (start ~generation:{ first_lane with requests = 1 } memory [5; 1; 3; 4]);
  let observed, _ = start memory [1; 2; 3; 4] in
  drive [[5; 1; 3; 4]] "the grouping applies only to the next observation"
    (start ~wake:N.Tick observed [5; 1; 3; 4])
;;

let test_quiet_turns () =
  let pending = [1; 2; 3] in
  let quiet, pass = start (fresh ()) pending in
  let quiet, _ = run quiet pass ~reply:(fun _ _ -> Heard []) in
  let interrupt memory row =
    let memory, tick = start ~wake:N.Tick memory pending in
    let sent = facts [row] in
    let memory, _ = accepted (N.input_changed memory tick ~sent ~affected:sent) in
    let memory, pass = start memory pending in
    Alcotest.(check bool) "commit spends no quiet turn" true (Option.is_none (N.next memory pass));
    N.reconcile_pending memory ~pending:(facts pending)
  in
  let memory = interrupt (interrupt quiet 1) 2 in
  let drive label expected (memory, pass) =
    let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
    check_batches label expected sent
  in
  let observed, tick = start ~wake:N.Tick memory pending in
  drive "both intervening commits preserved the third turn" [[3]; [1]; [2]] (observed, tick);
  drive "a tick without a walk consumes nothing" [[3]; [1]; [2]]
    (start ~wake:N.Tick observed pending);
  let quiet, _ = run observed tick ~reply:(fun _ _ -> Heard []) in
  drive "new silence consumes the prior turns" [pending] (start ~wake:N.Tick quiet pending);
  drive "no split for a missing retry" [[1; 3; 4]] (start ~wake:N.Tick memory [1; 3; 4]);
  drive "no split for an unreadable retry" [[1; 3; 4]]
    (N.start memory ~generation:first_lane ~slots:["a"] ~wake:N.Tick
       ~unavailable:(fun f -> Ledger.compare_fact_ref f (fact 2) = 0) ~pending:(facts [1; 2; 3; 4]));
  drive "reset forgets both the wait and the turns" [pending]
    (start ~generation:{first_lane with requests = 1} memory pending)
;;

let test_place_turns () =
  let refuse (memory, pass) rows =
    accepted (N.unanswered memory pass ~sent:(facts rows) ~heard:["a", N.Unsized])
  in
  let withdraw (memory, pass) rows =
    let sent = facts rows in
    let memory, _ = accepted (N.input_changed memory pass ~sent ~affected:sent) in
    Alcotest.(check bool) "withdrawal closes the old pass" false (N.live memory pass);
    memory
  in
  let drive label expected (memory, pass) =
    let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
    check_batches label expected sent
  in
  let pending = [1; 2; 3; 4; 5; 6] in
  let split = refuse (start (fresh ()) pending) pending in
  let memory = withdraw (refuse split [1; 2; 3]) [1] in
  let pending = pending @ [7; 8] in
  let memory = withdraw (refuse (start memory pending) [7; 8]) [7] in
  let memory = N.reconcile_pending memory ~pending:(facts pending) in
  drive "a commit cannot spend a turn" [[9]] (start memory (9 :: pending));
  let tick = start ~wake:N.Tick memory pending in
  drive "a second split cannot displace the earlier turns" [[2; 3]; [4; 5; 6]; [1]; [8]; [7]] tick;
  let memory = withdraw tick [2] in
  Alcotest.check size "a withdrawn prefix teaches no size" Request.Fill_frame (N.size memory);
  drive "fresh work first, then the waiting places, then the intact place"
    [[9]; [4; 5; 6]; [1]; [8]; [7]; [2; 3]] (start ~wake:N.Tick memory (9 :: pending));
  drive "temporary absence and departure leave a readable sibling in its turn"
    [[5; 6]; [1]; [8]; [2; 3]]
    (N.start memory ~generation:first_lane ~slots:["a"] ~wake:N.Tick
       ~unavailable:(fun f -> Ledger.compare_fact_ref f (fact 4) = 0)
       ~pending:(facts [1; 2; 3; 4; 5; 6; 8]));
  drive "a generation change resets places and order together" [pending]
    (start ~generation:{first_lane with requests = 1} memory pending)
;;

let test_response_is_single_use () =
  let memory, stale = start (fresh ()) [ 1; 2 ] in
  let memory, current =
    accepted (N.unanswered memory stale ~sent:(facts [ 1; 2 ]) ~heard:[ "a", N.Sized ])
  in
  let memory, ignored = accepted (N.answered memory stale ~sent:(facts [ 1; 2 ])) in
  Alcotest.(check bool) "an earlier question cannot be applied twice" true
    (Option.is_none (N.next memory ignored));
  let _, sent = run memory current ~reply:(fun _ _ -> Answered) in
  check_batches "the real continuation survives" [ [ 1 ]; [ 2 ] ] sent;
  let reset = N.restart memory ~requests:first_lane.requests in
  Alcotest.(check bool) "even an identical generation cannot revive a stale pass" true
    (Option.is_none (N.next reset current))
;;

let test_sent_cannot_exceed_size () =
  let memory, pass = start (fresh ()) [ 1; 2; 3; 4 ] in
  let memory, _ = run memory pass ~reply:(refuse_over_two N.Sized) in
  let memory, pass = start memory [ 5; 6; 7 ] in
  let sent = facts [ 5; 6; 7 ] in
  Alcotest.(check bool) "answer cannot exceed Up_to" true (Result.is_error (N.answered memory pass ~sent));
  Alcotest.(check bool) "nor can a rejection" true
    (Result.is_error (N.unanswered memory pass ~sent ~heard:[ "a", N.Unsized ]))
;;

let test_unique_pending () =
  let memory, pass = start (fresh ()) [ 2; 1; 2; 3; 1 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "one position per pending identity, in first-seen order" [ [ 2; 1; 3 ] ] sent
;;

let test_reconcile_without_a_walk () =
  let memory, pass = start (fresh ()) [ 1; 2; 3; 4 ] in
  let memory, _ = run memory pass ~reply:(refuse_over_two N.Sized) in
  let memory, pass = start memory [ 5; 6 ] in
  let refreshed = N.reconcile_pending memory ~pending:[] in
  Alcotest.check size "a quiet ledger preserves the lane's cap" (Request.Up_to 2) (N.size refreshed);
  Alcotest.(check bool) "an earlier request no longer owns a revision" false (N.live refreshed pass);
  Alcotest.(check bool) "stop also bars a current answer" false (N.live ~stopped:true memory pass)
;;

let test_partial_place () =
  let pending = [ 1; 2; 3; 4 ] in
  let memory, pass = start (fresh ()) pending in
  let memory, _ = run memory pass ~reply:(fun sent _ ->
    if List.length sent = 4 then Heard [ "a", N.Unsized ] else Heard []) in
  (* A missing head in one place, a missing tail in the other. *)
  let unavailable f = List.mem f (facts [ 1; 4 ]) in
  let memory, pass =
    N.start ~unavailable memory ~generation:first_lane ~slots:[ "a" ] ~wake:N.Tick
      ~pending:(facts [ 2; 3 ])
  in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "the readable siblings can both advance" [ [ 2 ]; [ 3 ] ] sent;
  let memory, pass = start memory [ 1; 4; 5 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "restored siblings stay separate from new work" [ [ 5 ] ] sent;
  let memory, pass = start ~wake:N.Tick memory [ 1; 4 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "restored siblings never rejoin" [ [ 1 ]; [ 4 ] ] sent
;;

let test_live_slot_history () =
  let slots = [ "a"; "b"; "c" ] in
  let memory, pass = start ~slots (fresh ~slots ()) [ 1; 2 ] in
  let memory, _ =
    run ~frame:1 memory pass ~reply:(fun sent _ ->
      if sent = facts [ 1 ] then Heard [ "a", N.Unsized ] else Answered)
  in
  let memory, pass =
    N.start ~unavailable:(( = ) (fact 1)) memory ~generation:first_lane ~slots
      ~wake:N.Tick ~pending:(facts [ 4 ])
  in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "another keeper can progress" [ [ 4 ] ] sent;
  let memory, pass = start ~slots memory [ 1; 1; 3 ] in
  let memory, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  check_batches "the mark isolates the restored fact" [ [ 3 ] ] sent;
  let refuse memory expected slot =
    let memory, pass = start ~slots ~wake:N.Tick memory [ 1 ] in
    let memory, sent = run memory pass ~reply:(fun _ _ -> Heard [ slot, N.Sized ]) in
    Alcotest.(check (list (list string))) "only eligible slots" [ expected ] (List.map snd sent);
    memory
  in
  let memory = refuse memory [ "b"; "c" ] "b" in
  let memory = refuse memory [ "c" ] "c" in
  let memory, pass = start ~slots ~wake:N.Tick memory [ 1 ] in
  Alcotest.(check bool) "no eligible slot" true (Option.is_none (N.next memory pass));
  let memory, _ = start ~slots memory [] in
  let memory, pass = start ~slots memory [ 1 ] in
  let _, sent = run memory pass ~reply:(fun _ _ -> Answered) in
  Alcotest.(check (list (list string))) "new occurrence" [ slots ] (List.map snd sent)
;;

let test_tick_wins () =
  Alcotest.(check bool) "tick with commit" true (N.combine_wake N.Commit N.Tick = N.Tick);
  Alcotest.(check bool) "commit with commit" true (N.combine_wake N.Commit N.Commit = N.Commit)
;;

let () =
  Alcotest.run
    "workspace_memory_narrowing"
    [ ( "rules"
      , [ Alcotest.test_case "every request refused" `Quick test_every_request_refused
        ; Alcotest.test_case "a poison fact" `Quick test_poison_fact
        ; Alcotest.test_case "an unspoken slot keeps the fact" `Quick test_unspoken_slot_keeps_the_fact
        ; Alcotest.test_case "size from size refusals only" `Quick test_size_from_sized_refusals_only
        ; Alcotest.test_case "a new generation empties the memory" `Quick test_new_generation_empties_memory
        ; Alcotest.test_case "an older pass writes nothing" `Quick test_older_pass_writes_nothing
        ; Alcotest.test_case "a quiet batch waits for the tick" `Quick test_quiet_batch_waits_for_the_tick
        ; Alcotest.test_case "halves stay apart" `Quick test_halves_stay_apart
        ; Alcotest.test_case "an unusable or overdue batch narrows" `Quick test_unusable_or_overdue_batch_narrows
        ; Alcotest.test_case "a tick asks places as they are" `Quick test_tick_asks_places_as_they_are
        ; Alcotest.test_case "a fact change forgets" `Quick test_fact_change_forgets
        ; Alcotest.test_case "the facts sent lead the request" `Quick test_sent_must_lead_the_request
        ; Alcotest.test_case "all pairs of slot outcomes" `Quick test_slot_pairs
        ; Alcotest.test_case "interrupted split" `Quick test_interrupted_split
        ; Alcotest.test_case "unsent newer half" `Quick test_interrupted_newer_half
        ; Alcotest.test_case "interrupted prefix" `Quick test_interrupted_prefix
        ; Alcotest.test_case "unsent suffix and quiet sibling" `Quick test_unsent_suffix_and_quiet_sibling
        ; Alcotest.test_case "interrupted quiet tick" `Quick test_interrupted_quiet_tick
        ; Alcotest.test_case "an input withdrawal preserves eligibility and generation boundaries" `Quick
            test_withdrawal_keeps_waiting_evidence
        ; Alcotest.test_case "withdrawn places wait their turn" `Quick test_place_turns
        ; Alcotest.test_case "quiet subjects keep their turn across commits" `Quick test_quiet_turns
        ; Alcotest.test_case "response is single use" `Quick test_response_is_single_use
        ; Alcotest.test_case "sent cannot exceed size" `Quick test_sent_cannot_exceed_size
        ; Alcotest.test_case "unique pending" `Quick test_unique_pending
        ; Alcotest.test_case "tick wins" `Quick test_tick_wins
        ; Alcotest.test_case "reconcile without a walk" `Quick test_reconcile_without_a_walk
        ; Alcotest.test_case "partial place" `Quick test_partial_place
        ; Alcotest.test_case "live slot history" `Quick test_live_slot_history
        ] )
    ]
;;
