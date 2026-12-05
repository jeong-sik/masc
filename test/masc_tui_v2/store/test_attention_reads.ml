(* Whether the reads an attention queue is built from were all answered.
   Each case asserts the state the store hands to a screen. Nothing here pins
   wording or layout. *)

open Masc_tui_core
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L

let read =
  Observed.read ~epoch:Epoch.initial ~since_ns:t0
    ~deadline_ns:(Clock.Mono.of_ns 9_000_000_000L)

let failure = Observed.failure ~reason:"HTTP 503" ~retryable:true ~at:t1

(* The model's epoch and clock while [read] is out and has time left. *)
let epoch = Epoch.initial
let now = t1
let later_epoch = Epoch.next epoch
let source_of slot = Attention_reads.source ~epoch ~now slot

(* One slot in each state a read can leave it in. The slot is polymorphic in
   what it holds, so the same states serve every field of the store. *)
let value () = Observed.known ~observed_at:t0 []
let absent () = Observed.absent
let unreported () = Observed.unreported
let loading () = Observed.reserve read Observed.unreported
let failed () = Observed.failed ~reason:"HTTP 503" ~retryable:true ~at:t1

(* A notice marked the value out of date. With no read sent it stays so. *)
let aged () = Observed.invalidate (value ())

(* The same, and the next read is out: what every change notice leaves until
   its answer comes. *)
let being_reread () = Observed.reserve read (aged ())

(* A notice came while a read was out; the answer to that read is already
   behind. *)
let answered_behind () =
  Observed.settle (Observed.answer ~observed_at:t1 [])
    (Observed.invalidate (Observed.reserve read (value ())))

let reread_failed () = Observed.settle (Observed.answer_failed failure) (value ())

(* The server had no answer ready: the value stays, out of date. *)
let not_ready () = Observed.settle Observed.answer_not_ready (value ())

(* Read again with nothing having said the value aged. *)
let value_being_read () = Observed.reserve read (value ())

let source_name : Attention_reads.source -> string = function
  | Settled -> "Settled"
  | Rereading -> "Rereading"
  | Stale -> "Stale"
  | Reread_failed -> "Reread_failed"
  | Unreported -> "Unreported"
  | Loading -> "Loading"
  | Failed -> "Failed"

let source =
  Alcotest.testable (fun ppf s -> Format.pp_print_string ppf (source_name s)) ( = )

let reads_name : Attention_reads.t -> string = function
  | Whole -> "Whole"
  | Some_rereading -> "Some_rereading"
  | Some_stale -> "Some_stale"
  | Some_reread_failed -> "Some_reread_failed"
  | Some_unreported -> "Some_unreported"
  | Some_loading -> "Some_loading"
  | Some_failed -> "Some_failed"

let reads =
  Alcotest.testable (fun ppf r -> Format.pp_print_string ppf (reads_name r)) ( = )

let test_each_slot_state_is_one_source_state () =
  let check label expected (slot : unit list Observed.t) =
    Alcotest.check source label expected (source_of slot)
  in
  check "a value that stands" Attention_reads.Settled (value ());
  check "an absent item is an answer" Attention_reads.Settled (absent ());
  check "a value read again with nothing having aged it" Attention_reads.Settled
    (value_being_read ());
  check "a value a notice aged, its next read out" Attention_reads.Rereading
    (being_reread ());
  check "a value a notice aged, no read out" Attention_reads.Stale (aged ());
  check "an answer a notice had already overtaken" Attention_reads.Stale
    (answered_behind ());
  check "a value kept when the server had no answer ready" Attention_reads.Stale
    (not_ready ());
  check "a value whose later read failed" Attention_reads.Reread_failed
    (reread_failed ());
  (* The slot holds the failure or the read that is out, not both. *)
  check "that read tried again: the slot no longer holds the failure"
    Attention_reads.Rereading
    (Observed.reserve read (reread_failed ()));
  check "a value being read again when another notice came" Attention_reads.Rereading
    (Observed.invalidate (being_reread ()));
  check "never read" Attention_reads.Unreported (unreported ());
  check "first read out" Attention_reads.Loading (loading ());
  check "first read out, and a notice came" Attention_reads.Loading
    (Observed.invalidate (loading ()));
  check "read again after a failure" Attention_reads.Loading
    (Observed.reserve read (failed ()));
  check "read failed with no value" Attention_reads.Failed (failed ())

(* [being_reread] waits on [read]: sent in the first epoch, with a deadline at
   nine seconds. *)
let test_a_read_that_cannot_answer_is_not_counted_as_out () =
  let at ~epoch ~now label expected (slot : unit list Observed.t) =
    Alcotest.check source label expected (Attention_reads.source ~epoch ~now slot)
  in
  at ~epoch ~now "in its epoch, in time" Attention_reads.Rereading (being_reread ());
  at ~epoch:later_epoch ~now "the epoch moved on, so its reply is dropped"
    Attention_reads.Stale (being_reread ());
  at ~epoch ~now:(Clock.Mono.of_ns 8_999_999_999L) "just before its deadline"
    Attention_reads.Rereading (being_reread ());
  at ~epoch ~now:(Clock.Mono.of_ns 9_000_000_000L) "at its deadline" Attention_reads.Stale
    (being_reread ());
  (* A first read: with no value to fall back on, the slot is as if unread. *)
  at ~epoch ~now "a first read in its epoch, in time" Attention_reads.Loading (loading ());
  at ~epoch:later_epoch ~now "a first read of an earlier epoch" Attention_reads.Unreported
    (loading ());
  at ~epoch ~now:(Clock.Mono.of_ns 8_999_999_999L) "a first read just before its deadline"
    Attention_reads.Loading (loading ());
  at ~epoch ~now:(Clock.Mono.of_ns 9_000_000_000L) "a first read at its deadline"
    Attention_reads.Unreported (loading ());
  (* The rest waits on no read. *)
  at ~epoch:later_epoch ~now "a fresh value read in an earlier epoch stands"
    Attention_reads.Settled (value_being_read ());
  at ~epoch:later_epoch ~now "a failed re-read is the same in any epoch"
    Attention_reads.Reread_failed (reread_failed ())

(* Every source state, with the state it gives alone and how bad that is.
   Each function is a total match, so a state added to either type does not
   compile here until it is placed. The list is written by hand. *)
let all_sources =
  Attention_reads.
    [ Settled; Rereading; Stale; Unreported; Loading; Reread_failed; Failed ]

let alone : Attention_reads.source -> Attention_reads.t = function
  | Settled -> Whole
  | Rereading -> Some_rereading
  | Stale -> Some_stale
  | Unreported -> Some_unreported
  | Loading -> Some_loading
  | Reread_failed -> Some_reread_failed
  | Failed -> Some_failed

(* Worse is larger: the order this file expects, written out apart from the
   store's own. *)
let rank : Attention_reads.t -> int = function
  | Whole -> 0
  | Some_rereading -> 1
  | Some_stale -> 2
  | Some_unreported -> 3
  | Some_loading -> 4
  | Some_reread_failed -> 5
  | Some_failed -> 6

let test_no_sources_is_whole () =
  Alcotest.check reads "no sources" Attention_reads.Whole
    (Attention_reads.of_sources [])

let test_settled_sources_are_whole () =
  Alcotest.check reads "all settled" Attention_reads.Whole
    (Attention_reads.of_sources Attention_reads.[ Settled; Settled; Settled ])

let test_one_source_gives_its_own_state () =
  List.iter
    (fun s ->
      Alcotest.check reads "one source" (alone s) (Attention_reads.of_sources [ s ]);
      Alcotest.check reads "among settled ones" (alone s)
        (Attention_reads.of_sources Attention_reads.[ Settled; s; Settled ]))
    all_sources

(* Every pair, in both orders: the worse of the two, whichever comes first. *)
let test_the_worst_source_decides () =
  List.iter
    (fun a ->
      List.iter
        (fun b ->
          let expected =
            if rank (alone a) >= rank (alone b) then alone a else alone b
          in
          Alcotest.check reads "a then b" expected (Attention_reads.of_sources [ a; b ]);
          Alcotest.check reads "b then a" expected (Attention_reads.of_sources [ b; a ]);
          Alcotest.check reads "worse" expected (Attention_reads.worse (alone a) (alone b)))
        all_sources)
    all_sources

(* The screens pass four and seven sources. One source decides wherever it
   stands among settled ones. *)
let test_a_source_decides_at_any_place () =
  List.iter
    (fun length ->
      List.iter
        (fun s ->
          List.iter
            (fun place ->
              let sources =
                List.init length (fun i -> if i = place then s else Attention_reads.Settled)
              in
              Alcotest.check reads
                (Printf.sprintf "%s at %d of %d" (source_name s) place length)
                (alone s)
                (Attention_reads.of_sources sources))
            (List.init length Fun.id))
        all_sources)
    [ 4; 7 ]

let test_a_failed_read_is_not_hidden_by_rows_that_were_read () =
  (* Three kinds of row were read and one read failed: the queue is not whole. *)
  Alcotest.check reads "failed among values" Attention_reads.Some_failed
    (Attention_reads.of_sources
       [
         source_of (value ());
         source_of (absent ());
         source_of (failed ());
         source_of (value ());
       ]);
  Alcotest.check reads "a value kept after a failed read" Attention_reads.Some_reread_failed
    (Attention_reads.of_sources
       [ source_of (value ()); source_of (reread_failed ()) ])

let test_a_failed_read_is_not_hidden_by_one_still_out () =
  (* A read that failed is known to have gone wrong. One that has not
     answered, or was not sent, does not take its place. *)
  List.iter
    (fun (label, pending) ->
      Alcotest.check reads (label ^ " beside a failed re-read")
        Attention_reads.Some_reread_failed
        (Attention_reads.of_sources [ source_of pending; source_of (reread_failed ()) ]);
      Alcotest.check reads (label ^ " beside a failed read") Attention_reads.Some_failed
        (Attention_reads.of_sources [ source_of (failed ()); source_of pending ]))
    [
      ("a first read out", loading ());
      ("a read not sent", unreported ());
      ("an aged value", aged ());
      ("a value being read again", being_reread ());
    ]

(* --- how much a screen makes of the state --- *)

let weight_name : Attention_reads.weight -> string = function
  | Quiet -> "Quiet"
  | Noted -> "Noted"
  | Alarming -> "Alarming"

let weight =
  Alcotest.testable (fun ppf w -> Format.pp_print_string ppf (weight_name w)) ( = )

let weight_rank : Attention_reads.weight -> int = function
  | Quiet -> 0
  | Noted -> 1
  | Alarming -> 2

let test_only_a_failed_read_alarms () =
  let check label expected slots =
    Alcotest.check weight label expected
      (Attention_reads.weight (Attention_reads.of_sources (List.map source_of slots)))
  in
  check "all read" Attention_reads.Quiet [ value (); absent () ];
  check "a value being read again" Attention_reads.Quiet [ value (); being_reread () ];
  check "an aged value" Attention_reads.Noted [ value (); aged () ];
  check "a read not sent" Attention_reads.Noted [ value (); unreported () ];
  check "a first read out" Attention_reads.Noted [ value (); loading () ];
  check "a failed re-read" Attention_reads.Alarming [ value (); reread_failed () ];
  check "a failed read" Attention_reads.Alarming [ value (); failed () ];
  check "a failed re-read beside a first read out" Attention_reads.Alarming
    [ loading (); reread_failed () ]

let test_the_weight_does_not_fall_as_the_state_gets_worse () =
  List.iter
    (fun a ->
      List.iter
        (fun b ->
          let a = alone a and b = alone b in
          if rank a <= rank b then
            Alcotest.(check bool)
              (Printf.sprintf "%s then %s" (reads_name a) (reads_name b))
              true
              (weight_rank (Attention_reads.weight a) <= weight_rank (Attention_reads.weight b)))
        all_sources)
    all_sources

(* --- the four reads behind the attention queue's rows --- *)

(* Tool approvals, Keeper asks, Channel Gate and Goals all read. *)
let all_read : Work_store.t =
  {
    Work_store.empty with
    tool_approvals = value ();
    asks = value ();
    gate_pending = value ();
    planning_goals = value ();
  }

let queue label expected work =
  Alcotest.check reads label expected (Work_store.attention_queue_reads ~epoch ~now work)

let test_the_queue_reads_its_four_sources () =
  queue "all four read" Attention_reads.Whole all_read;
  queue "nothing read yet" Attention_reads.Some_unreported Work_store.empty;
  (* Each of the four decides alone. *)
  queue "tool approvals failed" Attention_reads.Some_failed
    { all_read with tool_approvals = failed () };
  queue "Keeper asks failed" Attention_reads.Some_failed { all_read with asks = failed () };
  queue "Channel Gate failed" Attention_reads.Some_failed
    { all_read with gate_pending = failed () };
  queue "Goals failed" Attention_reads.Some_failed
    { all_read with planning_goals = failed () };
  queue "Goals never read" Attention_reads.Some_unreported
    { all_read with planning_goals = unreported () }

let test_a_change_notice_does_not_make_the_queue_incomplete () =
  (* A Task or a Goal changed: the Goals slot is read again. The rows are at
     most one round trip old, and the queue does not report a missing read. *)
  queue "Goals being read again" Attention_reads.Some_rereading
    { all_read with planning_goals = being_reread () };
  queue "the re-read failed" Attention_reads.Some_reread_failed
    { all_read with planning_goals = reread_failed () };
  queue "a failed re-read outranks one still out" Attention_reads.Some_reread_failed
    { all_read with planning_goals = reread_failed (); asks = being_reread () };
  (* A second notice came while the read was out. Its answer is already
     behind, and the slot holds no read until the next one is reserved. *)
  queue "an answer a second notice had overtaken" Attention_reads.Some_stale
    { all_read with gate_pending = answered_behind () }

let test_a_read_outside_the_four_does_not_change_the_queue () =
  queue "schedules failed" Attention_reads.Whole { all_read with schedules = failed () };
  queue "verifications failed" Attention_reads.Whole
    { all_read with verifications = failed () };
  queue "the Tasks read failed" Attention_reads.Whole { all_read with planning = failed () }

let test_the_queue_reads_what_the_inbox_names () =
  (* One list of reads serves the Work Inbox banner and this state. *)
  let work = { all_read with gate_pending = failed (); asks = loading () } in
  Alcotest.check reads "the same four, taken together"
    (Attention_reads.of_sources
       (List.map
          (fun (_source, slot) -> source_of slot)
          (Work_store.inbox_queue_reads work)))
    (Work_store.attention_queue_reads ~epoch ~now work);
  Alcotest.(check int) "four reads" 4 (List.length (Work_store.inbox_queue_reads work))

let test_a_read_of_an_earlier_epoch_is_counted_as_aged () =
  (* The session moved to a new epoch while the asks were being read again.
     The reply to that read is dropped, so nothing is on its way. *)
  let work = { all_read with asks = being_reread () } in
  Alcotest.check reads "in a later epoch" Attention_reads.Some_stale
    (Work_store.attention_queue_reads ~epoch:later_epoch ~now work);
  Alcotest.check reads "once the read is past its deadline" Attention_reads.Some_stale
    (Work_store.attention_queue_reads ~epoch ~now:(Clock.Mono.of_ns 60_000_000_000L) work)

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "masc_tui_v2 attention reads"
    [
      ( "source"
      , [
          case "each slot state is one source state"
            test_each_slot_state_is_one_source_state;
          case "a read that cannot answer is not counted as out"
            test_a_read_that_cannot_answer_is_not_counted_as_out;
        ] );
      ( "sources together"
      , [
          case "no sources is whole" test_no_sources_is_whole;
          case "settled sources are whole" test_settled_sources_are_whole;
          case "one source gives its own state" test_one_source_gives_its_own_state;
          case "the worst source decides" test_the_worst_source_decides;
          case "a source decides at any place" test_a_source_decides_at_any_place;
          case "a failed read is not hidden by rows that were read"
            test_a_failed_read_is_not_hidden_by_rows_that_were_read;
          case "a failed read is not hidden by one still out"
            test_a_failed_read_is_not_hidden_by_one_still_out;
        ] );
      ( "weight"
      , [
          case "only a failed read alarms" test_only_a_failed_read_alarms;
          case "the weight does not fall as the state gets worse"
            test_the_weight_does_not_fall_as_the_state_gets_worse;
        ] );
      ( "queue"
      , [
          case "the queue reads its four sources" test_the_queue_reads_its_four_sources;
          case "a change notice does not make the queue incomplete"
            test_a_change_notice_does_not_make_the_queue_incomplete;
          case "a read outside the four does not change the queue"
            test_a_read_outside_the_four_does_not_change_the_queue;
          case "the queue reads what the Inbox names"
            test_the_queue_reads_what_the_inbox_names;
          case "a read of an earlier epoch is counted as aged"
            test_a_read_of_an_earlier_epoch_is_counted_as_aged;
        ] );
    ]
